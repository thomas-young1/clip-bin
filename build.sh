#!/bin/bash
# Builds "Clip Bin.app" and a zip into dist/. Needs only Apple's Command Line Tools.
#   ./build.sh          local build (version 0.0.0, never updates itself)
#   ./build.sh 0.2.0    release build
set -euo pipefail
cd "$(dirname "$0")"
. scripts/versions.sh
VERSION="${1:-0.0.0}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must look like 0.2.0" >&2; exit 1; }
BUILD="$VERSION"; [ "$VERSION" = 0.0.0 ] && BUILD="0.0.$(date +%s)"
scripts/fetch-tools.sh
APP="dist/Clip Bin.app"; C="$APP/Contents"; ICON=dist/icon.iconset
rm -rf dist && mkdir -p "$C/MacOS" "$C/Frameworks" "$C/Resources/tools" "$ICON"
swiftc Resources/icon.swift -o dist/mkicon & I=$!
swiftc -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -O \
  -F vendor/sparkle -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  Sources/*.swift -o "$C/MacOS/ClipBin" & A=$!
wait $I; wait $A
dist/mkicon "$ICON" && iconutil -c icns "$ICON" -o "$C/Resources/AppIcon.icns"
ditto vendor/sparkle/Sparkle.framework "$C/Frameworks/Sparkle.framework"
for t in yt-dlp ffmpeg ffprobe deno; do cp -c "vendor/tools/$t" "$C/Resources/tools/$t"; done
cp -R Licenses "$C/Resources/Licenses"
cat > "$C/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.thomas-young1.clipbin</string>
<key>CFBundleName</key><string>Clip Bin</string>
<key>CFBundleExecutable</key><string>ClipBin</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>ClipBinYTDLPVersion</key><string>$YTDLP_VERSION</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.video</string>
<key>NSHighResolutionCapable</key><true/>
<key>SUFeedURL</key><string>https://github.com/thomas-young1/clip-bin/releases/latest/download/appcast.xml</string>
<key>SUPublicEDKey</key><string>izNeHqxjJUU/1ppmZPRostUq8elVVQfCz+czMweOprY=</string>
<key>SUEnableAutomaticChecks</key><true/>
</dict></plist>
P
codesign --force -s - "$APP"
codesign --verify --strict --deep "$APP"
rm -rf "$ICON" dist/mkicon
ditto -c -k --keepParent "$APP" dist/Clip-Bin.zip
du -sh "$APP" dist/Clip-Bin.zip
