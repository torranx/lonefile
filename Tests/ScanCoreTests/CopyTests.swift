import Foundation
import Testing
@testable import ScanCore

/// A home folder and a pretend drive. The drive is a folder here; the checks on real drives are tested separately.
private final class Desk {
  let s: Sandbox
  let drive: String, compared = Comparisons()
  var records: [CopyRecord] = []
  var isConnected = true
  var cloud = FakeCloud()
  var roots: [CloudRoot] = []

  init() throws {
    s = try Sandbox()
    drive = s.home + "-drive"
    try FileManager.default.createDirectory(atPath: drive, withIntermediateDirectories: true)
  }
  deinit { try? FileManager.default.removeItem(atPath: drive) }

  var place: CopyPlace { CopyPlace(name: "T7", path: drive, volume: "x", mount: drive) }
  var options: ScanOptions {
    var o = ScanOptions(roots: [s.home], home: s.home)
    (o.cloudStatus, o.cloudRoots, o.backupTools, o.copies, o.compared, o.trustsPlaces) = (cloud, roots, [], records, compared, true)
    let on = isConnected
    o.whereIs = { on ? $0.path : nil }
    return o
  }
  func scan() -> ScanResult { Scanner.scan(options) }
  /// What the list of copies says about one file.
  func claim(_ rel: String) -> Claim? {
    let found = walk(roots: [s.home], classifier: Classifier(home: s.home), cloudRoots: roots)
    return CopyIndex(records, for: found.files, options: options, roots: [s.home], home: s.home).claim(path: s.home + "/" + rel)
  }
  @discardableResult func copy(_ rows: [Row], keys: Bool = true, to: CopyPlace? = nil, stop: @escaping @Sendable () -> Bool = { false }) -> CopyReport {
    var c = Copier(to: to ?? place, includesKeys: keys, options: options)
    c.shouldStop = stop
    let r = c.copy(rows)
    records += r.records
    return r
  }
  func read(_ rel: String) -> String? { try? String(contentsOfFile: drive + "/" + rel, encoding: .utf8) }
  func all() -> [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: drive)) ?? []).sorted() }
  func git(_ dir: String, _ args: String...) throws -> String {
    let r = try #require(run("/usr/bin/git", ["-C", dir] + args, timeout: 30))
    try #require(r.status == 0, "git \(args): \(String(decoding: r.errors, as: UTF8.self))")
    return String(decoding: r.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

@Suite struct CopyTests {
  @Test func aCopiedFileLeavesTheListUntilItChanges() throws {
    let d = try Desk()
    let path = try d.s.write("Documents/Tax/Return.pdf", "2025")
    let row = try #require(d.scan().rows.first)
    let report = d.copy([row])
    #expect(report.problem == nil && report.missed.isEmpty && report.records.count == 1)
    #expect(d.read("Lonefile/Documents/Tax/Return.pdf") == "2025")
    #expect(d.scan().rows.isEmpty && d.scan().safe.count == 1)
    // Same size, new contents and date.
    try d.s.write("Documents/Tax/Return.pdf", "2026")
    let again = d.scan()
    #expect(again.rows.map(\.path) == [path])
    // A second copy never replaces the first.
    d.copy(again.rows)
    #expect(d.read("Lonefile/Documents/Tax/Return.pdf") == "2025")
    #expect(d.all().filter { $0.hasSuffix(".pdf") }.count == 2)
    #expect(d.scan().rows.isEmpty)
  }

  @Test func onlyNewFilesInACopiedFolderComeBack() throws {
    let d = try Desk()
    for i in 1...8 { try d.s.write("Pictures/Lisbon/\(i).jpg", "photo \(i)") }
    let row = try #require(d.scan().rows.first)
    #expect(row.isFolder)
    d.copy([row])
    #expect(d.all().filter { $0.hasSuffix(".jpg") }.count == 8)
    #expect(d.scan().rows.isEmpty)
    try d.s.write("Pictures/Lisbon/9.jpg", "photo 9")
    let new = d.scan().rows
    #expect(new.count == 1 && new[0].path.hasSuffix("/9.jpg"))
    d.copy(new)
    #expect(d.read("Lonefile/Pictures/Lisbon/9.jpg") == "photo 9")
    #expect(d.scan().rows.isEmpty)
  }

  @Test func aMissingOrDamagedCopyDoesNotCount() throws {
    let d = try Desk()
    try d.s.write("a.pdf"); try d.s.write("b.pdf")
    d.copy(d.scan().rows)
    #expect(d.scan().rows.isEmpty)
    let copies = d.all().filter { $0.hasSuffix(".pdf") }
    #expect(copies.count == 2)
    try FileManager.default.removeItem(atPath: d.drive + "/" + copies[0])
    #expect(d.scan().onlyHere.count == 1)
    try Data("longer".utf8).write(to: URL(fileURLWithPath: d.drive + "/" + copies[1]))
    #expect(d.scan().onlyHere.count == 2)
  }

  @Test func changedOriginalsAreFoundWithoutAScan() throws {
    let d = try Desk()
    let lease = try d.s.write("Documents/Lease.pdf", "2025"), folder = d.s.home + "/Documents"
    try d.s.write("Documents/Same.pdf")
    d.copy(d.scan().rows)
    func changed() -> [String] { CopyRecord.changed(d.records).map(\.path) }
    let before = d.scan()
    #expect(before.rows.isEmpty && d.records.map(\.row.path) == [folder] && changed().isEmpty)
    // Same size, new date. The folder is what was copied, and checking it again lists only the changed file.
    try d.s.write("Documents/Lease.pdf", "2026")
    #expect(changed() == [folder])
    let after = Scanner.recheck(d.records.map(\.row), in: before, options: d.options)
    #expect(after.rows.map(\.path) == [lease])
    // Copied again: the older copy is out of date for good, and that's fine.
    d.copy(after.rows)
    #expect(d.records.count == 2 && changed().isEmpty)
    // A file that can't be looked at isn't proof that nothing changed. A deleted original is no reason to list it again.
    #expect(chmod(folder, 0) == 0)
    #expect(Set(changed()) == [folder, lease])
    #expect(chmod(folder, 0o755) == 0)
    try FileManager.default.removeItem(atPath: lease)
    #expect(changed().isEmpty)
  }

  @Test func aChangeInsideALibraryIsFoundWithoutAScan() throws {
    let d = try Desk()
    for i in 1...3 { try d.s.write("Lib/Old.photoslibrary/originals/\(i).jpg", "p\(i)") }
    d.copy(d.scan().rows)
    #expect(d.records.count == 1 && CopyRecord.changed(d.records).isEmpty)
    try d.s.write("Lib/Old.photoslibrary/originals/2.jpg", "p9")
    #expect(CopyRecord.changed(d.records).count == 1)
  }

  @Test func anUnpluggedDriveIsInferredAndDated() throws {
    let d = try Desk()
    try d.s.write("a.pdf")
    d.copy(d.scan().rows)
    d.isConnected = false
    #expect(d.scan().rows.isEmpty)
    let c = d.claim("a.pdf")
    #expect(c?.kind == .inferred && c?.asOf != nil && c!.reason.contains("isn't connected"))
    #expect(d.copy([d.records[0].row]).problem == "T7 isn't connected.")
  }

  @Test func cloudCopiesCountOnlyOnceUploaded() throws {
    let d = try Desk()
    try d.s.write("Notes.pdf", "hello")
    let row = try #require(d.scan().rows.first)
    let box = CopyPlace(name: "Dropbox", path: d.drive, cloud: .dropbox, showsUploads: true)
    d.cloud.answers["Notes.pdf"] = .item(uploaded: false)
    d.copy([row], to: box)
    #expect(d.read("Lonefile/Notes.pdf") == "hello")
    let waiting = d.scan().rows
    #expect(waiting.count == 1 && waiting[0].detail.contains("waiting to upload"))
    #expect(d.records[0].isWaiting && d.records[0].waitingToUpload(status: d.cloud).count == 1)
    // Errors and empty answers aren't uploads either.
    for answer in [CloudStatus.empty, .notCloudItem, .failed(1), .item(uploaded: nil)] {
      #expect(d.records[0].waitingToUpload(status: FakeCloud(answers: ["Notes.pdf": answer])).count == 1)
    }
    #expect(d.records[0].waitingToUpload(status: FakeCloud(answers: ["Notes.pdf": .item(uploaded: true)])).isEmpty)
    d.records[0].uploaded = Date()
    #expect(d.scan().rows.isEmpty)
    // A service whose status can't be read is never "safe".
    d.records[0].place.showsUploads = false
    d.records[0].place.cloud = .googleDrive
    #expect(d.scan().rows.first?.verdict == .cantTell)
  }

  @Test func keysStayOutOfTheCloudUnlessAllowed() throws {
    let d = try Desk()
    try d.s.write("Keys/AuthKey_1.p8")
    for i in 1...4 { try d.s.write("Work/\(i).docx", "\(i)") }
    let rows = d.scan().rows
    let r = d.copy(rows, keys: false)
    #expect(r.keysLeftOut == 1)
    #expect(!d.all().contains { $0.hasSuffix(".p8") } && d.all().contains { $0.hasSuffix(".docx") })
    #expect(d.scan().rows.map(\.category) == [.keys])
    d.copy(d.scan().rows)
    #expect(d.scan().rows.isEmpty)
  }

  @Test func aKeyInsideACopiedFolderIsCountedOnce() throws {
    let d = try Desk()
    for n in ["Mixed/a.pdf", "Mixed/b.pdf", "Mixed/k.p8"] { try d.s.write(n, n) }
    let rows = d.scan().rows
    #expect(rows.count == 2)
    let r = d.copy(rows, keys: false)
    #expect(r.keysLeftOut == 1 && r.records.count == 1)
    #expect(d.scan().rows.map(\.category) == [.keys])
  }

  @Test func copyingUpdatesTheCountOfSafeFiles() throws {
    let d = try Desk()
    for i in 1...4 { try d.s.write("Pictures/Lisbon/\(i).jpg", "photo \(i)") }
    try d.s.write("Documents/a.pdf")
    let before = d.scan()
    d.copy(before.rows.filter { $0.path.contains("Pictures") })
    let after = Scanner.recheck(before.rows, in: before, options: d.options)
    #expect(before.safe.count == 0 && after.safe.count == 4 && after.rows.count == 1)
    try d.s.write("Pictures/Lisbon/1.jpg", "changed")
    #expect(Scanner.recheck(before.rows, in: after, options: d.options).safe.count == 3)
    #expect(d.scan().safe.count == 3)
  }

  @Test func sameKeyInSeveralPlacesIsCopiedOnce() throws {
    let d = try Desk()
    try d.s.pushedRepo("app")
    try d.s.write("app/.gitignore", ".env\n")
    try d.s.git("app", "add", "."); try d.s.git("app", "commit", "-qm", "ignore"); try d.s.markPushed("app")
    try d.s.write("app/.env", "SECRET=1")
    for (name, text) in [("one", "SECRET=1"), ("two", "SECRET=2")] {
      try d.s.git("app", "worktree", "add", "-q", "--detach", "../app-\(name)")
      try d.s.write("app-\(name)/.env", text)
    }
    // The one with another secret is a row of its own, not one more of the same.
    let rows = d.scan().rows.filter { $0.category == .keys }
    #expect(rows.map(\.copies).sorted() == [0, 1] && rows.map { $0.others?.count ?? 0 }.sorted() == [0, 1])
    d.copy(rows)
    #expect(d.all().filter { $0.hasSuffix(".env") } == ["Lonefile/app-two/.env", "Lonefile/app/.env"])
    #expect(!d.scan().rows.contains { $0.category == .keys })
  }

  /// What's there already has the right name, size and date, but other contents.
  @Test func whatIsAlreadyThereIsCompared() throws {
    let d = try Desk(), a = try d.s.write("a.pdf", "one"), there = d.drive + "/Lonefile/a.pdf"
    try FileManager.default.createDirectory(atPath: d.drive + "/Lonefile", withIntermediateDirectories: true)
    try Data("BAD".utf8).write(to: URL(fileURLWithPath: there))
    #expect(run("/usr/bin/touch", ["-r", a, there], timeout: 5)?.status == 0)
    d.copy(d.scan().rows)
    #expect(d.read(try #require(d.records.first?.files.first?.to)) == "one" && d.read("Lonefile/a.pdf") == "BAD")
  }

  /// Copying a folder again only copies what's new, so the older record is still needed.
  @Test func anOlderRecordIsKeptWhileItIsNeeded() throws {
    let d = try Desk()
    for i in 1...4 { try d.s.write("Downloads/f\(i).bin", "\(i)") }
    d.copy(d.scan().rows)
    try d.s.write("Downloads/new.bin", "n")
    d.copy(d.scan().rows)
    try #require(d.records.count == 2)
    #expect(!d.records[1].replaces(d.records[0]) && d.records[0].replaces(d.records[0]) && d.scan().rows.isEmpty)
  }

  /// For drives that can't rename without replacing.
  @Test func nothingIsReplacedOnSimpleDrives() throws {
    let s = try Sandbox(), from = try s.write("new.txt", "new"), to = try s.write("old.txt", "old")
    #expect(Copier.moveWithoutReplacing(from, to) == EEXIST)
    #expect(try String(contentsOfFile: to, encoding: .utf8) == "old" && String(contentsOfFile: from, encoding: .utf8) == "new")
    #expect(Copier.moveWithoutReplacing(from, s.home + "/free.txt") == 0)
    #expect(try String(contentsOfFile: s.home + "/free.txt", encoding: .utf8) == "new")
  }

  @Test func packagesAreCopiedWhole() throws {
    let d = try Desk()
    for i in 1...3 { try d.s.write("Lib/Old.photoslibrary/originals/\(i).jpg", "p\(i)") }
    symlink("originals/1.jpg", d.s.home + "/Lib/Old.photoslibrary/cover")
    try d.s.write("Lib/k.p8")
    let row = try #require(d.scan().rows.first { $0.kind == .package })
    #expect(d.copy([row]).missed.isEmpty)
    #expect(d.read("Lonefile/Lib/Old.photoslibrary/cover") == "p1")
    #expect(!d.scan().rows.contains { $0.kind == .package })
    try d.s.write("Lib/Old.photoslibrary/originals/4.jpg", "p4")
    #expect(d.scan().rows.contains { $0.kind == .package })
  }

  @Test func attributesAreKeptButLocksAreNot() throws {
    let d = try Desk()
    let path = try d.s.write("Locked.pdf", "x")
    setxattr(path, "com.apple.metadata:test", "tag", 3, 0, 0)
    var old = [timespec(tv_sec: 1_500_000_000, tv_nsec: 5), timespec(tv_sec: 1_500_000_000, tv_nsec: 5)]
    utimensat(AT_FDCWD, path, &old, 0)
    let row = try #require(d.scan().rows.first)
    chflags(path, UInt32(UF_IMMUTABLE))
    defer { chflags(path, 0) }
    #expect(d.copy([row]).missed.isEmpty)
    let to = d.drive + "/Lonefile/Locked.pdf"
    var st = stat()
    #expect(lstat(to, &st) == 0 && st.st_flags & UInt32(UF_IMMUTABLE) == 0 && st.st_mtimespec.tv_sec == 1_500_000_000)
    #expect(getxattr(to, "com.apple.metadata:test", nil, 0, 0, 0) == 3)
    #expect(d.scan().rows.isEmpty)
  }

  @Test func unreadableFilesStayInTheList() throws {
    let d = try Desk()
    for i in 1...5 { try d.s.write("Docs/\(i).pdf", "\(i)") }
    chmod(d.s.home + "/Docs/3.pdf", 0)
    let r = d.copy(d.scan().rows)
    #expect(r.missed == ["macOS didn't allow reading it": 1] && r.problem == nil)
    #expect(d.scan().rows.map { ($0.path as NSString).lastPathComponent } == ["3.pdf"])
  }

  @Test func stoppingLeavesNothingHalfDone() throws {
    let d = try Desk()
    try d.s.write("Big.mov", String(repeating: "x", count: 30_000_000))
    let rows = d.scan().rows, folder = d.drive + "/Lonefile"
    let r = d.copy(rows, stop: { (try? FileManager.default.contentsOfDirectory(atPath: folder))?.isEmpty == false })
    #expect(r.wasStopped && r.records.isEmpty)
    #expect(d.all() == ["Lonefile"])
    #expect(d.scan().rows.count == 1)
  }

  @Test func onlyOldLeftoversAreCleared() throws {
    let d = try Desk()
    try d.s.write("a.pdf")
    for name in ["old", "new"] { try FileManager.default.createDirectory(atPath: d.drive + "/Lonefile/.lonefile-partial-" + name, withIntermediateDirectories: true) }
    try Data().write(to: URL(fileURLWithPath: d.drive + "/Lonefile/mine.txt"))
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-200_000)], ofItemAtPath: d.drive + "/Lonefile/.lonefile-partial-old")
    d.copy(d.scan().rows)
    #expect(d.all() == ["Lonefile", "Lonefile/.lonefile-partial-new", "Lonefile/a.pdf", "Lonefile/mine.txt"])
  }

  /// Someone can also choose the folder itself.
  @Test func choosingTheFolderItselfAddsNoOther() throws {
    let d = try Desk(), name = "Lonefile", folder = d.drive + "/" + name
    try d.s.write("a.pdf", "one")
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    d.copy(d.scan().rows, to: CopyPlace(name: name, path: folder, volume: "x", mount: d.drive))
    #expect(d.all() == [name, name + "/a.pdf"])
  }

  @Test func theOriginalsAreNeverTouched() throws {
    let d = try Desk()
    try d.s.pushedRepo("app")
    try d.s.commit("app", "work.txt", "new"); try d.s.write("app/draft.txt"); try d.s.write("app/pushed.txt", "stash me"); try d.s.git("app", "stash")
    try d.s.write("a.pdf"); try d.s.write("Photos/1.jpg"); try d.s.write("Photos/2.jpg")
    func state() throws -> [String: String] {
      var out: [String: String] = [:]
      for sub in try FileManager.default.subpathsOfDirectory(atPath: d.s.home) {
        var st = stat()
        lstat(d.s.home + "/" + sub, &st)
        out[sub] = "\(st.st_mode) \(st.st_size) \(nanoseconds(st)) \(st.st_ino) \(st.st_flags) \(st.st_ctimespec.tv_sec).\(st.st_ctimespec.tv_nsec)"
      }
      return out
    }
    let rows = d.scan().rows, before = try state()
    #expect(d.copy(rows).problem == nil && !d.records.isEmpty)
    let after = try state()
    #expect(before == after)
  }

  // MARK: Repos

  @Test func aRepoIsSavedWithEverythingAndRestores() throws {
    let d = try Desk()
    try d.s.pushedRepo("Code/app")
    let repo = "Code/app"
    try d.s.commit(repo, "main.txt", "on main")
    try d.s.git(repo, "checkout", "-q", "-b", "feature"); try d.s.commit(repo, "feature.txt", "on feature")
    try d.s.git(repo, "checkout", "-q", "--detach"); try d.s.commit(repo, "loose.txt", "on no branch")
    let loose = try d.s.git(repo, "rev-parse", "HEAD")
    try d.s.git(repo, "checkout", "-q", "main")
    for i in 1...2 { try d.s.write(repo + "/pushed.txt", "stash \(i)"); try d.s.git(repo, "stash") }
    let stashes = try d.s.git(repo, "stash", "list", "--format=%H").split(separator: "\n").map(String.init)
    try d.s.write(repo + "/draft.txt", "not committed"); try d.s.write(repo + "/pushed.txt", "changed")

    let rows = d.scan().rows
    #expect(Set(rows.map(\.kind)) == [.unpushedCommits, .looseCommits, .stashes, .uncommitted])
    // Copying one of them saves the whole repo.
    let r = d.copy([rows[0]])
    #expect(r.problem == nil && r.missed.isEmpty && r.records.count == 1)
    #expect(r.records[0].row.detail == "History with 2 branches, 2 stashes, 1 loose commit and 2 uncommitted files")
    #expect(d.scan().rows.isEmpty)

    let top = r.records[0].top
    #expect(top.hasPrefix("Lonefile/Code/app/Repo "))
    #expect(d.read(top + "/Uncommitted files/draft.txt") == "not committed" && d.read(top + "/Uncommitted files/pushed.txt") == "changed")
    #expect(d.read(top + "/How to restore.txt")!.contains("git clone 'app.bundle' 'app'"))
    _ = try d.git(d.drive + "/" + top, "clone", "-q", "app.bundle", "app")
    let back = d.drive + "/" + top + "/app"
    #expect(try d.git(back, "show", "HEAD:main.txt") == "on main")
    #expect(try d.git(back, "show", "origin/feature:feature.txt") == "on feature")
    #expect(try d.git(back, "rev-parse", "origin/lonefile/loose-\(loose.prefix(10))") == loose)
    #expect(try [1, 2].map { try d.git(back, "rev-parse", "origin/lonefile/stash-\($0)") } == stashes)

    // New work after the copy comes back.
    try d.s.git(repo, "stash", "-u"); try d.s.commit(repo, "later.txt")
    #expect(Set(d.scan().rows.map(\.kind)) == [.unpushedCommits, .stashes])
  }

  @Test func aRepoWithNoRemoteIsCoveredByItsHistory() throws {
    let d = try Desk()
    try d.s.write("solo/a.txt"); try d.s.write("solo/b.txt")
    try d.s.git("solo", "init", "-q", "-b", "main"); try d.s.git("solo", "add", "."); try d.s.git("solo", "commit", "-qm", "1")
    d.copy(d.scan().rows)
    let r = d.scan()
    #expect(r.rows.isEmpty && r.onlyHere.count == 0 && r.safe.count >= 2)
    // Edits git was told to hide are in neither the history nor the uncommitted files.
    try d.s.git("solo", "update-index", "--skip-worktree", "a.txt"); try d.s.write("solo/a.txt", "hidden edit")
    #expect(d.scan().onlyHere.count == 1 && d.scan().rows.count == 1)
  }

  @Test func reposThatCannotBeSavedSayWhy() throws {
    let d = try Desk()
    try d.s.pushedRepo("big"); try d.s.commit("big", "work.txt")
    try d.s.write("big/.gitattributes", "*.psd filter=lfs\n"); try d.s.write("big/x.psd")
    try d.s.git("big", "add", "."); try d.s.git("big", "commit", "-qm", "lfs")
    let rows = d.scan().rows.filter { $0.kind == .unpushedCommits }
    let r = d.copy(rows)
    #expect(r.records.isEmpty && r.missed.keys.contains { $0.contains("Git LFS") })
    #expect(d.scan().rows.contains { $0.kind == .unpushedCommits })

    let origin = try d.s.git("big", "rev-parse", "--show-toplevel")
    try d.s.git("", "clone", "-q", "--depth", "1", "file://" + origin, "thin")
    try d.s.commit("thin", "more.txt")
    let thin = d.copy(d.scan().rows.filter { $0.path.hasSuffix("/thin") })
    #expect(thin.missed.keys.contains { $0.contains("shallow") } && thin.records.allSatisfy { $0.history == nil })
    // Its uncommitted files can still be copied, but the repo has to stay listed for its history.
    try d.s.write("thin/wip.txt", "not committed")
    let part = d.copy(d.scan().rows.filter { $0.path.hasSuffix("/thin") })
    #expect(part.missed.keys.contains { $0.contains("shallow") } && part.records.allSatisfy { $0.history == nil })
    #expect(part.records.flatMap(\.files).contains { $0.path.hasSuffix("/thin/wip.txt") })
    #expect(d.scan().rows.contains { $0.path.hasSuffix("/thin") && $0.kind != .uncommitted && $0.verdict == .onlyHere })
  }

  @Test func savingHistoryRunsNothingFromTheRepo() throws {
    let d = try Desk()
    try d.s.pushedRepo("app"); try d.s.commit("app", "work.txt")
    let mark = d.s.home + "/ran"
    let hook = try d.s.write("app/.git/hooks/post-checkout", "#!/bin/sh\ntouch \(mark)\n")
    chmod(hook, 0o755)
    for key in ["core.fsmonitor", "uploadpack.packObjectsHook", "core.sshCommand", "filter.x.clean", "core.alternateRefsCommand"] { try d.s.git("app", "config", key, "touch \(mark)") }
    try d.s.write("app/.gitattributes", "* filter=x\n"); try d.s.write("app/new.txt")
    #expect(d.copy(d.scan().rows).problem == nil && !d.records.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: mark))
  }

  // MARK: Places

  @Test func aNetworkDriveServedByThisMacIsRefused() {
    #expect(NetworkDrive.host("//me@My%20NAS._smb._tcp.local/share", "smbfs") == "my nas")
    #expect(NetworkDrive.host("https://nas.example:5006/share", "webdav") == "nas.example")
    #expect(NetworkDrive.host("[fe80::1]:/share", "nfs") == "fe80::1")
    for (from, type) in [
      ("http://127.0.0.1:18080/", "webdav"), ("http://localhost:42427/vault", "webdav"), ("localhost:/remote", "nfs"), ("[::1]:/x", "nfs"),
      ("fuse-t:/Vault", "nfs"), ("//me@\(ProcessInfo.processInfo.hostName)/share", "smbfs"), ("Vault@macfuse0", "macfuse"), ("odd", "smbfs"),
      // A name that nothing on the network answers to could be anyone's.
      ("//me@Lonefile%20Test%20NAS._smb._tcp.local/share", "smbfs"),
    ] { #expect(NetworkDrive.mayBeThisMac(from: from, type: type), "\(from)") }
    // 192.0.2.x and 198.51.100.x are set aside for examples, so they're never this Mac.
    for (from, type) in [("//me@192.0.2.10/share", "smbfs"), ("http://198.51.100.4:5005/", "webdav"), ("192.0.2.10:/export", "nfs")] {
      #expect(!NetworkDrive.mayBeThisMac(from: from, type: type), "\(from)")
    }
  }

  @Test func thisMacsOwnDriveIsRefused() throws {
    let d = try Desk()
    #expect(throws: CopyProblem.self) { try CopyPlace.check(d.drive, home: NSHomeDirectory(), clouds: []) }
    #expect(throws: CopyProblem.self) { try CopyPlace.check(d.drive + "/nothing", home: NSHomeDirectory(), clouds: []) }
    let cloud = try CopyPlace.check(d.drive, home: d.s.home, clouds: [CloudRoot(path: realPath(d.drive), source: .dropbox, trusted: true)])
    #expect(cloud.name == "Dropbox" && cloud.showsUploads && cloud.isCloud)
    #expect(wholeDisk("disk4s1") == "disk4" && wholeDisk("disk12") == "disk12" && wholeDisk("x") == nil)
  }

  @Test func theLogSurvivesSavingAndStaysPrivate() throws {
    let d = try Desk()
    try d.s.write("a.pdf")
    d.copy(d.scan().rows)
    let url = URL(fileURLWithPath: d.s.home + "/log/copies.json")
    try CopyLog.save(d.records, to: url)
    let back = CopyLog.load(from: url)
    #expect(back.count == 1 && back[0].files == d.records[0].files && back[0].place == d.records[0].place)
    #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    d.records = back
    #expect(!d.scan().rows.contains { $0.path.hasSuffix("a.pdf") })
    #expect(CopyLog.load(from: URL(fileURLWithPath: "/nonexistent")).isEmpty)
  }
}
