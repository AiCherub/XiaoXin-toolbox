# What else in Lenovo Vantage can be brought to macOS

Second pass over Vantage on the ThinkBook 16p G4 IRH (21J8), Windows 11, 2026-11-28.
Tools: REA `inspect-managed-members` on the add-ins, string scans of the native DLLs,
the Dolby driver's tuning files, and the settings Vantage stored in the registry.

## Summary

| Feature | Where it lives | Works on this laptop in Windows? | macOS port |
|---|---|---|---|
| **Dolby speaker tuning** | `DolbyAPO` driver + `dax3_ext_rtk` tuning XML; Vantage `MultimediaAddin` switches profiles | Yes (Dolby on, profile 5) | **Good.** The tuning is plain data; rebuild it as EQ + limiter |
| Dolby sound modes (Dynamic, Movie, Music, Game, Voice) | same | Yes | Good, as presets on top of the speaker EQ |
| Auto Dolby mode per app | `MultimediaAddin.AppScenario` (watches the foreground app) | Yes | Easy once the EQ exists |
| Smart Gesture (touchpad / touchscreen / air gesture) | `SmartInteractAddin` + native `GestureInner.dll` | **No.** Vantage stored `PadStatus=0 PanelStatus=0 TofStatus=0` | Nothing to port. See below |
| Eye Care Mode (warmer colours) | `SmartInteractAddin.EyeCareMode` → Windows `SetDeviceGammaRamp` | Yes (4500 K preset) | Easy, but Night Shift already does this |
| Extra thermal functions (CQL, TIO, FHP, AMT, MWS, PSC, DGPU off) | `ThinkSmartSenseAddin` → `\\.\EnergyDrv` → `DYTC` | Only MMC (the 3 power modes) is enabled; `Auto Capability=0` | Research only; see below |
| AI mic noise cancelling | Elevoc audio effect driver (Windows APO) | Yes | No. Closed Windows DSP |
| Camera background blur | Realtek `RtsBgBlur.dll` | Yes | Not needed: macOS Video Effects has it |
| Camera privacy | `MultimediaAddin.Camera` | Yes | Maybe; needs a separate look |

## 1. Dolby

How it works on Windows:

```
Vantage → MultimediaAddin.DolbyHSAControl  (Get/SetDolbyEnabled, Get/SetActiveProfile)
       → DolbyHSASupport.dll → Dolby "HSA" app/service
       → DolbyAPO (an audio-processing driver inside the Windows audio engine)
             reads DEV_0287_SUBSYS_17AA38AB_PCI_SUBSYS_384D17AA.xml   ← this laptop
```

The Dolby DSP itself is a closed Windows driver and cannot run on macOS. Its **tuning
file is ordinary XML**, and it holds what makes the speakers sound right. Extracted to
[`data/dolby-tuning-17AA38AB.json`](data/dolby-tuning-17AA38AB.json) (values in dB).

Speaker correction EQ (same for left and right, all modes except Voice and Off):

| Hz | 47 | 141 | 234 | 328 | 469 | 656 | 844 | 1031 | 1313 | 1688 |
|---|---|---|---|---|---|---|---|---|---|---|
| dB | 0 | +3 | +2 | +1 | −2 | 0 | 0 | −1 | +2 | +1 |

| Hz | 2250 | 3000 | 3750 | 4688 | 5813 | 7125 | 9000 | 11250 | 13875 | 19688 |
|---|---|---|---|---|---|---|---|---|---|---|
| dB | 0 | +2.5 | +4 | +4 | +4.5 | +5.5 | +5.5 | +5.5 | +4 | −2 |

Also in the file, per mode:

- **Speaker protection** ("regulator"): limits on the lowest bands (−6.3, −3.6, −5.9, −5,
  −5, −7.4, −2 dB at 47–844 Hz) so the small speakers don't distort when bass is loud.
- **Volume max boost**: +4 dB (Dynamic, Movie, Game), +6 dB (Music, Voice). This is most of
  why Windows sounds louder.
- **Intelligent EQ** targets (Balanced / Detailed / Warm curves), dialog enhancer amount,
  volume leveler amount, and virtualizer settings for each mode.

What a macOS version could reproduce:

| Dolby block | Reproducible? |
|---|---|
| 20-band speaker EQ | Exactly. The gains and frequencies are in the file |
| Volume max boost + speaker protection | Closely, with a gain stage plus a multiband limiter using the thresholds above |
| Mode presets (Dynamic/Movie/Music/Game/Voice) | Yes, as different EQ + boost + leveler settings |
| Volume leveler | Approximately (a standard compressor/AGC) |
| Dialog enhancer | Approximately (a mid-band boost on the centre/mid signal) |
| Atmos virtualizer / surround | No. Proprietary |

**Status: implemented in 1.3.0** as the app's *Speaker tuning*. It uses a Core Audio
process tap (macOS 14.2+) instead of a virtual driver: DSP in
`app/Sources/CSpeakerDSP/speaker_dsp.c`, offline checks in `app/Tests/dsp_test.c`. The
original idea is below.

How to build it: macOS has no system-wide audio-effect hook, so the usual method (used by
eqMac and others) is a **virtual output device** (an `AudioServerPlugIn` driver). Apps play
into "ThinkBook Speakers", the toolbox applies the DSP and sends the result to the real
speakers. A quicker test first: load the 20 EQ values into an existing EQ app and compare
by ear against Windows.

## 2. Gesture control

`SmartInteractAddin` has three kinds of "Smart Gesture":

- **Touchpad gestures**: `GestureInner.dll` reads the touchpad's raw HID data
  (`RegisterRawInputDevices`, `HidP_GetUsageValue`) and recognises Lenovo's own gestures.
- **Touchscreen gestures**: same engine on a touch panel.
- **Air gesture**: hand gestures over a **time-of-flight (ToF) sensor**, shown with an
  on-screen overlay (`AirGestureOSDShow`), e.g. to change brightness.

Each is enabled only if the model is on Lenovo's list. On this laptop Vantage stored
`PadStatus=0`, `PanelStatus=0`, `TofStatus=0`: none is supported. The 16p G4 has no
touchscreen and no ToF/presence sensor (only the Synaptics touchpad `SYNA2BA6` is present).
So there is no gesture feature to reverse-engineer for this model.

On macOS the touchpad gestures come from the touchpad kext (VoodooRMI / VoodooI2C), which
already give native multi-finger gestures; BetterTouchTool can add custom ones.

## 3. Extra thermal / Smart Sense functions

`ThinkSmartSenseAddin` checks for more `DYTC` functions than the toolbox uses: CQL (lap
mode), TIO, FHP, MMC (the 3 power modes, already done), AMT (automatic mode switching),
MWS, PSC and **DGPU OFF**. On this laptop the Lenovo ITS service records only MMC as
enabled (`MMC Capability=10`, `Auto Capability=0`, `DytcCapbility=0x10000`), so the
others are probably absent in this firmware. DGPU OFF would be the interesting one for
macOS, since the RTX 4060 can't be used there. It is usually handled with an ACPI `_OFF`
patch instead.

Checking for sure would need the kext's DYTC whitelist widened to allow the capability
query. That is a firmware experiment, so it should be done carefully and read-only first.
