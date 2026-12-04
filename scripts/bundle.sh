#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product Folio
app="$PWD/dist/Folio.app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/Folio" "$app/Contents/MacOS/Folio"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Folio</string>
<key>CFBundleExecutable</key><string>Folio</string>
<key>CFBundleIdentifier</key><string>org.folio.filemanager</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "$app"
