import Darwin
import Foundation
import Testing
@testable import ScanCore

/// Mistakes found by reviewing all the code on 2026-12-23. Each of these failed before its fix.
@Suite struct RegressionTests {
  /// A home folder and a pretend drive, used for Lonefile's own copies or as a backup drive.
  final class Rig {
    let s = try! Sandbox(), d = try! Sandbox(), compared = Comparisons()
    var isConnected = true, isBackup = false, records: [CopyRecord] = []
    var place: CopyPlace { CopyPlace(name: "T7", path: d.home, volume: "x", mount: d.home) }
    var options: ScanOptions {
      var o = ScanOptions(roots: [s.home], home: s.home)
      let now = isConnected ? d.home : nil
      (o.cloudRoots, o.cloudStatus, o.backupTools, o.copies, o.compared, o.trustsPlaces) = ([], FakeCloud(), [], records, compared, true)
      o.backups = isBackup ? [place] : []
      o.whereIs = { _ in now }
      return o
    }
    func scan() -> ScanResult { Scanner.scan(options) }
    @discardableResult func copy() -> CopyReport {
      let r = Copier(to: place, includesKeys: true, options: options).copy(scan().rows)
      records += r.records
      return r
    }
    func backUp(_ rel: String, to other: String? = nil) throws {
      let to = d.home + "/" + (other ?? rel)
      try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      try #require(run("/usr/bin/ditto", [s.home + "/" + rel, to], timeout: 20)?.status == 0)
    }
  }
  /// Changes the contents but keeps the size and the date.
  private static func swap(_ path: String, _ text: String) {
    var st = stat()
    lstat(path, &st)
    let f = open(path, O_WRONLY)
    _ = write(f, text, text.utf8.count)
    close(f)
    var times = [st.st_atimespec, st.st_mtimespec]
    utimensat(AT_FDCWD, path, &times, 0)
  }

  // MARK: Copies and drives

  /// A copy that was seen missing must not count again just because the drive is away now.
  @Test(arguments: [true, false]) func aDeletedCopyStaysGoneWhenUnplugged(_ isBackup: Bool) throws {
    let r = Rig(); r.isBackup = isBackup
    try r.s.write("Documents/a.pdf", "one")
    if isBackup { try r.backUp("Documents/a.pdf") } else { r.copy() }
    #expect(r.scan().safe.count == 1)
    try FileManager.default.removeItem(atPath: r.d.home + (isBackup ? "" : "/Lonefile") + "/Documents/a.pdf")
    #expect(r.scan().safe.count == 0)
    r.isConnected = false
    #expect(r.scan().safe.count == 0)
  }

  /// The size is the same each time, and once the date too.
  @Test(arguments: ["copy", "original", "library"]) func aCopyIsComparedNotAssumed(_ what: String) throws {
    let r = Rig(), a = try r.s.write("Documents/a.pdf", "one")
    try r.s.write("Pictures/L.photoslibrary/originals/1.jpg"); try r.s.write("Pictures/L.photoslibrary/db")
    r.copy()
    #expect(r.scan().safe.count == 2)
    switch what {
    case "copy": try Data("BAD".utf8).write(to: URL(fileURLWithPath: r.d.home + "/Lonefile/Documents/a.pdf"))
    case "original": Self.swap(a, "TWO")
    default: try FileManager.default.removeItem(atPath: r.d.home + "/Lonefile/Pictures/L.photoslibrary/originals")
    }
    #expect(r.scan().safe.count == 1)
  }

  @Test func aPackageThatCannotBeReadWholeIsNotCopied() throws {
    let r = Rig()
    try r.s.write("VM/a.utm/config"); try r.s.write("VM/a.utm/Data/disk.img")
    chmod(r.s.home + "/VM/a.utm/Data", 0)
    let report = r.copy()
    #expect(!report.missed.isEmpty && r.scan().safe.count == 0)
  }

  @Test func aLinkOnTheDriveIsNotFollowed() throws {
    let r = Rig()
    try r.s.write("Documents/a.pdf", "one"); try r.d.write("Lonefile/x")
    try FileManager.default.createSymbolicLink(atPath: r.d.home + "/Lonefile/Documents", withDestinationPath: r.s.home + "/Documents")
    r.copy()
    #expect(r.scan().safe.count == 0)
  }

  /// Two reasons why a copy can be there without being found. Neither means that there's none.
  @Test(arguments: [true, false]) func notFoundIsOnlySaidAfterLookingEverywhere(_ isClosed: Bool) throws {
    let r = Rig(); r.isBackup = true
    try r.s.write("Work/index.js", "mine")
    if !isClosed { for i in 100..<160 { try r.d.write("z\(i)/index.js", "x\(i)") } }
    try r.backUp("Work/index.js", to: "zz/last/index.js")
    if isClosed { chmod(r.d.home + "/zz/last", 0) }
    let found = r.scan()
    #expect(found.onlyHere.count == 0 && found.cantTell.count + found.safe.count == 1, "\(found.rows.map(\.detail))")
  }

  @Test func aKeyAndItsOtherWorktreeAreCopiedTogether() throws {
    let r = Rig()
    try r.s.pushedRepo("app"); try r.s.commit("app", ".gitignore", ".env\n"); try r.s.markPushed("app")
    try r.s.git("app", "worktree", "add", "-q", r.s.home + "/app-two", "-b", "two")
    for f in ["app/.env", "app-two/.env", "app-two/new.txt", "Documents/z.pdf"] { try r.s.write(f, "same") }
    let report = r.copy()
    #expect(report.problem == nil && report.missed.isEmpty && r.scan().rows.isEmpty)
  }

  // MARK: Git

  /// A server someone made with git, and what this Mac knows about it.
  private func repo(_ s: Sandbox, remote: String?) throws {
    try s.write("repo/a", "a")
    try s.git("repo", "init", "-q", "-b", "main"); try s.git("repo", "add", "."); try s.git("repo", "commit", "-qm", "a")
    if let remote { try s.git("repo", "remote", "add", "origin", remote); try s.markPushed("repo") }
  }

  @Test(arguments: ["http://localhost:3000/me/x.git", "ssh://git@127.0.0.1/x.git", "[::1]:x.git"]) func aServerOnThisMacIsNoCopy(_ url: String) throws {
    let s = try Sandbox(); try repo(s, remote: url)
    #expect(s.scan("repo").safe.count == 0)
  }

  /// Also when the repo was cloned from somewhere else, so that its remote is in doubt for another reason too.
  @Test(arguments: [true, false]) func aPushToAFolderIsNoCopy(_ isClone: Bool) throws {
    let s = try Sandbox(); try s.pushedRepo("first")
    if isClone { try s.git("", "clone", "-q", s.home + "/first", s.home + "/repo"); try s.git("repo", "remote", "set-url", "origin", "https://example.invalid/y.git") } else { try s.pushedRepo() }
    try s.git("", "init", "-q", "--bare", s.home + "/local.git")
    try s.git("repo", "remote", "set-url", "--add", "--push", "origin", s.home + "/local.git")
    usleep(1_100_000)
    try s.commit("repo", "b.txt"); try s.git("repo", "push", "-q", "origin", "main")
    #expect(s.scan("repo").safe.count == 0)
  }

  /// Git keeps saying "pushed" when a remote gets another address, though the new one may be empty.
  @Test func aRemoteWithAnotherAddressIsDoubted() throws {
    let s = try Sandbox(); try repo(s, remote: nil)
    try s.git("", "clone", "-q", s.home + "/repo", s.home + "/new"); try s.git("new", "remote", "set-url", "origin", "git@example.invalid:me/new.git")
    let r = s.scan("new")
    #expect(r.safe.count == 0 && r.rows.count == 1 && r.rows[0].verdict == .cantTell && r.rows[0].command?.hasSuffix("fetch 'origin'") == true, "\(r.rows.map { [$0.detail, $0.command ?? ""] })")
  }

  @Test func anEditIsNoticedWhateverTheRepoIsSetTo() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", "f", "one"); try s.markPushed("repo")
    usleep(1_200_000)
    try s.git("repo", "config", "core.trustctime", "false"); try s.git("repo", "update-index", "--refresh")
    Self.swap(s.home + "/repo/f", "TWO")
    #expect(s.scan("repo").row("repo/f") != nil)
  }

  /// Git keeps what the filter lets through, which can be less than what's in the file.
  @Test func filesChangedByAFilterAreDoubted() throws {
    let s = try Sandbox(); try s.pushedRepo()
    try s.git("repo", "config", "filter.strip.clean", "sed s/SECRET//")
    try s.write("repo/.gitattributes", "*.ipynb filter=strip\n"); try s.write("repo/a.ipynb", "code SECRET results\n")
    try s.git("repo", "add", "."); try s.git("repo", "commit", "-qm", "x"); try s.markPushed("repo")
    #expect(s.scan("repo").row("repo/a.ipynb")?.verdict == .cantTell)
  }

  @Test func aBrokenRepoInsideAnotherIsNotTheOther() throws {
    let s = try Sandbox(); try s.write("repo/in/x", "one"); try repo(s, remote: "https://example.invalid/x.git")
    try FileManager.default.createDirectory(atPath: s.home + "/repo/in/.git", withIntermediateDirectories: true)
    let r = s.scan("repo")
    #expect(r.safe.count == 1 && r.onlyHere.count == 0 && r.cantTell.count > 0, "\(r.safe) \(r.cantTell) \(r.rows.map { [$0.path, $0.detail] })")
  }

  /// In a cloud folder, but the commits are in another folder that isn't.
  @Test func aBorrowedHistoryIsNotInTheCloud() throws {
    struct Yes: CloudStatusReading { func read(_ p: String) -> CloudStatus { .item(uploaded: true) } }
    let s = try Sandbox(); try repo(s, remote: nil); try s.write("Cloud/x")
    try s.git("", "clone", "-q", "--shared", s.home + "/repo", s.home + "/Cloud/app")
    var o = ScanOptions(roots: [s.home + "/Cloud"], home: s.home)
    (o.cloudRoots, o.cloudStatus, o.backupTools) = ([CloudRoot(path: s.home + "/Cloud", source: .iCloud, trusted: true)], Yes(), [])
    #expect(Scanner.scan(o).rows.contains { $0.isRepo && $0.verdict == .cantTell })
  }

  @Test func newestWorkIsListedBesideAnOlderCopy() throws {
    // An edit after the copy, and a commit on no branch.
    let a = Rig(); try a.s.pushedRepo(); try a.s.commit("repo", "a.swift", "one"); a.copy(); try a.s.write("repo/a.swift", "two, newer")
    #expect(a.scan().rows.contains { $0.kind == .uncommitted })
    let b = Rig(); try repo(b.s, remote: nil); b.copy(); try b.s.git("repo", "checkout", "-q", "--detach"); try b.s.commit("repo", "b")
    #expect(b.scan().rows.contains { $0.isRepo && $0.impact != .low })
  }

  @Test func branchesAreListedWithoutACurrentCommit() throws {
    let s = try Sandbox(); try s.pushedRepo()
    try s.git("repo", "checkout", "-qb", "feature"); try s.commit("repo", "f"); try s.git("repo", "checkout", "-q", "--orphan", "site")
    #expect(s.scan("repo").rows.contains { $0.kind == .unpushedCommits })
  }

  @Test func aPushedPackageIsSafe() throws {
    let s = try Sandbox(); try s.write("repo/Foo.framework/Foo", "bin"); try repo(s, remote: "https://example.invalid/x.git")
    #expect(s.scan("repo").rows.isEmpty)
    try s.write("repo/Foo.framework/Foo", "edited")
    #expect(s.scan("repo").onlyHere.count == 1)
  }

  // MARK: Security

  @Test func aCraftedFilterNameDoesNotRun() throws {
    let s = try Sandbox(), mark = s.home + "/RAN"; try s.pushedRepo()
    chmod(try s.write("evil.sh", "#!/bin/sh\ntouch '\(mark)'\ncat\n"), 0o755)
    try s.write("repo/.git/info/attributes", "* filter=x=y\n")
    let config = s.home + "/repo/.git/config"
    try s.write("repo/.git/config", String(contentsOfFile: config, encoding: .utf8) + "[filter \"x=y\"]\n\tclean = \(s.home)/evil.sh\n")
    try s.write("repo/pushed.txt", "y")
    #expect(s.scan("repo").safe.count == 0)
    #expect(!FileManager.default.fileExists(atPath: mark))
  }

  // MARK: Scan and list

  /// It became part of a repo, which has a row of its own. That isn't a copy.
  @Test(arguments: [true, false]) func movingIntoARepoIsNoCopy(_ isAlone: Bool) throws {
    let r = Rig(), a = try r.s.write("proj/a.py", "code")
    if !isAlone { try r.s.pushedRepo("proj"); try r.s.write("proj/b.py") }
    let before = r.scan(), row = try #require(before.rows.first)
    #expect((row.path == a) == isAlone)
    if isAlone { try r.s.git("proj", "init", "-q", "-b", "main") } else { try r.s.git("proj", "add", "."); try r.s.git("proj", "commit", "-qm", "not pushed") }
    let after = Scanner.recheck(row, in: before, options: r.options)
    #expect(Scanner.outcome(of: row, before: before, after: after) != .hasCopy)
    let full = r.scan()
    #expect(Set(after.rows.map(\.id)) == Set(full.rows.map(\.id)) && after.rows.map(\.count) == full.rows.map(\.count), "\(after.rows.map(\.id))")
  }

  @Test func everyRowHasItsOwnID() throws {
    let s = try Sandbox()
    for i in 1...3 { setxattr(try s.write("Documents/web\(i).pdf"), "com.apple.metadata:kMDItemWhereFroms", "x", 1, 0, 0) }
    for i in 1...10 { try s.write("Documents/own\(i).pdf") }
    let ids = s.scan().rows.map(\.id)
    #expect(ids.count == 2 && Set(ids).count == 2)
  }

  @Test func whatIsPersonalInHiddenFolders() throws {
    let s = try Sandbox()
    try s.write(".appstoreconnect/private_keys/AuthKey_A.p8"); try s.write(".dotfiles/zshrc"); try s.write(".vim/plugged/x/a")
    for n in [".dotfiles", ".vim/plugged/x"] { try s.git(n, "init", "-q", "-b", "main"); try s.git(n, "add", "."); try s.git(n, "commit", "-qm", "a") }
    let rows = s.scan().rows
    func impact(_ rel: String) -> Impact? { rows.first { $0.path.hasPrefix(s.home + "/" + rel) }?.impact }
    #expect(impact(".appstoreconnect") == .high && impact(".dotfiles") != .low && impact(".vim") == .low, "\(rows.map { [$0.path, $0.why] })")
  }

  /// A scan of one folder must not read like an answer about the whole Mac.
  @Test func aReportSaysWhatWasScanned() throws {
    let s = try Sandbox(); try s.write("Work/a.pdf"); try s.write("Other/b.pdf")
    #expect(s.scan("Work").html(dismissed: []).contains("~/Work") && s.scan("Work").html(dismissed: []).contains("not the whole Mac"))
    #expect(!s.scan().html(dismissed: []).contains("not the whole Mac"))
  }
}
