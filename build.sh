#!/bin/sh
# Builds "build/Night Owl.app" and runs the self-check.
set -e
VERSION=0.1  # also the GitHub release tag (v0.1) the update check compares against
cd "$(dirname "$0")"
APP="build/Night Owl.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -target arm64-apple-macos13.0 main.swift -o "$APP/Contents/MacOS/NightOwl"
mkdir -p "$APP/Contents/Resources" build/icon.iconset
swiftc -O make-icon.swift -o build/mkicon && build/mkicon build/icon.png
for n in 16 32 128 256 512; do
  sips -z $n $n build/icon.png --out build/icon.iconset/icon_${n}x${n}.png >/dev/null
  sips -z $((n*2)) $((n*2)) build/icon.png --out build/icon.iconset/icon_${n}x${n}@2x.png >/dev/null
done
iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>NightOwl</string>
  <key>CFBundleIdentifier</key><string>app.nightowl.NightOwl</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleName</key><string>Night Owl</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
"$APP/Contents/MacOS/NightOwl" --selfcheck
ditto -c -k --keepParent "$APP" "build/Night Owl.zip"
# Installer that drops the app into /Applications (unsigned: no Developer ID installer cert)
pkgbuild --component "$APP" --install-location /Applications --identifier app.nightowl.NightOwl --version "$VERSION" "build/Night Owl.pkg"
echo "Built $APP, build/Night Owl.zip and build/Night Owl.pkg"
