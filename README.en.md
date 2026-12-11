# XiaoXin Toolbox for macOS

**English** | [简体中文](README.md)

A menu bar Lenovo Vantage replacement for **Lenovo XiaoXin Pro 13 2019 / 2020 (Intel IML)** running macOS through OpenCore.

<p align="center">
  <img src="assets/screenshot.png" alt="XiaoXin Toolbox" width="360" />
</p>

> [!NOTE]
> This project is modified from [pandariayu/thinkbook-toolbox](https://github.com/pandariayu/thinkbook-toolbox).

## What's New in This Fork

- **Customizable menu bar metrics (Settings → Status Bar):**
  - Display live monitoring metrics next to the menu bar icon (Battery level by default), with **13** selectable items: battery level, voltage, current, CPU / GPU / motherboard temperature, CPU usage, RAM usage, Fan 1 / Fan 2 RPM, network upload / download rate, and power mode
- **Inline panel telemetry & 5-minute trend charts:**
  - Added 4 live telemetry rows below the power card: **Temperature** (MB / CPU / GPU), **Fans** (`FAN1` / `FAN2`), **Battery** (voltage / current), and **Network**
  - Click any row to smoothly expand/collapse a rolling **5-minute** trend chart
- **Unified customizable shortcuts & system actions (Settings → Shortcuts):**
  - Record single keys, modifier combos, media keys, or Lenovo VPC / WMI hardware events for 9 actions:
    - **Cycle power mode:** Cycle through Battery Saving, Intelligent Cooling, and Extreme Performance
    - **Microphone mute:** Exclusive CoreAudio `HogMode` muting for injected built-in microphones so already-running call/meeting apps are genuinely silenced, releasing and restoring cleanly on unmute or quit
    - **Refresh:** Send Command + R to the frontmost app, same as pressing `⌘R`
    - **Touchpad popup:** Reads the real hardware state via `VPCR(0x1B)` and displays an enabled/disabled HUD popup
    - **Airplane mode:** Toggle Wi-Fi and Bluetooth together with a HUD popup
    - **Open System Settings:** Launch macOS System Settings
    - **Lock screen:** Lock the screen immediately
    - **Screen mirroring:** Open Control Center's Screen Mirroring submenu
    - **Open XiaoXin Toolbox:** Show or hide the menu bar panel
- **3-level keyboard backlight HUD tracking:**
  - Track hardware `Fn+Space` 3-level backlight (`Off` / `Low` / `High`) with HUD popups
- **Full XiaoXin rebranding (`v3.0.0`) & macOS 15 / Xcode 16 compatibility:**
  - Renamed app bundle, desktop widget (`XiaoXinWidget`), kext (`XiaoXinVPC.kext`), CLI, and DMG to XiaoXin, with in-app updates pointing at this repository's Releases
  - Maintained as an independent fork of [thinkbook-toolbox](https://github.com/pandariayu/thinkbook-toolbox), tailored specifically for Lenovo XiaoXin Pro 13 2019 / 2020 (Intel IML)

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

- **Custom status bar:** Open Settings (`⌘,`) → **Status Bar** and drag (or double-click / right-click) metrics to show, hide, or reorder readings next to the menu bar icon.
- **Custom shortcuts:** Open Settings (`⌘,`) → **Shortcuts**, click **Record** next to any action, and press a key, combo, or top-row hardware key (or click **Load XiaoXin Defaults**).
- **Accessibility permission:** Standard shortcuts and hardware hotkeys do **not** require Accessibility; it is only needed if you use the **Screen mirroring** shortcut to open Control Center's Screen Mirroring menu, or the **Refresh** shortcut to send Command + R.
- **Bluetooth permission:** Requested once when toggling Bluetooth via **Airplane mode**.
- **System Audio Recording permission:** Required on macOS 14.2+ when enabling **Speaker tuning**; audio is processed live and never recorded or saved.
- **Widget:** Right-click the desktop → *Edit Widgets…* → search *XiaoXin* (keep the menu bar app running; macOS 14+).

## Command Line

`tbctl` (in the DMG's *Command line* folder or `dist/tbctl`) provides CLI control and diagnostics:

```text
tbctl status                # show power mode, temps/fans, touchpad, EC battery info, and backends
tbctl conservation|rapid|usb|fnlock on|off
tbctl kbd off|low|high|auto
tbctl perf saving|cooling|extreme
tbctl keys                  # monitor live VPC / WMI hardware key events
tbctl ec [watch [seconds]]  # dump EC RAM (watch mode highlights changing bytes)
```

## Troubleshooting

- **"Driver not loaded":** Check the `XiaoXinVPC.kext` entry in `config.plist` and make sure `YogaSMC.kext` is disabled.
- **`Fn+Q` / top-row keys not detected, or MB / EC battery sensors missing:** Make sure the latest `XiaoXinVPC.kext` (`v1.6.0`) from this repo is installed in your EFI and rebooted; verify with `tbctl status` and `tbctl keys`.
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

Not affiliated with Lenovo. Use at your own risk.
