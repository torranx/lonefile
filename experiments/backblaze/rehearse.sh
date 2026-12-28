#!/bin/bash
# Tries limit.sh against a made-up Backblaze in an empty folder: rehearse.sh <empty folder>
# All goes well (also when the limits get lost once), the tool doesn't work, a personal file is waiting or was sent, and another drive was chosen.
set -u
top=${1:?Give an empty folder}; here=$(cd "$(dirname "$0")" && pwd)
make() { # <case> <what the made-up tool does>
  R=$top/$1; mkdir -p "$R/Library/Backblaze.bzpkg/bzdata/bzbackup/bzdatacenter" "$R/Applications/Backblaze.app/Contents/MacOS" "$R/Users/"{Someone,Shared,LonefileTest}
  bash "$here/limit.sh" "$R" 2 > "$R/out" 2>&1 & pid=$!
  sleep 1; D=$R/Library/Backblaze.bzpkg/bzdata; T=$R/Applications/Backblaze.app/Contents/MacOS/bzcli
  printf '#!/bin/bash\n%s\n' "$2" > "$T"; chmod +x "$T"
  plain='<bzinfo><do_backup backup_schedule_type="continuously"><bzdirfilter dir="/library/" whichfiles="none" /></do_backup></bzinfo>'
  echo "$plain" > "$D/bzinfo.xml"
}
expect() { grep -q "$2" "$R/out" && [ "$(cat "$R/wifi" 2>/dev/null)" = "$3" ] && echo "ok: $1" || { echo "FAILED: $1"; cat "$R/out"; }; }
works='[ "$1" = configure ] && grep -q "/users/someone/" "$3" && grep -q "/users/shared/" "$3" && ! grep -q "lonefiletest.*none" "$3" && python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$3" && echo "<bzinfo><do_backup backup_schedule_type=\"only_when_click_backup_now\"><bzdirfilter dir=\"/users/someone/\" whichfiles=\"none\" /><bzdirfilter whichfiles=\"none\" dir=\"/users/shared/\" /><bzdirfilter dir=\"/pkg/\" whichfiles=\"none\" /></do_backup></bzinfo>" > "'
line() { printf '5\t+\tm--\t20261224010000\tx\tu00\t0\tk0_n00000\tsha\t0\t0\t-\t5\t%s\n' "$1"; }

info() { echo "$top/$1/Library/Backblaze.bzpkg/bzdata/bzinfo.xml"; }
leak() { # <case> <the file that was sent>
  make $1 "${works}$(info $1)\""; sleep 2; line "$2" > "$D/bzbackup/bzdatacenter/bz_done_20261224_0.dat"; sleep 3; kill $pid; wait $pid
  expect "file outside the test folder sent ($1): Wi-Fi off" "WI-FI IS OFF: Backblaze has sent" off
}

# Every case has its own folder and made-up Backblaze, so they run at the same time.
{
  ( make well "${works}$(info well)\""; sleep 2
    echo "$plain" > "$D/bzinfo.xml"; line "/Users/LonefileTest/LonefileTest-1.bin" > "$D/bzbackup/bzdatacenter/bz_done_20261224_0.dat"; sleep 4; kill $pid; wait $pid
    expect "limits set, lost and set again" "Setting them again" ""; expect "the test file is counted" "sent: 0 personal, 1 test, 0 other" "" ) &
  ( make broken 'echo "no permission"; exit 1'; sleep 5; kill $pid; wait $pid 2> /dev/null; expect "tool doesn't work: Wi-Fi off" "WI-FI IS OFF: the limits couldn't" off ) &
  ( leak home "/System/Volumes/Data/Users/someone/secret.txt" ) &
  ( leak drive "/Volumes/Other Drive/secret.txt" ) &
  ( leak shared "/Users/Shared/secret.txt" ) &
  ( make waits "${works}$(info waits)\""; sleep 2; echo "x	/Users/someone/secret.txt" > "$D/bzbackup/bz_todo_1.dat"; sleep 3; kill $pid; wait $pid
    expect "personal file waiting: paused, Wi-Fi on" "Paused: personal files" "" ) &
  ( make chosen "sed -i '' 's|</bzinfo>|<bzvolume mountPointPath=\"/Volumes/Other Drive\" /></bzinfo>|' $(info chosen)"; sleep 5; kill $pid; wait $pid 2> /dev/null
    expect "another drive chosen: Wi-Fi off" "WI-FI IS OFF: the limits couldn't" off ) &
  ( make testdrive "${works}$(info testdrive)\""; sleep 2; sed -i '' 's|</bzinfo>|<bzvolume mountPointPath="/Volumes/Backblaze Test/" /></bzinfo>|' "$D/bzinfo.xml"
    line "/Volumes/Backblaze Test/a.bin" > "$D/bzbackup/bzdatacenter/bz_done_20261224_0.dat"; sleep 3; kill $pid; wait $pid; expect "the volume for tests may be chosen: Wi-Fi on" "sent: 0 personal, 1 test, 0 other" "" ) &
  ( make person "${works}$(info person)\""; sleep 2; mkdir "$R/Users/Newcomer"; sleep 3; kill $pid; wait $pid; expect "a new folder in /Users that isn't excluded: Wi-Fi off" "WI-FI IS OFF: the limits don't stay" off ) &
  wait
  grep -rq "secret" "$top"/*/limit.log "$top"/*/out && echo "FAILED: a file name is in the log" || echo "ok: no personal file names in the log"
} | tee "$top/result"
[ "$(grep -c '^ok' "$top/result")" = 11 ] && ! grep -q FAILED "$top/result"
