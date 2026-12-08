#!/bin/bash
# Builds ThinkBookVPC.kext, ThinkBookToolbox.app and tbctl into ./dist
set -euo pipefail
cd "$(dirname "$0")"
rm -rf dist && mkdir -p dist

echo "==> kext"
make -C kext clean all
cp -R kext/build/ThinkBookVPC.kext dist/

echo "==> app + tbctl"
(cd app && swift build -c release --arch x86_64)
BIN=app/.build/x86_64-apple-macosx/release
APP=dist/ThinkBookToolbox.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# App icon: assets/AppIcon.icon is the Icon Composer (Liquid Glass) document. Xcode 26's actool
# compiles it into Assets.car + AppIcon.icns. Older Xcode (e.g. the CI runner) falls back to
# assets/AppIcon-1024.png, a flat render of the same icon exported with ictool.
RES="$PWD/$APP/Contents/Resources"   # actool needs absolute paths
if ! xcrun actool "$PWD/assets/AppIcon.icon" --compile "$RES" --platform macosx --minimum-deployment-target 13.0 \
       --app-icon AppIcon --output-partial-info-plist "$(mktemp)" >/dev/null 2>&1 || [ ! -f "$RES/Assets.car" ]; then
  echo "    (actool cannot compile .icon here; using the flat PNG icon)"
  rm -f "$RES/Assets.car"
  ICONSET=$(mktemp -d)/AppIcon.iconset && mkdir -p "$ICONSET"
  for sz in 16 32 128 256 512; do
    sips -z $sz $sz assets/AppIcon-1024.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    sips -z $((sz*2)) $((sz*2)) assets/AppIcon-1024.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$RES/AppIcon.icns"
fi
cp "$BIN/ThinkBookToolbox" "$APP/Contents/MacOS/"
# Localisations (en, zh-Hans): Localizable.strings + InfoPlist.strings
cp -R app/Resources/*.lproj "$RES/"
cp "$BIN/tbctl" dist/
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
	<key>CFBundleDisplayName</key><string>XiaoXin Toolbox</string>
	<key>CFBundleExecutable</key><string>ThinkBookToolbox</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIconName</key><string>AppIcon</string>
	<key>CFBundleIdentifier</key><string>local.thinkbook.Toolbox</string>
	<key>CFBundleName</key><string>XiaoXin Toolbox</string>
	<key>LSHasLocalizedDisplayName</key><true/>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>2.0.1</string>
	<key>CFBundleVersion</key><string>20</string>
	<key>NSAudioCaptureUsageDescription</key><string>Speaker tuning passes system audio through the ThinkBook speaker EQ before it reaches the built-in speakers. Nothing is recorded or saved.</string>
	<key>NSBluetoothAlwaysUsageDescription</key><string>Airplane mode toggles Bluetooth together with Wi-Fi.</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
# Desktop widget (WidgetKit extension, macOS 14+). Built with swiftc because SwiftPM can't make
# app extensions; it shares only WidgetSnapshot.swift with the app. Like Xcode, link with
# _NSExtensionMain as the entry point: it finds the @main widget and keeps the extension
# running (with the plain Swift main the process exits straight away and the widget is blank).
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")
APPEX="$APP/Contents/PlugIns/ThinkBookWidget.appex"
mkdir -p "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
xcrun swiftc -O -parse-as-library -application-extension -module-name ThinkBookWidget \
  -target x86_64-apple-macos14.0 -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
  app/Widget/ThinkBookWidget.swift app/Sources/ThinkBookKit/WidgetSnapshot.swift \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -o "$APPEX/Contents/MacOS/ThinkBookWidget"
cp -R app/Resources/*.lproj "$APPEX/Contents/Resources/"
cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
	<key>CFBundleDisplayName</key><string>XiaoXin Toolbox</string>
	<key>CFBundleExecutable</key><string>ThinkBookWidget</string>
	<key>CFBundleIdentifier</key><string>local.thinkbook.Toolbox.Widget</string>
	<key>CFBundleName</key><string>ThinkBookWidget</string>
	<key>CFBundlePackageType</key><string>XPC!</string>
	<key>CFBundleShortVersionString</key><string>$VERSION</string>
	<key>CFBundleVersion</key><string>$BUILD</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>NSExtension</key>
	<dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>
</dict>
</plist>
PLIST
codesign -f -s - -r='designated => identifier "local.thinkbook.Toolbox.Widget"' \
  --entitlements app/Widget/ThinkBookWidget.entitlements "$APPEX"

# Ad-hoc signatures change with every build, and macOS ties privacy permissions (System Audio
# Recording for speaker tuning) to the signature's requirement. Requiring only the bundle id keeps
# the permission across updates.
codesign -f -s - -r='designated => identifier "local.thinkbook.Toolbox"' "$APP"
codesign -f -s - dist/tbctl
echo "Done: $(ls dist)"
