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
| F1 / F4 mute keys and their lights follow macOS (F4 = mic mute) | Lenovo Hotkeys |
| F10 snips an area to the clipboard, PrtSc opens the screenshot toolbar | Snipping Tool keys |
| Battery Saving / Intelligent Cooling / Extreme Performance | Power → Intelligent Cooling (Fn+Q) |
| Speaker tuning with Dynamic / Movie / Music / Game / Voice modes | Audio → Dolby Atmos |
| Battery charge, health, cycles, temperature, watts | Battery → Details |
| CPU and GPU temperature, both fan speeds (kext 1.2.0+) | Fan and temperature readouts |

The app is in English and Simplified Chinese (简体中文). It follows your macOS language, or pick one for this app only under System Settings → General → Language & Region → Applications.

Plus a **Drivers** window (menu → *Drivers…*) that checks and installs the two companion
audio drivers for this laptop:

| Driver | What the installer does |
|---|---|
| [Speakers](https://github.com/pandariayu/ThinkBook16p-Gen4-macOS-Speakers) | Checks the codec is `17AA:38AB`, downloads the pinned release files and verifies their SHA-256, backs up `config.plist` (to `~/Documents/ThinkBookToolbox Backups`), copies AppleALC / ThinkBookCirrusInit / ThinkBookI2C7Match (+ your SimpleHDA.kext) to the chosen EFI and merges the config entries in the order the README requires (layout-id 66, VoodooHDA block). |
| [Microphone](https://github.com/pandariayu/ThinkBook16p-Gen4-macOS-Microphone) | Checks the audio controller is `8086:51CA` / `17AA:384D`, builds the driver from the pinned source on your Mac (needs Xcode Command Line Tools), then runs the repo's own `install-driver.sh` and `install-autostart.sh` after checking their hashes. Can also add/remove the auto switch-on service. |

Root steps go through macOS's own administrator password dialog. `tbctl drivers` shows the
same status in Terminal; `tbctl speakers-plan <config.plist>` is a dry run of the config merge.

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

### Updates

From 1.7.0 the app updates itself from these GitHub releases. It checks shortly after launch and
every 6 hours; when there's a newer release the panel's top-right corner says *Update available*
and a **Software Update** dialog opens with the release notes (*Later* waits until the next
launch). *Update* downloads the release DMG and its `.sha256`, checks the hash, checks the app
inside (bundle id, version, a valid signature with the app's designated requirement), swaps it in
place (the old copy goes to the Trash) and restarts. Click the version in the top-right corner to
check by hand. Kext updates are not installed automatically: copy the new kext to your EFI.
The checks catch a broken or wrong download; trust is GitHub + HTTPS, as with a manual download.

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

### Mute keys (optional SSDT)

On this laptop F1 sends the normal PS/2 mute key, but F4 (mic mute) sends `e057`, which
VoodooPS2 passes on as a key that doesn't exist. `acpi/SSDT-PS2K-MicMute.aml` adds a VoodooPS2
`RMCF` remap `e057 → F20`; the app catches F20 and toggles the microphone mute. Copy it to
`EFI/OC/ACPI/` and add it under `ACPI → Add`. (It is built by `acpi/make-ssdt-ps2k-micmute.py`,
so no `iasl` is needed; it assumes the keyboard is `\_SB.PC00.LPCB.PS2K`.)

The keyboard controller toggles each key light by itself on every press, so the app sets both
lights from macOS's real mute state through `WMIU.WMSK` (kext 1.1.0+) and re-sends them after
presses and every 2 s. `tbctl led speaker|mic on|off` sets a light by hand.

### Desktop widget

**ThinkBook Status** (macOS 14+): right-click the desktop → *Edit Widgets…* → search *ThinkBook*.
The small size shows a CPU temperature gauge, the power mode, GPU temperature and fan speed; the
medium size adds both fans, speaker tuning and conservation mode. The battery is left out because
the menu bar already shows it. The menu bar app must be running: it writes
`~/Library/Application Support/ThinkBookToolbox/widget.json`, redraws the widget at once when a
setting changes, and lets temperatures and fans catch up on a 5-minute schedule (WidgetKit limits
how often a widget may redraw). The widget itself is sandboxed and only reads that file.

### Temperatures and fans

The EC keeps CPU/GPU temperatures and fan speeds in its RAM, which the firmware maps at
`0xFE0B0400` (DSDT `ERAX`) but no ACPI method reads. ThinkBookVPC 1.2.0 returns a read-only copy
of those 256 bytes (admin users only; it first checks the mapping against an EC field read through
ACPI and refuses if they differ). Confirmed with a full-load test: `0xB0` CPU °C, `0xB4` GPU °C,
`0x06` / `0xFE` fan 1 / fan 2. Fan values are shown as ×100 RPM, which matches their range but is
not yet checked against Windows. `tbctl ec watch` shows the whole block and highlights what changes.
(Lenovo's GameZone WMI interface exists on this model but only switches the GPU mode.)

### Screenshot keys

Keyboard → **Screenshot keys** makes the two screenshot keys work like on Windows, using macOS's own
screenshot shortcuts (nothing extra runs):

- **F10** sends Win+Shift+S, which reaches macOS as ⌘⇧S. That becomes *Copy picture of selected
  area to the clipboard*. Apps no longer get ⌘⇧S (Save As / Duplicate) while this is on.
- **F11 / PrtSc** reaches macOS as F13. That becomes *Screenshot and recording options* (the ⌘⇧5 toolbar).

Turning it off puts back the shortcuts you had before. `tbctl screenshot-keys on|off` does the same.

### Speaker tuning (Dolby replacement)

On Windows the speakers go through Dolby's audio driver, using a tuning file Lenovo made
for this laptop. Its data (20-band speaker EQ, +4/+6 dB loudness boost, bass protection,
per-mode settings) is extracted in `docs/data/dolby-tuning-17AA38AB.json`, and the app
rebuilds it: menu → **Sound** → *Speaker tuning*, then pick a mode.

- Needs macOS 14.2 or newer. The first time, macOS asks to allow **System Audio Recording**
  for ThinkBook Toolbox. Allow it. The audio is processed on the fly and never recorded or saved.
  Tuning doesn't start, and your sound is left alone, until it's allowed. If it isn't allowed,
  the Sound section shows **Ask again**: click it, then Allow. From 1.3.2 the permission carries
  over to later updates. Coming from 1.3.0 or 1.3.1 you need to click Ask again once, even if the
  switch in System Settings already looks on, because that switch belongs to the older version.
- Only runs on the built-in speakers. With headphones plugged in or another output (Bluetooth,
  HDMI, USB) selected, the switch is greyed out and the modes are hidden; it keeps its setting and
  carries on when you switch back to the built-in speakers.
- Nothing is installed in macOS. It works through a Core Audio process tap, and quitting the app
  returns audio to normal straight away.
- Not reproduced: Dolby's Atmos virtualizer. The volume leveler and dialog enhancer are
  simple stand-ins, not Dolby's algorithms.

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
tbctl led speaker|mic on|off   # mute-key lights
tbctl ec [watch]               # EC RAM dump (temperatures, fans)
tbctl screenshot-keys on|off   # F10 / PrtSc screenshot shortcuts
tbctl drivers                  # speaker + microphone driver status
tbctl speakers-plan <config>   # dry run of the speaker config merge
tbctl speakers-install <EFI> [SimpleHDA.kext]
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
