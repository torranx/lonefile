#!/bin/bash
# Keeps a new Backblaze installation away from personal files, for tests. Start it before the installer and leave it running:
#   sudo bash experiments/backblaze/limit.sh
#
# As soon as Backblaze is there, it excludes every folder in /Users by name, sets Backblaze to upload only when told, and pauses it. Then it keeps
# checking. The only folder left is /Users/LonefileTest, for made-up files, which this makes, and removes at the end if it's empty. Excluding /Users
# as a whole would exclude that too: Backblaze has no exceptions. Of the drives, only a volume called "Backblaze Test" may be chosen.
# "Personal" is anything else from /Users, or from any other drive. If such a file is waiting to be sent, it pauses Backblaze.
# It turns Wi-Fi off when the limits can't be set in 20 seconds, or when a personal file is in Backblaze's record of what it sent.
# It changes nothing else, and never writes to Backblaze's own files. The log has counts and LonefileTest files only.
#
# Without sudo it only rehearses, in a folder: limit.sh <folder> [seconds until Wi-Fi goes off]. See rehearse.sh.
set -u
patience=20; stopped=no; cut=no; last=
if [ "$(id -u)" = 0 ]; then
  R=; log=/Users/${SUDO_USER:?Start this with sudo}/Downloads/backblaze-test/limit.log
  wifi_off() { networksetup -setairportpower en0 off; }
  [ "${1:-}" != again ] && for v in /Volumes/*; do # The Mac's own disk is a link there
    [ -d "$v" ] && [ ! -L "$v" ] && { echo "Unplug every other drive first, and eject disk images. Backblaze includes every drive that's connected while it's being installed."; exit 1; }
  done
  [ -e /Library/Backblaze.bzpkg ] && [ "${1:-}" != again ] && { echo "Backblaze is already installed. To keep watching it: sudo bash $0 again"; exit 1; }
else
  R=${1:?Start this with sudo, or give a folder to rehearse in}; patience=${2:-3}; log=$R/limit.log
  wifi_off() { echo off > "$R/wifi"; }
fi
app=$R/Library/Backblaze.bzpkg; data=$app/bzdata; info=$data/bzinfo.xml; cli=$R/Applications/Backblaze.app/Contents/MacOS/bzcli
work=$(mktemp -d); trap 'stopped=yes' INT TERM

# Every folder in /Users except the one for the test, as Backblaze writes them.
people() { for d in "$R"/Users/*/; do d=$(basename "$d" | tr '[:upper:]' '[:lower:]'); [ "$d" = lonefiletest ] || echo "/users/$d/"; done; }
limits() {
  echo '{ "settings": { "backup_schedule_type": "only_when_click_backup_now", "backup_schedule_detail": "none", "backup_schedule_end_hour": "none",'
  echo '  "bzdirfilter_add": ['; { people; echo /pkg/; echo /opt/; } | sed 's/.*/    {"dir": "&", "whichfiles": "none"}/; $!s/$/,/'
  echo '  ], "bzdirfilter_remove": [ {"dir": "/users/", "whichfiles": "none"}, {"dir": "/users/lonefiletest/", "whichfiles": "all"} ] } }'
}
say() { echo "$(date +%H:%M:%S) $*" | tee -a "$log"; }
rules() { tr '>' '\n' < "$info" 2>/dev/null | grep -i '<bzdirfilter'; }
excluded() { rules | grep -i "dir=\"$1\"" | grep -qi 'whichfiles="none"'; }
missing() { people | while read -r d; do excluded "$d" || echo "$d"; done; }
# No other drive may be chosen, except the volume for tests.
others() { tr '>' '\n' < "$info" | grep -i '<bzvolume' | grep -v -E 'mountPointPath="(/|/Volumes/Backblaze Test/?)"'; }
limited() { [ -n "$(people)" ] && [ -z "$(missing)$(others)" ] && excluded /pkg/ && grep -q 'backup_schedule_type="only_when_click_backup_now"' "$info"; }
limit() { limits > "$work/limits.json"; "$cli" configure -j "$work/limits.json" > "$work/said" 2>&1; "$cli" action --pause-backup >> "$work/said" 2>&1; }
emergency() { [ "$cut" = yes ] && return; cut=yes; wifi_off; say "WI-FI IS OFF: $*"; say "Don't turn it on yet. Quit Backblaze or uninstall it first."; }
# Each line of the record is one upload ("+"), with the path in column 14.
sent() { cat "$data"/bzbackup/bzdatacenter/bz_done_*.dat 2>/dev/null; }
kinds='function kind(p) { p = tolower(p); gsub(/\/system\/volumes\/data\//, "/", p); if (index(p, "/users/lonefiletest/") || index(p, "/volumes/backblaze test/")) test++; else if (p ~ /\/(users|volumes)\//) personal++; else other++ }'
count() { sent | awk -F'\t' "$kinds"' $2 == "+" { kind($14) } END { printf "sent: %d personal, %d test, %d other", personal, test, other }'; }
waiting() { find "$data/bzbackup" -name 'bz_todo_*' -type f -exec cat {} + 2>/dev/null | awk "$kinds"' { kind($0) } END { printf "to send: %d personal, %d test, %d other", personal, test, other }'; }

[ -z "$R" ] && [ ! -e /Users/LonefileTest ] && mkdir /Users/LonefileTest && chown "$SUDO_USER" /Users/LonefileTest
say "Ready. Now start the Backblaze installer. Keep this window open."
until [ -x "$cli" ] && grep -q '<do_backup' "$info" 2>/dev/null; do [ $stopped = yes ] && exit 0; sleep 0.2; done
say "Backblaze is installed. Setting the limits."
began=$SECONDS
until limit; limited; do
  [ $stopped = yes ] && exit 0
  [ $((SECONDS - began)) -ge "$patience" ] && { emergency "the limits couldn't be set. Backblaze's tool said: $(tail -2 "$work/said" | tr '\n' ' ')"; [ $((SECONDS - began)) -ge $((patience + 60)) ] && exit 1; }
  sleep 0.5
done
say "The limits are set: every folder in /Users is excluded except LonefileTest, and it uploads only when told."
ls -lde "$app" "$data" "$data/bzbackup" "$data/bzbackup/bzdatacenter" "$info" 2>&1 | sed 's/^/  /' >> "$log"

# The installer or Backblaze itself may still write its settings again, so this goes on until Control-C.
while [ $stopped = no ]; do
  if ! limited; then say "The limits were gone. Setting them again."; limit; sleep 1; limited || emergency "the limits don't stay"; fi
  now="$(waiting) · $(count)"
  if [ "$now" != "$last" ]; then
    say "$now"; last=$now
    sent | grep -i -E 'lonefiletest|/backblaze test/' > "$log.lines"
    case "$now" in "to send: 0 personal"*) ;; *) "$cli" action --pause-backup > /dev/null 2>&1; say "Paused: personal files are waiting to be sent." ;; esac
    case "$now" in *"sent: 0 personal"*) ;; *) "$cli" action --pause-backup > /dev/null 2>&1; emergency "Backblaze has sent personal files" ;; esac
  fi
  sleep 1
done
[ -z "$R" ] && rmdir /Users/LonefileTest 2>/dev/null
say "Stopped watching."
