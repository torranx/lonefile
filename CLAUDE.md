# Lonefile

A Mac app that lists files with no second copy, on the Mac or on an external drive. `README.md` has the overview and commands, `SPEC.md` the full design and test results.

## The rule above all others

**A wrong "Safe" is the worst bug this app can have.** If a check fails, times out, lacks permission or meets something unfamiliar, the answer is `unknown` ("can't tell"), never `confirmed` or `inferred`.

- Trust a cloud service only after measuring that it says "uploaded" once everything is sent, when offline, and with its app closed. OneDrive failed this.
- For iCloud Photos, go by the record of each file. The picture's own record still says "uploaded" while an edit waits (`SPEC.md` 5.9).
- The same goes for backups. Time Machine keeps the old contents when an edit keeps the size and date, so a matching size and date isn't enough (`SPEC.md` 5.3).
- On a backup drive, the same name, size and date isn't proof either. Compare the contents once, then remember it (`SPEC.md` 5.5).
- Forget an answer as soon as it's proved wrong. A copy that was seen missing must not count again when its drive is unplugged (`SPEC.md` 5.5).
- Git's note of what's on a remote isn't proof when the remote's address was changed, or is on this Mac (`SPEC.md` 5.2).
- When a drive is scanned, this Mac is a place to look, but only if it's certain that the home folder is on another disk. Disk images count as part of this Mac. On ExFAT and FAT an edit can leave no trace, so earlier comparisons of a scanned file there don't count (`SPEC.md` 5.8).
- **Check Again** answers only for files inside its own list, and a drive that's away says nothing about its files.
- A file can be in several lists. Whatever makes or ends a copy goes through `refresh`, which updates all of them, or a hidden list would leave out a file that has no copy (`SPEC.md` 3, Several lists).
- Paths on a drive mean something only while `isWhereItWas` is true. Another stick with the same name has other files at the same paths.
- Never follow links in a backup or on a backup drive. They can lead back to this Mac, and a file would count as its own copy.
- Record a copy only after it's finished and flushed to the drive.
- Never replace or delete the person's files. Copy only when asked.

## Working on it

- Always `xcrun swift`. Swift 6, macOS 15 minimum, dependencies pinned to exact versions.
- `LonefileApp` is main-actor by default. Closures and types that macOS may call from another thread (colours, `Layout`) must be `@Sendable` or `nonisolated`, or the app crashes on macOS 15.
- Identify drives by the Disk Arbitration ID. `URL`'s volume ID changes on macOS 15 whenever a FAT stick is reconnected. Two drives can share an ID.
- Copying a drive's files isn't done until `settle` has run before and after the final move.
- Builds are signed with the certificate in `git config lonefile.sign`, so macOS permissions last. Without that setting, every rebuild looks like a new app and macOS asks again.
- Only the app has Full Disk Access, not the terminal, and only when opened with `open`. Started from a shell, it gets the terminal's permissions.
- The app has Full Disk Access, so it must never run a script or program named by an environment variable in a build that's given to others. Start programs only with `run`, which gives them `fixedEnvironment`. Settings for tests go through `AppModel.isTest`, which is off in release builds.
- Version and build number are in `scripts/make-app.sh`.
- Update `SPEC.md` in the same change as any change in behaviour, and `README.md` if the status or commands change.

## Testing

- Run the unit tests after every change. Before a release, run everything in the README's table, and a `--totals` scan of the home folder.
- After changing menus or copying, also click through the real app with throwaway files.
- `check-app.sh` fails on a crash and on any `TEST` line that isn't in `check-app.expected`. When a change is meant, change that file in the same commit.
- A fix for a wrong "Safe" gets a test that fails without it.
- Don't run disk image tests in a loop. Hundreds of mounts slow down Finder for minutes.
- Tests in cloud folders use one uniquely named file, and delete it afterwards.
- `LONEFILE_OFFLINE=en0` turns Wi-Fi off for about 75 seconds. Ask first.

## Two sessions at once

One session may work on how the app looks while another works on what it does.

- Give each its own worktree, started from the local `main`. It can be ahead of GitHub, and the built-in worktree tool starts from GitHub, so create it with `git worktree add .claude/worktrees/<name> -b <name> main` and then enter it by its path.
- Both builds share the same saved scan and settings. For design work, run the app with made-up files, which saves nothing: `LONEFILE_DEMO=1 build/Lonefile.app/Contents/MacOS/Lonefile`
- The bundle ID `app.lonefile.mac` and the `Application Support/Lonefile` folder stay the same unless that's agreed first, or saved scans and permissions get lost track of. Copy To makes a `Lonefile` folder.
- `AppModel.swift` and `Copying.swift` sit with the screens but hold working logic. A design session asks before changing them.
- Messages about safety can be reworded but must keep their meaning. "Couldn't be checked" must never sound safe.
- Quit only an app you started yourself, by its process ID.

## Real scans and settings

- `~/Library/Application Support/Lonefile/` and the `app.lonefile.mac` defaults can hold someone's real scans and settings. Back them up before pointing the app at a test folder, and restore them afterwards.
- `CFFIXED_USER_HOME=<folder>` gives the app another home folder and another saved scan, but not other settings. Those still have to be restored.
- Never show file names from a real scan in chat, logs or commits. Nor counts, drive names or anything else that describes someone's own Mac.

## Ask before

- Signing with any certificate other than the one in `git config lonefile.sign`, or sending anything to Apple
- Running `older-macos.yml` on GitHub. In a private repo it uses up a lot of the monthly minutes
- Pushing any branch to GitHub
- Anything that uses their cloud accounts beyond the throwaway tests above
