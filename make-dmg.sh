#!/bin/bash
# Packages ./dist into ThinkBookToolbox-<version>.dmg. Run build.sh first.
#   bash make-dmg.sh            # version taken from the app's Info.plist
#   bash make-dmg.sh 1.0.1
set -euo pipefail
cd "$(dirname "$0")"

APP=dist/ThinkBookToolbox.app
[ -d "$APP" ] && [ -d dist/ThinkBookVPC.kext ] && [ -f dist/tbctl ] || { echo "Run build.sh first" >&2; exit 1; }
VERSION=${1:-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")}
DMG=dist/ThinkBookToolbox-$VERSION.dmg
# A version with a suffix (1.10.0-beta.1) is a beta: say so in the read-me.
BETA_NOTE=""
case "$VERSION" in *-*) BETA_NOTE="
THIS IS A BETA. It is not offered through the app's updater. It updates itself to the
next official version when that is released.
";; esac

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ROOT="$STAGE/ThinkBook Toolbox"
mkdir -p "$ROOT/OpenCore kext" "$ROOT/Command line"

cp -R "$APP" "$ROOT/"
ln -s /Applications "$ROOT/Applications"
cp -R dist/ThinkBookVPC.kext "$ROOT/OpenCore kext/"
cp acpi/SSDT-PS2K-MicMute.aml "$ROOT/OpenCore kext/"
cp dist/tbctl "$ROOT/Command line/"

cat > "$ROOT/Command line/Install tbctl.command" <<'SH'
#!/bin/bash
# Installs tbctl into /usr/local/bin (asks for your password).
DIR="$(cd "$(dirname "$0")" && pwd)"
sudo mkdir -p /usr/local/bin && sudo install -o root -g wheel -m 755 "$DIR/tbctl" /usr/local/bin/tbctl \
  && echo "Installed: $(ls -l /usr/local/bin/tbctl)" && /usr/local/bin/tbctl status
SH
chmod +x "$ROOT/Command line/Install tbctl.command"

cat > "$ROOT/READ ME FIRST.txt" <<TXT
ThinkBook Toolbox $VERSION — a Lenovo Vantage replacement for macOS
For the ThinkBook 16p G4 IRH (21J8) running macOS through OpenCore.
$BETA_NOTE

1. KEXT (once, in your EFI)
   - Disable or remove YogaSMC.kext in config.plist (both drivers claim VPC2004).
   - Copy "OpenCore kext/ThinkBookVPC.kext" to EFI/OC/Kexts/.
   - config.plist > Kernel > Add, new entry:
       BundlePath     ThinkBookVPC.kext
       ExecutablePath Contents/MacOS/ThinkBookVPC
       PlistPath      Contents/Info.plist
       Arch           x86_64
       Enabled        true
   - Optional, for the F4 mic-mute key: copy "OpenCore kext/SSDT-PS2K-MicMute.aml"
     to EFI/OC/ACPI/ and add it under ACPI > Add (Path SSDT-PS2K-MicMute.aml,
     Enabled true). It turns F4 into F20, which the app uses as mic mute.
   - Tip: test on a USB EFI first. Reboot.

2. APP
   - Drag "ThinkBook Toolbox" onto Applications and open it; it lives in the menu bar.
   - Later versions install themselves: when one is out, the app shows "Update available"
     and a Software Update dialog. (A new kext still has to be copied to your EFI.)
   - The app is not notarised. If macOS blocks it, right-click > Open, or run:
       xattr -dr com.apple.quarantine "/Applications/ThinkBookToolbox.app"

3. AUDIO DRIVERS (optional)
   - Mute keys: F1 mutes the speakers, F4 the mic (with the SSDT above), and both
     key lights follow macOS. Turn it off in Settings (Cmd+,) > Keyboard > Mute keys & lights.
   - Temperatures and fans (Power mode section): CPU/GPU temperature and both fan speeds.
     They need ThinkBookVPC 1.2.0 or newer in your EFI (step 1).
   - Desktop widget (macOS 14+): right-click the desktop > Edit Widgets... > search
     "ThinkBook" > add ThinkBook Status. Keep the menu bar app running.
   - Screenshot keys (Settings > Keyboard): F10 copies a selected area to the clipboard,
     PrtSc opens the screenshot toolbar. F10 takes over the Cmd+Shift+S shortcut.
   - Speaker tuning (Sound section): Lenovo's Dolby speaker EQ with Dynamic / Movie /
     Music / Game / Voice modes. Needs macOS 14.2+ and asks once for System Audio
     Recording; if it says it isn't allowed, click Ask Again. Audio is processed live, never recorded.
   - Open the menu bar icon > Drivers... to check and install the companion
     speaker and internal-microphone drivers for this laptop.

4. COMMAND LINE (optional)
   - Double-click "Command line/Install tbctl.command", then:  tbctl status

Your macOS account must be an administrator.
To undo: remove the kext entry from config.plist (re-enable YogaSMC) and reboot.
Not affiliated with Lenovo. Use at your own risk.
TXT

rm -f "$DMG"
hdiutil create -quiet -volname "ThinkBook Toolbox $VERSION" -srcfolder "$ROOT" -fs HFS+ -format UDZO -ov "$DMG"
(cd dist && shasum -a 256 "$(basename "$DMG")") | tee "$DMG.sha256"
echo "Done: $DMG"
