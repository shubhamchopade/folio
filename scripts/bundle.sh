#!/bin/bash
set -eu
cd "$(dirname "$0")/.."

version="${FOLIO_RELEASE_VERSION:-0.2.0}"
build="${FOLIO_BUILD_NUMBER:-2}"
identity="${FOLIO_SIGNING_IDENTITY:--}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$build" =~ ^[0-9]+$ ]]; then
    echo 'Use a three-part release version and a numeric build number.' >&2
    exit 2
fi

for arch in arm64 x86_64; do
    swift build -c release --arch "$arch" --product Folio
done
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.bundle.XXXXXX")"
final="$PWD/dist/Folio.app"
cleanup() { rm -rf -- "$stage"; }
trap cleanup EXIT
app="$stage/Folio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp LICENSE "$app/Contents/Resources/LICENSE"
cp .build/checkouts/swift-cmark/COPYING "$app/Contents/Resources/LICENSE-swift-cmark"
cp .build/checkouts/SwiftTerm/LICENSE "$app/Contents/Resources/LICENSE-SwiftTerm"
arm_build="$(swift build -c release --arch arm64 --show-bin-path)"
ditto "$arm_build/SwiftTerm_SwiftTerm.bundle" "$app/Contents/Resources/SwiftTerm_SwiftTerm.bundle"
if [[ ! -f assets/AppIcon.icns || assets/icon.svg -nt assets/AppIcon.icns ]]; then
    bash scripts/generate-icon.sh
fi
cp assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
lipo -create "$arm_build/Folio" \
    "$(swift build -c release --arch x86_64 --show-bin-path)/Folio" -output "$app/Contents/MacOS/Folio"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Folio</string>
<key>CFBundleExecutable</key><string>Folio</string>
<key>CFBundleIdentifier</key><string>org.folio.filemanager</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$build</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
signing=(--force --options runtime --sign "$identity")
if [[ "$identity" != "-" ]]; then signing+=(--timestamp); fi
codesign "${signing[@]}" --entitlements scripts/Folio.entitlements "$app"
codesign --verify --deep --strict "$app"
lipo "$app/Contents/MacOS/Folio" -verify_arch arm64 x86_64
if [[ -e "$final" ]]; then mv "$final" "$stage/prior.app"; fi
if ! mv "$app" "$final"; then
    if [[ -e "$stage/prior.app" ]]; then mv "$stage/prior.app" "$final"; fi
    exit 1
fi
echo "$final"
if [[ "${1:-}" == "--launch" ]]; then open "$final"; fi
