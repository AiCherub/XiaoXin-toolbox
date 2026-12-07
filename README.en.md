# ThinkBook Toolbox for macOS

**English** | [简体中文](README.md)

A Lenovo Vantage replacement for the **ThinkBook 16p G4 IRH (21J8)** running macOS Tahoe
through OpenCore. It lives in the menu bar.

> [!CAUTION]
> **Using the NullMoth (1401) NVIDIA driver?** As of December 2026, users in Chinese Hackintosh
> communities report that it may have damaged some RTX 30–50 series GPUs. The suspected cause is
> the GPU firmware (GSP) taking over power management. This is **not confirmed**, but until it is
> resolved, use that driver at your own risk, avoid heavy GPU loads in macOS, and keep an eye on
> the GPU temperature in the toolbox's Power mode section. ThinkBook Toolbox itself does not
> install or need that driver.

## Features

- **Battery** (in Settings): conservation mode (stops at about 80%), rapid charge, always-on USB, plus charge, health, cycles and temperature
- **Power mode:** Battery Saving / Intelligent Cooling / Extreme Performance, with CPU and GPU temperature and both fan speeds
- **Sound:** speaker tuning that rebuilds Lenovo's Dolby speaker settings, with Movie, Music, Game and Voice modes an adaptive Dynamic mode that hears whether you're playing speech or music, and a wider soundstage in Dynamic and Movie
- **Keyboard:** Fn lock, backlight, working F1/F4 mute keys and lights, F10 / PrtSc screenshot keys
- **Hotkey popups:** a Liquid Glass popup, like macOS's volume popup, for Fn+Space (backlight), Fn+Esc (Fn lock), F4 (mic) and power-mode changes
- **Liquid Glass panel** in dark, light or automatic appearance
- **Desktop widget** showing power mode, temperatures, fans and speaker tuning
- **Drivers window** that checks and installs the [speaker](https://github.com/pandariayu/ThinkBook16p-Gen4-macOS-Speakers) and [microphone](https://github.com/pandariayu/ThinkBook16p-Gen4-macOS-Microphone) drivers

## Install

1. Download the latest `ThinkBookToolbox-<version>.dmg` from
   [Releases](https://github.com/pandariayu/thinkbook-toolbox/releases).
2. **Kext:**
   - Copy `OpenCore kext/ThinkBookVPC.kext` to `EFI/OC/Kexts/`.
   - Add it under `config.plist → Kernel → Add` (ProperTree's *OC Snapshot* does this).
   - Disable YogaSMC if you have it: both drivers use the same Lenovo ACPI device.
   - Reboot.
3. **App:** drag **ThinkBook Toolbox** to Applications and open it. It isn't notarised: if macOS
   blocks it, right-click → Open.
4. **Optional, for the F4 mic-mute key:** copy `SSDT-PS2K-MicMute.aml` to `EFI/OC/ACPI/` and add
   it under `ACPI → Add`.

Your macOS account must be an administrator. The DMG's *READ ME FIRST.txt* has the same steps.

## Notes

- **Speaker tuning** needs macOS 14.2+ and asks once for *System Audio Recording*; audio is
  processed live, never recorded. It only works on the built-in speakers. **Dynamic** listens with
  Apple's on-device sound classifier and adjusts dialogue boost, volume leveler and EQ to speech or
  music, like Dolby's Dynamic mode on Windows.
- **Widget:** right-click the desktop → *Edit Widgets…* → search *ThinkBook*. Keep the app running.
- **F10** takes over ⌘⇧S (Save As) while *Screenshot keys* is on.

## Command line

`tbctl` (in the DMG's *Command line* folder) does the same from Terminal:

```text
tbctl status
tbctl conservation|rapid|usb|fnlock on|off
tbctl kbd off|low|high|auto
tbctl perf saving|cooling|extreme
tbctl ec [watch]          # temperatures and fans
tbctl drivers             # speaker / microphone driver status
```

## Troubleshooting

- **"Driver not loaded":** check the kext entry in `config.plist`, and that YogaSMC is disabled.
- **No temperatures or fans:** these need ThinkBookVPC 1.2.0 or newer in your EFI.
- **Battery stats empty:** add `SMCBatteryManager.kext` (VirtualSMC) and ECEnabler.
- **Something misbehaves:** remove the kext entry from `config.plist` and reboot.

## Build

Needs Xcode 16 or newer.

```bash
bash build.sh       # dist/ThinkBookVPC.kext, ThinkBookToolbox.app, tbctl
bash make-dmg.sh    # dist/ThinkBookToolbox-<version>.dmg
```

How it works, and how it was worked out: [docs/details.md](docs/details.md) and
[docs/vantage-reverse-engineering.md](docs/vantage-reverse-engineering.md).

The kext only allows a fixed list of firmware calls with the values Vantage uses, plus a
read-only view of the EC for temperatures and fans. It never writes to the EC directly.

Not affiliated with Lenovo. Use at your own risk.

## Star History

<a href="https://www.star-history.com/#pandariayu/thinkbook-toolbox&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date" />
  </picture>
</a>
