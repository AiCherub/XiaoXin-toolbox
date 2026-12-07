// ThinkBookVPC — tiny bridge from user space to the Lenovo VPC2004 ACPI device.
//
// It only evaluates a fixed whitelist of VPC methods with a fixed whitelist of
// arguments, so the user-space app can never call arbitrary ACPI code.
#pragma once

#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>
#include <IOKit/IOLib.h>
#include <IOKit/acpi/IOACPIPlatformDevice.h>
#include <IOKit/acpi/IOACPITypes.h>
#include <sys/kauth.h>

// Must match ThinkBookKit/VPC.swift
enum TBVPCMethod : uint32_t {
    kTBMethodGBMD = 0,   // get battery mode            (no arg)
    kTBMethodSBMC = 1,   // set battery mode            (arg)
    kTBMethodHALS = 2,   // get hotkey/always-on state  (no arg)
    kTBMethodSALS = 3,   // set hotkey/always-on state  (arg)
    kTBMethodDYTC = 4,   // dynamic thermal control     (arg)
    kTBMethodKBLC = 5,   // keyboard backlight control  (arg)
    kTBMethodWMSK = 6,   // WMIU.WMSK(0, 2, arg): mute LEDs (1/2 mic on/off, 4/5 speaker on/off)
    kTBMethodCount
};

enum TBVPCSelector : uint32_t {
    kTBSelectorEvaluate = 0,   // in: method, arg   out: result
    kTBSelectorHasMethod = 1,  // in: method        out: 1/0
    kTBSelectorReadEC = 2,     // out: struct, kTBECSize bytes of EC RAM (read-only)
    kTBSelectorCount
};

// The ThinkBook 16p Gen 4 EC exposes its RAM as SystemMemory (DSDT: OperationRegion ERAX,
// SystemMemory, 0xFE0B0400, 0xFF under \_SB.PC00.LPCB.EC0). Temperatures and fan values live
// there but no ACPI method reads them, so the driver offers a read-only copy of the block.
// Before first use it checks the mapping against an EC field read through ACPI (B1DC, the
// battery design capacity at 0xCA), so on a machine with a different layout it refuses.
#define kTBECBase 0xFE0B0400ULL
#define kTBECSize 0x100
#define kTBECCheckField "B1DC"
#define kTBECCheckOffset 0xCA

class local_thinkbook_VPC : public IOService {
    OSDeclareDefaultStructors(local_thinkbook_VPC)

public:
    bool start(IOService *provider) override;
    void stop(IOService *provider) override;

    IOReturn evaluate(uint32_t method, uint32_t arg, uint32_t *result);
    bool hasMethod(uint32_t method);
    // Firmware notifications on VPC0 (hotkeys such as Fn+Q, mic mute, touchpad, airplane, mirror).
    // Supports both IdeaPad/ThinkBook VPCR/VPCW 16-bit event bitmask (kTBMessageVPCBitEvent)
    // and ThinkBook 16p G4 EC0.WEID notifications (kTBMessageVPCEvent).
    IOReturn message(UInt32 type, IOService *provider, void *argument) override;
    IOReturn readEC(uint8_t *out, uint32_t size);

private:
    IOACPIPlatformDevice *vpc = nullptr;
    IOACPIPlatformDevice *wmiu = nullptr;   // \_SB.WMIU / WMIL, for WMSK (found lazily)
    IOLock *lock = nullptr;
    IOACPIPlatformDevice *findWMIU();
    IOACPIPlatformDevice *findEC();
    IOACPIPlatformDevice *ec = nullptr;      // parent EC (H_EC / EC0 / PNP0C09), found lazily
    uint32_t vpcEventCount = 0;
    uint32_t vpcBitEventCount = 0;
    bool hasVPCBitEvents = false;
    int lastTouchpadHW = -1;                 // -1 unknown, 0 off, 1 on (dedupes EC reports)
    bool vpcWrite(uint32_t cmd, uint32_t data);
    bool vpcRead(uint32_t cmd, uint32_t *result);
    bool readVPCECData(uint32_t cmd, uint32_t *result);
    void publishState();

    // EC RAM (mapped lazily, read-only, uncached)
    IOMemoryDescriptor *ecDesc = nullptr;
    IOMemoryMap *ecMap = nullptr;
    int ecState = 0;   // 0 untested, 1 verified, -1 refused
    IOReturn mapEC();
    void copyEC(uint8_t *out, uint32_t size);
};

// Message sent to user-space interest clients of local_thinkbook_WMIU on each Lenovo
// special-key event (WMIU Notify 0xD0). The argument is the key code from _WED(0xD0).
#define kTBMessageSpecialKey iokit_vendor_specific_msg(0x54)
// VPC0 notification; argument = EC0.WEID (e.g. 0xF4 from EC query _Q44, 0xF5/0xF6 brightness).
#define kTBMessageVPCEvent iokit_vendor_specific_msg(0x55)
// GameZone WMI (\_SB.GZFD, _UID "GMZN") notification; argument = the notify code. Recorded only:
// the driver never calls GZFD._WED, which can change power settings by itself.
#define kTBMessageGameZoneEvent iokit_vendor_specific_msg(0x56)
// IdeaPad/ThinkBook VPC2004 bitmask event (via VPCR/VPCW, as in YogaSMC IdeaVPC / ideapad-laptop).
// Argument packs: ((uint32_t)vpc_bit << 16) | (data & 0xFFFF).
#define kTBMessageVPCBitEvent iokit_vendor_specific_msg(0x57)

// Attaches to the Lenovo "Super Hotkey" WMI device (\_SB.WMIU / WMIL, PNP0C14, _UID "LSK20" or "LSK").
class local_thinkbook_WMIU : public IOService {
    OSDeclareDefaultStructors(local_thinkbook_WMIU)

public:
    IOService *probe(IOService *provider, SInt32 *score) override;
    bool start(IOService *provider) override;
    void stop(IOService *provider) override;
    IOReturn message(UInt32 type, IOService *provider, void *argument) override;

private:
    IOACPIPlatformDevice *wmi = nullptr;
    uint32_t eventCount = 0;
    bool gameZone = false;          // attached to GZFD (record only) instead of WMIU/WMIL
    bool eventEnabledD0 = false;    // whether WED0(1) was called in start()
};

class local_thinkbook_VPCUserClient : public IOUserClient {
    OSDeclareDefaultStructors(local_thinkbook_VPCUserClient)

public:
    bool initWithTask(task_t owningTask, void *securityID, UInt32 type) override;
    bool start(IOService *provider) override;
    IOReturn clientClose() override;
    IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *args,
                            IOExternalMethodDispatch *dispatch, OSObject *target,
                            void *reference) override;

private:
    local_thinkbook_VPC *owner = nullptr;
    task_t task = nullptr;
};
