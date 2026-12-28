# Lonefile

A Mac app that answers one question: **if this Mac died right now, what would I lose?** It can ask the same about an external drive.

It scans the Mac, checks whether each file has a copy somewhere else, and lists what doesn't, worst losses first. It never changes, moves or deletes your files, and only copies them when you ask. No account and no server.

![The app listing 11 things that would hurt to lose, with one unpushed branch selected](docs/app.png)

*Made-up files.*

## Status

Version 1.0.0 (December 2026), the first public one, and no longer developed. The source is here for anyone who wants to use it, learn from it or continue it. Issues and pull requests may not get an answer.

**Don't erase a Mac or a drive only because Lonefile lists nothing.** It was tested on only a few Macs. The services it checks can change how they work at any time, and nobody is watching for that.

There's no download, so you build it yourself.

| Where a copy could be | Can Lonefile check it? |
|---|---|
| This Mac, when an external drive is scanned | Yes. It looks in your home folder and the shared folder, and compares contents |
| Git remotes | Yes |
| iCloud Drive, Dropbox, Google Drive ("stream files" mode) | Yes |
| Drives and network drives, for copies Lonefile made itself | Yes |
| Backup drives and folders you add, such as those made by Carbon Copy Cloner, SuperDuper! or ChronoSync, or by hand | Yes. It compares the contents of each file once. Tested with ordinary copies, not yet with those apps |
| OneDrive | No. It says "uploaded" before the upload has happened, so files show as "Couldn't be checked" |
| iCloud Photos | Yes, with Full Disk Access on macOS 27. Libraries with slow motion or unusual edits still show as "Couldn't be checked" |
| Time Machine | Yes, with Full Disk Access. While the backup drive isn't connected, only for files whose dates show nothing was missed |
| Backblaze | Yes, by comparing each file with Backblaze's own record, also on external drives that it backs up. Tested with a trial licence. A paid one probably works the same way. If not, files show as "Couldn't be checked" |
| IDrive, Carbonite, CrashPlan, Acronis, Arq, Duplicati and similar | No. They're recognised, and files show as "Couldn't be checked" unless you set the tool aside |

Needs macOS 15 or later. The app's own check passes on macOS 15, 26 and 27, and the unit tests on 15 and 27 (`SPEC.md` 11 has the details for 15 and 26). Time Machine has been tested on macOS 15 and 27, and the cloud services only on 27.

## Build and run

Needs Xcode 27. No Apple developer account is needed, but without a certificate macOS asks for permissions again after every rebuild. If you have one, name it with `git config lonefile.sign "<certificate>"`.

```sh
./scripts/make-app.sh && open build/Lonefile.app
```

There's also a command-line version, which only reads:

```sh
xcrun swift build -c release --product lonefile
.build/release/lonefile --totals     # counts only, no file names
.build/release/lonefile ~/Documents  # one folder
.build/release/lonefile /Volumes/LaCie  # what's only on this drive
.build/release/lonefile --backup /Volumes/LaCie  # also look on a backup drive
```

## Test

| Command | What it tests |
|---|---|
| `xcrun swift test` | The logic. Takes seconds |
| `./scripts/check-places.sh` | Real copies to disk images, disk images as backup drives and as scanned drives, and copies to the cloud folders on this Mac. Deletes what it made |
| `./scripts/with-network-drive.sh ./scripts/check-places.sh` | The same, plus a network drive |
| `./scripts/make-app.sh && ./scripts/check-app.sh <empty folder>` | The app itself, with a picture of every screen. Fails if a step says something new |
| `experiments/time-machine/run.sh` | Files in a real Time Machine backup, changed in ways that could fool the app. Needs a test backup, see the file |
| `gh workflow run older-macos.yml` | macOS 15 and 26, on GitHub's Macs. One run takes about 12 Mac minutes. In a private repo, those count as about 120 of the monthly allowance |

## Where things are

| Folder | Contents |
|---|---|
| `Sources/ScanCore` | Scanning, checking and copying. No interface |
| `Sources/LonefileApp` | The Mac app (SwiftUI) |
| `Sources/lonefile` | The command-line version |
| `Tests` | Tests for `ScanCore` |
| `scripts` | Building and checking |
| `docs` | `tester-guide.pdf`, one page for people who test the app, and the HTML it was made from. Also the picture above |
| `experiments` | Small programs that measured how honest each cloud service's "uploaded" is |

`SPEC.md` has the full design, the reasons behind it, everything that was measured, and what was left to do. `CLAUDE.md` has the working rules for coding agents, and most of them are just as useful to people.

If you change how a copy is checked, start with the first rule there: a wrong "Safe" is the worst bug this app can have.

## Licence

[MIT](LICENSE). The app uses [Swift Argument Parser](https://github.com/apple/swift-argument-parser) (Apache 2.0) for its command-line version.
