#include "ThinkBookVPC.hpp"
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
        // 8/9 kbd light on/off, A/B always-on USB on/off, E/F Fn-lock on/off
        return arg == 0x08 || arg == 0x09 || arg == 0x0A || arg == 0x0B ||
               arg == 0x0E || arg == 0x0F;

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
// EC RAM, read-only
// ---------------------------------------------------------------------------
void local_thinkbook_VPC::copyEC(uint8_t *out, uint32_t size) {
    // The ACPI field is ByteAcc, so read it a byte at a time like the firmware does.
    volatile const uint8_t *p = (volatile const uint8_t *)ecMap->getVirtualAddress();
    for (uint32_t i = 0; i < size; i++) out[i] = p[i];
}

IOReturn local_thinkbook_VPC::mapEC() {
    if (ecState == 1) return kIOReturnSuccess;
    if (ecState == -1) return kIOReturnUnsupported;

    // Find the EC device (\_SB.PC00.LPCB.EC0) and read the check field through ACPI.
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
    if (!haveExpected || expected == 0) {
        LOG("EC RAM: no %s field to check against; not mapping", kTBECCheckField);
        ecState = -1;
        return kIOReturnUnsupported;
    }

    ecDesc = IOMemoryDescriptor::withPhysicalAddress(kTBECBase, kTBECSize, kIODirectionIn);
    if (ecDesc) ecMap = ecDesc->map(kIOMapReadOnly | kIOMapInhibitCache);
    if (!ecMap) {
        OSSafeReleaseNULL(ecDesc);
        LOG("EC RAM: map failed");
        ecState = -1;
        return kIOReturnNoMemory;
    }

    uint8_t buf[kTBECSize];
    copyEC(buf, kTBECSize);
    UInt32 got = (UInt32)buf[kTBECCheckOffset] | ((UInt32)buf[kTBECCheckOffset + 1] << 8);
    if (got != (expected & 0xFFFF)) {
        LOG("EC RAM: layout check failed (%s ACPI=0x%x mapped=0x%x); not using it",
            kTBECCheckField, expected, got);
        OSSafeReleaseNULL(ecMap);
        OSSafeReleaseNULL(ecDesc);
        ecState = -1;
        return kIOReturnUnsupported;
    }
    LOG("EC RAM: mapped 0x%llx (+0x%x), check %s=0x%x ok", kTBECBase, kTBECSize, kTBECCheckField, got);
    ecState = 1;
    return kIOReturnSuccess;
}

IOReturn local_thinkbook_VPC::readEC(uint8_t *out, uint32_t size) {
    if (!out || size < kTBECSize) return kIOReturnBadArgument;
    IOLockLock(lock);
    IOReturn r = mapEC();
    if (r == kIOReturnSuccess) copyEC(out, kTBECSize);
    IOLockUnlock(lock);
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
    }
    return kIOReturnUnsupported;
}
