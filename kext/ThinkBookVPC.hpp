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
    kTBSelectorEvaluate = 0,           // in: method, arg   out: result
    kTBSelectorHasMethod = 1,          // in: method        out: 1/0
    kTBSelectorReadEC = 2,             // out: struct, kTBECSize bytes of EC RAM (read-only)
    kTBSelectorReadSensors = 3,        // out: TBSensorSnapshot (read-only; supports 16B legacy or 32B)
    kTBSelectorReadTouchpad = 4,       // out: 0 (disabled) / 1 (enabled) via VPCR(0x1B)
    kTBSelectorCompalKbdBacklight = 5, // in: op (0=get, 1=set), level (0..2)  out: level (0..2)
    kTBSelectorCount
};

enum TBSensorFlags : uint32_t {
    kTBSensorFlagCpuTemp     = 1U << 0,
    kTBSensorFlagGpuTemp     = 1U << 1,
    kTBSensorFlagFan1        = 1U << 2,
    kTBSensorFlagFan2        = 1U << 3,
    kTBSensorFlagMbTemp      = 1U << 4,  // Motherboard / Ambient (Compal TSR3 at 0x5E)
    kTBSensorFlagChargerTemp = 1U << 5,  // Charger IC / VRM (Compal TSR4 at 0x59)
    kTBSensorFlagBattVolt    = 1U << 6,  // Battery voltage in mV (Compal B1VT at 0x64..0x65)
    kTBSensorFlagBattCurr    = 1U << 7,  // Battery signed current in mA (Compal B1CR at 0x66..0x67)
};

struct TBSensorSnapshot {
    uint32_t flags;
    int32_t  cpuTempC;
    int32_t  gpuTempC;
    uint16_t fan1RPM;
    uint16_t fan2RPM;
    int32_t  mbTempC;
    int32_t  chargerTempC;
    int32_t  battVoltageMV;
    int32_t  battCurrentMA;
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

// Lenovo XiaoXin Pro 13 IML / S540-13IML (Compal KONA1 / CLEC36WW, ITE IT8227E EC) enables
// LDN 0x12 (PMC2) on I/O ports 0x6C (cmd/status) and 0x68 (data), unused by AppleACPIEC (0x62/0x66).
// Firmware exposes strictly read-only commands:
//   0x80: read ECF2 (0x00080300 + offset) — GPUT(0x46), TSR4(0x59), TSR3(0x5E), B1VT(0x64), B1CR(0x66), B1DC(0x76), CTMP(0xB4)
//   0xAE: read extended SRAM (0x00080500 + offset) — Fan 1 RPM (uint16 LE) at 0xC0, Fan 2 at 0xC2
#define kTBPMC2DataPort      0x68
#define kTBPMC2CmdPort       0x6C
#define kTBPMC2CmdReadECF2   0x80
#define kTBPMC2CmdReadExt    0xAE
#define kTBCompalGPUTOffset  0x46
#define kTBCompalTSR4Offset  0x59
#define kTBCompalTSR3Offset  0x5E
#define kTBCompalB1VTOffset  0x64
#define kTBCompalB1CROffset  0x66
#define kTBCompalB1DCOffset  0x76
#define kTBCompalHALS0Offset 0xB0
#define kTBCompalCTMPOffset  0xB4
#define kTBCompalFan1Offset  0xC0
#define kTBCompalFan2Offset  0xC2

// CLEC36WW 3-level keyboard backlight SRAM offsets relative to EC SRAM base (0x00080000):
//   0x0C20: target PWM duty (0=off, 50=low, 100=high)
//   0x0C21: level (0=off, 1=low, 2=high)
//   0x0C24: saved PWM duty (0=off, 50=low, 100=high)
#define kTBCompalKbdDutyOffset  0x0C20
#define kTBCompalKbdLevelOffset 0x0C21
#define kTBCompalKbdSavedOffset 0x0C24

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
    IOReturn readSensors(TBSensorSnapshot *out);
    IOReturn readTouchpadState(uint32_t *out);
    IOReturn compalKbdBacklight(uint32_t op, uint32_t level, uint32_t *outLevel);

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

    // EC RAM / Sensors (mapped or probed lazily, strictly read-only)
    IOMemoryDescriptor *ecDesc = nullptr;
    IOMemoryMap *ecMap = nullptr;
    int ecState = 0;   // 0 untested, 1 ThinkBook MMIO, 2 Compal PMC2, -1 refused
    IOReturn mapEC();
    IOReturn probeCompalPMC2();
    void copyEC(uint8_t *out, uint32_t size);
    bool pmc2WaitIBE();
    bool pmc2WaitOBF();
    bool pmc2ReadByte(uint8_t cmd, uint8_t offset, uint8_t *out);
    bool pmc2ReadWordLE(uint8_t cmd, uint8_t offset, uint16_t *out);

    // Optional ITE IT8227E independent I2EC/SMFI bridge for Compal 3-level keyboard backlight.
    // Verified strictly read-only against PMC2 B1DC/CTMP/HALS0 and valid backlight invariants
    // before any write is permitted; writes are hard-whitelisted to 0x0C20/0x0C21/0x0C24 only.
    int i2ecState = 0;       // 0 untested, 1 verified SuperIO D2, 2 verified SMFI 0x200, -1 refused
    uint16_t i2ecPort = 0;   // 0x2E / 0x4E (D2) or 0x200 (SMFI)
    uint16_t i2ecRamBase = 0;
    IOReturn probeCompalI2EC();
    uint8_t i2ecReadRaw(int mode, uint16_t port, uint16_t addr);
    void i2ecWriteKbdByte(uint16_t offset, uint8_t val);
    bool verifyCompalI2ECBackend(int mode, uint16_t port, uint16_t ramBase,
                                 uint16_t pmc2B1DC, uint8_t pmc2CTMP, uint8_t pmc2HALS0);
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
