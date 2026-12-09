#!/bin/bash
set -eu
cd "$(dirname "$0")/.."

swift build --product FolioRecoveryTests
runner="$(swift build --show-bin-path)/FolioRecoveryTests"
work="$(mktemp -d "${TMPDIR:-/tmp}/folio-recovery.XXXXXX")"
mount="$work/volume"
image="$work/folio.sparseimage"
writer=""
mounted=false

cleanup() {
    if [[ -n "$writer" ]]; then
        kill -KILL "$writer" 2>/dev/null || true
        wait "$writer" 2>/dev/null || true
    fi
    if "$mounted"; then
        diskutil eject "$mount" >/dev/null || return
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
mkdir "$mount" "$work/source"
printf 'Folio recovery test\n' > "$work/source/notes.txt"
dd if=/dev/zero of="$work/source/payload.bin" bs=1048576 count=256 2>/dev/null
hdiutil create -quiet -size 512m -fs APFS -type SPARSE -volname FolioRecoveryTest "$image"
hdiutil attach -quiet -nobrowse -mountpoint "$mount" "$image"
mounted=true
mkdir "$mount/inbox"

"$runner" start "$work/source" "$mount/inbox" "$work/state" >"$work/writer.log" 2>&1 &
writer="$!"
deadline=$((SECONDS + 15))
interrupted=false
shopt -s nullglob
while kill -0 "$writer" 2>/dev/null && (( SECONDS < deadline )); do
    for payload in "$mount"/inbox/.folio-transfer-*/payload; do
        if [[ -f "$mount/inbox/notes.txt" && -f "$work/source/payload.bin" && -f "$payload" ]]; then
            kill -KILL "$writer" 2>/dev/null
            interrupted=true
            break 2
        fi
    done
    sleep 0.01
done
if ! "$interrupted"; then
    cat "$work/writer.log"
    echo 'Could not interrupt the transfer while staging its second item.' >&2
    exit 1
fi
wait "$writer" 2>/dev/null || true
writer=""

diskutil eject "$mount" >/dev/null
mounted=false
"$runner" offline "$work/source" "$mount/inbox" "$work/state"
hdiutil attach -quiet -nobrowse -mountpoint "$mount" "$image"
mounted=true
"$runner" resume "$work/source" "$mount/inbox" "$work/state"
"$runner" undo "$work/source" "$mount/inbox" "$work/state"
