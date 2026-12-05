#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
for arch in arm64 x86_64; do
    swift build -c release --arch "$arch" --product Folio
done
app="$PWD/dist/Folio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp LICENSE "$app/Contents/Resources/LICENSE"
if [[ ! -f assets/AppIcon.icns || assets/icon.svg -nt assets/AppIcon.icns ]]; then
    bash scripts/generate-icon.sh
fi
cp assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
lipo -create "$(swift build -c release --arch arm64 --show-bin-path)/Folio" \
    "$(swift build -c release --arch x86_64 --show-bin-path)/Folio" -output "$app/Contents/MacOS/Folio"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Folio</string>
<key>CFBundleExecutable</key><string>Folio</string>
<key>CFBundleIdentifier</key><string>org.folio.filemanager</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
codesign --force --options runtime --entitlements scripts/Folio.entitlements --sign - "$app"
codesign --verify --strict "$app"
echo "$app"
if [[ "${1:-}" == "--launch" ]]; then open "$app"; fi
