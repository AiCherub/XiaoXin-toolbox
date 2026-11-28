#include "ThinkBookVPC.hpp"

#define LOG(fmt, ...) IOLog("ThinkBookVPC: " fmt "\n", ##__VA_ARGS__)

static const char *kMethodNames[kTBMethodCount] = {
    "GBMD", "SBMC", "HALS", "SALS", "DYTC", "KBLC",
};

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

    publishState();
    setProperty("IOUserClientClass", "local_thinkbook_VPCUserClient");
    registerService();
    LOG("started on %s", provider->getName());
    return true;
}

void local_thinkbook_VPC::stop(IOService *provider) {
    if (lock) {
        IOLockFree(lock);
        lock = nullptr;
    }
    OSSafeReleaseNULL(vpc);
    IOService::stop(provider);
}

bool local_thinkbook_VPC::hasMethod(uint32_t method) {
    if (method >= kTBMethodCount || !vpc) return false;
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
    if (takesArg) {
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
    if (takesArg && method != kTBMethodDYTC && method != kTBMethodKBLC) publishState();
    return kIOReturnSuccess;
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
    }
    return kIOReturnUnsupported;
}
