#include "ThinkBookVPC.hpp"
#include <architecture/i386/pio.h>
#include <kern/clock.h>

#define LOG(fmt, ...) IOLog("ThinkBookVPC: " fmt "\n", ##__VA_ARGS__)

// Lenovo IdeaPad / ThinkBook VPC2004 EC read commands (from ideapad-laptop / YogaSMC IdeaVPC).
enum {
    kTBVPCCmdRVPC1          = 0x10,
    kTBVPCCmdRBLPower       = 0x18,
    kTBVPCCmdRNovo          = 0x19,
    kTBVPCCmdRVPC2          = 0x1A,
    kTBVPCCmdRTouchpad      = 0x1B,
    kTBVPCCmdRSpecialBtns   = 0x31,
};

static const char *kMethodNames[kTBMethodCount] = {
    "GBMD", "SBMC", "HALS", "SALS", "DYTC", "KBLC", "WMSK",
};

static bool isLenovoUtilityWMI(IOService *dev) {
    OSString *uid = OSDynamicCast(OSString, dev->getProperty("_UID"));
    return uid && (uid->isEqualTo("LSK20") || uid->isEqualTo("LSK"));
}

static bool isGameZoneWMI(IOService *dev) {
    OSString *uid = OSDynamicCast(OSString, dev->getProperty("_UID"));
    return uid && uid->isEqualTo("GMZN");
}

// ---------------------------------------------------------------------------
// Argument whitelist. Anything not listed here is refused with kIOReturnBadArgument.
// ---------------------------------------------------------------------------
static bool argumentAllowed(uint32_t method, uint32_t arg) {
    switch (method) {
    case kTBMethodGBMD:
    case kTBMethodHALS:
        return true; // getters, argument ignored

    case kTBMethodSBMC:
        // 3/5 conservation on/off, 7/8 rapid charge on/off
        return arg == 0x03 || arg == 0x05 || arg == 0x07 || arg == 0x08;

    case kTBMethodSALS:
        // 8/9 kbd light on/off, A/B always-on USB on/off, E/F Fn-lock on/off,
        // 12/13 always-on USB in battery mode off/on (note reversed parity verified in CLEC36WW!)
        return arg == 0x08 || arg == 0x09 || arg == 0x0A || arg == 0x0B ||
               arg == 0x0E || arg == 0x0F || arg == 0x12 || arg == 0x13;

    case kTBMethodDYTC: {
        uint32_t cmd = arg & 0x1FF;
        if (arg == 0x1FF) return true;             // reset -> balanced
        if (cmd == 0 || cmd == 2) return arg == cmd; // query / get
        if (cmd == 1) {                            // set
            uint32_t function = (arg >> 12) & 0xF;
            uint32_t mode     = (arg >> 16) & 0xF;
            uint32_t valid    = (arg >> 20) & 0xF;
            if ((arg & 0xFF000E00) != 0) return false; // stray bits
            if (valid > 1) return false;
            // MMC (0xB) with balance/perform/low-power, or CQL (0x1) toggle with balance
            if (function == 0xB) return mode == 0x2 || mode == 0x3 || mode == 0xF;
            if (function == 0x1) return mode == 0xF;
            return false;
        }
        return false;
    }

    case kTBMethodKBLC: {
        uint32_t cmd   = arg & 0xF;
        uint32_t type  = (arg >> 4) & 0xF;
        uint32_t level = (arg >> 16) & 0xF;
        if ((arg & 0xFFF0FF00) != 0) return false;
        if (cmd == 1) return type == 0;            // query type
        if (cmd == 2) return level == 0;           // get level
        if (cmd == 3) return level <= 3;           // set level (0 off .. 3 auto)
        return false;
    }

    case kTBMethodWMSK:
        // Lenovo LUD "set feature": mic-mute LED on/off (1/2), speaker-mute LED on/off (4/5)
        return arg == 0x01 || arg == 0x02 || arg == 0x04 || arg == 0x05;
    }
    return false;
}

// ===========================================================================
// local_thinkbook_VPC
// ===========================================================================
OSDefineMetaClassAndStructors(local_thinkbook_VPC, IOService)

bool local_thinkbook_VPC::start(IOService *provider) {
    if (!IOService::start(provider)) return false;

    vpc = OSDynamicCast(IOACPIPlatformDevice, provider);
    if (!vpc) {
        LOG("provider is not an ACPI device");
        return false;
    }
    vpc->retain();

    lock = IOLockAlloc();
    if (!lock) {
        OSSafeReleaseNULL(vpc);
        return false;
    }

    for (uint32_t m = 0; m < kTBMethodCount; m++) {
        LOG("%s %s", kMethodNames[m], hasMethod(m) ? "present" : "missing");
    }

    hasVPCBitEvents = (vpc->validateObject("VPCR") == kIOReturnSuccess &&
                       vpc->validateObject("VPCW") == kIOReturnSuccess);
    LOG("VPCR/VPCW %s", hasVPCBitEvents ? "present" : "missing");

    // Publish event counters immediately so user-space KextEventListener always matches at launch.
    setProperty("VPCEvents", 0ULL, 32);
    setProperty("VPCBitEvents", 0ULL, 32);
    setProperty("HasVPCR", hasVPCBitEvents);

    publishState();
    setProperty("IOUserClientClass", "local_thinkbook_VPCUserClient");
    registerService();
    LOG("started on %s", provider->getName());
    return true;
}

IOACPIPlatformDevice *local_thinkbook_VPC::findEC() {
    if (ec) return ec;
    // Prefer the direct ACPI parent of VPC0 (e.g. H_EC or EC0).
    if (vpc) {
        if (IOACPIPlatformDevice *parent = OSDynamicCast(IOACPIPlatformDevice, vpc->getParentEntry(gIOACPIPlane))) {
            parent->retain();
            ec = parent;
            return ec;
        }
    }
    const char *candidates[] = {"PNP0C09", "EC0", "H_EC"};
    for (uint32_t i = 0; i < 3 && !ec; i++) {
        if (OSDictionary *match = IOService::nameMatching(candidates[i])) {
            if (OSIterator *it = IOService::getMatchingServices(match)) {
                while (OSObject *o = it->getNextObject()) {
                    IOACPIPlatformDevice *d = OSDynamicCast(IOACPIPlatformDevice, o);
                    if (d) { d->retain(); ec = d; break; }
                }
                it->release();
            }
            match->release();
        }
    }
    return ec;
}

bool local_thinkbook_VPC::vpcWrite(uint32_t cmd, uint32_t data) {
    OSNumber *a0 = OSNumber::withNumber(cmd, 32);
    OSNumber *a1 = OSNumber::withNumber(data, 32);
    if (!a0 || !a1) {
        OSSafeReleaseNULL(a0);
        OSSafeReleaseNULL(a1);
        return false;
    }
    OSObject *params[2] = {a0, a1};
    UInt32 out = 0;
    IOReturn ret = vpc->evaluateInteger("VPCW", &out, params, 2);
    a0->release();
    a1->release();
    return ret == kIOReturnSuccess;
}

bool local_thinkbook_VPC::vpcRead(uint32_t cmd, uint32_t *result) {
    OSNumber *a0 = OSNumber::withNumber(cmd, 32);
    if (!a0) return false;
    OSObject *params[1] = {a0};
    UInt32 out = 0;
    IOReturn ret = vpc->evaluateInteger("VPCR", &out, params, 1);
    a0->release();
    if (ret != kIOReturnSuccess) return false;
    *result = out;
    return true;
}

bool local_thinkbook_VPC::readVPCECData(uint32_t cmd, uint32_t *result) {
    if (!vpcWrite(1, cmd)) return false;
    uint64_t abstime = 0, deadline = 0, now = 0;
    nanoseconds_to_absolutetime(200ULL * 1000000ULL, &abstime);
    clock_get_uptime(&now);
    clock_absolutetime_interval_to_deadline(abstime, &deadline);
    uint32_t spins = 0;
    while (now < deadline) {
        uint32_t status = 0;
        if (!vpcRead(1, &status)) return false;
        if (status == 0) return vpcRead(0, result);
        if (spins++ < 4) IODelay(250); else IOSleep(1);
        clock_get_uptime(&now);
    }
    LOG("VPCR cmd 0x%x timed out", cmd);
    return false;
}

IOReturn local_thinkbook_VPC::message(UInt32 type, IOService *provider, void *argument) {
    if (type != kIOACPIMessageDeviceNotification || provider != vpc)
        return IOService::message(type, provider, argument);
    UInt32 notify = argument ? *(UInt32 *)argument : 0;
    setProperty("LastVPCNotify", notify, 32);

    bool handledBits = false;
    if (hasVPCBitEvents) {
        uint32_t vpc1 = 0, vpc2 = 0;
        uint32_t pending[16];
        uint32_t pendingCount = 0;
        uint32_t mask = 0;

        IOLockLock(lock);
        bool ok1 = readVPCECData(kTBVPCCmdRVPC1, &vpc1);
        bool ok2 = ok1 ? readVPCECData(kTBVPCCmdRVPC2, &vpc2) : false;
        if (ok1) {
            mask = (vpc1 & 0xFF) | (ok2 ? ((vpc2 & 0xFF) << 8) : 0);
            for (uint32_t bit = 0; bit < 16; bit++) {
                if (!(mask & (1U << bit))) continue;
                uint32_t data = 0;
                if (bit == 0) {
                    readVPCECData(kTBVPCCmdRSpecialBtns, &data);
                } else if (bit == 2) {
                    readVPCECData(kTBVPCCmdRBLPower, &data);
                } else if (bit == 3) {
                    readVPCECData(kTBVPCCmdRNovo, &data);
                } else if (bit == 5) {
                    if (readVPCECData(kTBVPCCmdRTouchpad, &data)) {
                        int hw = data ? 1 : 0;
                        if (lastTouchpadHW == hw) continue; // skip duplicate hardware report
                        lastTouchpadHW = hw;
                        data = (uint32_t)hw;
                    }
                }
                pending[pendingCount++] = (bit << 16) | (data & 0xFFFF);
            }
        }
        IOLockUnlock(lock);

        if (pendingCount > 0) {
            handledBits = true;
            for (uint32_t i = 0; i < pendingCount; i++) {
                uint32_t packed = pending[i];
                uint32_t bit = packed >> 16;
                uint32_t data = packed & 0xFFFF;
                vpcBitEventCount++;
                setProperty("VPCBitEvents", vpcBitEventCount, 32);
                setProperty("LastVPCBit", bit, 32);
                setProperty("LastVPCBitData", data, 32);
                LOG("VPC bit %u data 0x%x (mask 0x%x)", bit, data, mask);
                messageClients(kTBMessageVPCBitEvent, (void *)(uintptr_t)packed);
            }
        }
    }

    if (!handledBits) {
        UInt32 weid = 0;
        if (IOACPIPlatformDevice *e = findEC()) {
            if (e->validateObject("WEID") == kIOReturnSuccess) {
                e->evaluateInteger("WEID", &weid);
            }
        }
        vpcEventCount++;
        setProperty("VPCEvents", vpcEventCount, 32);
        setProperty("LastVPCEvent", weid, 32);
        LOG("VPC notify 0x%x WEID 0x%x", notify, weid);
        messageClients(kTBMessageVPCEvent, (void *)(uintptr_t)weid);
    }
    return kIOReturnSuccess;
}

void local_thinkbook_VPC::stop(IOService *provider) {
    OSSafeReleaseNULL(ec);
    OSSafeReleaseNULL(ecMap);
    OSSafeReleaseNULL(ecDesc);
    OSSafeReleaseNULL(wmiu);
    if (lock) {
        IOLockFree(lock);
        lock = nullptr;
    }
    OSSafeReleaseNULL(vpc);
    IOService::stop(provider);
}

IOACPIPlatformDevice *local_thinkbook_VPC::findWMIU() {
    if (wmiu) return wmiu;
    OSDictionary *match = IOService::nameMatching("PNP0C14");
    if (!match) return nullptr;
    OSIterator *it = IOService::getMatchingServices(match);
    match->release();
    if (!it) return nullptr;
    while (OSObject *o = it->getNextObject()) {
        IOACPIPlatformDevice *d = OSDynamicCast(IOACPIPlatformDevice, o);
        if (d && isLenovoUtilityWMI(d) && d->validateObject("WMSK") == kIOReturnSuccess) {
            d->retain();
            wmiu = d;
            break;
        }
    }
    it->release();
    return wmiu;
}

bool local_thinkbook_VPC::hasMethod(uint32_t method) {
    if (method >= kTBMethodCount || !vpc) return false;
    if (method == kTBMethodWMSK) return findWMIU() != nullptr;
    return vpc->validateObject(kMethodNames[method]) == kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::evaluate(uint32_t method, uint32_t arg, uint32_t *result) {
    if (method >= kTBMethodCount || !result) return kIOReturnBadArgument;
    if (!argumentAllowed(method, arg)) {
        LOG("refused %s(0x%x)", kMethodNames[method], arg);
        return kIOReturnBadArgument;
    }
    if (!hasMethod(method)) return kIOReturnUnsupported;

    bool takesArg = method != kTBMethodGBMD && method != kTBMethodHALS;
    IOReturn ret;
    UInt32 out = 0;

    IOLockLock(lock);
    if (method == kTBMethodWMSK) {
        // WMI method call: WMSK(instance 0, method id 2 = set feature, data = arg)
        OSNumber *a0 = OSNumber::withNumber(0ULL, 32), *a1 = OSNumber::withNumber(2ULL, 32),
                 *a2 = OSNumber::withNumber(arg, 32);
        if (!a0 || !a1 || !a2) {
            OSSafeReleaseNULL(a0); OSSafeReleaseNULL(a1); OSSafeReleaseNULL(a2);
            IOLockUnlock(lock);
            return kIOReturnNoMemory;
        }
        OSObject *params[3] = {a0, a1, a2};
        ret = wmiu->evaluateInteger("WMSK", &out, params, 3);
        a0->release(); a1->release(); a2->release();
    } else if (takesArg) {
        OSNumber *num = OSNumber::withNumber(arg, 32);
        if (!num) {
            IOLockUnlock(lock);
            return kIOReturnNoMemory;
        }
        OSObject *params[1] = {num};
        ret = vpc->evaluateInteger(kMethodNames[method], &out, params, 1);
        num->release();
    } else {
        ret = vpc->evaluateInteger(kMethodNames[method], &out);
    }
    IOLockUnlock(lock);

    if (ret != kIOReturnSuccess) {
        LOG("%s(0x%x) failed 0x%x", kMethodNames[method], arg, ret);
        return ret;
    }
    *result = out;
    if (takesArg && method != kTBMethodDYTC && method != kTBMethodKBLC && method != kTBMethodWMSK) publishState();
    return kIOReturnSuccess;
}

// ---------------------------------------------------------------------------
// EC RAM & Sensors, strictly read-only
// ---------------------------------------------------------------------------
void local_thinkbook_VPC::copyEC(uint8_t *out, uint32_t size) {
    // The ACPI field is ByteAcc, so read it a byte at a time like the firmware does.
    volatile const uint8_t *p = (volatile const uint8_t *)ecMap->getVirtualAddress();
    for (uint32_t i = 0; i < size; i++) out[i] = p[i];
}

bool local_thinkbook_VPC::pmc2WaitIBE() {
    for (uint32_t i = 0; i < 1000; i++) {
        uint8_t st = inb(kTBPMC2CmdPort);
        if (st == 0xFF) return false;
        if ((st & 0x02) == 0) return true;
        if (i < 50) IODelay(20); else IOSleep(1);
    }
    return false;
}

bool local_thinkbook_VPC::pmc2WaitOBF() {
    for (uint32_t i = 0; i < 1000; i++) {
        uint8_t st = inb(kTBPMC2CmdPort);
        if (st == 0xFF) return false;
        if ((st & 0x01) != 0) return true;
        if (i < 50) IODelay(20); else IOSleep(1);
    }
    return false;
}

bool local_thinkbook_VPC::pmc2ReadByte(uint8_t cmd, uint8_t offset, uint8_t *out) {
    if (!out) return false;
    // Strict read-only command whitelist (verified in CLEC36WW IT8227E firmware).
    if (cmd != kTBPMC2CmdReadECF2 && cmd != kTBPMC2CmdReadExt) return false;

    uint8_t st = inb(kTBPMC2CmdPort);
    if (st == 0xFF) return false;

    // Drain any stale byte left in the output buffer.
    for (int i = 0; i < 8 && (st & 0x01) && st != 0xFF; i++) {
        (void)inb(kTBPMC2DataPort);
        IODelay(10);
        st = inb(kTBPMC2CmdPort);
    }
    if (st == 0xFF) return false;

    if (!pmc2WaitIBE()) return false;
    outb(kTBPMC2CmdPort, cmd);
    if (!pmc2WaitIBE()) return false;
    outb(kTBPMC2DataPort, offset);
    if (!pmc2WaitOBF()) return false;
    *out = inb(kTBPMC2DataPort);
    return true;
}

bool local_thinkbook_VPC::pmc2ReadWordLE(uint8_t cmd, uint8_t offset, uint16_t *out) {
    if (!out || offset == 0xFF) return false;
    uint8_t hi1 = 0, lo = 0, hi2 = 0;
    if (!pmc2ReadByte(cmd, offset + 1, &hi1)) return false;
    if (!pmc2ReadByte(cmd, offset, &lo)) return false;
    if (!pmc2ReadByte(cmd, offset + 1, &hi2)) return false;
    if (hi1 != hi2) {
        if (!pmc2ReadByte(cmd, offset, &lo)) return false;
        hi1 = hi2;
    }
    *out = (uint16_t)((uint32_t)lo | ((uint32_t)hi1 << 8));
    return true;
}

IOReturn local_thinkbook_VPC::probeCompalPMC2() {
    uint8_t st = inb(kTBPMC2CmdPort);
    if (st == 0xFF) {
        LOG("Compal PMC2: port 0x6C returned 0xFF; not present");
        return kIOReturnUnsupported;
    }

    UInt32 expected = 0;
    bool haveExpected = false;
    if (IOACPIPlatformDevice *e = findEC()) {
        if (e->evaluateInteger(kTBECCheckField, &expected) == kIOReturnSuccess && expected != 0) {
            haveExpected = true;
        } else {
            IOACPIAddress a0, a1;
            a0.addr64 = kTBCompalB1DCOffset;
            a1.addr64 = kTBCompalB1DCOffset + 1;
            UInt64 lo = 0, hi = 0;
            if (e->readAddressSpace(&lo, kIOACPIAddressSpaceIDEmbeddedController, a0, 8) == kIOReturnSuccess &&
                e->readAddressSpace(&hi, kIOACPIAddressSpaceIDEmbeddedController, a1, 8) == kIOReturnSuccess) {
                expected = (UInt32)((lo & 0xFF) | ((hi & 0xFF) << 8));
                haveExpected = (expected != 0);
            }
        }
    }

    if (haveExpected) {
        uint16_t got = 0;
        if (!pmc2ReadWordLE(kTBPMC2CmdReadECF2, kTBCompalB1DCOffset, &got)) {
            LOG("Compal PMC2: read timeout on B1DC");
            return kIOReturnUnsupported;
        }
        if (got != (expected & 0xFFFF)) {
            LOG("Compal PMC2: layout check failed (%s ACPI=0x%x PMC2=0x%x); not using it",
                kTBECCheckField, expected, got);
            return kIOReturnUnsupported;
        }
        LOG("Compal PMC2: verified on 0x6C/0x68 (%s=0x%x)", kTBECCheckField, got);
        ecState = 2;
        setProperty("ECMode", "compal-pmc2");
        return kIOReturnSuccess;
    }

    // Fallback check when battery is absent: cross-check VPC0.MHTT(0) against ECF2[0xB4] (CTMP)
    // and HALS capability bits against ECF2[0xB0]/ECF2[0xB1].
    if (vpc && vpc->validateObject("MHTT") == kIOReturnSuccess && hasMethod(kTBMethodHALS)) {
        OSNumber *zero = OSNumber::withNumber(0ULL, 32);
        UInt32 mhtt = 0, hals = 0;
        IOReturn rMhtt = kIOReturnNoMemory;
        if (zero) {
            OSObject *params[1] = {zero};
            rMhtt = vpc->evaluateInteger("MHTT", &mhtt, params, 1);
            zero->release();
        }
        if (rMhtt == kIOReturnSuccess && mhtt >= 1 && mhtt <= 120 &&
            vpc->evaluateInteger("HALS", &hals) == kIOReturnSuccess) {
            uint8_t ctmp = 0, b0 = 0, b1 = 0;
            if (pmc2ReadByte(kTBPMC2CmdReadECF2, kTBCompalCTMPOffset, &ctmp) &&
                pmc2ReadByte(kTBPMC2CmdReadECF2, 0xB0, &b0) &&
                pmc2ReadByte(kTBPMC2CmdReadECF2, 0xB1, &b1)) {
                int diff = (int)ctmp - (int)mhtt;
                if (diff < 0) diff = -diff;
                bool klspMatch = (((b0 >> 4) & 1) == ((hals >> 4) & 1));
                bool f11eMatch = (((b1 >> 1) & 1) == ((hals >> 9) & 1));
                if (diff <= 2 && klspMatch && f11eMatch) {
                    LOG("Compal PMC2: verified via MHTT/HALS (CTMP=%u)", ctmp);
                    ecState = 2;
                    setProperty("ECMode", "compal-pmc2");
                    return kIOReturnSuccess;
                }
            }
        }
    }

    LOG("Compal PMC2: no matching verification field; not using it");
    return kIOReturnUnsupported;
}

IOReturn local_thinkbook_VPC::mapEC() {
    if (ecState == 1 || ecState == 2) return kIOReturnSuccess;
    if (ecState == -1) return kIOReturnUnsupported;

    // 1) Try ThinkBook 16p Gen 4 MMIO EC RAM (\_SB.PC00.LPCB.EC0, ERAX at 0xFE0B0400).
    UInt32 expected = 0;
    bool haveExpected = false;
    if (OSDictionary *match = IOService::nameMatching("EC0")) {
        if (OSIterator *it = IOService::getMatchingServices(match)) {
            while (OSObject *o = it->getNextObject()) {
                IOACPIPlatformDevice *dev = OSDynamicCast(IOACPIPlatformDevice, o);
                if (dev && dev->evaluateInteger(kTBECCheckField, &expected) == kIOReturnSuccess) {
                    haveExpected = true;
                    break;
                }
            }
            it->release();
        }
        match->release();
    }

    if (haveExpected && expected != 0) {
        ecDesc = IOMemoryDescriptor::withPhysicalAddress(kTBECBase, kTBECSize, kIODirectionIn);
        if (ecDesc) ecMap = ecDesc->map(kIOMapReadOnly | kIOMapInhibitCache);
        if (ecMap) {
            uint8_t buf[kTBECSize];
            copyEC(buf, kTBECSize);
            UInt32 got = (UInt32)buf[kTBECCheckOffset] | ((UInt32)buf[kTBECCheckOffset + 1] << 8);
            if (got == (expected & 0xFFFF)) {
                LOG("EC RAM: mapped 0x%llx (+0x%x), check %s=0x%x ok", kTBECBase, kTBECSize, kTBECCheckField, got);
                ecState = 1;
                setProperty("ECMode", "mmio");
                return kIOReturnSuccess;
            }
            LOG("EC RAM: MMIO layout check failed (%s ACPI=0x%x mapped=0x%x)",
                kTBECCheckField, expected, got);
            OSSafeReleaseNULL(ecMap);
            OSSafeReleaseNULL(ecDesc);
        } else {
            OSSafeReleaseNULL(ecDesc);
            LOG("EC RAM: MMIO map failed");
        }
    }

    // 2) Try Compal ITE IT8227E PMC2 (0x6C/0x68) used on XiaoXin Pro 13 IML / S540-13IML.
    if (probeCompalPMC2() == kIOReturnSuccess) {
        return kIOReturnSuccess;
    }

    ecState = -1;
    setProperty("ECMode", "none");
    return kIOReturnUnsupported;
}

IOReturn local_thinkbook_VPC::readEC(uint8_t *out, uint32_t size) {
    if (!out || size < kTBECSize) return kIOReturnBadArgument;
    IOLockLock(lock);
    IOReturn r = mapEC();
    if (r == kIOReturnSuccess) {
        if (ecState == 1) {
            copyEC(out, kTBECSize);
        } else if (ecState == 2) {
            for (uint32_t i = 0; i < kTBECSize; i++) {
                if (!pmc2ReadByte(kTBPMC2CmdReadECF2, (uint8_t)i, &out[i])) {
                    r = kIOReturnIOError;
                    break;
                }
            }
        }
    }
    IOLockUnlock(lock);
    return r;
}

IOReturn local_thinkbook_VPC::readSensors(TBSensorSnapshot *out) {
    if (!out) return kIOReturnBadArgument;
    bzero(out, sizeof(*out));
    IOLockLock(lock);
    IOReturn r = mapEC();
    if (r == kIOReturnSuccess) {
        if (ecState == 1) {
            uint8_t b[kTBECSize];
            copyEC(b, kTBECSize);
            if (b[0xB0] >= 1 && b[0xB0] <= 120) {
                out->flags |= kTBSensorFlagCpuTemp;
                out->cpuTempC = b[0xB0];
            }
            if (b[0xB4] >= 1 && b[0xB4] <= 120) {
                out->flags |= kTBSensorFlagGpuTemp;
                out->gpuTempC = b[0xB4];
            }
            out->flags |= kTBSensorFlagFan1 | kTBSensorFlagFan2;
            out->fan1RPM = (uint16_t)b[0x06] * 100U;
            out->fan2RPM = (uint16_t)b[0xFE] * 100U;
        } else if (ecState == 2) {
            uint8_t ctmp = 0, gput = 0, tsr3 = 0, tsr4 = 0;
            uint16_t fan1 = 0, fan2 = 0, b1vt = 0, b1cr = 0;
            if (pmc2ReadByte(kTBPMC2CmdReadECF2, kTBCompalCTMPOffset, &ctmp) && ctmp >= 1 && ctmp <= 120) {
                out->flags |= kTBSensorFlagCpuTemp;
                out->cpuTempC = ctmp;
            }
            if (pmc2ReadByte(kTBPMC2CmdReadECF2, kTBCompalGPUTOffset, &gput) && gput >= 1 && gput <= 120) {
                out->flags |= kTBSensorFlagGpuTemp;
                out->gpuTempC = gput;
            }
            if (pmc2ReadByte(kTBPMC2CmdReadECF2, kTBCompalTSR3Offset, &tsr3) && tsr3 >= 1 && tsr3 <= 120) {
                out->flags |= kTBSensorFlagMbTemp;
                out->mbTempC = tsr3;
            }
            if (pmc2ReadByte(kTBPMC2CmdReadECF2, kTBCompalTSR4Offset, &tsr4) && tsr4 >= 1 && tsr4 <= 120) {
                out->flags |= kTBSensorFlagChargerTemp;
                out->chargerTempC = tsr4;
            }
            if (pmc2ReadWordLE(kTBPMC2CmdReadECF2, kTBCompalB1VTOffset, &b1vt) && b1vt >= 5000 && b1vt <= 25000) {
                out->flags |= kTBSensorFlagBattVolt;
                out->battVoltageMV = (int32_t)b1vt;
            }
            if (pmc2ReadWordLE(kTBPMC2CmdReadECF2, kTBCompalB1CROffset, &b1cr)) {
                int16_t signedMA = (int16_t)b1cr;
                if (signedMA >= -15000 && signedMA <= 15000) {
                    out->flags |= kTBSensorFlagBattCurr;
                    out->battCurrentMA = (int32_t)signedMA;
                }
            }
            if (pmc2ReadWordLE(kTBPMC2CmdReadExt, kTBCompalFan1Offset, &fan1) && fan1 <= 15000) {
                out->flags |= kTBSensorFlagFan1;
                out->fan1RPM = fan1;
            }
            if (pmc2ReadWordLE(kTBPMC2CmdReadExt, kTBCompalFan2Offset, &fan2) && fan2 <= 15000) {
                out->flags |= kTBSensorFlagFan2;
                out->fan2RPM = fan2;
            }
            if (out->flags == 0) r = kIOReturnIOError;
        }
    }
    IOLockUnlock(lock);
    return r;
}

IOReturn local_thinkbook_VPC::readTouchpadState(uint32_t *out) {
    if (!out) return kIOReturnBadArgument;
    if (!hasVPCBitEvents) return kIOReturnUnsupported;
    uint32_t data = 0;
    IOLockLock(lock);
    bool ok = readVPCECData(kTBVPCCmdRTouchpad, &data);
    int hw = ok ? (data ? 1 : 0) : -1;
    if (ok) lastTouchpadHW = hw;
    IOLockUnlock(lock);
    if (!ok) return kIOReturnIOError;
    *out = (uint32_t)hw;
    return kIOReturnSuccess;
}

// ---------------------------------------------------------------------------
// ITE IT8227E independent I2EC / SMFI bridge for 3-level keyboard backlight
// ---------------------------------------------------------------------------
uint8_t local_thinkbook_VPC::i2ecReadRaw(int mode, uint16_t port, uint16_t addr) {
    if (mode == 1) {
        // SuperIO Depth-2 I2EC via 0x2E/0x2F (or 0x4E/0x4F): D2ADR=0x2E, D2DAT=0x2F
        // I2EC registers: 0x11 = ADDR_H, 0x10 = ADDR_L, 0x12 = DATA
        uint16_t dataPort = (uint16_t)(port + 1);
        outb(port, 0x2E); outb(dataPort, 0x11);
        outb(port, 0x2F); outb(dataPort, (uint8_t)(addr >> 8));
        outb(port, 0x2E); outb(dataPort, 0x10);
        outb(port, 0x2F); outb(dataPort, (uint8_t)(addr & 0xFF));
        outb(port, 0x2E); outb(dataPort, 0x12);
        outb(port, 0x2F);
        return inb(dataPort);
    } else if (mode == 2) {
        // LDN 0x0F SMFI direct I2EC I/O window (base+1=ADDR_H, base+2=ADDR_L, base+3=DATA)
        outb((uint16_t)(port + 1), (uint8_t)(addr >> 8));
        outb((uint16_t)(port + 2), (uint8_t)(addr & 0xFF));
        return inb((uint16_t)(port + 3));
    }
    return 0xFF;
}

void local_thinkbook_VPC::i2ecWriteKbdByte(uint16_t offset, uint8_t val) {
    // Hard whitelist: only the 3 verified CLEC36WW keyboard backlight SRAM bytes may ever be written.
    if (i2ecState != 1 && i2ecState != 2) return;
    if (offset != kTBCompalKbdDutyOffset && offset != kTBCompalKbdLevelOffset && offset != kTBCompalKbdSavedOffset)
        return;
    if (offset == kTBCompalKbdLevelOffset && val > 2) return;
    if ((offset == kTBCompalKbdDutyOffset || offset == kTBCompalKbdSavedOffset) &&
        val != 0 && val != 50 && val != 100) return;

    uint16_t addr = (uint16_t)(i2ecRamBase + offset);
    if (i2ecState == 1) {
        uint16_t dataPort = (uint16_t)(i2ecPort + 1);
        outb(i2ecPort, 0x2E); outb(dataPort, 0x11);
        outb(i2ecPort, 0x2F); outb(dataPort, (uint8_t)(addr >> 8));
        outb(i2ecPort, 0x2E); outb(dataPort, 0x10);
        outb(i2ecPort, 0x2F); outb(dataPort, (uint8_t)(addr & 0xFF));
        outb(i2ecPort, 0x2E); outb(dataPort, 0x12);
        outb(i2ecPort, 0x2F); outb(dataPort, val);
    } else if (i2ecState == 2) {
        outb((uint16_t)(i2ecPort + 1), (uint8_t)(addr >> 8));
        outb((uint16_t)(i2ecPort + 2), (uint8_t)(addr & 0xFF));
        outb((uint16_t)(i2ecPort + 3), val);
    }
}

bool local_thinkbook_VPC::verifyCompalI2ECBackend(int mode, uint16_t port, uint16_t ramBase,
                                                  uint16_t pmc2B1DC, uint8_t pmc2CTMP, uint8_t pmc2HALS0) {
    // Cross-check 6 independent invariants before trusting this channel:
    // 1) B1DC (0x0376..0x0377) exact 16-bit match against PMC2
    uint8_t b1dcLo = i2ecReadRaw(mode, port, (uint16_t)(ramBase + 0x0300 + kTBCompalB1DCOffset));
    uint8_t b1dcHi = i2ecReadRaw(mode, port, (uint16_t)(ramBase + 0x0300 + kTBCompalB1DCOffset + 1));
    uint16_t b1dc = (uint16_t)((uint32_t)b1dcLo | ((uint32_t)b1dcHi << 8));
    if (pmc2B1DC != 0 && b1dc != pmc2B1DC) return false;

    // 2) CTMP (0x03B4) matches PMC2 within +-2 C
    uint8_t ctmp = i2ecReadRaw(mode, port, (uint16_t)(ramBase + 0x0300 + kTBCompalCTMPOffset));
    int diff = (int)ctmp - (int)pmc2CTMP;
    if (diff < 0) diff = -diff;
    if (ctmp < 1 || ctmp > 120 || diff > 2) return false;

    // 3) HALS0 (0x03B0) exact byte match against PMC2
    uint8_t hals0 = i2ecReadRaw(mode, port, (uint16_t)(ramBase + 0x0300 + kTBCompalHALS0Offset));
    if (hals0 != pmc2HALS0) return false;

    // 4-6) Keyboard backlight SRAM invariants (0x0C21 level, 0x0C20 duty, 0x0C24 saved duty)
    uint8_t lvl = i2ecReadRaw(mode, port, (uint16_t)(ramBase + kTBCompalKbdLevelOffset));
    uint8_t duty = i2ecReadRaw(mode, port, (uint16_t)(ramBase + kTBCompalKbdDutyOffset));
    uint8_t saved = i2ecReadRaw(mode, port, (uint16_t)(ramBase + kTBCompalKbdSavedOffset));
    if (lvl > 2) return false;
    if (duty != 0 && duty != 50 && duty != 100) return false;
    if (saved != 0 && saved != 50 && saved != 100) return false;

    bool klst = ((hals0 >> 5) & 1) != 0;
    if (!klst && (lvl != 0 || duty != 0)) return false;
    if (klst && (lvl == 0 || saved == 0)) return false;

    i2ecState = mode;
    i2ecPort = port;
    i2ecRamBase = ramBase;
    setProperty("KbdBacklightMode", mode == 1 ? "compal-i2ec-d2" : "compal-smfi-200");
    LOG("Compal KBD 3-level verified: mode=%d port=0x%x base=0x%x (lvl=%u duty=%u saved=%u)",
        mode, port, ramBase, lvl, duty, saved);
    return true;
}

IOReturn local_thinkbook_VPC::probeCompalI2EC() {
    if (i2ecState == 1 || i2ecState == 2) return kIOReturnSuccess;
    if (i2ecState == -1) return kIOReturnUnsupported;

    // Only run on verified Compal PMC2 laptops without ACPI KBLC.
    if (mapEC() != kIOReturnSuccess || ecState != 2 || hasMethod(kTBMethodKBLC)) {
        i2ecState = -1;
        setProperty("KbdBacklightMode", hasMethod(kTBMethodKBLC) ? "acpi-kblc" : "sals-2level");
        return kIOReturnUnsupported;
    }

    uint16_t pmc2B1DC = 0;
    uint8_t pmc2CTMP = 0, pmc2HALS0 = 0;
    if (!pmc2ReadWordLE(kTBPMC2CmdReadECF2, kTBCompalB1DCOffset, &pmc2B1DC) ||
        !pmc2ReadByte(kTBPMC2CmdReadECF2, kTBCompalCTMPOffset, &pmc2CTMP) ||
        !pmc2ReadByte(kTBPMC2CmdReadECF2, kTBCompalHALS0Offset, &pmc2HALS0) ||
        pmc2CTMP < 1 || pmc2CTMP > 120) {
        i2ecState = -1;
        setProperty("KbdBacklightMode", "sals-2level");
        return kIOReturnUnsupported;
    }

    const uint16_t ramBases[] = {0x0000, 0xC000};

    // 1) Try ITE SuperIO Depth-2 I2EC (0x2E/0x2F, 0x4E/0x4F) after verifying ITE Chip ID.
    const uint16_t sioPorts[] = {0x2E, 0x4E};
    for (uint32_t i = 0; i < 2; i++) {
        uint16_t p = sioPorts[i];
        outb(p, 0x20);
        uint8_t idHi = inb((uint16_t)(p + 1));
        outb(p, 0x21);
        uint8_t idLo = inb((uint16_t)(p + 1));
        if ((idHi == 0x82 || idHi == 0x85 || idHi == 0x89 || idHi == 0x55) && idLo != 0x00 && idLo != 0xFF) {
            LOG("Compal I2EC: found ITE SuperIO chip 0x%02x%02x at 0x%x", idHi, idLo, p);
            for (uint32_t b = 0; b < 2; b++) {
                if (verifyCompalI2ECBackend(1, p, ramBases[b], pmc2B1DC, pmc2CTMP, pmc2HALS0)) {
                    return kIOReturnSuccess;
                }
            }
        }
    }

    // 2) Try CLEC36WW LDN 0x0F SMFI indirect I/O window at 0x0200 (0x201=hi, 0x202=lo, 0x203=data).
    for (uint32_t b = 0; b < 2; b++) {
        if (verifyCompalI2ECBackend(2, 0x0200, ramBases[b], pmc2B1DC, pmc2CTMP, pmc2HALS0)) {
            return kIOReturnSuccess;
        }
    }

    LOG("Compal KBD 3-level: I2EC/SMFI channel unavailable or locked; falling back to SALS 2-level");
    i2ecState = -1;
    setProperty("KbdBacklightMode", "sals-2level");
    return kIOReturnUnsupported;
}

IOReturn local_thinkbook_VPC::compalKbdBacklight(uint32_t op, uint32_t level, uint32_t *outLevel) {
    if (!outLevel || op > 1 || (op == 1 && level > 2)) return kIOReturnBadArgument;
    if (!hasMethod(kTBMethodSALS)) return kIOReturnUnsupported;

    IOLockLock(lock);
    IOReturn r = probeCompalI2EC();
    if (r != kIOReturnSuccess) {
        IOLockUnlock(lock);
        return r;
    }

    if (op == 0) {
        uint8_t hals0 = 0;
        bool klst = pmc2ReadByte(kTBPMC2CmdReadECF2, kTBCompalHALS0Offset, &hals0) && (((hals0 >> 5) & 1) != 0);
        uint8_t lvl = i2ecReadRaw(i2ecState, i2ecPort, (uint16_t)(i2ecRamBase + kTBCompalKbdLevelOffset));
        uint8_t saved = i2ecReadRaw(i2ecState, i2ecPort, (uint16_t)(i2ecRamBase + kTBCompalKbdSavedOffset));
        IOLockUnlock(lock);
        if (lvl > 2) return kIOReturnIOError;
        if (!klst) {
            *outLevel = 0;
        } else if (lvl == 1 || lvl == 2) {
            *outLevel = (uint32_t)lvl;
        } else {
            *outLevel = (saved >= 100) ? 2 : 1;
        }
        return kIOReturnSuccess;
    }

    // op == 1: set 0 (off), 1 (low = 50%), or 2 (high = 100%).
    if (level == 0) {
        OSNumber *num = OSNumber::withNumber(0x09ULL, 32);
        UInt32 out = 0;
        if (num) {
            OSObject *params[1] = {num};
            r = vpc->evaluateInteger("SALS", &out, params, 1);
            num->release();
        } else {
            r = kIOReturnNoMemory;
        }
        IOLockUnlock(lock);
        if (r == kIOReturnSuccess) {
            publishState();
            *outLevel = 0;
        }
        return r;
    }

    uint8_t duty = (level == 2) ? 100 : 50;
    uint8_t hals0 = 0;
    bool wasOn = pmc2ReadByte(kTBPMC2CmdReadECF2, kTBCompalHALS0Offset, &hals0) && (((hals0 >> 5) & 1) != 0);

    // Pre-set saved duty & level so SALS(0x08)'s 0x0EBE8 handler copies `duty` and keeps `level`.
    i2ecWriteKbdByte(kTBCompalKbdSavedOffset, duty);
    i2ecWriteKbdByte(kTBCompalKbdLevelOffset, (uint8_t)level);
    i2ecWriteKbdByte(kTBCompalKbdDutyOffset, duty);

    if (!wasOn) {
        OSNumber *num = OSNumber::withNumber(0x08ULL, 32);
        UInt32 out = 0;
        if (num) {
            OSObject *params[1] = {num};
            r = vpc->evaluateInteger("SALS", &out, params, 1);
            num->release();
        } else {
            r = kIOReturnNoMemory;
        }
    }
    IOLockUnlock(lock);
    if (r == kIOReturnSuccess) {
        publishState();
        *outLevel = level;
    }
    return r;
}

// Mirror the raw getters into the IORegistry so `ioreg -c local_thinkbook_VPC` is useful
// for debugging even without the app.
void local_thinkbook_VPC::publishState() {
    UInt32 v = 0;
    if (hasMethod(kTBMethodGBMD) && vpc->evaluateInteger("GBMD", &v) == kIOReturnSuccess)
        setProperty("GBMD", v, 32);
    if (hasMethod(kTBMethodHALS) && vpc->evaluateInteger("HALS", &v) == kIOReturnSuccess)
        setProperty("HALS", v, 32);
}

// ===========================================================================
// local_thinkbook_WMIU — Lenovo special keys (speaker mute, mic mute, …)
// ===========================================================================
OSDefineMetaClassAndStructors(local_thinkbook_WMIU, IOService)

IOService *local_thinkbook_WMIU::probe(IOService *provider, SInt32 *score) {
    IOACPIPlatformDevice *d = OSDynamicCast(IOACPIPlatformDevice, provider);
    if (!d) return nullptr;
    if (isGameZoneWMI(d)) return IOService::probe(provider, score);   // record events only
    if (!isLenovoUtilityWMI(d)) return nullptr;
    if (d->validateObject("_WED") != kIOReturnSuccess) return nullptr;
    return IOService::probe(provider, score);
}

bool local_thinkbook_WMIU::start(IOService *provider) {
    if (!IOService::start(provider)) return false;
    wmi = OSDynamicCast(IOACPIPlatformDevice, provider);
    if (!wmi) return false;
    wmi->retain();
    gameZone = isGameZoneWMI(wmi);
    if (OSString *uid = OSDynamicCast(OSString, wmi->getProperty("_UID"))) {
        setProperty("WMIUID", uid);
    }
    if (!gameZone && wmi->validateObject("WED0") == kIOReturnSuccess) {
        if (OSNumber *en = OSNumber::withNumber(1ULL, 32)) {
            OSObject *params[1] = {en};
            if (wmi->evaluateObject("WED0", nullptr, params, 1) == kIOReturnSuccess) {
                eventEnabledD0 = true;
            }
            en->release();
        }
    }
    setProperty(gameZone ? "GameZoneEvents" : "SpecialKeyEvents", 0ULL, 32);
    registerService();
    LOG("%s: attached to %s", gameZone ? "gamezone events" : "special keys", provider->getName());
    return true;
}

void local_thinkbook_WMIU::stop(IOService *provider) {
    if (eventEnabledD0 && wmi) {
        if (OSNumber *dis = OSNumber::withNumber(0ULL, 32)) {
            OSObject *params[1] = {dis};
            wmi->evaluateObject("WED0", nullptr, params, 1);
            dis->release();
        }
        eventEnabledD0 = false;
    }
    OSSafeReleaseNULL(wmi);
    IOService::stop(provider);
}

IOReturn local_thinkbook_WMIU::message(UInt32 type, IOService *provider, void *argument) {
    if (type != kIOACPIMessageDeviceNotification || !argument || !wmi)
        return IOService::message(type, provider, argument);
    UInt32 event = *(UInt32 *)argument;
    if (gameZone) {
        eventCount++;
        setProperty("GameZoneEvents", eventCount, 32);
        setProperty("LastGameZoneEvent", event, 32);
        LOG("gamezone notify 0x%x", event);
        messageClients(kTBMessageGameZoneEvent, (void *)(uintptr_t)event);
        return kIOReturnSuccess;
    }

    // Evaluate _WED(event); supports both Integer and Buffer returns (used by LSK and LSK20).
    OSNumber *arg = OSNumber::withNumber((uint64_t)event, 32);
    if (!arg) return kIOReturnNoMemory;
    OSObject *params[1] = {arg};
    OSObject *result = nullptr;
    IOReturn r = wmi->evaluateObject("_WED", &result, params, 1);
    arg->release();

    UInt32 code = 0;
    bool haveCode = false;
    if (r == kIOReturnSuccess && result) {
        if (OSNumber *num = OSDynamicCast(OSNumber, result)) {
            code = num->unsigned32BitValue();
            haveCode = true;
        } else if (OSData *data = OSDynamicCast(OSData, result)) {
            uint32_t len = data->getLength();
            if (len > 0) {
                const uint8_t *bytes = reinterpret_cast<const uint8_t *>(data->getBytesNoCopy());
                uint32_t n = len > 4 ? 4 : len;
                for (uint32_t i = 0; i < n; i++) code |= ((UInt32)bytes[i]) << (i * 8);
                haveCode = true;
            }
        }
    }
    OSSafeReleaseNULL(result);

    UInt32 forwarded = haveCode
        ? (event == 0xD0 ? code : (((event & 0xFF) << 24) | (code & 0x00FFFFFF)))
        : (0xFF000000U | (event & 0xFF));

    eventCount++;
    setProperty("SpecialKeyEvents", eventCount, 32);
    setProperty("LastSpecialNotify", event, 32);
    setProperty("LastSpecialKey", forwarded, 32);
    LOG("special key notify 0x%x -> 0x%x (haveCode=%d)", event, forwarded, haveCode ? 1 : 0);
    messageClients(kTBMessageSpecialKey, (void *)(uintptr_t)forwarded);
    return kIOReturnSuccess;
}

// ===========================================================================
// local_thinkbook_VPCUserClient
// ===========================================================================
OSDefineMetaClassAndStructors(local_thinkbook_VPCUserClient, IOUserClient)

// kIOClientPrivilegeAdministrator only passes for root, so the menu-bar app (running as the
// logged-in user) would always be refused. Accept root, or a member of the "admin" group (gid 80).
// initWithTask runs in the opening process's context, so kauth_cred_get() is the caller's credential.
static bool callerIsAdmin(task_t owningTask) {
    if (IOUserClient::clientHasPrivilege(owningTask, kIOClientPrivilegeAdministrator) == kIOReturnSuccess)
        return true;
    kauth_cred_t cred = kauth_cred_get();
    if (!cred) return false;
    int member = 0;
    return kauth_cred_ismember_gid(cred, 80 /* admin */, &member) == 0 && member;
}

bool local_thinkbook_VPCUserClient::initWithTask(task_t owningTask, void *securityID, UInt32 type) {
    if (!IOUserClient::initWithTask(owningTask, securityID, type)) return false;
    // Only admin users may talk to the firmware.
    if (!callerIsAdmin(owningTask)) {
        LOG("refused non-admin client");
        return false;
    }
    task = owningTask;
    return true;
}

bool local_thinkbook_VPCUserClient::start(IOService *provider) {
    owner = OSDynamicCast(local_thinkbook_VPC, provider);
    if (!owner) return false;
    return IOUserClient::start(provider);
}

IOReturn local_thinkbook_VPCUserClient::clientClose() {
    if (!isInactive()) terminate();
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPCUserClient::externalMethod(uint32_t selector, IOExternalMethodArguments *args,
                                                       IOExternalMethodDispatch *, OSObject *, void *) {
    if (!owner || !args) return kIOReturnNotAttached;

    switch (selector) {
    case kTBSelectorEvaluate: {
        if (args->scalarInputCount != 2 || args->scalarOutputCount != 1) return kIOReturnBadArgument;
        uint32_t result = 0;
        IOReturn r = owner->evaluate((uint32_t)args->scalarInput[0], (uint32_t)args->scalarInput[1], &result);
        if (r == kIOReturnSuccess) args->scalarOutput[0] = result;
        return r;
    }
    case kTBSelectorHasMethod: {
        if (args->scalarInputCount != 1 || args->scalarOutputCount != 1) return kIOReturnBadArgument;
        args->scalarOutput[0] = owner->hasMethod((uint32_t)args->scalarInput[0]) ? 1 : 0;
        return kIOReturnSuccess;
    }
    case kTBSelectorReadEC: {
        if (args->scalarInputCount != 0 || !args->structureOutput || args->structureOutputSize < kTBECSize)
            return kIOReturnBadArgument;
        IOReturn r = owner->readEC((uint8_t *)args->structureOutput, args->structureOutputSize);
        if (r == kIOReturnSuccess) args->structureOutputSize = kTBECSize;
        return r;
    }
    case kTBSelectorReadSensors: {
        // Accept both legacy 16-byte buffers (v1.5.0 clients) and full 32-byte TBSensorSnapshot.
        if (args->scalarInputCount != 0 || !args->structureOutput || args->structureOutputSize < 16)
            return kIOReturnBadArgument;
        TBSensorSnapshot snap;
        IOReturn r = owner->readSensors(&snap);
        if (r == kIOReturnSuccess) {
            uint32_t copySize = args->structureOutputSize >= sizeof(TBSensorSnapshot)
                ? (uint32_t)sizeof(TBSensorSnapshot) : 16U;
            bcopy(&snap, args->structureOutput, copySize);
            args->structureOutputSize = copySize;
        }
        return r;
    }
    case kTBSelectorReadTouchpad: {
        if (args->scalarInputCount != 0 || args->scalarOutputCount != 1) return kIOReturnBadArgument;
        uint32_t state = 0;
        IOReturn r = owner->readTouchpadState(&state);
        if (r == kIOReturnSuccess) args->scalarOutput[0] = state;
        return r;
    }
    case kTBSelectorCompalKbdBacklight: {
        if (args->scalarInputCount != 2 || args->scalarOutputCount != 1) return kIOReturnBadArgument;
        uint32_t outLevel = 0;
        IOReturn r = owner->compalKbdBacklight((uint32_t)args->scalarInput[0], (uint32_t)args->scalarInput[1], &outLevel);
        if (r == kIOReturnSuccess) args->scalarOutput[0] = outLevel;
        return r;
    }
    }
    return kIOReturnUnsupported;
}
