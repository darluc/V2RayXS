#!/bin/bash
# Package the unsigned Xcode Release output, never an installed application.
set -euo pipefail
cd "$(dirname "$0")/../build/Release"
zip=${1:?Expected an output zip filename}
[[ "$zip" == *.zip && "$zip" != */* ]]
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
app="$stage/V2RayXS.app"
ditto V2RayXS.app "$app"

verify() {
    local bundle=$1 file
    for file in "$bundle/Contents/Resources/"{xray,v2rayx_sysconf} "$bundle/Contents/MacOS/V2RayXS"; do
        [[ -x "$file" && $(lipo -archs "$file") == arm64 ]]
        codesign --verify --strict --verbose=2 "$file"
    done
    codesign --verify --deep --strict --verbose=2 "$bundle"
}

# Seal the bundle last: both executables are stored as resources.
for file in "$app/Contents/Resources/"{xray,v2rayx_sysconf}; do
    codesign --force --sign - --timestamp=none "$file"
done
codesign --force --sign - --timestamp=none "$app"
verify "$app"
ditto -c -k --keepParent "$app" "$stage/package.zip"
mkdir "$stage/unpacked"
ditto -x -k "$stage/package.zip" "$stage/unpacked"
verify "$stage/unpacked/V2RayXS.app"
mv "$stage/package.zip" "$zip"
