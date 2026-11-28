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
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/ThinkBookToolbox" "$APP/Contents/MacOS/"
cp "$BIN/tbctl" dist/
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>ThinkBookToolbox</string>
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
