#!/bin/zsh
# Package WinterIsComing into a double-clickable Mac app + a zip ready for GitHub Releases.
# Usage: zsh make_app.sh [version]        e.g.  zsh make_app.sh 1.0
set -e
cd "$(dirname "$0")"

VERSION="${1:-1.0}"
APP="dist/WinterIsComing.app"
ZIP="dist/WinterIsComing-mac-v${VERSION}.zip"

echo "❄︎ Building WinterIsComing ${VERSION}…"
rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" dist/tmp

# 1. Universal binary: runs on both Apple silicon and Intel Macs
swiftc -O -target arm64-apple-macos12  WinterIsComing.swift -o dist/tmp/WinterIsComing-arm64
swiftc -O -target x86_64-apple-macos12 WinterIsComing.swift -o dist/tmp/WinterIsComing-x86_64
lipo -create dist/tmp/WinterIsComing-arm64 dist/tmp/WinterIsComing-x86_64 -output "$APP/Contents/MacOS/WinterIsComing"

# 2. App icon (from assets/icon.png)
ICONSET=dist/tmp/AppIcon.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s assets/icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) assets/icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# 3. Info.plist (LSUIElement = no Dock icon, it lives in the menu bar)
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>               <string>WinterIsComing</string>
  <key>CFBundleDisplayName</key>        <string>WinterIsComing</string>
  <key>CFBundleIdentifier</key>         <string>io.github.yike-shi.winteriscoming</string>
  <key>CFBundleExecutable</key>         <string>WinterIsComing</string>
  <key>CFBundleIconFile</key>           <string>AppIcon</string>
  <key>CFBundlePackageType</key>        <string>APPL</string>
  <key>CFBundleShortVersionString</key> <string>${VERSION}</string>
  <key>CFBundleVersion</key>            <string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key>     <string>12.0</string>
  <key>LSUIElement</key>                <true/>
  <key>NSHighResolutionCapable</key>    <true/>
  <key>NSLocalNetworkUsageDescription</key> <string>WinterIsComing looks for friends on your network so you can throw snowballs at each other.</string>
  <key>NSBonjourServices</key>          <array><string>_winterball._tcp</string></array>
</dict>
</plist>
EOF

# 4. Ad-hoc signature (free; required for apps to run on Apple silicon). The designated requirement names
#    the bundle id instead of this build's hash, so macOS keeps the Accessibility permission across rebuilds
#    and updates instead of asking again every time.
codesign --force --deep --sign - -r='designated => identifier "io.github.yike-shi.winteriscoming"' "$APP"

# 5. Zip it for GitHub Releases (ditto keeps the app bundle intact)
ditto -c -k --keepParent "$APP" "$ZIP"
rm -rf dist/tmp

echo ""
echo "✅ Done!"
echo "   App: $APP   (double-click to test)"
echo "   Zip: $ZIP   (upload this to GitHub Releases)"
