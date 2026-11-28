# ThinkBook Toolbox for macOS

A small "Lenovo Vantage" replacement for the **ThinkBook 16p G4 IRH (21J8)** running
macOS Tahoe through OpenCore.

| Feature | Vantage name |
|---|---|
| Conservation mode (stop at ~80%) | Battery → Conservation Mode |
| Rapid charge | Battery → Rapid Charge |
| Always-on USB charging | Power → Always On USB |
| Fn lock | Keyboard → Fn Lock |
| Keyboard backlight Off/Low/High(/Auto) | Keyboard → Backlight |
| Battery Saving / Intelligent Cooling / Extreme Performance | Power → Intelligent Cooling (Fn+Q) |
| Battery charge, health, cycles, temperature, watts | Battery → Details |

How it was worked out: [docs/vantage-reverse-engineering.md](docs/vantage-reverse-engineering.md)
(REA analysis of Vantage's `IdeaNotebookAddin`, plus this laptop's DSDT).

## How it works

```
ThinkBookToolbox.app / tbctl  (Swift, user space)
        │ IOConnectCallScalarMethod
        ▼
ThinkBookVPC.kext  — matches ACPI _HID "VPC2004", evaluates only
        │            whitelisted methods/arguments, admin users only
        ▼
\_SB.PCI0.LPCB.EC0.VPC0  GBMD / SBMC / HALS / SALS / KBLC / DYTC   (same firmware Vantage uses)
```

macOS user space cannot call ACPI methods itself, so the kext is the macOS equivalent
of Lenovo's Windows `EnergyDrv` driver.

## Download

Grab `ThinkBookToolbox-<version>.dmg` from the
[Releases](https://github.com/pandariayu/thinkbook-toolbox/releases) page. It holds the app,
the OpenCore kext, `tbctl` and a "READ ME FIRST.txt" with the install steps below.
The app is ad-hoc signed, not notarised: if macOS blocks it, right-click → Open.

## Build (on the Mac)

Needs Xcode 16 or newer (Xcode 26 for Tahoe is fine).

```bash
cd ThinkBookToolbox
bash build.sh          # -> dist/ThinkBookVPC.kext, dist/ThinkBookToolbox.app, dist/tbctl
bash make-dmg.sh       # -> dist/ThinkBookToolbox-<version>.dmg
```

Or push this folder to a GitHub repo: the included workflow builds it on a macOS
runner and uploads `dist/` as an artifact.

## Install

1. **Remove YogaSMC** from your EFI if it is there; both drivers claim `VPC2004`.
2. Copy `ThinkBookVPC.kext` to `EFI/OC/Kexts/`.
3. In `config.plist` → `Kernel` → `Add`, add an entry:
   - `BundlePath` = `ThinkBookVPC.kext`
   - `ExecutablePath` = `Contents/MacOS/ThinkBookVPC`
   - `PlistPath` = `Contents/Info.plist`
   - `Arch` = `x86_64`, `Enabled` = `true`
   (ProperTree → *OC Snapshot* does this for you.)
4. Reboot, then check it loaded:
   ```bash
   ioreg -l -c local_thinkbook_VPC | grep -E 'GBMD|HALS'
   log show --last 10m --predicate 'eventMessage CONTAINS "ThinkBookVPC"'
   ```
   The log lists each method as `present` / `missing`.
5. Copy `ThinkBookToolbox.app` to `/Applications`, open it. It lives in the menu bar.
   Optional: `sudo cp dist/tbctl /usr/local/bin/`.

Your macOS user must be an administrator; the kext refuses other users.

## CLI

```text
tbctl status
tbctl conservation on|off
tbctl rapid on|off
tbctl usb on|off
tbctl fnlock on|off
tbctl kbd off|low|high|auto
tbctl perf saving|cooling|extreme
tbctl raw GBMD                 # raw getter, for debugging
```

## Troubleshooting

- **"kext is not loaded"**: run `ioreg -p IODeviceTree -n VPC0 -r`. If `VPC0` is missing
  or its `_STA` returns 0, your ACPI patches (e.g. an `_OSI` rename) are hiding it.
- **Power mode shows "Not available"**: `tbctl raw DYTC 0` — bit 8 must be 1. If it is 0,
  the firmware has DYTC disabled for the OS it detects.
- **Battery stats empty**: add `SMCBatteryManager.kext` (VirtualSMC) and ECEnabler.
- **Something misbehaves**: delete the kext entry from `config.plist` and reboot. The
  firmware keeps conservation/rapid-charge state in the EC, so set it back from
  Windows Vantage if needed.

## Safety notes

- The kext only accepts the exact argument values Vantage uses (see `argumentAllowed`
  in `kext/ThinkBookVPC.cpp`). It never writes EC registers directly.
- Conservation mode and rapid charge are mutually exclusive; the toolbox switches one
  off before turning the other on, as Vantage does.
- Power modes do not unlock anything beyond what Vantage offers.
- Not affiliated with Lenovo. Use at your own risk.
