#!/bin/bash
# Asks the Photos library's own database questions, through a test build of the app, because the terminal can't open the library.
# Usage: run.sh <file with one SELECT per line> <file for the answers> [seconds to keep watching]     Create "<answers>.stop" to end early.
# The app needs Full Disk Access, and "git config lonefile.sign" so this build counts as the same app.
# It builds a copy in .build/photos with PhotosProbe.swift added. The app itself never has it. BUILD=no uses the last build.
set -euo pipefail
cd "$(dirname "$0")/../.."
C=.build/photos
if [ "${BUILD:-}" != no ]; then
  SIGN_IDENTITY=$(git config lonefile.sign); export SIGN_IDENTITY
  mkdir -p $C; rsync -a --delete --exclude .build --exclude build --exclude .git --exclude .claude ./ $C/
  cp experiments/photos/PhotosProbe.swift $C/Sources/LonefileApp/
  perl -0pi -e 's/(  var body: some Scene \{)/  init() { PhotosProbe.runIfAsked() }\n\n$1/ or die' $C/Sources/LonefileApp/App.swift
  (cd $C && ./scripts/make-app.sh 2>&1 | grep -E "error:|Built")
fi
[ -n "${1:-}" ] || exit 0
open -n -g --env LONEFILE_DEMO=1 --env LONEFILE_PHOTOS_SQL="$1" --env LONEFILE_PHOTOS_OUT="$2" --env LONEFILE_PHOTOS_SECONDS="${3:-0}" $C/build/Lonefile.app
