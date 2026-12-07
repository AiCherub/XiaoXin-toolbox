# ThinkBook Toolbox: technical details
The [README](../README.md) covers installing and using the app. This page keeps the details:
how each part works, what the installers do, and the safety rules.

## Drivers window

| Driver | What the installer does |
|---|---|
| [Speakers](https://github.com/pandariayu/ThinkBook16p-Gen4-macOS-Speakers) | Checks the codec is `17AA:38AB`, downloads the pinned release files and verifies their SHA-256, backs up `config.plist` (to `~/Documents/ThinkBookToolbox Backups`), copies AppleALC / ThinkBookCirrusInit / ThinkBookI2C7Match (+ your SimpleHDA.kext) to the chosen EFI and merges the config entries in the order the README requires (layout-id 66, VoodooHDA block). |
| [Microphone](https://github.com/pandariayu/ThinkBook16p-Gen4-macOS-Microphone) | Checks the audio controller is `8086:51CA` / `17AA:384D`, builds the driver from the pinned source on your Mac (needs Xcode Command Line Tools), then runs the repo's own `install-driver.sh` and `install-autostart.sh` after checking their hashes. Can also add/remove the auto switch-on service. |

Root steps go through macOS's own administrator password dialog. `tbctl drivers` shows the
same status in Terminal; `tbctl speakers-plan <config.plist>` is a dry run of the config merge.

## How it works

```
ThinkBookToolbox.app / tbctl  (Swift, user space)
        │ IOConnectCallScalarMethod
        ▼
ThinkBookVPC.kext  — matches ACPI _HID "VPC2004", evaluates only
        │            whitelisted methods/arguments, admin users only
        ▼
\_SB.PC00.LPCB.EC0.VPC0  GBMD / SBMC / HALS / SALS / KBLC / DYTC   (same firmware Vantage uses)
```

macOS user space cannot call ACPI methods itself, so the kext is the macOS equivalent
of Lenovo's Windows `EnergyDrv` driver.

## Updates

From 1.7.0 the app updates itself from these GitHub releases. It checks shortly after launch and
every 6 hours; when there's a newer release the panel's top-right corner says *Update available*
and a **Software Update** dialog opens with the release notes (*Later* waits until the next
launch). *Update* downloads the release DMG and its `.sha256`, checks the hash, checks the app
inside (bundle id, version, a valid signature with the app's designated requirement), swaps it in
place (the old copy goes to the Trash) and restarts. To check by hand, use *Check for Updates…* in
Settings → General. Kext updates are not installed automatically: copy the new kext to your EFI.
The checks catch a broken or wrong download; trust is GitHub + HTTPS, as with a manual download.

## Manual kext install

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

## Mute keys (optional SSDT)

On this laptop F1 sends the normal PS/2 mute key, but F4 (mic mute) sends `e057`, which
VoodooPS2 passes on as a key that doesn't exist. `acpi/SSDT-PS2K-MicMute.aml` adds a VoodooPS2
`RMCF` remap `e057 → F20`; the app catches F20 and toggles the microphone mute. Copy it to
`EFI/OC/ACPI/` and add it under `ACPI → Add`. (It is built by `acpi/make-ssdt-ps2k-micmute.py`,
so no `iasl` is needed; it assumes the keyboard is `\_SB.PC00.LPCB.PS2K`.)

The keyboard controller toggles each key light by itself on every press, so the app sets both
lights from macOS's real mute state through `WMIU.WMSK` (kext 1.1.0+) and re-sends them after
presses and every 2 s. `tbctl led speaker|mic on|off` sets a light by hand.

## Desktop widget

**ThinkBook Status** (macOS 14+): right-click the desktop → *Edit Widgets…* → search *ThinkBook*.
The small size shows a CPU temperature gauge, the power mode, GPU temperature and fan speed; the
medium size adds both fans, speaker tuning and conservation mode. The battery is left out because
the menu bar already shows it. The menu bar app must be running: it writes
`~/Library/Application Support/ThinkBookToolbox/widget.json`, redraws the widget at once when a
setting changes, and lets temperatures and fans catch up on a 5-minute schedule (WidgetKit limits
how often a widget may redraw). The widget itself is sandboxed and only reads that file.

## Temperatures and fans

The EC keeps CPU/GPU temperatures and fan speeds in its RAM, which the firmware maps at
`0xFE0B0400` (DSDT `ERAX`) but no ACPI method reads. ThinkBookVPC 1.2.0 returns a read-only copy
of those 256 bytes (admin users only; it first checks the mapping against an EC field read through
ACPI and refuses if they differ). Confirmed with a full-load test: `0xB0` CPU °C, `0xB4` GPU °C,
`0x06` / `0xFE` fan 1 / fan 2. Fan values are shown as ×100 RPM, which matches their range but is
not yet checked against Windows. `tbctl ec watch` shows the whole block and highlights what changes.
(Lenovo's GameZone WMI interface exists on this model but only switches the GPU mode.)

## Screenshot keys

Keyboard → **Screenshot keys** makes the two screenshot keys work like on Windows, using macOS's own
screenshot shortcuts (nothing extra runs):

- **F10** sends Win+Shift+S, which reaches macOS as ⌘⇧S. That becomes *Copy picture of selected
  area to the clipboard*. Apps no longer get ⌘⇧S (Save As / Duplicate) while this is on.
- **F11 / PrtSc** reaches macOS as F13. That becomes *Screenshot and recording options* (the ⌘⇧5 toolbar).

Turning it off puts back the shortcuts you had before. `tbctl screenshot-keys on|off` does the same.

## Speaker tuning (Dolby replacement)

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

### Modes

Values per mode come from Lenovo's Dolby tuning XML
(`dax3_ext_rtk…DEV_0287_SUBSYS_17AA38AB…xml`):

| Mode | Boost | Volume leveler | Dialogue enhancer | Wider soundstage | Extra EQ |
|---|---|---|---|---|---|
| Dynamic | +4 dB | adaptive | adaptive | surround +6 dB + virtualizer, narrower for speech | – |
| Movie | +4 dB | 3 | 5 | surround +6 dB + virtualizer | – |
| Music | +6 dB | off | off | off | – |
| Game | +4 dB | off | off | virtualizer only | – |
| Voice | +6 dB | off | 3 | off | flatter bass curve |

### Adaptive Dynamic

In the tuning file, **Dynamic** is the only profile with Dolby *Media Intelligence* steering
switched on (`mi-dialog-enhancer`, `mi-dv-leveler`, `mi-ieq`, `mi-surround-compressor`,
`mi-virt-steering-enable = 1`): Dolby analyses the content and moves those effects in real time,
and turns on Intelligent EQ (`ieq_balanced`, amount 10). It is not a per-app switch; Vantage's
per-app scenarios are a separate feature (not reproduced here).

The app does the same with its own, much simpler parts (no Dolby code):

1. While Dynamic runs, the DSP copies a mono mix of its input into a lock-free ring buffer
   (`tb_dsp_set_analysis` / `tb_dsp_read_analysis`, realtime-safe).
2. Every 0.25 s the app takes the new samples, averages them down to 16 kHz and feeds Apple's
   on-device classifier (`SoundAnalysis`, `SNClassifySoundRequest` version 1), which rates each
   3-second window. Speech = max(`speech`, `whispering`, `shout`); music = max(`music`, `singing`,
   `rapping`, `choir_singing` and common instruments).
3. The speech share (speech ÷ (speech + music)) is smoothed over a few seconds. Silence and
   windows that are neither are ignored, so the last setting stays.
4. It sets music (0) … speech (1) → dialogue 0.2 … 7, leveler 0.2 … 5, moving a small step every
   0.25 s so changes fade in instead of jumping. The panel shows
   *Dynamic hears: speech / music / mixed*.

Intelligent EQ is not reproduced. 1.8.0 tried a fixed stand-in (30% of the `ieq_balanced`
target's shape), but it cut 1–3 dB above 6 kHz and made orchestral treble duller than on Windows,
so 1.9.0 removed it. Dolby's IEQ adapts to the content and doesn't simply cut treble. The three IEQ
target curves stay in `docs/data/dolby-tuning-17AA38AB.json` for reference. Surround compressor and
virtualizer steering are not reproduced either.

### Wider soundstage (1.9.0)

Lenovo's tuning turns on Dolby's surround decoder with `surround-boost` 96 (= 6 dB) for Dynamic and
Movie, the decoder without boost for Game, and nothing for Music and Voice, with the virtualizer's
speaker angle at 10° in every profile. The app's own stand-in (not Dolby's algorithm):

1. Split into mid (L+R) and side (L−R). Only the side band between 200 Hz and 8 kHz is touched, so
   centred sound (voices, bass) and mono material are left exactly as they are.
2. **Surround boost:** raise that side band by the profile's value, with a "surround compressor"
   that never lets it get louder than the mid signal (no hollow sound on already-wide recordings).
3. **Virtualizer:** a gentle recursive crosstalk canceller on the side band (feedback 0.3, delay
   from the 10° speaker angle: ~4 samples at 48 kHz), which spreads the image beyond the two
   closely spaced speakers.
4. In Dynamic, the width follows what it hears: full for music, down to 40% for speech.

Checks: mono input is bit-identical with and without widening; typical stereo music gets about
+6–9 dB more side signal but stays below the centre; left-only tones and loud noise stay stable and
under the ceiling.

### Peak control (1.9.0)

After the loudness boost, peaks are kept under −1 dBFS by turning the **low band (below 850 Hz)
down first, by at most about 3 dB** (ramped over ~2 ms), like Dolby's per-band speaker regulator;
the full-band limiter shares anything beyond that. This keeps loud bass from pulling the treble
down without thinning the bass. (A first try that only ever cut the low band lost up to 12 dB of
bass in very loud passages.) Measured with a loud test tutti, Music mode: 80 Hz −2.9 dB (1.8.1:
−1.5 dB), 7 kHz +8.8 dB (1.8.1: +8.2 dB); Dynamic hearing music keeps 7 kHz at +8.8 dB (1.8.1: +7.3 dB).

Measured on the i9-13900H: the app uses about 2% of one core with tuning in a fixed mode and about
5.5% in Dynamic, so the listening costs roughly 3–4% of one core.

## Full CLI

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

## Panel and hotkey popups (2.0.0)

**Panel.** The menu bar panel keeps the controls used day to day (power mode, sound, keyboard);
battery and the other set-once options are in Settings (⌘,). Its look follows Apple's Liquid Glass
guidelines and takes ideas from [QuotaView](https://github.com/Duoasa/QuotaView)'s island panel
(design reference only, no code): the system panel glass under a progressive tint (solid over the
top third, then easing to a light veil, so the bottom is nearly clear glass), translucent cards,
outlined option tiles with a selection mark, and round footer buttons. Settings → General →
*Panel appearance* picks Dark, Light or Auto. Glass is never stacked on glass: glass can't sample
other glass, so a glass button on the glass panel would render flat.

**Hotkey popups.** Fn+Space and Fn+Esc are handled by the keyboard controller itself, so the app
polls their result (KBLC level and the HALS Fn-lock bit, twice a second) and shows a popup when it
changes; changes made from the panel don't pop up. F4 shows the microphone state after the toggle.
A power-mode change made elsewhere shows too. The popup is an `NSGlassEffectView` in a borderless,
non-activating panel below the menu bar's right end, modelled on macOS 26's volume popup: private
glass variant 11 (falls back to plain clear glass if a later macOS drops it) plus a faded blur, one
tick per level. It ignores clicks, never takes focus, and respects Reduce Motion.

**Fn+Q (not active yet).** Fn+Q sends no scancode and no WMI key event; the DSDT points to EC query
`_Q44`, which sets `EC0.WEID = 0xF4` and notifies VPC0. Kext 1.3.0 (source in this repo, not yet in
a release) records VPC0 notifications with the WEID and GameZone WMI events (recorded only; it never
calls `GZFD._WED`, which can change power settings by itself), and the app cycles the power mode on
WEID 0xF4. Releases ship kext 1.2.0 until 1.3.0 is tested; `tbctl keys` prints all event kinds.

