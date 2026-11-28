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
# App icon: assets/AppIcon-1024.png (redraw with: swift assets/make-icon.swift assets/AppIcon-1024.png)
ICONSET=$(mktemp -d)/AppIcon.iconset && mkdir -p "$ICONSET"
for sz in 16 32 128 256 512; do
  sips -z $sz $sz assets/AppIcon-1024.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  sips -z $((sz*2)) $((sz*2)) assets/AppIcon-1024.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cp "$BIN/ThinkBookToolbox" "$APP/Contents/MacOS/"
cp "$BIN/tbctl" dist/
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>ThinkBookToolbox</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIdentifier</key><string>local.thinkbook.Toolbox</string>
	<key>CFBundleName</key><string>ThinkBook Toolbox</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign -f -s - "$APP"
codesign -f -s - dist/tbctl
echo "Done: $(ls dist)"
