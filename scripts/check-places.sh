#!/bin/bash
# Tests copying to real places: disk images in four formats, and one small throwaway file in Dropbox and iCloud Drive if they're set up. Deletes what it made.
# Fails when a test fails, or when none ran.
set -o pipefail
cd "$(dirname "$0")/.."
out=$(mktemp); trap 'rm -f "$out"' EXIT
LONEFILE_REAL=1 xcrun swift test --filter RealPlacesTests 2>&1 | sed $'s/\x1b\\[[0-9;]*m//g' > "$out"; status=$?
grep -E "error:|recorded an issue|^↳|^REAL|Test run with" "$out" | grep -v "Target Platform\|Library Version"
grep -qE "Test run with [1-9][0-9]* tests? .*passed" "$out" || { echo "FAILED: the tests didn't all run and pass"; exit 1; }
exit $status
