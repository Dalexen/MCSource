#!/bin/zsh
# Builds dist/MCSource.app for Apple silicon and Intel Macs, and dist/MCSource-macOS.zip
set -euo pipefail
cd "${0:A:h}/.."
archs=(--arch arm64 --arch x86_64)
swift build -c release $archs --product MCSource
app=dist/MCSource.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release $archs --show-bin-path)/MCSource" "$app/Contents/MacOS/"
# SwiftPM records the oldest supported system as the SDK, which makes macOS switch Liquid Glass off.
xcrun vtool -set-build-version macos 15.0 "$(xcrun --show-sdk-version)" -replace \
  -output "$app/Contents/MacOS/MCSource" "$app/Contents/MacOS/MCSource"
iconset=$(mktemp -d)/AppIcon.iconset
swift Scripts/make-icon.swift "$iconset"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.mcsource</string>
<key>CFBundleName</key><string>MCSource</string>
<key>CFBundleExecutable</key><string>MCSource</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${VERSION:-1.0.0}</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
cp LICENSE THIRD-PARTY-NOTICES.md "$app/Contents/Resources/"
codesign --force --sign - "$app"
built=$(lipo -archs "$app/Contents/MacOS/MCSource")
[[ $built == *arm64* && $built == *x86_64* ]] || { echo "Expected a universal app, got: $built" >&2; exit 1 }
ditto -c -k --keepParent "$app" dist/MCSource-macOS.zip
echo "Built $app ($built)"
