import Foundation
import Testing
@testable import ScanCore

/// Real backups are tested with the app itself, because a terminal can't read them. See experiments/time-machine.
@Suite struct TimeMachineTests {
  /// A home folder, and folders standing in for a backup of it and the snapshot that backup was made from.
  private struct Fake {
    let s: Sandbox, backup: Sandbox, snapshot: Sandbox
    var tm: TimeMachine
    init(backup hasBackup: Bool = true, snapshot hasSnapshot: Bool = false) throws {
      (s, backup, snapshot) = (try Sandbox(), try Sandbox(), try Sandbox())
      tm = TimeMachine(state: .init(source: .timeMachine, isOn: true, note: "Test"))
      tm.volumes = ["/": "MAC"]
      tm.leftOut = LeftOut(always: [])
      tm.home = s.home
      let soon = Date().addingTimeInterval(60)
      if hasBackup { tm.copies.append(.init(kind: .backup, drive: "D", root: backup.home, volume: "MAC", finished: soon, history: [.init(started: soon, finished: soon.addingTimeInterval(60), highest: .max)])) }
      if hasSnapshot { tm.copies.append(.init(kind: .snapshot, drive: "D", root: snapshot.home, volume: "MAC", finished: soon)) }
    }
    /// Like a backup: another file with the same contents and dates.
    func backUp(_ rel: String, to other: Sandbox? = nil) throws {
      let to = (other ?? backup).home + s.home + "/" + rel
      try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      _ = run("/bin/cp", ["-pR", s.home + "/" + rel, to], timeout: 20)
      let inside = FileManager.default.enumerator(atPath: to)?.map { to + "/" + ($0 as! String) } ?? []
      for f in [to] + inside { written(f, Date().addingTimeInterval(90)) }
    }
    /// Sets when a copy's contents were written, which is what "last opened" means in a backup.
    func written(_ path: String, _ d: Date) {
      var st = stat(); lstat(path, &st)
      if st.st_mode & S_IFMT != S_IFREG { return }
      let t = [timespec(tv_sec: Int(d.timeIntervalSince1970), tv_nsec: 0), st.st_mtimespec]
      _ = utimensat(AT_FDCWD, path, t, 0)
    }
    /// Like a snapshot: the very same file.
    func freeze(_ rel: String) throws {
      let to = snapshot.home + s.home + "/" + rel
      try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      try FileManager.default.linkItem(atPath: s.home + "/" + rel, toPath: to)
    }
    func scan() -> ScanResult {
      var o = ScanOptions(roots: [s.home], home: s.home)
      (o.cloudStatus, o.cloudRoots, o.backupTools, o.ignored, o.timeMachine) = (FakeCloud(), [], [], [.iCloudPhotos], tm)
      return Scanner.scan(o)
    }
    func age(_ rel: String, days: Double = 400) throws {
      try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: s.home + "/" + rel)
    }
  }
  private func reason(_ r: Row?) -> String { r?.claims.first { $0.source == .timeMachine }?.reason ?? "" }

  @Test func aFileInTheBackupIsSafe() throws {
    let f = try Fake(); try f.s.write("a.txt"); try f.backUp("a.txt")
    let r = f.scan()
    #expect(r.safe.count == 1 && r.rows.isEmpty)
    #expect(r.services.contains { $0.source == .timeMachine && $0.isOn })
  }

  /// The folder was a link when it was backed up. Following that link would lead back to this Mac and find the file itself.
  @Test(arguments: [true, false]) func linksInTheBackupArentFollowed(_ isBackup: Bool) throws {
    let f = try Fake(backup: isBackup, snapshot: !isBackup), old = isBackup ? f.backup : f.snapshot
    try f.s.write("Real/a.txt"); try f.s.write("Real/Trip.photoslibrary/1.jpg")
    try f.s.pushedRepo("Real/app"); try f.s.commit("Real/app", "work.txt")
    try FileManager.default.createDirectory(atPath: old.home + f.s.home, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: old.home + f.s.home + "/Real", withDestinationPath: f.s.home + "/Real")
    let r = f.scan()
    #expect(r.safe.count == 1 && r.rows.allSatisfy { $0.verdict == .onlyHere }, "\(r.safe) \(r.rows.map { [$0.path, $0.detail, $0.verdict.rawValue] })")  // only the pushed file
    #expect(r.rows.contains { $0.kind == .unpushedCommits })
  }

  @Test func newAndChangedFilesAreOnlyHere() throws {
    let f = try Fake()
    for n in ["bigger.txt", "same-size.txt", "older.txt"] { try f.s.write(n, "one"); try f.age(n); try f.backUp(n) }
    try f.s.write("bigger.txt", "one more"); try f.s.write("same-size.txt", "two"); try f.s.write("older.txt", "two"); try f.age("older.txt", days: 900); try f.s.write("new.txt")
    let r = f.scan()
    #expect(r.safe.count == 0 && r.onlyHere.count == 4)
    var tm = f.tm; tm.copies[0].history = []
    for n in ["bigger.txt", "same-size.txt", "older.txt", "new.txt"] {
      let c = try #require(claim(f.s.home + "/" + n, tm))
      #expect(c.kind == .none && c.reason.contains(n == "new.txt" ? "New, moved or renamed" : "An older version is in the backup"))
    }
  }

  private func claim(_ path: String, _ tm: TimeMachine) -> Claim? {
    var st = stat(); lstat(path, &st)
    return tm.claim(for: .init(path: path, dir: 0, repo: -1, cloud: -1, size: 0, modified: Date(), length: st.st_size, stamp: nanoseconds(st)), inCloud: false)
  }

  /// Time Machine keeps the old contents when only the contents changed (tested on macOS 27).
  @Test func anEditThatKeptTheSizeAndDateIsNeverSafe() throws {
    var f = try Fake(); try f.s.write("a.txt", "one"); try f.age("a.txt"); try f.backUp("a.txt")
    #expect(f.scan().safe.count == 1)
    let copy = f.backup.home + f.s.home + "/a.txt", now = Date()
    var st = stat(); lstat(copy, &st)
    let id = UInt64(st.st_ino)
    func run(_ from: Double, _ to: Double, _ highest: UInt64) -> TimeMachine.Run { .init(started: now.addingTimeInterval(from * 60), finished: now.addingTimeInterval(to * 60), highest: highest) }
    func verdict() -> Verdict { let r = f.scan(); return r.safe.count == 1 ? .safe : r.rows[0].verdict }
    // It last changed after it was copied, in the only backup or in one that later backups kept the copy from.
    f.written(copy, now.addingTimeInterval(-55 * 60))
    f.tm.copies[0].history = [run(-60, -50, id + 5)]; #expect(verdict() == .cantTell)
    f.tm.copies[0].history = [run(-60, -50, id + 5), run(10, 20, .max)]; #expect(verdict() == .cantTell)
    // The backup that copied it was deleted, so a later one is the first on the list.
    f.tm.copies[0].history = [run(10, 20, .max)]; #expect(verdict() == .cantTell)
    // A later backup copied it again.
    f.written(copy, now.addingTimeInterval(15 * 60))
    f.tm.copies[0].history = [run(-60, -50, id - 1), run(10, 20, .max)]; #expect(verdict() == .safe)
    // The date can't be right if the file's number is from an earlier backup, or if there's no list.
    f.tm.copies[0].history = [run(-60, -50, id + 5), run(10, 20, .max)]; #expect(verdict() == .cantTell)
    f.tm.copies[0].history = []; #expect(verdict() == .cantTell)
  }

  @Test func whenACopyWasWritten() {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ m: Double) -> Date { t.addingTimeInterval(m * 60) }
    func from(_ written: Double, _ id: UInt64, _ h: [TimeMachine.Run], modified: Double = -9_999) -> Double? {
      var st = stat(); st.st_ino = id
      (st.st_atimespec.tv_sec, st.st_mtimespec.tv_sec) = (Int(at(written).timeIntervalSince1970), Int(at(modified).timeIntervalSince1970))
      return TimeMachine.copiedFrom(st, h).map { $0.timeIntervalSince(t) / 60 }
    }
    let h: [TimeMachine.Run] = [.init(started: at(0), finished: at(300), highest: 100), .init(started: at(1440), finished: at(1442), highest: 200), .init(started: at(2880), finished: at(2900), highest: 300)]
    #expect(from(200, 50, h) == 0 && from(1441, 150, h) == 1440)
    #expect(from(1500, 250, h) == 1480)  // by a deleted backup: no later than the longest one would have started
    #expect(from(1445, 250, h) == 1440)  // but after the one before it
    #expect(from(-60, 50, h) == -1500)  // before the list starts, a day
    #expect(from(1500, 150, h) == nil && from(200, 400, h) == nil && from(200, 50, []) == nil)
    #expect(from(200, 50, h, modified: 200) == nil)
  }

  @Test func theSnapshotShowsWhetherContentsChanged() throws {
    let f = try Fake(snapshot: true); let path = try f.s.write("a.txt", "one"); try f.backUp("a.txt"); try f.freeze("a.txt")
    let before = try #require(TimeMachine.edits(path))
    _ = run("/bin/chmod", ["600", path], timeout: 5); _ = run("/usr/bin/xattr", ["-w", "test", "x", path], timeout: 5); try f.age("a.txt")
    #expect(TimeMachine.edits(path) == before)
    let h = try #require(FileHandle(forUpdatingAtPath: path)); try h.write(contentsOf: Data("two".utf8)); try h.close(); try f.age("a.txt")
    #expect(TimeMachine.edits(path) != before)
  }

  /// The snapshot has everything on the disk, including what the backup skipped.
  @Test func theSnapshotNeverSpeaksForAConnectedDrive() throws {
    let f = try Fake(snapshot: true); try f.s.write("skipped.txt"); try f.freeze("skipped.txt"); try f.s.write("ok.txt"); try f.backUp("ok.txt")
    let r = f.scan()
    #expect(r.safe.count == 1 && r.row("skipped.txt")?.verdict == .onlyHere)
  }

  @Test func withoutTheDriveOnlyUnchangedFilesAreSafe() throws {
    let f = try Fake(backup: false, snapshot: true)
    for n in ["same.txt", "copied.txt", "old-date.txt"] { try f.s.write(n) }
    try f.age("old-date.txt")
    for n in ["same.txt", "old-date.txt"] { try f.freeze(n) }
    try f.backUp("copied.txt", to: f.snapshot)  // the same size and date, but another file
    try f.s.write("new.txt")
    let r = f.scan()
    #expect(r.safe.count == 1)
    #expect(r.row("copied.txt")?.verdict == .cantTell && r.row("old-date.txt")?.verdict == .cantTell && r.row("new.txt")?.verdict == .onlyHere)
    #expect(try #require(claim(f.s.home + "/same.txt", f.tm)).kind == .inferred)
  }

  @Test func withoutTheDriveLeftOutFilesAreNotSafe() throws {
    var f = try Fake(backup: false, snapshot: true)
    for n in ["listed/a.txt", "marked/a.txt", "Library/Caches/a.txt", "Library/Mobile Documents/a.txt", "ok/a.txt"] { try f.s.write(n); try f.freeze(n) }
    f.tm.leftOut = LeftOut([["SkipPaths": [f.s.home + "/LISTED/"]]], always: [])
    let mark = "com.apple.metadata:com_apple_backup_excludeItem"
    #expect(run("/usr/bin/xattr", ["-w", mark, "com.apple.backupd", f.snapshot.home + f.s.home + "/marked"], timeout: 5)?.status == 0)
    #expect(try #require(claim(f.s.home + "/listed/a.txt", f.tm)).kind == .none)
    #expect(try #require(claim(f.s.home + "/marked/a.txt", f.tm)).kind == .none)
    #expect(try #require(claim(f.s.home + "/Library/Caches/a.txt", f.tm)).kind == .unknown)
    #expect(try #require(claim(f.s.home + "/Library/Mobile Documents/a.txt", f.tm)).kind == .unknown)
    #expect(try #require(claim(f.s.home + "/ok/a.txt", f.tm)).kind == .inferred)
  }

  @Test func doubtIsNeverSafe() throws {
    let f = try Fake(); let path = try f.s.write("a.txt"); try f.backUp("a.txt")
    var t = f.tm; t.problem = "Needs access"
    #expect(claim(path, t)?.kind == .unknown)
    t = f.tm; t.volumes = [:]
    #expect(claim(path, t)?.kind == .unknown)
    t = f.tm; t.copies[0].root = "/nowhere"  // unplugged halfway through
    #expect(claim(path, t)?.kind == .unknown)
    t = f.tm; t.copies[0].volume = "OTHER"
    #expect(claim(path, t)?.kind == Claim.Kind.none)
    t = f.tm; t.copies[0].isOnThisMac = true
    #expect(claim(path, t)?.kind == Claim.Kind.none)
    t = f.tm; t.copies = []
    #expect(claim(path, t)?.kind == Claim.Kind.none)
    t = f.tm; t.state.isOn = false
    #expect(claim(path, t) == nil)
    _ = run("/bin/chmod", ["000", (f.backup.home + path as NSString).deletingLastPathComponent], timeout: 5)
    #expect(claim(path, f.tm)?.kind == .unknown)
  }

  /// A virtual machine whose disk someone left out of the backup. The rest being there doesn't save it.
  @Test func aPackageWithAPartLeftOutIsNotSafe() throws {
    let f = try Fake(); try f.s.write("a.utm/config"); let disk = try f.s.write("a.utm/disk.img")
    setxattr(disk, "com.apple.metadata:com_apple_backup_excludeItem", "x", 1, 0, 0)
    try f.backUp("a.utm"); try FileManager.default.removeItem(atPath: f.backup.home + disk)
    let r = f.scan()
    #expect(r.safe.count == 0 && reason(r.rows.first).contains("disk.img"), "\(reason(r.rows.first))")
  }

  @Test func withoutTheDriveADatabaseWithAPartLeftOutIsNotSafe() throws {
    let f = try Fake(backup: false, snapshot: true)
    for n in ["PG_VERSION", "base/16384/1"] { try f.s.write("pg/" + n); try f.freeze("pg/" + n) }
    for h in [f.s.home, f.snapshot.home + f.s.home] { setxattr(h + "/pg/base", "com.apple.metadata:com_apple_backup_excludeItem", "x", 1, 0, 0) }
    #expect(f.scan().safe.count == 0)
  }

  /// The backup's clock only has whole seconds.
  @Test func savedAgainWithinTheSameSecondIsNotSafe() throws {
    var f = try Fake()
    while Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1) > 0.2 { usleep(5_000) }
    try f.s.write("a.txt", "one"); try f.backUp("a.txt")
    f.tm.copies[0].history = [.init(started: Date(), finished: Date().addingTimeInterval(120), highest: .max)]
    usleep(100_000); try f.s.write("a.txt", "TWO")
    #expect(try String(contentsOfFile: f.backup.home + f.s.home + "/a.txt", encoding: .utf8) == "one" && f.scan().safe.count == 0)
  }

  /// With two drives, one that can't be read may still have what the other one doesn't.
  @Test func anotherDriveInDoubtIsMentioned() throws {
    var f = try Fake(); try f.s.write("there.txt"); try f.backUp("there.txt"); try f.s.write("new.txt")
    f.tm.doubts = ["One of your Time Machine drives couldn't be read"]
    let r = f.scan()
    #expect(r.safe.count == 1 && r.rows.map(\.verdict) == [.cantTell] && reason(r.rows.first).contains("couldn't be read"))
  }

  @Test func aPackageIsSafeOnlyAsAWhole() throws {
    let f = try Fake()
    for p in ["Same.rtfd", "Changed.rtfd", "Cache.rtfd"] { try f.s.write(p + "/TXT.rtf"); try f.s.write(p + "/in/photo.jpg"); try f.backUp(p) }
    try f.s.write("Changed.rtfd/in/photo.jpg", "other")
    let cache = try f.s.write("Cache.rtfd/cache/big")
    #expect(f.scan().row("Cache.rtfd")?.verdict == .onlyHere)
    #expect(run("/usr/bin/xattr", ["-w", "com.apple.metadata:com_apple_backup_excludeItem", "x", (cache as NSString).deletingLastPathComponent], timeout: 5)?.status == 0)
    let r = f.scan()
    #expect(r.row("Same.rtfd") == nil && r.row("Cache.rtfd") == nil && r.row("Changed.rtfd")?.verdict == .onlyHere)
    #expect(reason(r.row("Changed.rtfd")).hasPrefix("1 of its 2 files changed"))
  }

  @Test func databasesNeedEveryFile() throws {
    let f = try Fake(); for n in ["PG_VERSION", "base/16384/1"] { try f.s.write("db/" + n) }; try f.backUp("db")
    #expect(f.scan().safe.count == 1)
    let extra = try f.s.write("db/base/16384/2"); _ = run("/usr/bin/xattr", ["-w", "com.apple.metadata:com_apple_backup_excludeItem", "x", extra], timeout: 5)
    #expect(f.scan().rows.first?.verdict == .onlyHere)
  }

  @Test func historyInTheBackupCounts() throws {
    let f = try Fake(); try f.s.pushedRepo(); try f.s.commit("repo", "new.txt", "one"); try f.backUp("repo")
    #expect(f.scan().finding("unpushed commit") == nil)
    try f.s.commit("repo", "newer.txt", "two")
    #expect(f.scan().finding("2 unpushed commits")?.verdict == .onlyHere)
  }

  @Test func damagedOrBorrowedHistoryIsNotSafe() throws {
    let f = try Fake(); try f.s.pushedRepo(); try f.s.commit("repo", "new.txt", "one"); try f.backUp("repo")
    let objects = f.backup.home + f.s.home + "/repo/.git/objects"
    try FileManager.default.createDirectory(atPath: objects + "/info", withIntermediateDirectories: true)
    try Data((f.s.home + "/repo/.git/objects\n").utf8).write(to: URL(fileURLWithPath: objects + "/info/alternates"))
    #expect(f.scan().finding("unpushed commit")?.verdict == .cantTell)
    try FileManager.default.removeItem(atPath: objects + "/info/alternates")
    #expect(f.scan().finding("unpushed commit") == nil)
    let blob = try f.s.git("repo", "rev-parse", "HEAD:new.txt")
    try FileManager.default.removeItem(atPath: objects + "/" + blob.prefix(2) + "/" + blob.dropFirst(2))
    #expect(f.scan().finding("unpushed commit")?.verdict == .cantTell)
  }

  /// Most Macs have no backup drive. Taking that for "couldn't be read" would put everything under "Couldn't be checked".
  @Test func noBackupDriveIsAClearAnswer() throws {
    func plist(_ inside: String) -> Data { Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\">\(inside)</plist>".utf8) }
    func count(_ out: Data, _ err: String = "", _ status: Int32 = 0) -> Int? { TimeMachine.drives(in: out, Data(err.utf8), status: status)?.count }
    #expect(count(plist("<dict>\n</dict>")) == 0)
    #expect(count(Data(), "tmutil: No destinations configured.", 1) == 0)
    #expect(count(plist("<dict><key>Destinations</key><array/></dict>")) == 0)
    #expect(count(plist("<dict><key>Destinations</key><array><dict><key>ID</key><string>A</string></dict></array></dict>")) == 1)
    for (d, s) in [(Data(), 0), (Data("?".utf8), 0), (plist("<dict><key>Other</key><string>A</string></dict>"), 0), (plist("<dict/>"), 1)] as [(Data, Int32)] { #expect(count(d, "", s) == nil) }
    let s = try Sandbox()
    try s.write("a.txt")
    var o = ScanOptions(roots: [s.home], home: s.home)
    (o.cloudStatus, o.cloudRoots) = (FakeCloud(), [])
    (o.backupTools, o.timeMachine) = ([], TimeMachine(state: .init(source: .timeMachine, isOn: false, note: "Not set up")))
    #expect(Scanner.scan(o).rows.map(\.verdict) == [.onlyHere])
  }

  @Test func theDrivesListOfBackups() {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func one(_ h: Double, _ id: Int) -> [Any] { [t.addingTimeInterval(h * 3600), ["maximumFileID": id, "startDate": t.addingTimeInterval(h * 3600 - 60)] as [String: Any]] }
    #expect(TimeMachine.history(one(0, 10) + one(1, 20), until: t.addingTimeInterval(3600)).map(\.highest) == [10, 20])
    #expect(TimeMachine.history(one(0, 10) + one(1, 20), until: t).map(\.highest) == [10])  // another one just finished
    // macOS 15 puts the newest first.
    #expect(TimeMachine.history(one(2, 30) + one(1, 20) + one(0, 10), until: t.addingTimeInterval(7200)).map(\.highest) == [10, 20, 30])
    #expect(TimeMachine.history(one(1, 20) + one(0, 10), until: t).map(\.highest) == [10])
    #expect(TimeMachine.history(one(1, 10) + one(0, 20), until: t.addingTimeInterval(3600)).isEmpty)
    #expect(TimeMachine.history(one(0, 10), until: t.addingTimeInterval(3600)).isEmpty)  // the newest isn't in it
    #expect(TimeMachine.history(one(0, 20) + one(1, 10), until: t.addingTimeInterval(3600)).isEmpty)  // numbers never go down
    #expect(TimeMachine.history([t, "?"], until: t).isEmpty && TimeMachine.history([], until: t).isEmpty)
  }

  @Test func anOldBackupIsPointedOut() {
    func days(_ d: Double?) -> Int? { ServiceState(source: .timeMachine, isOn: true, note: "", asOf: d.map { Date(timeIntervalSince1970: 1_800_000_000 - $0 * 86_400) }).daysBehind(now: Date(timeIntervalSince1970: 1_800_000_000)) }
    #expect(days(nil) == nil && days(0) == nil && days(13.9) == nil && days(14) == 14 && days(40.5) == 40)
  }

  @Test func placesLeftOut() {
    let l = LeftOut([["SkipPaths": ["~/Big", "/Volumes/X/", "/Caf\u{e9}"], "Other": ["/not/this"]], ["ExcludeByPath": ["/a/b"]]], home: "/Users/me")
    for p in ["/Users/me/Big", "/users/me/big/deep/file", "/System/Volumes/Data/Users/me/Big/x", "/Volumes/X", "/cafe\u{301}/x", "/a/b/c", "/private/tmp/x", "/Library/Caches/y"] { #expect(l.covers(p), "\(p)") }
    for p in ["/Users/me/Bigger", "/Users/me", "/a", "/a/bc", "/not/this", "/Library/Cachesx"] { #expect(!l.covers(p), "\(p)") }
    #expect(l.mayCover("/Users/me/Library/Containers/x/Data/Library/Caches/y", home: "/Users/me") && !l.mayCover("/Users/me/Documents/Caches/y", home: "/Users/me"))
  }

  @Test func snapshotsKeepTheirNameAfterTravelling() throws {
    let utc = try #require(TimeZone(secondsFromGMT: 0)), d = Date(timeIntervalSince1970: 1_797_967_945.7)  // 2026-12-22 19:32:25 UTC
    func n(_ s: String) -> String { "com.apple.TimeMachine.\(s).local" }
    #expect(TimeMachine.snapshotName(for: d, in: [n("2026-12-22-193225"), n("2026-12-23-033225")], zone: utc) == n("2026-12-22-193225"))
    #expect(TimeMachine.snapshotName(for: d, in: [n("2026-12-23-033225"), n("2026-12-23-034011")], zone: utc) == n("2026-12-23-033225"))
    #expect(TimeMachine.snapshotName(for: d, in: [n("2026-12-23-033225"), n("2026-12-23-043225")], zone: utc) == nil)  // can't tell which
    #expect(TimeMachine.snapshotName(for: d, in: [n("2026-12-23-033226"), "rubbish"], zone: utc) == nil)
  }
}
