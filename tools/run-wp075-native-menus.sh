#!/bin/bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd -P)"
source_app="${1:-$repo/dist/悬页.app}"
fixture="$(mktemp -d /tmp/wp075-native-menus.XXXXXX)"
echo "evidence=$fixture"

xcrun swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    "$repo/tools/verify-wp075-native-menus.swift" -o "$fixture/FloatNotes"

scope=""
trap 'if [[ -n "$scope" ]]; then /usr/bin/defaults delete "$scope" >/dev/null 2>&1 || true; fi' EXIT
for tag in zh-Hans zh-Hant en; do
    scope="com.xy.floatnotes.wp075.menus.$(uuidgen | tr 'A-Z' 'a-z')"
    target="$fixture/$tag.app"
    mkdir -p "$target/Contents/MacOS" "$target/Contents/Resources"
    cp "$fixture/FloatNotes" "$target/Contents/MacOS/FloatNotes"
    cp "$source_app/Contents/Info.plist" "$target/Contents/Info.plist"
    for locale in zh-Hans zh-Hant en; do
        cp -R "$source_app/Contents/Resources/$locale.lproj" "$target/Contents/Resources/"
    done
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $scope" "$target/Contents/Info.plist"
    codesign --force --sign - "$target"
    /usr/bin/defaults write "$scope" AppleLanguages -array "$tag"
    open -gnW -a "$target" --stdout "$fixture/$tag.log" --stderr "$fixture/$tag.log" --args "$tag"
    cat "$fixture/$tag.log"
    /usr/bin/grep -qx 'exit_code=0' "$fixture/$tag.log"
    /usr/bin/defaults delete "$scope"
    scope=""
done
