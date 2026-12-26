#!/bin/bash
# Builds "Clip Bin.app" and a zip to send. Needs only Apple's Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Clip Bin.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/tools" build/icon.iconset
swiftc Resources/icon.swift -o build/mkicon & I=$!
swiftc -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -O Sources/*.swift -o "$APP/Contents/MacOS/ClipBin" & A=$!
wait $I; wait $A
build/mkicon build/icon.iconset && iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
for t in yt-dlp ffmpeg ffprobe deno; do cp -c "vendor/$t" "$APP/Contents/Resources/tools/$t"; done
cp vendor/darwin-arm64.LICENSE "$APP/Contents/Resources/ffmpeg-LICENSE.txt"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.clipbin</string>
<key>CFBundleName</key><string>Clip Bin</string>
<key>CFBundleExecutable</key><string>ClipBin</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M%S)</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.video</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force -s - "$APP"
codesign --verify --strict "$APP"
rm -rf build/icon.iconset build/mkicon
ditto -c -k --keepParent "$APP" "build/Clip Bin.zip"
du -sh "$APP" "build/Clip Bin.zip"
