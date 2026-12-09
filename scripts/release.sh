#!/bin/bash
set -eu
cd "$(dirname "$0")/.."

mode="${1:---public}"
case "$mode" in
    --local) export FOLIO_SIGNING_IDENTITY="-" ;;
    --public)
        if [[ "${FOLIO_SIGNING_IDENTITY:-}" != "Developer ID Application: "* || -z "${FOLIO_NOTARY_PROFILE:-}" ]]; then
            echo 'Set FOLIO_SIGNING_IDENTITY to a Developer ID Application identity and FOLIO_NOTARY_PROFILE to a notarytool Keychain profile.' >&2
            exit 2
        fi
        export FOLIO_SIGNING_IDENTITY
        xcrun notarytool history --keychain-profile "$FOLIO_NOTARY_PROFILE" --no-progress >/dev/null
        ;;
    *) echo 'Usage: scripts/release.sh [--local | --public]' >&2; exit 2 ;;
esac

bash scripts/bundle.sh
app="$PWD/dist/Folio.app"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
stage="$(mktemp -d "$PWD/dist/.release.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
if [[ "$mode" == "--public" ]]; then
    ditto -c -k --keepParent "$app" "$stage/Folio.zip"
    xcrun notarytool submit "$stage/Folio.zip" --keychain-profile "$FOLIO_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose "$app"
fi
mkdir "$stage/disk"
ditto "$app" "$stage/disk/Folio.app"
ln -s /Applications "$stage/disk/Applications"
suffix=""
if [[ "$mode" == "--local" ]]; then suffix="-local"; fi
filename="Folio-$version$suffix.dmg"
hdiutil create -quiet -volname "Folio $version" -srcfolder "$stage/disk" -format UDZO "$stage/$filename"
if [[ "$mode" == "--public" ]]; then
    codesign --timestamp --sign "$FOLIO_SIGNING_IDENTITY" "$stage/$filename"
    xcrun notarytool submit "$stage/$filename" --keychain-profile "$FOLIO_NOTARY_PROFILE" --wait
    xcrun stapler staple "$stage/$filename"
    xcrun stapler validate "$stage/$filename"
fi
hdiutil verify -quiet "$stage/$filename"
(
    cd "$stage"
    shasum -a 256 "$filename" > "$filename.sha256"
)
mv -f "$stage/$filename" "$stage/$filename.sha256" "$PWD/dist/"
echo "$PWD/dist/$filename"
