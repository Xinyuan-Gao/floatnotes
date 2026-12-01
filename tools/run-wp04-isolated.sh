#!/bin/bash
set -euo pipefail
wp04_root="$(cd "$1" && pwd)"
[[ "$wp04_root" == "/private/tmp/floatnotes-wp04-selftest."* || "$wp04_root" == "/tmp/floatnotes-wp04-selftest."* ]]
export FLOATNOTES_WP04_BUNDLE="$(cat "$wp04_root/bundle-id")"
[[ "$FLOATNOTES_WP04_BUNDLE" == com.xy.floatnotes.wp04.* ]]
export FLOATNOTES_DEFAULT_NOTES_DIRECTORY="$wp04_root/notes"
export FLOATNOTES_REVERSIBLE_DIRECTORY="$wp04_root/reversible"
export FLOATNOTES_EDGE_TABS_DIRECTORY="$wp04_root/edge-tabs"
export FLOATNOTES_APPEARANCE_DIRECTORY="$wp04_root/appearance"
export FLOATNOTES_AI_KEYCHAIN_TEST_FILE="$wp04_root/test-credentials.json"
trap '/usr/bin/defaults delete "$FLOATNOTES_WP04_BUNDLE" >/dev/null 2>&1 || true' EXIT
cd "$wp04_root/repo"
run() {
    local name="$1" argument="$2" result=0
    ./dist/悬页.app/Contents/MacOS/FloatNotes "$argument" > "$wp04_root/$name.log" 2>&1 || result=$?
    printf '%s exit=%s\n' "$name" "$result" | tee -a "$wp04_root/results.txt"
    return "$result"
}
if [[ "${2:-all}" == "all" ]]; then
    run selftest --selftest
else
    [[ "$2" == "native" ]]
fi
/usr/bin/defaults delete "$FLOATNOTES_WP04_BUNDLE" || true
for scoped_dir in notes reversible edge-tabs appearance; do
    [[ -d "$wp04_root/$scoped_dir" ]]
    mv "$wp04_root/$scoped_dir" "$wp04_root/$scoped_dir-before-$(date +%s)"
    mkdir -m 700 "$wp04_root/$scoped_dir"
done
run native --wp04-native
run restart --wp04-restart-guard
