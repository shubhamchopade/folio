#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
if [[ -d "$frameworks/Testing.framework" ]]; then
    set --
    if [[ ! -d "$frameworks/_Testing_Foundation.framework/Modules" ]]; then
        set -- -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays
    fi
    swift test --disable-xctest -Xswiftc -F -Xswiftc "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" "$@"
else
    swift test --disable-xctest
fi
swift run --skip-build FolioWindowTests
