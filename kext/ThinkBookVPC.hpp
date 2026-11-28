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
    kTBSelectorCount
};

class local_thinkbook_VPC : public IOService {
    OSDeclareDefaultStructors(local_thinkbook_VPC)

public:
    bool start(IOService *provider) override;
    void stop(IOService *provider) override;

    IOReturn evaluate(uint32_t method, uint32_t arg, uint32_t *result);
    bool hasMethod(uint32_t method);

private:
    IOACPIPlatformDevice *vpc = nullptr;
    IOACPIPlatformDevice *wmiu = nullptr;   // \_SB.WMIU, for WMSK (found lazily)
    IOLock *lock = nullptr;
    IOACPIPlatformDevice *findWMIU();
    void publishState();
};

// Message sent to user-space interest clients of local_thinkbook_WMIU on each Lenovo
// special-key event (WMIU Notify 0xD0). The argument is the key code from _WED(0xD0).
#define kTBMessageSpecialKey iokit_vendor_specific_msg(0x54)

// Attaches to the Lenovo "Super Hotkey" WMI device (\_SB.WMIU, PNP0C14, _UID "LSK20").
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
