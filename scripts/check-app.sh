#!/bin/bash
# Tests the app itself: runs a real scan of a throwaway folder and copies to a disk image, and saves a picture of every screen, light and dark, all at once.
# Usage: scripts/check-app.sh <empty folder for the pictures>. Needs build/Lonefile.app. Never touches the saved scan.
# Fails when the app crashes, or when a step says anything but what check-app.expected has for it. When a change is meant, change that file too.
# CHECK_BINARY is a debug LonefileApp built elsewhere. CHECK_SECONDS is how long to wait, 90 unless set.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=$1; T=$(mktemp -d); mkdir -p "$OUT" "$T/fake/Code" "$T/home"
[ -n "${CHECK_BINARY:-}" ] || xcrun swift build --product LonefileApp 2>&1 | grep -E "error:|Build complete" || exit 1
APP="$T/Check.app"; cp -R build/Lonefile.app "$APP"; cp "${CHECK_BINARY:-.build/debug/LonefileApp}" "$APP/Contents/MacOS/Lonefile"
plutil -replace CFBundleIdentifier -string app.lonefile.check "$APP/Contents/Info.plist"; codesign --force --sign - "$APP" 2>/dev/null
(
  cd "$T/fake"; G=(git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false)
  python3 -I -c '
import os
for d in range(600):
    os.makedirs(f"Pictures/a{d}")
    for f in range(100): open(f"Pictures/a{d}/{f}.jpg","w").close()'
  echo x > only.p8; mkdir Keys; for k in a b c; do echo x > Keys/$k.p8; done
  # Its own message, or in the same second it would be the same commit as in shop, and a copy of shop would hold it too.
  git init -q -b main Code/lonely; cd Code/lonely; echo x > a; git add a; "${G[@]}" commit -qm lonely; cd ../..
  git init -q -b main Code/shop; cd Code/shop; echo x > a; git add a; "${G[@]}" commit -qm a
  git remote add origin https://example.invalid/x.git; git update-ref refs/remotes/origin/main HEAD
  for b in one two; do git checkout -q -b $b main; echo $b > $b; git add $b; "${G[@]}" commit -qm $b; done
  echo x > new.txt
) >/dev/null 2>&1
hdiutil create -size 400m -fs APFS -volname OCDRIVE -quiet "$T/drive.dmg" && hdiutil attach "$T/drive.dmg" -nobrowse -quiet -mountpoint "$T/drive"
hdiutil create -size 40m -fs ExFAT -volname OCSTICK -quiet "$T/stick.dmg" && hdiutil attach "$T/stick.dmg" -nobrowse -quiet -mountpoint "$T/stick"
trap 'for d in drive stick; do hdiutil detach "$T/$d" -quiet -force 2>/dev/null; done; rm -rf "$T"' EXIT
BIN="$APP/Contents/MacOS/Lonefile"; P=()
for look in light dark; do LONEFILE_DEMO=1 LONEFILE_LOOK=$look LONEFILE_SNAPSHOTS="$OUT" "$BIN" 2>/dev/null & P+=($!); done
LONEFILE_SNAPSHOTS="$OUT" LONEFILE_SCAN="$T/fake" LONEFILE_DRIVE="$(cd "$T/drive" && pwd -P)" "$BIN" 2> "$T/log" & P+=($!)
# A scan of a drive looks for copies in the home folder, so this one gets a home of its own.
CFFIXED_USER_HOME="$(cd "$T/home" && pwd -P)" LONEFILE_SNAPSHOTS="$OUT" LONEFILE_SCAN=1 LONEFILE_SCAN_DRIVE="$(cd "$T/stick" && pwd -P)" "$BIN" 2> "$T/log2" & P+=($!)
for _ in $(seq 1 "${CHECK_SECONDS:-90}"); do alive=0; for p in "${P[@]}"; do kill -0 "$p" 2>/dev/null && alive=1; done; [ $alive = 0 ] && break; sleep 1; done
BAD=0
for p in "${P[@]}"; do
  if kill "$p" 2>/dev/null; then echo "had to stop one"; BAD=1; else wait "$p" || { echo "one crashed: $?"; BAD=1; }; fi
done
cat "$T/log2" >> "$T/log"
grep TEST "$T/log"
# The seconds and the moment of the cancel differ each time.
grep TEST "$T/log" | sed -E 's/^TEST +[-0-9.]+ //; s/^(COPY cancelled at) [0-9]+ /\1 N /' > "$T/said"
if ! diff scripts/check-app.expected "$T/said" > "$T/diff"; then echo "DIFFERENT from check-app.expected (< expected, > said):"; cat "$T/diff"; BAD=1; fi
pictures=$(ls "$OUT" | grep -c '\.png$'); [ "$pictures" -ge 85 ] || { echo "only $pictures pictures, expected 85"; BAD=1; }
[ $BAD = 0 ] && echo "All steps as expected, $pictures pictures"
exit $BAD
