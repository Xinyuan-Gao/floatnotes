#!/bin/bash
set -euo pipefail
wp05_root="$1"
[[ "$wp05_root" == /tmp/floatnotes-wp05-selftest.* ]]
wp05_root="$(cd "$wp05_root" && pwd -L)"
[[ "$wp05_root" == /tmp/floatnotes-wp05-selftest.* ]]
export FLOATNOTES_WP05_BUNDLE="$(cat "$wp05_root/bundle-id")"
[[ "$FLOATNOTES_WP05_BUNDLE" == com.xy.floatnotes.wp05.* ]]
export FLOATNOTES_DEFAULT_NOTES_DIRECTORY="$wp05_root/notes"
export FLOATNOTES_REVERSIBLE_DIRECTORY="$wp05_root/reversible"
export FLOATNOTES_EDGE_TABS_DIRECTORY="$wp05_root/edge-tabs"
export FLOATNOTES_APPEARANCE_DIRECTORY="$wp05_root/appearance"
export FLOATNOTES_AI_KEYCHAIN_TEST_FILE="$wp05_root/test-credentials.json"
trap '/usr/bin/defaults delete "$FLOATNOTES_WP05_BUNDLE" >/dev/null 2>&1 || true' EXIT
code=0
("$wp05_root/repo/dist/悬页.app/Contents/MacOS/FloatNotes" --selftest) > "$wp05_root/selftest.log" 2>&1 || code=$?
printf 'selftest exit=%s\n' "$code" | tee "$wp05_root/selftest-exit.txt"
[[ "$code" == 0 ]]
/usr/bin/defaults delete "$FLOATNOTES_WP05_BUNDLE" >/dev/null 2>&1 || true
for dir in notes reversible edge-tabs appearance; do
    mv "$wp05_root/$dir" "$wp05_root/$dir-before-fixture"
    mkdir -m 700 "$wp05_root/$dir"
done
python3 "$(dirname "$0")/run.py" "$wp05_root"
