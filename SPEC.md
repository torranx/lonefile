# Lonefile: product and technical spec

Describes the app as it is at version 1.0.0, the first public one. For a short overview, see `README.md`.

## 1. Summary

Lonefile is a Mac app that answers one question: **if this Mac died right now, what would I lose?**

It scans the Mac, or an external drive, checks each file against the places a second copy could be (iCloud Drive, Dropbox, Google Drive, Time Machine, Backblaze, git remotes), and lists what has no other copy, riskiest first. It never changes, moves or deletes your files, and only copies them when you ask.

There's no account and no server.

### Who it is for

| Person | Moment they need it |
|---|---|
| Someone replacing, selling or wiping a Mac | "Is it safe to erase this?" |
| Developer or freelancer with many projects | "What haven't I pushed, and where are my `.env` files?" |
| Someone who pays for backup and assumes it works | "Is it really covering everything?" |

### Goals

1. Give a trustworthy answer in one scan, with no setup beyond granting access.
2. Never say something is safe without evidence.
3. Put the things people would regret losing in the first screen of results.

### Not in version 1

- Automatic or scheduled backups. Copies are made one at a time, when asked (section 3).
- Fixing problems automatically
- Background monitoring, menu bar status or alerts
- Windows, iPhone or iPad
- Cleaning up disk space
- OneDrive, Arq and Carbon Copy Cloner checks (detected and reported as "can't tell"). Google Drive passed the U4 test and is in version 1. OneDrive failed it. Asking Microsoft's servers directly (sign-in, `Files.Read`, comparing `quickXorHash`) would work, and is an option for later.

## 2. Verdicts

Every item gets exactly one verdict.

| Verdict | Meaning | Shown as |
|---|---|---|
| **Safe** | At least one service has a copy | "Safe: in iCloud Drive" |
| **Only here** | Every relevant service was checked and none has it | "Only on this Mac", or "Only on this drive" |
| **Can't tell** | No copy found, and at least one service couldn't be checked | "Can't tell: OneDrive isn't supported yet" |

Each check returns one of four claims, and the verdict follows from them in this order:

1. Any claim is `confirmed` or `inferred` → **Safe**
2. Otherwise, any claim is `unknown` → **Can't tell**
3. Otherwise (all `none`) → **Only here**

- `confirmed`: we saw the copy, or macOS reports the upload finished.
- `inferred`: the service's own rules say it should have a copy. The detail view says so and gives the date it relies on.
- `unknown`: we couldn't check. A reason is always attached.
- `none`: we checked and there is no copy.

**The rule that outranks every other:** a wrong "Safe" is the worst bug this app can have. When a check errors, times out, lacks permission or meets something unfamiliar, it returns `unknown`, never `inferred`.

The app never says "everything is safe". The best possible headline is "Nothing found that exists only on this Mac", followed by the count of items it couldn't check.

## 3. User flow

1. **Start.** One screen: the question, what will be scanned, where it looks for copies, and whether Full Disk Access is on. **Scan This Mac** covers every place in section 4. **Change** offers this Mac, each connected drive, and **Choose Folder…**. Dropping a folder or drive works too. A new scan replaces only the last one of the same thing. **Show Last Scan** opens that one, or the list that was showing.
2. **Access.** **Turn On…** gives three steps and opens the right System Settings page. The app notices when it's on. Scanning without it is allowed; blocked folders are then listed as "couldn't be checked".
3. **Services found.** Shown on the start screen, for example "Git, iCloud Drive, Dropbox. Time Machine isn't set up." **Add Backup Drive…** adds a drive or folder to look in (5.5). A backup tool that can't be checked can be set aside with a click, and then files are listed as if it weren't there.
4. **Scan.** Three steps, and one more for each backup drive, each with its own progress. The Dock icon bounces at the end if the app is in the background. Cancelling throws the partial scan away, because half a list looks like good news. A dodo walks past the files above the steps, and stands still when Reduce Motion is on.
5. **Results.** The Overview, then groups, then items.
6. **Item detail.** What it is, why it has this verdict, what each service said, and what to do about it.

### Overview

The app opens here, on the last scan, and comes back here after each new one.

- **The first line says what was scanned and when**, with **Change…** beside it, which opens the start screen.
- **One number leads**: how many things would hurt to lose. The dodo stands over that many files, up to 11. **Go Through Them** opens the group, and **Copy All To…** copies the whole group. Its menu says how much that is.
- **It never looks all safe while something couldn't be checked.** Once nothing is left in the first group, the "couldn't be checked" count takes over the headline, with a question mark and a way to settle it. "Nothing left here" with the empty nest appears only when both are zero, and says that changes since the scan aren't included.
- **Progress** ("3 of 11 dealt with") counts from what the group held when the scan ended. The meter is grey, not green, because it includes what was marked as done by hand. An item that turned into "couldn't be checked" isn't dealt with, and copies still uploading aren't either. When in doubt it counts too few.
- **A scan more than a week old** gets a warning with **Scan Again** at the top, because the list may be wrong.
- The other groups are below, each with its count. When Full Disk Access is off and could settle something, **Open Settings** is beside "Couldn't be checked".
- The last line says how many files have a copy, and how many replaceable ones were skipped. It opens to show what was skipped. Nothing is hidden silently.

### Look

- Mostly neutral, with little text and one orange button per screen. No red. The dodo appears on the start, scanning and overview screens, and never in the sidebar.
- Orange marks "Only on this Mac" and "Only on this drive", slate with a question mark means "can't tell", and green is only for a copy that was seen. Each also has its own symbol, so colour is never the only sign.
- The colours are in `Look.swift` and the drawings in `Dodo.swift`. They're drawn in code, so there are no picture files.

### Groups

- The sidebar has the Overview, then Would hurt to lose and Couldn't be checked, then Annoying to replace and Probably fine to lose, then Copied and Done. Then your scans, when there's more than one. Below them: Time Machine, backup drives, the age of the scan, and **New Scan…**, which opens the start screen from any page.
- Each row says why it's there, such as "1 unpushed commit" or "May only be downloadable once".
- Fold a folder into one row when nothing in it needs separate attention.

### Several lists

The app keeps the latest list of each thing that was scanned: this Mac, each drive and each folder. Clicking one in the sidebar shows it, without a new scan. It keeps no older scans of the same thing, because an old list can call a file safe when its copy is long gone.

- Every list has its own date, progress and warning after a week. The app opens on the list that was showing last.
- **When a copy is made, lost or taken off, every list that has the file changes**, not just the one on screen. Otherwise a hidden list would leave out a file that has no copy.
- Drives are recognised by their ID. Two sticks can both be called "NO NAME" and have the same paths, so they get separate lists, and an item marked as done on one isn't done on the other.
- When a list's drive isn't connected, or another drive is in its place, the list says "not connected now". Nothing on it is opened, previewed or copied, and copies of its files can't be taken off the list, because the originals couldn't be listed again.
- **Scan Again** finds the drive again when it's mounted somewhere else.
- **Copied** shows the copies of what's in this list. Undo works for the list that's showing.
- **Delete This List…** removes one list and keeps your copies and what you marked as done. **Delete All Scan Data…** removes everything.
- This Mac's list is in `last-scan.json`, and the others are in the `lists` folder beside it. Until 0.9 there was only `last-scan.json`, for whatever was scanned last. If that was a drive or a folder, it moves over the first time.

### Folders

- Items from the same repo or folder show as one folder, closed at first. It names its worst item and says how many others there are. A plain list is one click away, and the choice is remembered.
- One level only, so nothing is more than one click deep. Everything in a repo belongs to that repo, however deep it is.
- A folder with only one item joins the folder above it until it has company. Items that share nothing but the home folder stay on their own.
- **Worst first survives grouping**: a folder sits where its worst item would be. Sorting by size uses the folder's total.
- Selecting a folder shows what's in it, and **Check Again** and **Mark All as Done** work on the whole folder.
- Filtering by name opens every folder, so matches are never hidden.

### Actions on an item

- **Show in Finder**
- **Copy path**
- **What to do**: one sentence of advice for every item. Git and database items also get a command to copy. The app never runs it. **Open in Terminal** opens the folder and runs nothing.
- **Check Again** looks at just that item and says what happened: it has a copy now, it changed, it's gone, or it's the same. When a repo's row speaks for the item now, that isn't a copy, and the app shows that row. A file copied somewhere the app can't see, such as a password manager, still shows as "only here", so its advice ends in "mark it as done".
- **Mark as Done** covers both "I saved it myself" and "I don't need it". It can be undone and works on several items at once. **A done item comes back when its files change later or there are more of them**, because an older copy is out of date. It stays done when only the answer changes, such as from "couldn't be checked" to "only here" once a drive is connected. Databases and low-impact folders change by themselves, so those stay done.
- **A small preview** shows a photo, a document, or the first photos of a folder. Selecting an item opens those files to draw it, on this Mac only. Keys are never previewed, and files that are only in the cloud are left alone, so nothing is downloaded.
- **Space** previews a file with Quick Look.

The list is kept between launches, so it works as a checklist over several days. It describes the last scan. When the app opens, it also compares every copied original with the size and date it had when it was copied, and lists it again if they differ. Other changes come back with the next scan or **Check Again** (section 10).

### Copy To

Copies one item, a folder, a repo or several items at once to iCloud Drive, Dropbox, Google Drive, another drive, or any folder in those. The button remembers the last place. Several copies can be queued.

- **A copy is one more check, not a tick box.** It's checked the way backup drives are (5.5): the contents were compared when it was made, and they're compared again when either file may have changed. While they match, the file counts as Safe. When a file changes, only that file comes back. A repo's history file is checked by its hash.
- **In a cloud folder, an item stays in its group until macOS says every file has uploaded.** Services whose status can't be relied on (OneDrive) move it to "Couldn't be checked", never to Safe.
- **On a drive, each file is read back and compared with the original.** When the drive isn't connected the claim is `inferred`, with the date. A copy that was seen missing or different stops counting, also once the drive is away. Drives are recognised by their ID, not their name. Two connected drives can share an ID (ExFAT drives formatted in the same second, or cloned sticks), and then they're told apart by where they're mounted. If it still isn't clear which is which, the drive counts as not connected.
- **Places that would be lost with the Mac are refused**: this Mac's own drive, any other volume on the same physical disk, disk images, and network drives that this Mac serves to itself (some encrypted-vault apps work that way, with the files still on this Mac). If the drive can't be identified, or the network drive's computer can't be found by its name, that's refused too. An item that's on the drive itself isn't copied to it.
- **macOS asks before an app first uses a removable drive**, and holds the copy until the person answers. After 3 seconds with nothing written, the app says it's waiting for macOS. Disk images never trigger the question, so only a real drive tests this.
- **A file the service won't take is named, with macOS's reason.** Dropbox refuses some names, for example. The item stays in its group and can be copied somewhere else.
- **Menu commands act on what's selected when they're pressed.** An early build kept the previous selection and copied the wrong item, so check this after any change to the menus.
- **Nothing is ever replaced.** Copies go in a `Lonefile` folder and keep the folders they were in. If something is there already, the new copy gets the date in its name. If the `Lonefile` folder or one inside it is a link, nothing is copied through it, because it could lead back to this Mac.
- If someone chooses a folder that's called `Lonefile` already, copies go straight into it.
- **Packages are copied whole or not at all.** If part of one can't be read, it stays in the list.
- **Keys go to a cloud folder only after a warning.** Keys inside a copied folder are left out and stay in the list.
- **Repos** are saved as one history file (a git bundle) with every branch, tag, stash and commit on no branch, plus the uncommitted files and a note on how to restore it. The file is restored once as a test before it counts. The repo itself is only read. Shallow clones and repos that use Git LFS are refused with the reason.
- **Databases** can't be copied. They keep the dump command.
- A copy is built out of sight and moved into place when complete, so cancelling, a full drive or an unplugged drive leaves no half copy. Files that can't be read, or change during the copy, stay in the list. So do files the drive can't store: 4 GB or more on FAT32, or a name or path that's too long. The rest is still copied. On a drive, a copy is recorded only once its contents and its move into place are on the drive itself, not in memory. When a drive is plugged in, and when the app opens, its copies are checked, and anything missing is listed again. Unfinished copies from a pulled-out drive are removed by the next copy, or after a day if another Mac made them.
- The **Copied** group lists every copy, where it is and whether it's uploaded. **Check Copy** looks for missing files. **Take Off List** stops counting it and leaves the files alone.

Time Machine and Backblaze don't accept single files, so they can't be places to copy to.

### Report

**Export report** saves an HTML or PDF file: scan date, services checked, everything marked "only here" or "can't tell", and tick boxes. This is the "before you wipe" checklist. If only a folder or a drive was scanned, the title and the first line say so.

## 4. What gets scanned

**Included**

- The home folder, including hidden files and `~/Library`
- `/Users/Shared`
- `/opt/homebrew/var` and `/usr/local/var`, where local databases often live. Homebrew's own folder is a git repo that ignores `var`, so git rules don't apply there.

**On an external drive**, everything on it (5.8).

**Skipped as replaceable** (counted and listed, not hidden)

- Caches, logs and Trash
- `node_modules`, `.build`, `target`, `.venv`, `.next` and similar build output
- Xcode build output, recognised by its contents, whatever the folder is called. If there's anything else in the folder, such as the project itself, only the build output is skipped
- Downloaded packages: Composer `vendor`, Bundler `vendor/bundle`, Xcode's Swift packages
- Package manager stores and installed apps

A build folder is skipped only when its project file sits beside it. For example, `target` is skipped next to a `Cargo.toml`. A folder that merely has that name is scanned normally.

Another disk that's open inside a scanned folder isn't scanned. It's listed as "couldn't be checked", unless it's a network drive on another computer, or Xcode's view of a connected iPhone.

**Treated as one item**

- Photos libraries, app bundles and other packages. Empty ones aren't listed
- Virtual machine and Docker disk images
- MySQL, MariaDB, PostgreSQL and MongoDB data folders, recognised by the files each server always creates. The row says how many databases you created, and warns that copying the files isn't a backup.

### Impact

The verdict says whether a copy exists. Impact says what happens if the item is lost, and it decides the order.

| Impact | Meaning | Examples |
|---|---|---|
| **Would hurt to lose** | Can't be recreated | Branches with work that isn't on the remote, repos with no remote, `.p8` and signing keys, original photos and documents, message history |
| **Annoying to replace** | You'd redo or re-request it | `.env` files, SSH keys, your settings, stashes, local databases |
| **Probably fine to lose** | A tool made it, or you can get it again | Session keys, `debug.keystore`, app data, downloads, anything git ignores |

It's judged from names, places, dates and git, without opening files:

1. **Who made it?** Tool folders, temporary folders and installed packages rank low. Folders people fill in by hand, such as skills or prompts, don't. Neither do signing keys in a hidden folder, or a repo right at the top of the home folder, such as `~/.dotfiles`.
2. **Can you get it again?** Files macOS marks as downloaded or received rank low. Keys are judged one kind at a time.
3. **Does git say it matters?** Files git is told to ignore rank low, except keys and databases. A branch whose files are all on the remote was already merged, so it ranks low.
4. **Is it a duplicate?** The same key in several worktrees of one repo is one row. Keys with the same name are compared for this, because each worktree can have other secrets.
5. **How recent is it?** This orders items within a level. It never lowers a signing key.

Rules:

- Every row says why it has its impact.
- Nothing is dropped. Low-impact items are counted and summarised by place.
- Uncommitted files are one row per repo, and committed files are covered by their branch's row. An edit made after a repo was copied has its own row.
- Commits on no branch rank low as leftovers, unless they're what's checked out now.
- Names never decide the order, and neither does size.

Known limits: impact is a guess from names and places. An app that keeps your only copy of something in its own folder, and isn't on the known list, will rank too low.

## 5. How each check works

### 5.1 iCloud Drive and Dropbox

Both use the same check, because Dropbox answers Apple's file attributes the same way iCloud does (tested, section 11). This covers Dropbox folders in `~/Library/CloudStorage`. The older layout, with the folder directly in the home folder, is untested and stays `unknown`.

- Read each item's iCloud status through Apple's public file attributes: is it an iCloud item, has it uploaded, was there an upload error, is it excluded from sync.
- Uploaded with no error → `confirmed`. Uploading or failed → `none`, with the reason. Not an iCloud item → `none`.
- macOS gives three answers: yes, no, or empty. An empty answer outside iCloud's folders → `none`. An empty answer inside them → `unknown`.
- A new file briefly reports an upload error while it waits to start. Show "waiting to upload", not "failed", unless the error persists.
- **iCloud is briefly late too.** After an edit it kept saying "uploaded" for 0.2 seconds when quiet, and up to 1.5 seconds with 400 files changing at once (section 11). So "uploaded" becomes `unknown` for a minute after a file is touched.
- **Google Drive follows the same rules as Dropbox** below, and also marks each file after every upload. Files inside packages have no status in either service, so they're `unknown`. In its "mirror files" mode the files sit in an ordinary folder with no status, so they aren't recognised as copies.
- **A synced Desktop or Documents folder is trusted only if macOS names iCloud as its owner.** Other services can take over those folders.
- **Dropbox is late to notice edits.** After an edit it kept saying "uploaded" for about 28 seconds (section 11), and it can't say anything while it's closed. So for Dropbox, "uploaded" becomes `unknown` when Dropbox isn't running, when the file was touched in the last minute, or when nothing has marked the file since its last change (Dropbox marks each file once it's uploaded).
- What that rule can still miss: a file replaced by one with an old date while Dropbox syncing is paused.
- iCloud Drive and Dropbox upload a package, such as a Pages document, as one item. The files inside have no status, so the package's is used. Dropbox showed no sign of a change inside a package within 10 seconds, so its answer for packages is only believed for copies Lonefile just made.
- A `.git` folder that borrows part of its history from another folder, or has links in it, is `unknown`. Being in the cloud says nothing about the other folder.
- Being inside the iCloud Drive folder is not evidence. Some files there never sync, such as `.DS_Store`. Only the item's own upload status counts.
- Detail text says: "iCloud syncs, so deleting this file on any device deletes it here too."
- iCloud Photos works in another way, see 5.9.

### 5.2 Git

Git is both a check and a source of items.

| Finding | How it is detected |
|---|---|
| Unpushed commits, including branches never pushed | `git log --branches --not --remotes` |
| Commits on no branch | `git log --all --reflog --not --remotes`, minus the results above |
| Stashes | `git stash list` |
| Changed and untracked files | `git status --porcelain` |
| Ignored files such as `.env` | `git status --porcelain --ignored`, minus replaceable folders |
| No remote | `git remote` is empty |

Rules:

- A tracked, unchanged file whose commit is on a remote is `inferred`, with the text "as of your last push or fetch on <date>". Version 1 doesn't contact the remote.
- A remote on this same Mac doesn't count as a copy, whether it's a folder or a server such as `localhost`. The addresses that git pushes to are checked too, because they can differ from the ones it fetches from.
- **Git's note of what's on a remote says nothing about which address it came from.** When a remote's address was changed after cloning, or it also pushes to a folder on this Mac, only what was fetched or pushed since then counts. The rest is `unknown`, and the row gives the `git fetch` that settles it.
- Files in a package, such as an `.xcodeproj` or a `.framework`, are judged one by one, and the worst speaks for the package.
- A `.git` folder that's broken makes git answer for the repo around it. That's noticed, and the repo is `unknown`.
- Unpushed work lives in the repo's `.git` folder, so other services can still protect it. If Time Machine covers `.git`, the commits are Safe.
- Linked worktrees share one `.git` folder and are reported once.
- Submodules are checked as separate repos.
- Files with a content filter, such as Git LFS, are `unknown`. A filter can leave things out, so what was pushed isn't always what's in the file.

Safety:

- A repo's own settings can make git run programs. Override the ones that can: file monitor, hooks, pager, signature checks, external diff and content filters. A filter whose name makes that impossible (with a "=" in it) makes the whole repo `unknown`.
- Every program the app starts gets a fixed set of environment variables. Otherwise one such as `DEVELOPER_DIR` could make Apple's git start another program with this app's access.
- Set `GIT_OPTIONAL_LOCKS=0` so git never writes to the repo, and `GIT_NO_LAZY_FETCH=1` and `GIT_ALLOW_PROTOCOL=none` so it never contacts a remote.
- Repos can be set up so that git overlooks edits that keep the size and date (`core.trustctime`, `core.checkStat`). Those settings are overridden.
- Git can be told to ignore changes to a file (`skip-worktree`, `assume-unchanged`). `git status` then hides real edits, so those files are `unknown`.
- `/usr/bin/git` can trigger an install prompt when Apple's developer tools are missing. Check for the tools first. If they're missing, repos are `unknown`.

### 5.3 Time Machine

Reading backups needs Full Disk Access, but not an administrator. Without it, items are `unknown` with that reason. Only files that nothing else has are looked up, because this is slower than the other checks.

**Drive connected.** Each item is looked up in the newest finished backup, by the volume's ID, not its name.

| In the backup | Claim |
|---|---|
| Same size and date, and nothing changed after it was copied | `confirmed` |
| Same size and date, but something changed after it was copied | `unknown` |
| Another size or date | `none`, "An older version is in the backup" |
| Not there | `none`, either "Left out of your Time Machine backups" or "New, moved or renamed" |
| Can't be read, or the drive went away | `unknown` |

The second row is there because **Time Machine misses changes that keep a file's size and date**. It keeps the old contents, backup after backup. So the app works out when a copy was written:

- When Time Machine writes a file, the copy gets a new, higher number and its "last opened" date is set. Skipping or reading the file later moves neither. The copy's "last changed" date does move, so it proves nothing.
- The drive's `backup_manifest.plist` lists when each backup started and its highest file number. macOS 15 writes the newest first, so the app sorts it.
- Old backups get deleted to make room. A file written by one of those counts as written earlier than it was: by the longest time a backup on the list took, at least 10 minutes, or by a day if it's from before the list starts.
- "Last changed" on the Mac also moves when a file is opened or tagged. The snapshot below shows if that's all it was.
- Backups keep whole seconds only. A file that changed within a few seconds of a backup's start is `unknown`, because it may have been saved twice in that second.

**Drive not connected, or ejected.** macOS usually keeps the snapshot that the last backup was made from. It shows what has changed since, but not what the backup has. So `inferred` needs all of these, and anything else is `unknown` with "Connect your Time Machine drive":

1. The file is the same one as in the snapshot, and its contents haven't changed.
2. Its date is also when it last changed, so Time Machine can't have missed a change. Downloads often fail this, because they keep an older date.
3. Neither it nor a folder it's in was left out, now or at the time of the backup. A few places that macOS may skip are `unknown`.

While the drive is connected its snapshot is ignored, because it also has what the backup skipped.

A backup has to be opened as a hidden, read-only volume before it can be read. The app opens only the newest one and closes it when it's done, so it can't get in the way of ejecting the drive. `tmutil latestbackup -m` isn't used, because it opens every backup on the drive and leaves them open.

Other rules:

- Packages and database folders are safe only if every file inside is. Only caches that an app marked itself may be missing. Something else that's left out, such as a virtual machine's disk, is named.
- Commits and stashes are looked up in the backup's copy of the `.git` folder, including all their contents.
- A backup on the same disk as the files, on a disk image or on a folder this Mac shares doesn't count.
- What a company or school leaves out through managed settings counts too.
- 14 days or more since the last backup: still counts, with a warning on the start screen and beside the results.
- Several backup drives: the best answer wins. "Only here" needs an answer from every drive, so one that's away or can't be read makes it `unknown`.

### 5.4 Backblaze

Backblaze keeps a record of what it has uploaded, in `/Library/Backblaze.bzpkg/bzdata`. Everyone on the Mac can read it, so this needs no Full Disk Access. Nothing is ever written there. The check goes by what was measured (section 11). For lines about deleted and expired files it goes by the [table of columns](https://www.ski-epic.com/2020_backblaze_client_architecture/index.html) from the person who designed the format, which agrees with every line that was measured. Anything else is `unknown`.

A file is `confirmed` only if all of this is true:

| What | Why |
|---|---|
| The newest line about its path says it was sent (`+`), that the server had the same contents already (`=`), or that every piece of a large file was sent or was there already (`!`) | Any other line, flag or number of pieces has never been seen, so it can't be judged |
| The line has a full ID from the server | Until then the file may still be on its way |
| No line says that a copy with that ID was deleted from the server (`x` or `z`), whichever file the line is about | Files with the same contents share one copy there. Most of these lines are about an older version that expired after 30 days, and those say nothing about the newer one |
| The file's contents have the SHA-1 that's in the line. For files over 100 MB, every piece of 10 MiB does | Backblaze doesn't notice an edit that keeps the size and date. It also doesn't send a changed file over 100 MB again within 48 hours, and says "You are backed up" meanwhile |
| The server has the record too: the receipt in `bz_sent` is as long as the record, isn't for 0 bytes, and is older than the server's last check | Without its record, Backblaze has the contents but not which file they belong to. With macOS blocking its temporary files, it sent every file, said "You are backed up", and never sent the record |
| The file is on Backblaze's current list of files, and that list is newer than its settings and rules, and under 14 days old | When something is left out later, the record stays as it is, but the copy is deleted after about 30 days. The list includes all of Backblaze's own rules, so they aren't repeated here |
| The server's last answer is under 14 days old, says all is well, and shows a licence that hasn't ended | |

- Each file is read once and then remembered, like files on a backup drive (5.5). It's compared again when it or its line changes.
- `none` when there's no line, or when the size or date shows that Backblaze has an older version. If the contents differ but the date doesn't, it's `unknown`.
- After a `-` line, which says that the file was deleted from this Mac, a file that came back is `unknown` until there's a newer line about it.
- When the server says the backup isn't complete, the reason names Full Disk Access, because Backblaze's own window can say "You are backed up" at the same time.
- A package counts when every file in it does. With links inside it's `unknown`, because the record leaves links out.
- While Backblaze is working, files from the last day or two show as "Couldn't be checked" until it has sent its record. During a first backup that's all of them.
- Git history that isn't on a remote counts when Backblaze has every file of the repo's `.git` folder as it is now. With only some of them it's `unknown`, and with none it's `none`.
- **Files on another drive** are checked the same way when Backblaze backs that drive up. The record goes by the drive's name only, so the ID that Backblaze keeps on the drive (`.bzvol/bzvol_id.xml`) has to be the one in its settings, for a drive with exactly this name. The drive also has its own list of files, which has to be as recent as the Mac's. Otherwise files there are `unknown`: another stick with the same name, a renamed drive, or one that was away for 14 days or more. Backblaze [may delete a drive's backup](https://www.backblaze.com/computer-backup/docs/external-hard-drives) once the drive has been away for 30 days, or a year with extended history.
- Files on a drive that Backblaze doesn't back up are `none`, also while Backblaze has a problem.
- On ExFAT and FAT, files are compared again in every scan (5.8).
- **Only a trial licence was measured.** Its status says `expires_` and a date. A paid one probably says the same with a later date, because that's the only wording Backblaze's own window and menu look for, but nobody has checked. With any other wording, files show as "Couldn't be checked".

### 5.5 Backup drives

For Carbon Copy Cloner, SuperDuper!, ChronoSync, FreeFileSync, `rsync` and copies made by hand, which all leave ordinary files. The user adds the drive or folder once. Only files that nothing else has are looked for.

1. **Look.** The drive is read once for names and sizes. A likely copy has the same name and size, in any folder. From 64 KB on, the size alone is enough, because Photos and people rename files. Smaller renamed copies aren't found.
2. **Compare.** The contents of both files are read in full. A matching name, size and date isn't proof: `rsync --size-only`, for one, puts the new date on old contents.
3. **Remember.** Each match is kept in `compared.json`, with what shows that either file has changed since. So each version is read once, and cancelling loses nothing.

| Situation | Answer |
|---|---|
| Contents compared, both files unchanged since | `confirmed` |
| The same, but the drive isn't connected | `inferred` |
| Drive not connected, and never compared or changed since | `unknown`, "Connect LaCie to check it" |
| Not found, or another version is there | `none` |
| Seen before, but now gone or different | `none`, and forgotten, so it doesn't count when the drive is away |
| Not found, but part of the drive can't be read, or there are too many files with that name and size to compare | `unknown` |
| Unplugged during the scan | `unknown` |

Rules:

- ExFAT and FAT drives don't record when a file was last changed, so files there are compared again in every scan.
- Everything has to have reached the drive, and not just memory, before it counts.
- **Check Again** doesn't look through the drive again. It says "not found" only if the last scan did, and otherwise "Scan again to look for it".
- Up to 500 files with the same name and size are compared, and at least 20 if they're large. The likeliest place goes first.
- Links on the drive are never followed. On a clone, they can lead back to this Mac, and a file would be compared with itself.
- Trash and archives don't count, because they're cleared out: `.Trashes`, `_CCC SafetyNet`, `_Archived Items`, recycle bins on network drives.
- A package or database folder counts only if every file in it matches. Commits and stashes are looked up in copies of the `.git` folder.
- Refused: this Mac's own disk, disk images, cloud folders, Time Machine drives, and network drives that may be this Mac. A scanned folder that's on the backup drive itself, or on another volume of the same disk, doesn't count as copied.
- Nothing is written to the drive, and comparing doesn't change the "last opened" date of files.

### 5.6 Tools detected but not checked

- **Backup tools:** Arq, IDrive, Carbonite, CrashPlan, Acronis, Duplicati, Duplicacy, Kopia, Vorta. Any of them could have a copy of anything, so items with no other copy become `unknown`, until the user sets the tool aside.
- **iCloud Photos**, when it can't be read (5.9): Photos libraries only.
- **Tools that copy to a drive:** the ones in 5.5. The same, until a backup drive is added.
- **Clouds:** OneDrive, and everything else macOS lists as a cloud service. MEGA, Sync.com, Nextcloud, ownCloud, Synology Drive, Seafile, Syncthing and Resilio Sync are recognised by their app and the usual name of their folder. Only items in that folder become `unknown`. With a folder of another name, its files show as only here.
- Not recognised: the options in Google Drive and Dropbox that back up other folders on the Mac.

### 5.7 Files that aren't really on the Mac

Cloud files that haven't been downloaded are left out, because their contents aren't on this Mac to lose. The app must never cause a download. It switches off automatic downloading for its own process. A scan opens the contents of files only to compare them with a backup drive or a copy it made, and to see if keys with the same name in several worktrees are the same.

### 5.8 Scanning an external drive

Asks the same question about a drive: if it died, what would be lost? Git, backup drives and other backup tools are checked as above. Cloud folders on this Mac are searched as part of this Mac. Other drives count only if they were added as backup drives. The scanned drive is never its own backup.

**This Mac is a place to look**, in the home folder and `/Users/Shared`. It works like a backup drive (5.5): likely copies by name and size, then the contents are compared in full.

- Only if it's certain that the home folder is on another disk. Otherwise every file is `unknown`. Another volume on the Mac's own disk is scanned as part of this Mac.
- **Disk images count as part of this Mac**, because the image may be a file on it.
- Copies in the Trash, caches, temporary folders and build output don't count, because they get cleared. A file in a cloud folder that isn't downloaded can't be compared, so that's `unknown`.
- A folder on this Mac that can't be opened makes "not found" `unknown`, if a copy could be in there: one of the main folders, such as Desktop, for everything, and a closed Photos library for photos and films. The reason names the folder.
- **On ExFAT and FAT, an edit that keeps the size and date leaves no trace** (measured: "last changed" always equals "modified"). So files on such a drive are compared again in every scan, and never count from memory while a backup drive is away.
- **HFS+ keeps dates in whole seconds**, so an edit in the same second as the comparison leaves no trace either. Where dates are whole seconds, a comparison is remembered only if it was made at least two seconds after the last change. This goes for backup drives too.
- A repo whose `.git` folder is on the other disk isn't its own copy.

**What's left out**: the drive's Trash, Spotlight and other notes that macOS and Windows keep, `._name` files beside `name`, and on a clone, macOS's own folders. Home folders on a clone follow the same rules as the one on this Mac.

**Time Machine** doesn't back up most external drives. macOS is asked once per drive. If the drive is left out, the answer is `none`. If it's included, files are looked up as usual, but on ExFAT and similar formats they're `unknown`.

**Refused:** a Time Machine drive. Its backups are looked at when this Mac is scanned.

**The drive goes away.** During a scan: the scan stops and says so, and the earlier lists stay. Afterwards: **Check Again** asks to connect it and leaves the list as it is. Files on a drive that's away are never called deleted.

**Check Again** answers only for files inside the scan. A folder on this Mac isn't a place for **Copy To** yet, so the advice says to drag the file there and check again.

Speed: comparing a small ExFAT drive with this Mac's whole home folder took 9.4 seconds (2026-12-23).

### 5.9 iCloud Photos

There's no official way to ask Photos what has uploaded. This reads the records that Photos keeps in the library itself, with Full Disk Access and without writing anything. Apple doesn't document them, so it goes only by what was measured (section 11). It answers for the library as a whole:

| What the library says | Claim |
|---|---|
| iCloud Photos is on, every photo is uploaded, and Photos reached iCloud in the last 14 days | `confirmed` |
| Something hasn't been uploaded yet | `none`, with how many |
| iCloud Photos is off, and never had anything from this library | `none` |
| It's off now, but had something before | `unknown` |
| Photos last reached iCloud 14 days ago or longer. Photos deleted on another device stay in iCloud for 30 days, so before that they're still there | `unknown` |
| There's slow motion, or an edit unlike the tested ones, such as an edited Live Photo without a film. They're uploaded according to Photos, but that wasn't tested yet | `unknown` |
| A database from another macOS than 27, a state never seen in tests, a file among the originals that Photos doesn't list, or anything that can't be read | `unknown` |

- **On or off:** `cpl_enabled_marker` in `resources/cpl/cloudsync.noindex`. **Last reached:** `lastSyncDate` in `syncstatus.plist` there.
- **Uploaded:** the picture (`ZCLOUDMASTER`) and each of its files (`ZINTERNALRESOURCE`) have `ZCLOUDLOCALSTATE` = 3, and the original is among them, and the edited version if there is one. Live Photos have a film besides the picture, and edited videos and Live Photos have an edited film besides the edited picture. The picture's own record isn't enough, because it still says uploaded while an edit waits. Files with `ZVERSION` = 3 are small ones that Photos makes for itself and never uploads.
- **Left out:** items from shared albums, whose files aren't on this Mac, and what's in Recently Deleted. Albums, titles and other details aren't checked.
- The database is opened with `readonly_shm=1`. With read-only mode alone, SQLite adds the journal's index file when it's missing. A library without one, such as an incomplete copy, is `unknown`.
- The start screen says whether it's on, off or can't be checked, from the libraries in Pictures. Without Full Disk Access it doesn't look inside, or macOS would ask for access to Photos.
- Speed: 1.2 seconds for a made-up library of 100,000 photos, and far less for a small real one.

## 6. Architecture

```
Lonefile.app (SwiftUI)     lonefile (command line)
            \               /
             ScanCore (Swift package)
             ├─ Walker        finds files, applies skip rules
             ├─ Classifier    category and weight
             ├─ Checks        CloudFolder, Git, TimeMachine, BackupDrive, Backblaze, Detected
             ├─ Resolver      claims → verdict
             └─ Report        JSON, HTML, PDF
```

```swift
enum Claim {
  case confirmed(source: Source, asOf: Date?)
  case inferred(source: Source, asOf: Date, basis: String)
  case none(source: Source, reason: String)
  case unknown(source: Source, reason: String)
}

protocol CopyCheck {
  var source: Source { get }
  func prepare() async -> Availability      // on, off, or can't access
  func claims(for items: [Item]) async -> [Item.ID: Claim]
}
```

- Checks work in batches, because starting a process per file would be far too slow.
- The command-line tool comes first and shares all logic with the app.
- Swift 6, SwiftUI, macOS 15 or later. The automated tests pass on macOS 15.8.3 and 27, and the app checks on 15.8.3, 26.7.3 and 27 (section 11).
- Code that macOS may call from another thread (colours, layouts) must not be tied to the main one. macOS 15 does this and stops the app.
- Drives are recognised by the ID from Disk Arbitration. `URL`'s volume ID changes on macOS 15 each time a FAT stick is connected.
- The only dependency is swift-argument-parser, for the command line, pinned exactly.
- Performance target: one million files in under three minutes on Apple silicon, under 500 MB of memory. This is a target, not a measurement.

### Test summary

**Copy Test Summary**, on the Overview and in the File menu, copies text for a tester to send to us. Nothing is sent by itself.

- It has the versions of the app and macOS, how many items are in each group, the kinds of reasons why files couldn't be checked, and the state of each service.
- **It never takes text from the scan.** Paths, notes and reasons can hold the names of files, drives and folders, so each reason is turned into one of a fixed set of phrases, and one that isn't recognised becomes "another reason". `TestSummaryTests` puts a secret word in every text field and checks that it doesn't come out.
- `docs/tester-guide.pdf` is a page for testers, made from the HTML beside it: how to open the app, what to look for, and what to send back.

### Privacy

- File names, paths and results never leave the Mac.
- The app has no update check, no analytics and no account.
- The last scan, the list of copies and the list of compared files are stored in Application Support, with a **Delete scan data** button. It also clears what the group held when the scan ended, which is kept in the app's settings to count progress. A check that's still running can't write them again after that.
- Settings for tests, such as `LONEFILE_SCAN`, only work in debug builds. In the app people get, only the made-up data (`LONEFILE_DEMO`) can be switched on.

## 7. Getting it to people

- There's no ready-made download. People build it themselves (`README.md`).
- A download for others would need a Developer ID certificate and notarisation by Apple.
- Full Disk Access makes the Mac App Store a poor fit.

## 8. Tests

The key measure is **zero wrong "Safe" results** across the full test set. Any wrong "Safe" blocks a release.

| Test case | Expected |
|---|---|
| Commit on a branch never pushed | Only here |
| Commit on no branch | Only here |
| Stash | Only here |
| `.env` ignored by git | Only here, top group |
| `node_modules` beside `package.json` | Skipped, counted |
| Remote is a folder on the same Mac | Only here |
| Two worktrees of one repo | Reported once, but different secrets in them are separate rows |
| Remote on this Mac's own server, or that pushes to a folder here | Only here |
| Remote's address changed after cloning | Can't tell, until it's fetched from |
| File that a git filter changes before it's pushed | Can't tell |
| Edit that the repo is set up to overlook | Only here |
| Repo whose settings try to run a program | Program doesn't run |
| iCloud, Dropbox or Google Drive file still uploading | Only here |
| Dropbox file edited a moment ago, or while Dropbox is closed | Can't tell |
| iCloud file not downloaded | Left out, and not downloaded by the scan |
| File inside a folder excluded from Time Machine | Only here |
| Old file whose parent folder was moved after the last backup | Not Safe |
| Backup disk set up, no backup ever finished | Only here |
| Changed since the backup with the same size and date | Not Safe |
| The same, after the backup that copied it was deleted | Not Safe |
| Backup drive not connected, file unchanged but left out of backups | Only here |
| Backup drive unplugged during a scan | Can't tell |
| New commit or stash since the backup | Only here |
| On a backup drive with the same name, size and date, but other contents | Only here |
| On a backup drive only in its trash, or through a link back to this Mac | Only here |
| Folder that was a link when Time Machine backed it up | Only here |
| Virtual machine whose disk is left out of Time Machine backups | Only here |
| Saved twice in the second that a backup started | Not Safe |
| Copy seen missing from a drive, then the drive is unplugged | Not Safe |
| Copied to the disk it's on, or through a link back to this Mac | Only here |
| Package that can't be read in full | Not copied |
| Compared, then either file changed but kept its size and date | Not Safe |
| Backup drive unplugged while files are being compared | Can't tell |
| Anything unfamiliar in Backblaze's record | Can't tell |
| Photos library that iCloud Photos has in full, by the record of each file | Safe |
| The same, but a photo or an edit is still waiting | Only here |
| The same, but Photos last reached iCloud 14 days ago, or iCloud Photos was turned off since | Can't tell |
| Photos library from an unfamiliar macOS, or with a kind of photo that wasn't tested | Can't tell |
| Photos library with iCloud Photos off or set aside | Only here |
| Folder the app has no permission to read | Can't tell |
| Any check crashes or times out | Can't tell |
| On a scanned drive, same contents on this Mac, also renamed if 64 KB or more | Safe |
| On a scanned drive, only in this Mac's Trash or a cache | Only here |
| On a scanned ExFAT drive, changed but with the same size and date | Not Safe |
| Scanned volume on the Mac's own disk, same file in the home folder | Not Safe |
| Repo on a drive whose history is on that drive too | Only here |
| Scanned drive pulled out during the scan | No list |
| Scanned drive away, then Check Again | List stays, nothing called gone |
| File in two lists, its copy taken off while the other list shows | Listed again in both |
| Another stick with the same name in place of the scanned one, then Copy To | Not copied |
| Copied by Lonefile, original unchanged, copy still there | Safe |
| Copied to a cloud folder, not uploaded yet | Only here |
| Copied, then the original or the copy changed | Only here |

Also confirm that a scan leaves every file and repo unchanged, by comparing before and after.

## 9. How it was built and tested

Small experiments came first, for U1 to U4 in section 10.

**The command-line scanner.** Built 2026-12-22 with git, iCloud Drive and Dropbox, in plain text and JSON.

```
swift build -c release
.build/release/lonefile [folder] [--totals] [--all] [--json]
```

- 183 tests cover the section 8 cases that can be staged with throwaway files. Six deliberate breaks were each caught (2026-12-22). The ones in `RegressionTests.swift` were run against 0.6.0, and all failed there (2026-12-23).
- 100,000 empty files in one folder tree took 0.3 seconds and 69 MB. Cloud folders and large repos will be slower and haven't been measured.
- Time Machine is checked since 0.5.0 (5.3). Backup drives are checked since 0.6.0 (5.5). The new look, and checking copied originals when the app opens, came in 0.8.0 (section 3). Other tools are detected only (5.6).
- Files that aren't downloaded were tested on 2026-12-22 by removing the contents of throwaway files in iCloud Drive and Dropbox. The scan counted them and didn't download them, and a copy whose contents are only in the cloud still counts.
- Not tested: synced Desktop and Documents.

The first runs on a real home folder changed two things:

- Most of what was listed was noise: Composer packages, Xcode and React Native build output, and downloaded Swift packages. Those are skipped now (section 4).
- The ranking used only file type and date, so throwaway files came first. Section 4's impact rules replaced it.

**The app.** First version built 2026-12-22. Build it with `scripts/make-app.sh`, which makes `build/Lonefile.app`.

- Done: everything in section 3 except the PDF report, an app icon (`scripts/make-icon.swift`), and an HTML report with advice for each item.
- Not done: PDF report, updates, notarisation.
- Apps opened from the Dock may have only 256 files open, while Terminal allows about a million. The first version left pipes open after each git command, so many repos failed in the app but not in Terminal. Before a release, run a full scan with `ulimit -n 256` as well.
- `scripts/check-app.sh <folder>` tests the app itself: it scans a throwaway folder, cancels, marks, undoes, re-checks and uses the keyboard in the real list, copies to a disk image, then saves a picture of every screen. It never touches the saved scan. It fails when a step says anything but what `check-app.expected` has for it.
- `scripts/check-places.sh` copies to real disk images (APFS, HFS+, ExFAT, FAT32), pulls one out halfway, and uploads one throwaway file to Dropbox and iCloud Drive. On 2026-12-22 those uploads were confirmed after 5.2 and 8.6 seconds. It also checks a Pages document and a name Dropbox refuses. It also scans disk images in all four formats as external drives. Set `LONEFILE_NET` to a mounted network drive to test one of those too. Set `LONEFILE_OFFLINE` to the Wi-Fi device, such as `en0`, to test being offline: it turns Wi-Fi off for about 75 seconds.
- **Clicked through by hand on 2026-12-22 (0.4.1)** with throwaway files: every button and menu, uploads to both clouds, 30,000 small files, a full drive, a drive pulled out mid-copy, a network server that vanished mid-copy, quitting mid-copy and mid-upload, keys, repos restored from their copies, and refused folders. Every original was identical afterwards.
- A physical external SSD (APFS) passed the same day with one small folder: identical copy, counted after a rescan, and listed again once the copy was deleted. Unplugging it mid-copy (2026-12-23) found a serious bug in 0.4.3: 16 folders were recorded, and the last one's move into place had never reached the drive. In 0.4.4 the same test recorded 19 folders, all identical on the drive, and copying the rest afterwards worked. Disk images hide this when they're ejected, so `whatIsRecordedSurvivesUnplugging` snapshots the image the moment a copy returns.
- Refusing the removable-drive question (2026-12-23): the copy stops with "macOS didn't allow writing to" and the drive's name, and where to change it. Nothing is written or recorded, and the item stays listed. macOS doesn't ask a second time; trying again shows the same message.
- Not tested: a network drive on another computer, being offline for hours, Google Drive's mirror mode, OneDrive running Desktop and Documents, and other Macs or macOS versions.
- **New look, 2026-12-23**, clicked through with made-up data and once for real: three throwaway items were scanned, copied to a disk image and compared byte by byte, and one came back after it was edited and scanned again. The walking dodo used about 16% of one processor core in a debug build. Not tested: the new look on macOS 15 and 26, Reduce Motion switched on, and VoiceOver by ear (its labels were read out of the app).
- The picture in `README.md` (`docs/app.png`) shows made-up files (`LONEFILE_DEMO`). Retake it when that screen changes.
- The offline test (`beingOffline`) also passes when Lonefile itself doubts an "uploaded". So it shows that the app is right offline, not what each service said.
- `check-app.sh` also scans an ExFAT disk image as a drive, with a home folder of its own (`LONEFILE_SCAN_DRIVE`), and then two folders, to test several lists.
- **Drive scans, 2026-12-23 (0.9.0)**, tested on throwaway disk images in four formats, in the logic and in the app. **Change…**, **New Scan…**, **Show Last Scan** and **Scan This Mac** were clicked in the real app. A scan of a home folder gave the same rows in 0.8.0 and 0.9.0. Not tested: choosing a drive by hand in the **Change** menu, a real external drive, a clone with macOS on it, and macOS 15 and 26.
- **Several lists, 2026-12-23 (0.10.0)**, clicked through with two throwaway folders: lists saved by an earlier version moved over, switching, **Scan Again**, reopening the app, and deleting one. The first build's sidebar rows did nothing when pressed, which the automated check missed because it switched in code. It now clicks a row with the mouse. Not tested: two real sticks with the same name.
- For screenshots, set `LONEFILE_DEMO=1` to show made-up data, or `LONEFILE_DEMO=scanning` in a debug build for the scanning screen. With `LONEFILE_SNAPSHOTS`, `LONEFILE_ONLY="0- 11b"` saves only the pictures whose names start that way. Don't use launch arguments: macOS treats them as documents, and the window never opens.
- Signed with the certificate named by `git config lonefile.sign` or `SIGN_IDENTITY`, so Full Disk Access lasts from one build to the next. Without one it's signed for this Mac only, and macOS asks again after each rebuild.

**Backblaze.** Built 2026-12-24 (0.12.0). Works with a trial licence. Nobody has checked what a paid one says (5.4).

## 10. Unknowns and risks

### To answer first

| # | Question | If the answer is no |
|---|---|---|
| U1 | Can a normal app read iCloud upload status for files in iCloud Drive, Desktop and Documents? **Yes** for iCloud Drive, including during an upload (one run, 2026-12-22, section 11). Still to check: Desktop and Documents on a Mac that syncs them. | Fall back to "can't tell" for iCloud. |
| U2 | Can Time Machine backups be read with Full Disk Access alone? **Yes** on macOS 27, including `tmutil latestbackup`, whatever its manual says (2026-12-23, section 11). Also on macOS 15 (2026-12-26). Still to check: macOS 26. | Ask the user to connect the drive, or say "can't tell". |
| U3 | Can Backblaze's upload record be read reliably on a current version? **Yes** on version 10.0.4 with a trial licence (2026-12-24, section 11). Restored files were the same. Still to check: a paid licence, and a large backup that's years old. | Leave it as "can't tell". |
| U4 | Do Apple's file attributes report upload status for Dropbox, Google Drive and OneDrive? **Dropbox: yes for new files, about 28 seconds late for edits** (2026-12-22, section 11). **OneDrive: no** (2026-12-23, section 11). **Google Drive: yes**, in streaming mode (2026-12-23, section 11). Plan below. | Keep them as "can't tell". If yes, they become easy additions. |

### Test plan for other services

Each cloud service gets the same test, `experiments/upload-status-test.swift <folder>`. It creates one 5 MB file, watches its status, then deletes it. Reporting "not uploaded" first and "uploaded" after isn't enough, because OneDrive does that while the file is still on its way. A service moves from "can't tell" to supported only if it also (1) says "uploaded" only after that many bytes have left the Mac, using a file of 100 MB or more, (2) never says "uploaded" while offline, and (3) notices edits, or is late by a known time. `experiments/upload-honesty-test.swift` covers edits. Its download check proves nothing for a service that keeps its own local copy.

| Service | Needs | Watch out for |
|---|---|---|
| Dropbox | **Passed 2026-12-22** | Older home-folder layout still untested |
| Google Drive | **Passed 2026-12-23** in streaming mode | macOS asks the person to enable its folder in Finder first. Mirror mode untested. |
| OneDrive | **Failed 2026-12-23**, so it stays "can't tell" | Retest after major OneDrive updates |
| Time Machine | **Passed 2026-12-23** on a 50 GB volume added to an external SSD | Network drives, older HFS+ backups and macOS 15 and 26 untested |
| iCloud Photos | **Passed 2026-12-23** for photos, videos, Live Photos and edits of each, going by each file | Slow motion, full iCloud storage, and macOS 15 and 26 untested. Apple can change the database at any time |
| Backblaze | **Passed 2026-12-24** with a trial licence, with everything but a test folder left out | A paid licence is untested. `experiments/backblaze/limit.sh` has to run before it's installed, because it backs up all user data by default |

### Risks

| Risk | Response |
|---|---|
| A wrong "Safe" causes real loss | Section 2 rules, the section 8 release block, and evidence shown on every item |
| A copied, done or safe file changes after the scan, and the list still counts it | Known. The next scan catches it, the scan's age is always shown, and the Overview says later changes aren't included. Since 0.8.0, copied files that changed are found when the app opens. New files in a copied folder, new commits in a copied repo, and items marked as done still wait for the next scan |
| Too many results to act on | Folder grouping and ranking |
| Full Disk Access is a lot to ask | No analytics and no account, and the source can be read |

## 11. Already checked

Tested on macOS 27.0.1 with throwaway files, 2026-12-22:

- The git commands in 5.2 found an unpushed commit, a never-pushed branch, a commit on no branch, a stash and an ignored `.env`.
- Plain `git status` ran a program named in the repo's settings. With the override in 5.2, it didn't.
- Excluding a folder from Time Machine marks only the folder, not the files inside. Path-based exclusions leave no mark at all. `tmutil isexcluded` doesn't mention macOS's own list. That's in `.exclusions.plist` inside a backup.
- Moving a folder doesn't update the dates of the files inside it. So an old date doesn't mean a file was in the last backup.
- `tmutil latestbackup` and `listbackups` are documented as needing administrator rights and Full Disk Access. In fact Full Disk Access is enough.
- macOS has a setting that stops a process from triggering cloud downloads. It exists in the SDK; its effect hasn't been tested.

First U1 run (`experiments/u1-icloud-status.swift`), same day:

- macOS blocked Terminal from listing iCloud Drive and Desktop. The probe reported the block as an error, not as an empty folder, which is what the app must do too.

Second U1 run, same day, after Terminal was allowed to read iCloud Drive:

- An ordinary command-line program read the status of every file there.
- Files that weren't downloaded said so, and the scan didn't download them.
- `.DS_Store` files answered "no". They never sync.
- An ordinary local file gives an empty answer.

Upload test, same day, with one 20 MB file of random data in iCloud Drive (since deleted):

| Time after creation | Status |
|---|---|
| 0.05 s | Not uploaded, error reported |
| 0.34 s | Not uploaded, uploading |
| 8.50 s | Uploaded, and stayed that way for 8 s |

- Apple's sync processes had sent 23.4 MB by about 5 seconds in, before the status changed to "uploaded". So "uploaded" did not come early.
- This was one run on one Mac with a good connection. Repeat it offline and on a slow connection before release.
- Control: the same kind of test in an ordinary folder gave empty answers throughout.

Dropbox 283.4.6250, same day, with one 5 MB file (since deleted):

| Time after creation | Status |
|---|---|
| 0.02 s | Not uploaded |
| 0.41 s | Uploading |
| 3.52 s | Uploaded |

- Dropbox's processes had sent about 5 MB roughly two seconds after the file was created, before the status changed.
- One run, good connection. Repeat offline and on a slow connection, as for iCloud.

Editing a file that had already uploaded, same day:

| Time after the edit | iCloud Drive | Dropbox |
|---|---|---|
| 0.12 s | Not uploaded | Uploaded (wrong) |
| 28 s | | Uploading |
| 42 s | | Uploaded |

- Offline for about 75 seconds (2026-12-22 and 2026-12-23, two runs): in both services, an edited file and a new copy read as not uploaded at 1, 35 and 68 seconds, so nothing counted as safe. After reconnecting, the copies made offline uploaded in 10 seconds (iCloud Drive) and 6 seconds (Dropbox) in the second run. In the first run at least one service needed more than a minute, and Dropbox was still slow with new files for a few minutes, so the time varies.
- One run each. Nothing else on the file showed Dropbox's true state before then, except that Dropbox marks a file (which changes its "last touched" date) only after uploading it.

### OneDrive (2026-12-23, version 26.228.1122)

| Time after creating a 150 MB file | macOS says | Sent by OneDrive |
|---|---|---|
| 0.02 s | Not uploaded | Nothing |
| 0.11 s | **Uploaded (wrong)** | Nothing seen yet |
| 4.6 s | Uploaded | About 30 MB |
| By 18.6 s | Uploaded | All of it |

"Uploaded" only means that OneDrive's own app has the file. A changed 60 MB file did the same after 0.26 seconds. No other mark on the file showed the true state.

iCloud Drive, time until an edit was noticed: 0.23 s (1 file), 0.19 to 0.65 s (91 files at once), 0.70 to 1.53 s (400 at once). Uploading again took at least 3 seconds, so "uploaded" before then was out of date.

### Older macOS versions (2026-12-23, version 0.4.7)

Run on GitHub's Macs with `gh workflow run older-macos.yml`. The app is built with Xcode 27, then that same copy runs on the older versions. No cloud accounts there, so cloud services on older versions are untested.

| Found on macOS 15.8.3 | Fixed in 0.4.7 |
|---|---|
| The app crashed when the list changed, because its colours insisted on the main thread | Yes. `check-app.sh` now uses the colours from another thread, which crashes the old code on every version |
| FAT32 and FAT16 sticks weren't recognised when connected again, so a copy deleted from one went unnoticed | Yes |

A network drive that dropped out during a copy (by accident, in the test setup) was handled correctly: the copy stopped, said so, and the unfinished file stayed listed.

### A virtual Mac with macOS 15.7.7 (2026-12-26, version 0.14.0)

The release build, opened the way a tester would, following the guide. Throwaway files only, no cloud account and no backup.

| Step | Result |
|---|---|
| Open the downloaded app, which isn't notarised | Blocked at first. **Open Anyway** has to be chosen twice, then the Mac's password entered. The guide says so now |
| Turn on Full Disk Access | Works. Asks for the password again, and offers **Quit & Reopen** |
| Scan, list, **Copy Test Summary** from the button and the menu | Works. No names in the summary |
| iCloud Photos | "Couldn't be checked", as it should on a version that wasn't measured |
| `check-app.sh` | Every step as expected |

- After **Quit & Reopen**, or when the app is stopped without quitting, the window was 1,180 points wide on a 1,024-point screen, so its sides were cut off. It happens whenever the app is stopped while another app is in front. Fixed in 0.14.1: when the window opens wider than the screen and off its edge, it's made to fit. A size the person chose is kept.
- `check-app.sh` failed one run in three at first. It made two repos with the same first commit, and Git gives those the same ID when they're made in the same second. The copy of one then rightly counted for the other. They have different messages now.
- **Delete All Scan Data** removed the lists and marks, and left the files alone.
- The unit tests and the tests with drives in four formats pass there. They were built on macOS 27 and run with Xcode's test frameworks.
- **Add Backup Drive…** with a second virtual disk, by hand: good copies counted, and a false copy with the same name, size and date didn't. With the disk away, an edited file stopped counting. After it came back, a copy deleted from it was noticed.
- Copying to that disk works too. `check-app.sh` couldn't count the copies on a real disk, because a hidden folder of macOS stopped its listing. It can since 0.14.1.
- An empty folder that macOS made in `Library/Application Scripts`, with a name ending in `.app`, was listed as "Time Machine's copy couldn't be read". Since 0.14.1, a package with nothing in it isn't listed. One that can't be read, or holds only a link or an empty file, still is.
- Not tested there: cloud services, and a drive that's really plugged in.

Time Machine on the same virtual Mac, with three real backups to a virtual disk and `experiments/time-machine`:

| Check | Result |
|---|---|
| The 231 changed files, drive connected, during a backup and after a stopped one | All answers right, no wrong "Safe" |
| Drive treated as away, and really disconnected | No wrong "Safe". Three files that were only touched are "can't tell" |
| 2,827 files called safe, compared with the backup byte by byte | All in it |
| After a second backup | **Nearly every file with an older date became "can't tell".** The drive's list of backups is newest first there, and the app took that for a broken list. Fixed in 0.14.0. After that, 2,850 files are called safe, and all are in the backup |
| Left open on the drive after a scan | Nothing |

### Google Drive (2026-12-23, streaming mode)

| Time after creating a 150 MB file | macOS says | Sent by Google Drive |
|---|---|---|
| 0.06 s | Not uploaded | Nothing |
| 0.20 s | Uploading | Nothing |
| 14.7 s | Uploading | 143.5 MB |
| 16.3 s | Uploaded | All of it |

- Edits were noticed after 0.07 to 0.86 seconds, including replaced files, same-size changes with an old date, and changes inside a package (on the package itself).
- Offline for 75 seconds: never "uploaded". Both files finished within 12 seconds of reconnecting. In the same run, Dropbox hadn't finished after 170 seconds.
- With the app fully closed, an edited and a new file read as not uploaded at 1, 10 and 35 seconds, and uploaded within 9 seconds of reopening. The app takes up to 35 seconds to close, and uploads during that time.
- Before the person enables the folder, reading it times out. A scan still finished in under a second and called nothing safe.

### Time Machine (2026-12-23, macOS 27.0.1, version 0.5.0)

Two real backups of throwaway files and the system, to a 50 GB encrypted volume. Repeat it with `experiments/time-machine/run.sh`. In between, 231 files were changed, moved, renamed, replaced, tagged or left out in different ways.

| Check | Result |
|---|---|
| The 231 changed files, drive connected | No wrong "Safe" |
| The same with the drive treated as away, during a backup, and after a stopped one | No wrong "Safe" |
| 2,867 files called safe, compared with the backup byte by byte | All in it |
| New commit and stash after the backup | Found |
| Drive really unplugged, and ejected but still plugged in | Same answers as when treated as away |
| Drive ejected the normal way while the app is open | Works, and the app notices. Nothing is left open on the drive after a scan |

| How Time Machine behaves | |
|---|---|
| An edit or a replaced file that keeps the size and date | Never backed up. The first version of the check called two such files safe |
| Two folders that swapped names | Everything is in the backup, but under the other name |
| Dates in a backup | Whole seconds only |
| `CSBackupIsItemExcluded` | Says no for folders chosen in System Settings |
| No backup drive set up | `tmutil destinationinfo -X` answers with an empty dictionary, not an error. The first 0.5.0 took that for "couldn't be read" |
| A snapshot that a running backup has open | Can't be opened twice, so the app uses the open one |

While the drive is away, only files whose date is also when they last changed can be called safe. Many downloads fail that. Remembering answers from the last scan with the drive connected would help.

Links inside a backup were followed until 0.6.0. A folder that was a link when it was backed up, and is a real folder now, could lead back to this Mac, and its files were called safe. Found and fixed with pretend backups, then repeated on a real one on macOS 15 (2026-12-26): the file that was never backed up stayed listed.

Not checked: how the list of backups looks after macOS deletes old ones (covered by unit tests only), a backup on a disk image that's closed, backups on network drives, HFS+ backups, slow hard disks, macOS 26, a backup of a whole home folder, and anything against Backblaze.

Backup drives, tested 2026-12-23 on macOS 27 with disk images in APFS, HFS+, ExFAT and FAT32, and a network drive:

- Files copied by `rsync`, `ditto` and by hand were found, also after the drive came back in another place. A file with other contents but the same name, size and date wasn't called safe.
- Unplugged at the first, 30th and 79th piece being read: files compared before that counted, the rest couldn't be checked, and none was called "only here".
- 60,000 small files on a disk image: 3.9 s the first time, 0.8 s after that, 0.6 s with the drive away. The list takes about 440 bytes for each file.
- Not tested: copies made by Carbon Copy Cloner, SuperDuper! or ChronoSync themselves, slow hard disks, very large drives, and a network drive on another computer.

iCloud Photos, tested 2026-12-23 on macOS 27.0.1 with three made-up pictures (100, 41 and 5 MB). `experiments/photos/run.sh` read the library's database about ten times a second, and the Wi-Fi card's own counter showed what was sent:

- With iCloud Photos off, photos have no upload record. After it was turned on, the photos already there said "waiting" (1) within a second.
- While Photos had paused syncing for a low battery, everything kept saying "waiting".
- Wi-Fi was off for about 71 seconds in the middle of the upload. Nothing was sent, and nothing changed to "uploaded" (3). The smaller two changed after 60 MB more had been sent, and the largest after 205 MB, which is enough for each.
- **An edit:** the picture's own record kept saying "uploaded" while the edited version was still waiting. The record of the edited file was right: not uploaded when it first appeared, "uploaded" about 4 seconds later, after 1.5 MB had been sent for a 1 MB file.
- `ZREMOTEAVAILABILITY` changes to 1 before anything is sent, so it must not be used.
- Items from shared albums are in the library too (`ZSAVEDASSETTYPE` = 4), though their files aren't on this Mac.
- With Photos closed, the record could still be read, and said the same.
- **A second test the same night**, with a 6 MB picture, a 51 MB video and a 13 MB Live Photo. Wi-Fi was off for 75 seconds in the middle of the upload. The video and both files of the Live Photo stayed "waiting", and changed 42 seconds after it was back, when everything had been sent.
- **A second edit** of a picture that was already uploaded: the edited file's old record disappeared in the same reading in which the new one appeared as "waiting". It never looked uploaded in between. It took 6 seconds to upload.
- **An edit without a connection:** Wi-Fi went off 0.3 seconds after the edit was saved. It stayed "waiting" for all 45 seconds, and changed 9 seconds after Wi-Fi was back.
- **An edited Live Photo** (rotated): the edited picture and film were "waiting" from the first reading. Both changed 14 seconds later, after 22 MB had been sent for 13 MB of files.
- **An edited video** (rotated, 26 MB): the edited film and picture stayed "waiting" for 27 seconds and then changed, but only 14 MB had been sent. Probably iCloud already had most of the film, because rotating keeps the size and may keep the contents. So the video was edited again with Auto Enhance, which makes a new film (6 MB). That stayed "waiting" for 40 seconds, and changed after 13 MB had been sent since the film was ready.
- These edits were made with Wi-Fi on.
- Not tested: an upload or an edit that's still waiting when Photos is closed, slow motion, portrait and other kinds of edits, a Live Photo with Live turned off, full iCloud storage, a library on another drive, macOS 15 and 26. Nobody looked at iCloud from another device to see that the pictures had arrived.

### macOS 15 and 26, on GitHub (2026-12-24, version 0.12.0)

The app passed its own check on both. On macOS 26, 216 of 218 tests passed. One failure was a real bug: an edit on an HFS+ drive in the same second as the comparison still counted as safe (fixed in 0.12.1, 5.8). The other was the test's own `git clone`, which needed git-lfs. On macOS 15 the tests didn't compile, because the Swift in Xcode 26.3 gave up on one long expression. All three are fixed, but this hasn't run on GitHub again.

### Backblaze (2026-12-24, version 10.0.4.1082, trial licence, macOS 27.0.1)

Tested with made-up files in `/Users/LonefileTest`. Everything else in `/Users` was left out, and `experiments/backblaze/limit.sh` watched that nothing else was sent. Nothing was: all lines in the record are about the test folder and the test volume.

| Test | Result |
|---|---|
| 17 uploads: small, empty, accented names, 20 to 120 MB | Every SHA-1, size and date in the record was right. Files over 100 MB were in pieces of 10,485,760 bytes, the last one shorter |
| Rename and duplicate | A `=` line with the ID of the first upload. Nothing was sent again |
| Rename a file of 105 MB, duplicate one of 115 MB | A `=` line for every piece, with the ID it got first, then the `!` line. Nothing was sent again |
| Edit that keeps size and date | Not noticed. The record kept the old SHA-1 |
| One byte changed in a 120 MB file | Not sent again, while the window said "You are backed up" and "0 files remaining" |
| Delete a file, or leave out its folder | No new line. The list of files no longer had it |
| Wi-Fi off for 40 seconds, after 22 MB of five new files | Nothing was recorded. The upload then hung for about 18 minutes, until it was ended by hand. The next one recorded everything correctly |
| No Full Disk Access for Backblaze, twice | It sent the files but not its record of them. The receipt said 0 bytes, and the server's check wasn't clean. Everything became "Couldn't be checked", in the real app too |
| Lonefile's check, run 1,263 times during an upload | Never "Safe" before the server had the record, 23 seconds after the file itself |
| A repo with commits that weren't pushed | Every file in `.git` was uploaded. "Safe" after that, and "can't tell" as soon as there was another commit |
| Two files with the same contents in one upload | Backblaze went through its list twice and wrote a second line for every file, with `=` and `dp-`. Such a line counts only if it repeats what the line before it said about the same path |
| Full Disk Access given back | The record was sent only once there was a new file to upload. Until then the window said "You are backed up", and Lonefile said "Couldn't be checked" |
| A 5 GB volume on an external SSD, with five files | Same record, same kinds of lines, with paths that start with `/Volumes/<name>/`. The volume has its own list of files, named after an ID that's also in `bzinfo.xml` and in `.bzvol/bzvol_id.xml` on the volume. Lonefile never said "Safe" in 14 scans during the upload |
| Lonefile's check on that volume (0.13.0) | All 5 files "Safe". One byte changed with the old size and date: "can't tell". A new file: only here. The ID on the drive missing: "can't tell" for everything. All 5 "Safe" again once that was put back |
| That volume unmounted, then another backup | No new lines. The volume's list of files kept its old date |
| The real app with the real record | "Can't be checked now" with the reason, then 17 safe, one older version and one hidden edit after it was fixed. **Don't Count Backblaze** and **Count Backblaze Again** were clicked |
| Everything restored from Backblaze's website as a ZIP | All 54 files had exactly the contents in the record, also the renamed one, a duplicate and the large ones. The large file with one changed byte and the note with the hidden edit came back as their older versions |
| Lonefile's check against a separate calculation | The same for all 14 files: 12 safe, one older version, one hidden edit |

Speed: 9.5 seconds for a made-up record of a million files, before any comparing.

Not checked: a paid licence, a private encryption key, real lines for deleted or expired files (Backblaze looks for deleted ones once a day, and not on its first day), whether a renamed file or a duplicate keeps its copy when the first upload is deleted after 30 days, a large backup that's years old, and what happens after a licence ends.

### Review of all the code (2026-12-23, version 0.6.0)

Everything was read again from the start, and suspicions were tried out with throwaway files. It found 56 mistakes, all fixed in 0.7.0: 26 that could make a file look safe when it wasn't, or could have, 2 that let someone else's program run, 1 that could replace a file, 17 in what's listed, and 10 smaller ones. One of the 17 turned out to be no problem for people: ⌘⌫ in the filter field only marked files as done when another program sent the keys while the app was in the background.

What the wrong "Safe" results had in common:

- **An old answer was kept after it was proved wrong.** A deleted copy counted again once its drive was unplugged.
- **Someone else's note was taken for proof.** Git's record of a remote survives a change of address.
- **"Same place" was checked for one kind of place only.** A folder on this Mac was refused as a remote, but a server on this Mac wasn't.
- **A part that couldn't be read was left out of a whole.** A package looked complete without it.

Not proved with the real thing: managed Time Machine settings, a second Time Machine drive that's away, and a network drive on another computer.

## Sources

- [Backblaze: what is backed up](https://www.backblaze.com/computer-backup/docs/supported-backup-data), [Explainfile](https://www.backblaze.com/computer-backup/docs/use-explainfile-to-diagnose-backup-issues-mac), [local log layout, 2020](https://www.ski-epic.com/2020_backblaze_client_architecture/index.html)
