#!/bin/bash
# Asks the real app what it thinks of a throwaway folder that's in a Time Machine backup, and compares it with the backup.
# Usage: [AWAY=1] run.sh <file for the answers> [home]     AWAY pretends the drive isn't connected. "home" scans the home folder, counts only.
#
# 1. traps.py make       Makes the files in /Users/Shared/Lonefile Test. Then back up.
# 2. traps.py change     Changes them in ways that could fool the app, and writes down the right answers.
# 3. run.sh out.txt && check.py out.txt
#
# The app needs Full Disk Access, and "git config lonefile.sign" so this build counts as the same app.
# It builds a copy in .build/time-machine with a test hook added. The app itself never has the hook.
set -euo pipefail
cd "$(dirname "$0")/../.."
SIGN_IDENTITY=$(git config lonefile.sign) OUT=$(cd "$(dirname "$1")" && pwd)/$(basename "$1") C=.build/time-machine
export SIGN_IDENTITY
mkdir -p $C; rsync -a --delete --exclude .build --exclude build --exclude .git --exclude .claude ./ $C/
cp experiments/time-machine/BackupProbe.swift $C/Sources/LonefileApp/
perl -0pi -e 's/(  var body: some Scene \{)/  init() { BackupProbe.runIfAsked() }\n\n$1/ or die' $C/Sources/LonefileApp/App.swift
perl -0pi -e 's/(      guard let mount = d\["MountPoint"\])/      if ProcessInfo.processInfo.environment["LONEFILE_PROBE_AWAY"] != nil { away.append(id); continue }\n$1/ or die' $C/Sources/ScanCore/TimeMachine.swift
(cd $C && ./scripts/make-app.sh 2>&1 | grep -E "error:|Built")
rm -f "$OUT"; X=(--env LONEFILE_DEMO=1 --env LONEFILE_PROBE="$OUT")
[ -z "${2:-}" ] || X+=(--env LONEFILE_PROBE_HOME=1)
[ -z "${AWAY:-}" ] || X+=(--env LONEFILE_PROBE_AWAY=1)
open -n -g "${X[@]}" $C/build/Lonefile.app
for _ in $(seq 1 300); do [ -s "$OUT" ] && exit 0; sleep 0.5; done
echo "no answer"; exit 1
