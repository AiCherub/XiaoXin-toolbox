# How Lenovo Vantage controls the ThinkBook 16p G4 IRH

Machine examined: **LENOVO 21J8 — ThinkBook 16p G4 IRH**, Windows 11, Lenovo Vantage
with add-in `IdeaNotebookAddin 1.0.13.114`.

Tool: [REA](https://github.com/morluto/rea) `inspect-managed-members` (static .NET
metadata + CIL, nothing executed), plus a string scan of the mixed-mode C++/CLI DLLs and
a scan of the live DSDT (`HKLM\HARDWARE\ACPI\DSDT\LENOVO\CB-01___`).

## Call chain

```
Vantage UI (UWP)
  └─ LenovoVantageService  (RPC: Lenovo.Vantage.RpcClient)
       └─ IdeaNotebookAddin.dll              (C#)
            ├─ ContractHandlers.BatteryMgmtHandler / KeyboardHandler / PowerProfileHandler
            ├─ IdeaBatteryAgent.dll          (C++/CLI)  PowerBattery::CChargingMode,
            │                                            CStorageMode, CExpressMode, CUSBCharger
            ├─ IdeaPowerAgent.dll            (C++/CLI)  PowerBattery::CIntelligentCooling
            └─ NativeHelper.DoDeviceIoControl(...)
                    │  CreateFile("\\.\EnergyDrv")   FILE_DEVICE_ENERGYDRV = 0x8310
                    ▼
            Lenovo Energy Management driver (kernel)
                    ▼
            ACPI device  \_SB.PCI0.LPCB.EC0.VPC0   (_HID "VPC2004")
              GBMD / SBMC   battery mode get / set
              HALS / SALS   hotkey + "always-on" feature get / set (Fn-lock, KB light, USB)
              KBLC          keyboard backlight level
              DYTC          dynamic thermal control (performance mode)
```

Intelligent Cooling (Fn+Q modes) is additionally mirrored in registry by the
`LITSSVC` service (`SYSTEM\CurrentControlSet\Services\LITSSVC\LNBITS\IC\MMC\CurrentSetting`),
but the firmware side is `DYTC` function **MMC (0xB)**.

## IOCTL table recovered from `IdeaNotebookAddin.Const`

| Name | Code |
|---|---|
| IoctlEnergydrvControl | 0x831020C0 |
| IoctlEnergydrvInfo | 0x831020C4 |
| IoctlEnergydrvGetevent1 | 0x831020C8 |
| IoctlEnergydrvDevinfo | 0x831020DC |
| IoctlEnergydrvAlscontrol | 0x831020E8 |
| IoctlPmdrvBatcontrol | 0x831020F8 |
| IoctlEnergydrvGetevent3 | 0x83102124 |
| IoctlPmdrvSmartbattery | 0x8310212C |
| IoctlEnergydrvKblccontrol | 0x83102144 |
| IoctlEnergydrvKblrcontrol / Kblacontrol | 0x83102154 / 0x83102158 |

Event sources (`LnvVpcEventMonitorType`): TouchpadStatus, KeyboardBacklightStatus,
KeyboardFnLockStatus, BatteryInformation, AlwaysOnUsbStatus, BatteryChargingMode,
AdapterStatus, BatteryStretchStatus, BatteryHealthStatus, PowerPlan, UsbChargingMode,
BatteryOverTemp, MicrophoneStatus, BatteryGaugeReset.

## DSDT confirmation (this machine)

`VPC2004` present once; `GBMD`, `SBMC`, `HALS`, `SALS`, `KBLC` each defined once inside
the VPC0 scope; `DYTC` present. `GZFD`/`WMAA` (GameZone WMI) also exist but are not
needed for the features below.

## Feature → ACPI mapping used by the macOS toolbox

| Vantage feature | Read | Write |
|---|---|---|
| Conservation mode (cap ~80%) | `GBMD` bit 5 | `SBMC(0x03)` on, `SBMC(0x05)` off |
| Rapid charge | `GBMD` bit 2 | `SBMC(0x07)` on, `SBMC(0x08)` off |
| Fn lock | `HALS` bit 9 = supported, bit 10 = on | `SALS(0x0E)` on, `SALS(0x0F)` off |
| Always-on USB charging | `HALS` bit 6 = supported, bit 7 = on | `SALS(0x0A)` on, `SALS(0x0B)` off |
| Keyboard backlight (on/off) | `HALS` bit 4 = supported, bit 5 = on | `SALS(0x08)` on, `SALS(0x09)` off |
| Keyboard backlight (levels) — type = `KBLC(1)>>1` (2 tristate, 3 tristate+auto) | `KBLC(type<<4 \| 2)` → level = (ret>>1)&0x7FFF | `KBLC(level<<16 \| type<<4 \| 3)` |
| Intelligent Cooling / Extreme Performance / Battery Saving | `DYTC(2)` → function=(r>>8)&0xF, mode=(r>>12)&0xF | Balanced: `DYTC(0x1FF)`; others: `DYTC(1 \| 0xB<<12 \| mode<<16 \| 1<<20)` with mode 2 = performance, 3 = battery saving |

Bit layouts match the Linux `ideapad-laptop` driver and YogaSMC, which target the same
Lenovo IdeaPad/ThinkBook firmware interface. Conservation and rapid charge are mutually
exclusive; the toolbox turns one off before turning the other on, as Vantage does.
