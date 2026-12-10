# XiaoXin Toolbox for macOS

**English** | [简体中文](README.md)

A menu bar Lenovo Vantage replacement for **Lenovo XiaoXin Pro 13 2019 / 2020 (Intel IML)** running macOS through OpenCore.

<p align="center">
  <img src="assets/screenshot.png" alt="XiaoXin Toolbox" width="360" />
</p>

> [!NOTE]
> This project is modified from [pandariayu/thinkbook-toolbox](https://github.com/pandariayu/thinkbook-toolbox). The original repository link and architecture are preserved, with added hardware hotkey event support for Lenovo XiaoXin Pro 13 2019 / 2020 (Intel IML), unified customizable shortcuts, and macOS 15 compatibility fixes.

## What's New in This Fork

- **Unified customizable shortcuts (Settings → Shortcuts):** Record single keys, modifier combos, media keys, or Lenovo VPC / WMI hardware events—plus a one-click **Load Lenovo Defaults** helper—for 8 actions:
  - **Cycle power mode (`Fn+Q`):** Cycle through Battery Saving, Intelligent Cooling, and Extreme Performance
  - **Microphone mute:** Toggle mic mute with an on-screen HUD popup
  - **Touchpad popup:** Show enabled/disabled touchpad HUD popup using real hardware state
  - **Airplane mode:** Toggle Wi-Fi and Bluetooth together with a HUD popup
  - **Open System Settings:** Launch macOS System Settings
  - **Lock screen:** Lock the screen immediately
  - **Screen mirroring:** Open Control Center's Screen Mirroring menu directly
  - **Open XiaoXin Toolbox:** Show or hide the menu bar panel (great for the Star / Super key)
- **`XiaoXinVPC.kext` enhancements** (referencing [zhen-zen/YogaSMC](https://github.com/zhen-zen/YogaSMC)):
  - Support XiaoXin Pro 13 (IML) `VPC0` `VPCR`/`VPCW` 16-bit event bitmasks and `WMIL` (`_UID = "LSK"`) hotkey events, with automatic parent EC lookup (`H_EC` / `PNP0C09`)
  - Add a strictly read-only Compal IT8227E PMC2 (`0x6C`/`0x68`) sensor channel (`v1.5.0+`) for XiaoXin Pro 13 (IML) CPU/GPU temperatures and exact 1-RPM dual-fan speeds (`FAN1` / `FAN2`), with `AppleSMC` fallback while preserving ThinkBook 16p Gen 4 MMIO EC support
  - Publish event counters in `start()` so user-space listeners match immediately at launch
- **macOS 15 / Xcode 16 build & UI fixes:**
  - Guard macOS 26 SDK Liquid Glass APIs with `#if compiler(>=6.2)` so builds succeed on Xcode 16 / Swift 6.1 while keeping full Liquid Glass on Xcode 26 / macOS 26
  - Fix translucent corner gaps around the menu bar panel on macOS 13–15

## Features

- **Battery** (in Settings): conservation mode (stops at ~80%), rapid charge, always-on USB, plus charge, health, cycles, and temperature
- **Power mode & thermals:** Battery Saving / Intelligent Cooling / Extreme Performance (panel or `Fn+Q`), plus live CPU/GPU temperatures and dual-fan RPM (`FAN1` / `FAN2`)
- **Keyboard & shortcuts:** Fn lock, keyboard backlight, customizable shortcuts, and top-row hardware hotkey capture
- **Hotkey popups:** on-screen HUD popups for backlight, Fn lock, mic mute, touchpad, airplane mode, and power-mode changes
- **Desktop widget:** shows power mode, conservation mode, and status at a glance

## Supported & Tested Model

- **Lenovo XiaoXin Pro 13 2019 / 2020 (Intel IML / S540-13IML)**
  - Tested on: `i5-10210U`, `H_EC` + `VPC0` + `WMIL (LSK)` + Compal IT8227E (`CLEC36WW`), macOS 15.8.3 (power mode, CPU/GPU temperatures, dual-fan RPM, conservation mode, Fn lock, keyboard backlight, `Fn+Q`, and top-row hardware hotkeys verified)

## Install

1. Download the latest `XiaoXinToolbox-<version>.dmg` from [Releases](https://github.com/AiCherub/XiaoXin-toolbox/releases) (or GitHub Actions artifacts), or build from source below.
2. **Kext:**
   - Copy `OpenCore kext/XiaoXinVPC.kext` to `EFI/OC/Kexts/`.
   - Add it under `config.plist → Kernel → Add` (ProperTree's *OC Snapshot* does this).
   - Disable `YogaSMC.kext` if present: both drivers claim the same Lenovo `VPC2004` ACPI device.
   - Reboot.
3. **App:** Drag **XiaoXin Toolbox** to Applications and open it. Because it isn't notarised, right-click → Open if blocked, or run:
   ```bash
   xattr -dr com.apple.quarantine "/Applications/XiaoXinToolbox.app"
   ```

Your macOS account must be an administrator.

## Permissions & Notes

- **Custom shortcuts:** Open Settings (`⌘,`) → **Shortcuts**, click **Record** next to any action, and press a key, combo, or top-row hardware key (or click **Load Lenovo Defaults**).
- **Accessibility permission:** Standard shortcuts and hardware hotkeys do **not** require Accessibility; it is only needed if you use the **Screen mirroring** shortcut to open Control Center's Screen Mirroring menu.
- **Bluetooth permission:** Requested once when toggling Bluetooth via **Airplane mode**.
- **Widget:** Right-click the desktop → *Edit Widgets…* → search *XiaoXin* (keep the menu bar app running).
- **F10** takes over `⌘⇧S` (Save As) while *Screenshot keys* is enabled.

## Command Line

`tbctl` (in the DMG's *Command line* folder or `dist/tbctl`) provides CLI control and diagnostics:

```text
tbctl status
tbctl conservation|rapid|usb|fnlock on|off
tbctl kbd off|low|high|auto
tbctl perf saving|cooling|extreme
tbctl keys                  # monitor live VPC / WMI hardware key events
```

## Troubleshooting

- **"Driver not loaded":** Check the `XiaoXinVPC.kext` entry in `config.plist` and make sure `YogaSMC.kext` is disabled.
- **`Fn+Q` or top-row keys not detected:** Make sure the updated `XiaoXinVPC.kext` from this repo is installed in your EFI and rebooted; verify events with `tbctl keys`.
- **Battery stats empty:** Add `SMCBatteryManager.kext` (VirtualSMC) and `ECEnabler.kext`.
- **Something misbehaves:** Remove or disable `XiaoXinVPC.kext` in `config.plist` and reboot.

## Build

Requires Xcode 16 or newer (works with both macOS 15 and macOS 26 SDKs):

```bash
bash build.sh       # builds dist/XiaoXinVPC.kext, XiaoXinToolbox.app, tbctl
bash make-dmg.sh    # packages dist/XiaoXinToolbox-<version>.dmg
```

Technical details: [docs/details.md](docs/details.md) and [docs/vantage-reverse-engineering.md](docs/vantage-reverse-engineering.md).

## Credits

- Original project: [pandariayu/thinkbook-toolbox](https://github.com/pandariayu/thinkbook-toolbox)
- Lenovo VPC / WMI event reference: [zhen-zen/YogaSMC](https://github.com/zhen-zen/YogaSMC)

The kext only allows a fixed whitelist of firmware calls plus read-only event queries and EC inspection. It never writes to the EC directly.

Not affiliated with Lenovo. Use at your own risk.
