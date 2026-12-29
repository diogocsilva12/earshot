#!/bin/bash
# Builds build/Earshot.app. Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."

version=${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null || echo 0.0.0)}
version=${version#v}
swift build -c release
bin=$(swift build -c release --show-bin-path)
app=build/Earshot.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp "$bin/Earshot" "$app/Contents/MacOS/Earshot"
cp "$bin/earshotctl" "$app/Contents/Helpers/earshot"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Earshot</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>local.earshot.Earshot</string>
    <key>CFBundleName</key><string>Earshot</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>14.2</string>
    <key>LSUIElement</key><true/>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Earshot connects your Redmi Buds to this Mac and changes their settings.</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>macOS shares the Wi-Fi network name only with location access. Earshot uses the name for your Wi-Fi rules and never reads where you are.</string>
    <key>CFBundleURLTypes</key>
    <array><dict>
        <key>CFBundleURLName</key><string>local.earshot.Earshot</string>
        <key>CFBundleURLSchemes</key><array><string>earshot</string></array>
    </dict></array>
</dict>
</plist>
PLIST

codesign --force --sign - "$app/Contents/Helpers/earshot"
codesign --force --sign - "$app"
echo "Built $PWD/$app ($version)"
