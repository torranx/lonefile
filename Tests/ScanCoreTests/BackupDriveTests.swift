import Darwin
import Foundation
import Synchronization
import Testing
@testable import ScanCore

/// A second folder stands in for the drive. Real drives are tested in RealPlacesTests.
@Suite struct BackupDriveTests {
  final class Setup {
    let mac = try! Sandbox(), drive = try! Sandbox(), compared = Comparisons()
    var isConnected = true
    var place: CopyPlace { CopyPlace(name: "LaCie", path: drive.home, volume: "TEST", mount: drive.home) }
    /// Where a clone keeps a file.
    func clone(_ rel: String) -> String { String(mac.home.dropFirst()) + "/" + rel }

    /// Copies with the original's date, as backup tools do.
    func back(up rel: String, to: String? = nil) throws {
      let to = drive.home + "/" + (to ?? clone(rel))
      try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      try #require(run("/usr/bin/ditto", [mac.home + "/" + rel, to], timeout: 20)?.status == 0)
    }
    func options(quick: Bool = false) -> ScanOptions {
      var o = ScanOptions(roots: [mac.home], home: mac.home)
      let now = isConnected ? drive.home : nil
      (o.cloudRoots, o.backupTools, o.cloudStatus, o.backups) = ([], [], FakeCloud(), [place])
      (o.compared, o.whereIs, o.trustsPlaces, o.isQuick) = (compared, { _ in now }, true, quick)
      return o
    }
    func scan() -> ScanResult { Scanner.scan(options()) }
    /// What the drive says about each file, by its name.
    func answers(_ change: (inout ScanOptions) -> Void = { _ in }) -> [String: Claim] {
      var o = options(), out: [String: Claim] = [:]
      change(&o)
      let found = walk(roots: [mac.home], classifier: Classifier(home: mac.home), cloudRoots: [])
      let d = BackupDrive(place, options: o, clouds: [], roots: [mac.home], home: mac.home)
      for (f, c) in zip(found.files, d.claims(for: found.files, repos: [], report: { _ in }, stop: { false })) { out[(f.path as NSString).lastPathComponent] = c }
      return out
    }
  }
  /// Changes the contents but keeps the size and the date.
  private func swap(_ path: String, _ text: String) throws {
    var st = stat()
    lstat(path, &st)
    let f = open(path, O_WRONLY)
    try #require(f >= 0 && write(f, text, text.utf8.count) == text.utf8.count)
    close(f)
    var times = [st.st_atimespec, st.st_mtimespec]
    utimensat(AT_FDCWD, path, &times, 0)
  }

  @Test func copiesAreFoundWhereverTheyAre() throws {
    let s = Setup()
    for (name, to) in [("clone.txt", nil), ("home.txt", "me/Papers/home.txt"), ("byhand.txt", "Old stuff/2019/byhand.txt")] {
      try s.mac.write("Papers/" + name, "same " + name)
      try s.back(up: "Papers/" + name, to: to)
    }
    try s.mac.write("Papers/new.txt"); try s.mac.write("Papers/renamed.txt", "moved"); try s.back(up: "Papers/renamed.txt", to: "other name.txt")
    try s.mac.write("Papers/older.txt", "a longer text"); try s.drive.write(s.clone("Papers/older.txt"), "short")
    let a = s.answers()
    for name in ["clone.txt", "home.txt", "byhand.txt"] { #expect(a[name]?.kind == .confirmed, "\(name): \(String(describing: a[name]))") }
    #expect(a["new.txt"]?.reason == "Not found on LaCie" && a["renamed.txt"]?.kind == Claim.Kind.none)
    #expect(a["older.txt"] == Claim(.none, .drive, "The version on LaCie is different"))
    let r = s.scan()
    #expect(r.safe.count == 3 && r.onlyHere.count == 3 && r.services.contains { $0.source == .drive && $0.title == "LaCie" })
  }

  /// Big files are also recognised under another name. And "dev" is only macOS's own folder when macOS is on the drive.
  @Test func renamedCopiesAndFoldersNamedLikeMacOS() throws {
    let s = Setup(), film = String(repeating: "film ", count: 20_000)
    try s.mac.write("Movies/Lisbon.mov", film); try s.back(up: "Movies/Lisbon.mov", to: "2019/clip 1.mov")
    try s.mac.write("Movies/Porto.mov", film.uppercased())
    try s.mac.write("dev/notes.txt"); try s.back(up: "dev/notes.txt", to: "dev/notes.txt")
    let a = s.answers()
    #expect(a["Lisbon.mov"]?.kind == .confirmed && a["Porto.mov"]?.kind == Claim.Kind.none && a["notes.txt"]?.kind == .confirmed, "\(a)")
  }

  /// The right one is found among many with the same name and size, also when it was copied somewhere else.
  @Test func commonNamesAreMatchedByFolder() throws {
    let s = Setup()
    for i in 100..<400 { try s.mac.write("Sites/site\(i)/index.js", "site \(i)"); try s.back(up: "Sites/site\(i)/index.js", to: "Old/site\(i)/index.js") }
    try s.mac.write("Sites/site500/index.js", "site 500")
    let r = s.scan()
    #expect(r.safe.count == 300 && r.onlyHere.count == 1 && r.row("Sites/site500/index.js") != nil, "\(r.safe) \(r.onlyHere)")
  }

  /// Everything here looks like a copy by name, size and date, and isn't one.
  @Test func lookalikesDontCount() throws {
    let s = Setup()
    for n in ["swapped.txt", "elsewhere.txt", "binned.txt", "linked.txt", "fork.txt", "history.txt"] { try s.mac.write("Work/" + n, "real contents"); try s.back(up: "Work/" + n) }
    // Old contents with a new date, as rsync --size-only leaves them.
    try swap(s.drive.home + "/" + s.clone("Work/swapped.txt"), "OLD! contents")
    try s.back(up: "Work/swapped.txt", to: "x/other/swapped2.txt")
    func move(_ rel: String, _ to: String) throws {
      try FileManager.default.createDirectory(atPath: ((s.drive.home + "/" + to) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      try FileManager.default.moveItem(atPath: s.drive.home + "/" + s.clone(rel), toPath: s.drive.home + "/" + to)
    }
    try move("Work/binned.txt", ".Trashes/501/binned.txt")
    try move("Work/history.txt", "_CCC SafetyNet/2026-01-01/history.txt")
    // A link on a clone leads back to the original.
    try move("Work/linked.txt", "gone")
    try FileManager.default.createSymbolicLink(atPath: s.drive.home + "/" + s.clone("Work/linked.txt"), withDestinationPath: s.mac.home + "/Work/linked.txt")
    try s.mac.write("Moved/inside.txt"); try FileManager.default.createSymbolicLink(atPath: s.drive.home + "/" + s.clone("Moved"), withDestinationPath: s.mac.home + "/Moved")
    // Old kinds of files keep their contents in a second part.
    setxattr(s.mac.home + "/Work/fork.txt", "com.apple.ResourceFork", [1, 2, 3] as [UInt8], 3, 0, 0)
    for quick in [false, true] {
      let a = s.answers { $0.isQuick = quick }
      #expect(a["elsewhere.txt"]?.kind == .confirmed)
      for n in ["swapped.txt", "binned.txt", "linked.txt", "inside.txt", "fork.txt", "history.txt"] { #expect(a[n]?.kind == (quick ? .unknown : Claim.Kind.none), "\(n), quick \(quick): \(String(describing: a[n]))") }
    }
  }

  @Test func changesAfterComparingAreNoticed() throws {
    let s = Setup(), names = ["mine.txt", "theirs.txt", "tagged.txt", "same.txt"]
    for n in names { try s.mac.write(n, "version 1"); try s.back(up: n) }
    #expect(names.allSatisfy { s.answers()[$0]?.kind == .confirmed })
    try swap(s.mac.home + "/mine.txt", "VERSION 2")
    try swap(s.drive.home + "/" + s.clone("theirs.txt"), "VERSION 0")
    setxattr(s.mac.home + "/tagged.txt", "tag", "red", 3, 0, 0)

    // Away: only what's certain to be unchanged still counts.
    s.isConnected = false
    var a = s.answers()
    #expect(a["same.txt"]?.kind == .inferred && a["tagged.txt"]?.kind == .inferred && a["theirs.txt"]?.kind == .inferred)
    #expect(a["mine.txt"] == Claim(.unknown, .drive, "Connect LaCie to check it"))
    s.isConnected = true
    a = s.answers()
    #expect(a["same.txt"]?.kind == .confirmed && a["tagged.txt"]?.kind == .confirmed)
    #expect(a["mine.txt"]?.kind == Claim.Kind.none && a["theirs.txt"]?.kind == Claim.Kind.none, "\(a)")
  }

  @Test func eachVersionIsReadOnce() throws {
    let s = Setup()
    try s.mac.write("a.txt", "contents"); try s.back(up: "a.txt", to: "by hand/a.txt")
    func bytesRead(_ quick: Bool = false) -> Int64 {
      let most = Mutex<Int64>(0)
      var o = s.options(quick: quick)
      o.progress = { if case .comparing(_, let of, _) = $0 { most.withLock { $0 = max($0, of) } } }
      let r = Scanner.scan(o)
      #expect(r.safe.count == 1, "\(r.rows)")
      return most.withLock { $0 }
    }
    #expect(bytesRead() == 8)
    #expect(bytesRead() == 0 && bytesRead(true) == 0)
  }

  @Test func theListIsKeptPrivate() throws {
    let s = Setup(), file = URL(fileURLWithPath: s.mac.home + "/../list-\(UUID().uuidString).json").standardized
    defer { try? FileManager.default.removeItem(at: file) }
    try s.mac.write("a.txt", "contents"); try s.mac.write("b.txt"); try s.back(up: "a.txt"); try s.back(up: "b.txt")
    var o = s.options()
    o.compared = Comparisons(file)
    #expect(Scanner.scan(o).safe.count == 2)
    var st = stat()
    #expect(lstat(file.path, &st) == 0 && st.st_mode & 0o777 == 0o600)
    // Read back from disk, with the drive away.
    (o.compared, o.whereIs) = (Comparisons(file), { _ in nil })
    let r = Scanner.scan(o)
    #expect(r.safe.count == 2 && r.services.first { $0.source == .drive }?.isAway == true)
    // What's gone isn't remembered for ever.
    try FileManager.default.removeItem(atPath: s.mac.home + "/b.txt")
    (o.compared, o.whereIs) = (Comparisons(file), s.options().whereIs)
    _ = Scanner.scan(o)
    #expect(try !String(contentsOf: file, encoding: .utf8).contains("b.txt"))
    Comparisons(file).delete()
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  /// Someone deletes the list while a scan is still comparing.
  @Test func aDeletedListIsNotWrittenAgain() throws {
    let s = Setup(), file = URL(fileURLWithPath: s.drive.home + "/list/compared.json")
    try s.mac.write("a.txt"); try s.back(up: "a.txt")
    var o = s.options()
    o.compared = Comparisons(file)
    o.compared.delete()
    #expect(Scanner.scan(o).safe.count == 1)
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  /// ExFAT and FAT drives don't record when a file was changed, so remembering isn't enough there.
  @Test func drivesThatHideChangesAreComparedAgain() throws {
    let s = Setup(), read = Mutex<Int64>(0)
    try s.mac.write("a.txt", "one"); try s.back(up: "a.txt")
    func scan(_ shows: Bool) -> (safe: Int, bytes: Int64) {
      var o = s.options()
      (o.showsChanges, o.progress) = (shows, { if case .comparing(_, let of, _) = $0 { read.withLock { $0 = max($0, of) } } })
      read.withLock { $0 = 0 }
      return (Scanner.scan(o).safe.count, read.withLock { $0 })
    }
    #expect(scan(true) == (1, 3) && scan(true) == (1, 0) && scan(false) == (1, 3))
  }

  @Test func aDriveThatCannotBeReadSaysSo() throws {
    let s = Setup(); try s.mac.write("a.txt"); try s.back(up: "a.txt")
    chmod(s.drive.home, 0)
    let r = s.scan()
    #expect(r.safe.count == 0 && r.services.first { $0.source == .drive }?.isStuck == true)
  }

  @Test func packagesNeedEveryPart() throws {
    let s = Setup()
    for n in ["Whole", "Short", "Swapped"] {
      for f in ["Info.plist", "Data/1.jpg", "Data/2.jpg", "Data/.DS_Store"] { try s.mac.write("\(n).photoslibrary/\(f)", "\(f) of \(n)") }
      try FileManager.default.createSymbolicLink(atPath: s.mac.home + "/\(n).photoslibrary/link", withDestinationPath: "Data")
      try s.back(up: "\(n).photoslibrary", to: "Pictures backup/\(n).photoslibrary")
    }
    let there = s.drive.home + "/Pictures backup/"
    try FileManager.default.removeItem(atPath: there + "Whole.photoslibrary/Data/.DS_Store")
    try FileManager.default.removeItem(atPath: there + "Short.photoslibrary/Data/2.jpg")
    try swap(there + "Swapped.photoslibrary/Data/2.jpg", "Data/2.jpg of SWAPPED")
    func check(_ whole: Claim.Kind, _ rest: Claim.Kind) {
      let a = s.answers()
      #expect(a["Whole.photoslibrary"]?.kind == whole && a["Short.photoslibrary"]?.kind == rest && a["Swapped.photoslibrary"]?.kind == rest, "\(a)")
    }
    check(.confirmed, .none)
    s.isConnected = false
    check(.inferred, .unknown)
    try s.mac.write("Whole.photoslibrary/Data/3.jpg")
    check(.unknown, .unknown)
  }

  @Test func doubtIsNeverSafe() throws {
    let s = Setup()
    for n in ["Locked/a.txt", "Closed folder/b.txt", "c.txt"] { try s.mac.write(n, "text"); try s.back(up: n) }
    try s.mac.write("d.txt", "not there")
    chmod(s.drive.home + "/" + s.clone("Locked/a.txt"), 0)
    chmod(s.drive.home + "/" + s.clone("Closed folder"), 0)
    defer { chmod(s.drive.home + "/" + s.clone("Closed folder"), 0o755) }
    var a = s.answers()
    #expect(a["a.txt"]?.kind == .unknown && a["b.txt"]?.kind == .unknown && a["c.txt"]?.kind == .confirmed && a["d.txt"]?.kind == Claim.Kind.none, "\(a)")

    // Pulled out while it's being looked through: "not found" then means nothing.
    let asked = Atomic<Int>(0), root = s.drive.home
    a = s.answers { $0.whereIs = { _ in asked.add(1, ordering: .relaxed).oldValue == 0 ? root : nil } }
    #expect(a["d.txt"] == Claim(.unknown, .drive, "LaCie was disconnected during the scan"))
  }

  @Test func historyOnTheDriveCounts() throws {
    let s = Setup()
    try s.mac.pushedRepo("app"); try s.mac.commit("app", "work.txt")
    #expect(s.scan().rows.contains { $0.kind == .unpushedCommits })
    try s.back(up: "app", to: "Projects/app")
    #expect(!s.scan().rows.contains { $0.isRepo })
    s.isConnected = false
    #expect(!s.scan().rows.contains { $0.isRepo })
    s.isConnected = true
    try s.mac.commit("app", "later.txt")
    #expect(s.scan().rows.first { $0.kind == .unpushedCommits }?.verdict == .onlyHere)
    s.isConnected = false
    #expect(s.scan().rows.first { $0.kind == .unpushedCommits }?.verdict == .cantTell)
  }

  @Test func toolsCanBeSetAside() throws {
    let s = Setup()
    try s.mac.write("a.txt")
    var o = s.options()
    o.backups = []
    o.backupTools = detectBackupTools(apps: ["IDrive.app", "SuperDuper!.app", "Notes.app"])
    #expect(o.backupTools!.map(\.source) == [.iDrive, .superDuper])
    #expect(Scanner.scan(o).cantTell.count == 1)
    o.ignored = [.iDrive]
    #expect(Scanner.scan(o).cantTell.count == 1)  // SuperDuper! may still have it
    o.backups = [s.place]
    let r = Scanner.scan(o)
    #expect(r.onlyHere.count == 1 && r.cantTell.count == 0 && r.services.first { $0.source == .iDrive }?.isIgnored == true && r.services.first { $0.source == .superDuper }?.isOn == false)
  }

  @Test func appsAndPlainCloudFoldersAreRecognised() throws {
    let s = try Sandbox()
    try s.write("Apps/IDrive/IDrive.app/x"); try s.write("Apps/MEGAsync.app/x"); try s.write("Apps/Folder/notes.txt")
    #expect(installedApps(in: [s.home + "/Apps", s.home + "/none"]) == ["IDrive.app", "MEGAsync.app"])
    try s.write("MEGA/a.txt"); try s.write("Nextcloud/b.txt")
    let roots = CloudRoot.find(home: s.home, status: FakeCloud(), apps: ["MEGAsync.app"])
    #expect(roots.map(\.source) == [.mega] && !roots[0].trusted)
    let r = s.scan(roots: roots)
    #expect(r.row("MEGA/a.txt")?.verdict == .cantTell && r.row("Nextcloud/b.txt")?.verdict == .onlyHere)
  }

  /// Older Mac drives (HFS+) keep dates in whole seconds, so an edit in the same second as the comparison looks like no edit.
  @Test func aComparisonRightAfterAnEditDoesNotCount() {
    var st = stat()
    (st.st_size, st.st_mtimespec.tv_sec, st.st_ctimespec.tv_sec) = (5, 1000, 1000)
    func isStill(comparedAt t: Double) -> Bool { Compared(file: Fingerprint(st), number: 1, edits: 0, to: "", copy: Fingerprint(st), date: Date(timeIntervalSince1970: t)).isStill("/", st) }
    #expect(!isStill(comparedAt: 1000.4) && !isStill(comparedAt: 1001.9) && isStill(comparedAt: 1002))
    st.st_ctimespec.tv_nsec = 1
    #expect(isStill(comparedAt: 1000.4))
  }
}
