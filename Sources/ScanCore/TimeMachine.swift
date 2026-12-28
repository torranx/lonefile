import Darwin
import DiskArbitration
import Foundation
import Synchronization

/// What Time Machine has. Reading it needs Full Disk Access, but not an administrator (tested 2026-12-23).
///
/// With the backup drive connected, each file is looked up in the newest finished backup. Without it, macOS usually still
/// keeps the snapshot of the disk that the backup was made from. That shows exactly what has changed since, but not
/// what the backup has, so it only ever gives `inferred`.
///
/// Time Machine itself misses changes that keep a file's size and dates: the next backups keep the old contents (tested
/// 2026-12-23). So a file that looks the same in the backup is only trusted when nothing about it changed after it was copied.
struct TimeMachine: Sendable {
  enum Kind: Sendable { case backup, snapshot }

  /// One volume in a finished backup, or in the snapshot a backup was made from.
  struct Copy: Sendable {
    var kind: Kind
    /// The backup drive's ID in Time Machine's settings.
    var drive: String
    /// The folder that stands for the top of the volume. Its path has no links in it.
    var root: String
    /// The ID of the volume it's a copy of.
    var volume: String
    /// When the backup finished, to show.
    var finished: Date
    /// The backups still on the drive, oldest first.
    var history: [Run] = []
    /// Set when the backup is on the same disk as the files, so both would be lost together.
    var isOnThisMac = false

    /// Whether it's possible that a backup took its picture of the disk in the second this date is in. Two versions saved in one second
    /// look the same to Time Machine, so it can have the first of them.
    func mayHaveStarted(at t: Double) -> Bool {
      let end = finished.timeIntervalSince1970
      if history.isEmpty { return t > end - 86_400 && t <= end + 3 }
      return history.contains { r in
        let start = r.started.timeIntervalSince1970
        return t >= start - 3 && t <= min(r.finished.timeIntervalSince1970, start + 600) + 3
      }
    }
  }

  /// One backup in the drive's own list. A file that's copied again gets a new number, higher than any before it.
  struct Run: Equatable, Sendable { var started: Date, finished: Date, highest: UInt64 }

  var state: ServiceState
  var copies: [Copy] = []
  /// Set when Time Machine is on but can't be read.
  var problem: String?
  /// Backup drives that couldn't be checked while others could. What isn't on the others may still be on these.
  var doubts: [String] = []
  /// Top folder → ID, for every volume that's mounted now. "/" stands for the volume with the person's files.
  var volumes: [String: String] = [:]
  var leftOut = LeftOut()
  var home = NSHomeDirectory()
  /// The snapshots this check opened, to close afterwards.
  var opened: [String] = []
  private let marks = Marks()
  private let others = OtherDrives()

  init(state: ServiceState) { self.state = state }

  // MARK: Answers

  enum Match: Equatable { case same, touched, changed, missing, unreadable, gone }

  /// What Time Machine says about one file, package or database folder. nil when it isn't set up.
  func claim(for f: Walk.File, inCloud: Bool) -> Claim? {
    let c = answer(f.path) { copy, rel in
      if f.isPackage {
        return claim(compare(folder: f.path, with: copy, rel, isDatabase: f.database != nil), f.path, rel, copy, inCloud: inCloud)
      }
      var live = stat()
      guard lstat(f.path, &live) == 0 else { return Claim(.unknown, .timeMachine, "It changed while it was being checked") }
      return claim((compare(live, f.path, with: copy, rel), 0, 0, nil), f.path, rel, copy, inCloud: inCloud)
    }
    // Some drives have only one date for each file. Then nothing shows that it was changed without getting a new one.
    if let c, [.confirmed, .inferred].contains(c.kind), let mount = otherDrive(f.path), !others.showChanges(mount) {
      return Claim(.unknown, .timeMachine, "The format of this drive doesn't show every change, so Time Machine may have an older version", asOf: c.asOf)
    }
    return c
  }

  /// Whether the commits a finding is about are in the backup's copy of the repo.
  func claim(tips: [String], gitFolder: String, remotes: [String], git: Git?) -> Claim? {
    answer(gitFolder) { copy, rel in
      let day = Self.text(copy.finished)
      guard let git, !tips.isEmpty else { return Claim(.unknown, .timeMachine, "This history can't be checked in Time Machine") }
      if copy.kind == .snapshot {
        if let c = leftOutClaim(gitFolder, rel, copy, inCloud: false) { return c }
        if isPartLeftOut(rel, copy) { return Claim(.unknown, .timeMachine, "Part of this repo is left out of your Time Machine backups. Connect your Time Machine drive to check") }
      }
      if Self.isBehindLink(copy.root + rel) { return Claim(.none, .timeMachine, "Not in the last Time Machine backup, from \(day)", asOf: copy.finished) }
      switch git.holds(tips, in: copy.root + rel, remotes: remotes) {
      case true?:
        return copy.kind == .backup
          ? Claim(.confirmed, .timeMachine, "In the Time Machine backup from \(day)", asOf: copy.finished)
          : Claim(.inferred, .timeMachine, Self.unchanged(day), asOf: copy.finished)
      case false?:
        guard isThere(copy) else { return Claim(.unknown, .timeMachine, "The Time Machine drive was disconnected during the scan") }
        return Claim(.none, .timeMachine, "Not in the last Time Machine backup, from \(day)", asOf: copy.finished)
      case nil: return Claim(.unknown, .timeMachine, "This history couldn't be read in the Time Machine backup from \(day)")
      }
    }
  }

  /// Asks every backup of the volume a path is on, and keeps the best answer.
  private func answer(_ path: String, _ ask: (Copy, String) -> Claim) -> Claim? {
    guard state.isOn else { return nil }
    // Drives are left out unless someone added them. That's known without a backup to look in.
    let other = otherDrive(path)
    if let other, others.isLeftOut(other) { return Claim(.none, .timeMachine, "Time Machine doesn't back up this drive") }
    if let problem { return Claim(.unknown, .timeMachine, problem) }
    guard let (id, rel) = place(path) else { return Claim(.unknown, .timeMachine, "The drive this is on couldn't be recognised") }
    // A snapshot also has what its backup skipped or couldn't copy, so it never speaks for a drive that's connected.
    let connected = Set(copies.filter { $0.kind == .backup }.map(\.drive))
    let own = copies.filter { $0.volume == id && !($0.kind == .snapshot && connected.contains($0.drive)) }
    if other != nil, own.isEmpty, !copies.isEmpty, connected.isEmpty { return Claim(.unknown, .timeMachine, "Connect your Time Machine drive to check it") }
    var best = Claim(.none, .timeMachine, copies.isEmpty ? "Time Machine hasn't finished a backup yet" : "Time Machine doesn't back up this drive"), isFirst = true
    for copy in own.sorted(by: { $0.kind == .backup && $1.kind == .snapshot }) {
      let c = copy.isOnThisMac ? Claim(.none, .timeMachine, "The Time Machine backup is on the same disk") : ask(copy, rel)
      if isFirst || Self.rank(c.kind) < Self.rank(best.kind) { best = c }
      isFirst = false
      if c.kind == .confirmed { break }
    }
    if best.kind == .none, let doubt = doubts.first { return Claim(.unknown, .timeMachine, doubt) }
    return best
  }

  private static func rank(_ k: Claim.Kind) -> Int { [.confirmed, .inferred, .unknown, .none].firstIndex(of: k)! }

  private func claim(_ m: (match: Match, off: Int, total: Int, left: String?), _ path: String, _ rel: String, _ copy: Copy, inCloud: Bool) -> Claim {
    let day = Self.text(copy.finished)
    let backup = copy.kind == .backup
    func no(_ s: String) -> Claim { Claim(.none, .timeMachine, s, asOf: copy.finished) }
    func unsure(_ s: String) -> Claim { Claim(.unknown, .timeMachine, s, asOf: copy.finished) }
    if !backup, [.same, .touched].contains(m.match), let c = leftOutClaim(path, rel, copy, inCloud: inCloud) { return c }
    switch m.match {
    case .same:
      if backup { return Claim(.confirmed, .timeMachine, "In the Time Machine backup from \(day)", asOf: copy.finished) }
      return Claim(.inferred, .timeMachine, Self.unchanged(day), asOf: copy.finished)
    case .touched:
      return unsure(
        backup
          ? "It changed after it was backed up, but its size and date didn't. Time Machine can miss changes like that"
          : "Its date doesn't show when it last changed. Connect your Time Machine drive to check it")
    case .changed:
      if let left = m.left { return no("“\(left)” in it is left out of your Time Machine backups") }
      let older = backup ? "An older version is in the backup." : "An older version may be in the backup."
      if m.total > 1 { return no("\(m.off.formatted()) of its \(m.total.formatted()) files changed since the last Time Machine backup on \(day). \(older)") }
      return no("Changed since the last Time Machine backup on \(day). \(older)")
    case .missing:
      if leftOut.covers(rel) || marks.isMarked(path) { return no("Left out of your Time Machine backups") }
      return no("New, moved or renamed since the last Time Machine backup on \(day)")
    case .unreadable: return unsure("Time Machine's copy couldn't be read")
    case .gone: return unsure("The Time Machine drive was disconnected during the scan")
    }
  }

  /// The snapshot has everything on the disk, including what the backup skipped. nil if nothing says it was skipped.
  private func leftOutClaim(_ path: String, _ rel: String, _ copy: Copy, inCloud: Bool) -> Claim? {
    if leftOut.covers(rel) || marks.isMarked(copy.root + rel, below: copy.root) { return Claim(.none, .timeMachine, "Left out of your Time Machine backups") }
    if inCloud || leftOut.mayCover(path, home: home) { return Claim(.unknown, .timeMachine, "macOS may leave this out of backups. Connect your Time Machine drive to check") }
    if leftOut.isIncomplete { return Claim(.unknown, .timeMachine, "What Time Machine leaves out couldn't be read in full. Connect your Time Machine drive to check") }
    return nil
  }

  /// Whether anything inside this folder of a snapshot was skipped by the backup.
  private func isPartLeftOut(_ rel: String, _ copy: Copy) -> Bool {
    if leftOut.hasPlaces(in: rel) { return true }
    guard let parts = packageParts(copy.root + rel, withFolders: true) else { return true }
    return parts.contains { Marks.has(copy.root + rel + $0.sub) }
  }

  private static func unchanged(_ day: String) -> String { "Unchanged since the last Time Machine backup on \(day). The backup drive isn't connected, so the backup itself wasn't checked." }

  static func text(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .shortened) }

  // MARK: Comparing

  /// Where the drive that a path is on is mounted. nil for the volume with the person's files.
  private func otherDrive(_ path: String) -> String? { volumes.keys.first { $0 != "/" && (path == $0 || path.hasPrefix($0 + "/")) } }

  /// The volume a path is on, and the path from the top of that volume.
  func place(_ path: String) -> (id: String, rel: String)? {
    let data = "/System/Volumes/Data"
    let path = path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : path
    var top = "/"
    for v in volumes.keys where v.count > top.count && path.hasPrefix(v + "/") { top = v }
    guard let id = volumes[top] else { return nil }
    return (id, top == "/" ? path : String(path.dropFirst(top.count)))
  }

  /// Looks at something in a backup, but never through a link. A folder that was a link back then can lead to the file on this Mac
  /// itself, which would then seem to have a copy.
  private static func look(_ path: String, _ st: inout stat) -> Int32 { fstatat(AT_FDCWD, path, &st, AT_SYMLINK_NOFOLLOW_ANY) }
  private static func isBehindLink(_ path: String) -> Bool { var st = stat(); return look(path, &st) != 0 && errno == ELOOP }

  private func compare(_ live: stat, _ path: String, with copy: Copy, _ rel: String) -> Match {
    var old = stat()
    guard Self.look(copy.root + rel, &old) == 0 else {
      let code = errno
      guard [ENOENT, ENOTDIR, ELOOP].contains(code) else { return isThere(copy) ? .unreadable : .gone }
      return isThere(copy) ? .missing : .gone
    }
    guard live.st_mode & S_IFMT == old.st_mode & S_IFMT, live.st_size == old.st_size else { return .changed }
    if live.st_mode & S_IFMT == S_IFLNK { return Self.target(path) == Self.target(copy.root + rel) ? .same : .changed }
    // Backups only keep whole seconds.
    let sameDate = copy.kind == .snapshot ? nanoseconds(live) == nanoseconds(old) : live.st_mtimespec.tv_sec == old.st_mtimespec.tv_sec
    guard sameDate else { return .changed }
    if copy.kind == .snapshot {
      let m = Self.sameContents(path, live, copy.root + rel, old)
      // With any other date, the backup may have an older version that looked the same.
      return m == .same && !Self.isDated(live, changed: old.st_ctimespec.tv_sec) ? .touched : m
    }
    // When it last changed in any way. That can't be set by hand. Opening or tagging a file counts too, but the snapshot
    // shows whether that's all it was.
    var changed = live.st_ctimespec.tv_sec
    if let s = copies.first(where: { $0.kind == .snapshot && $0.drive == copy.drive && $0.volume == copy.volume }) {
      var then = stat()
      if Self.look(s.root + rel, &then) == 0, then.st_size == live.st_size, then.st_mtimespec.tv_sec == live.st_mtimespec.tv_sec {
        // Saved again within the second that the backup started.
        if nanoseconds(then) != nanoseconds(live) { return .touched }
        switch Self.sameContents(path, live, s.root + rel, then) {
        case .same: changed = then.st_ctimespec.tv_sec
        case .changed: return .changed
        default: break
        }
      }
    }
    if let from = Self.copiedFrom(old, copy.history), Date(timeIntervalSince1970: Double(changed) + 1) < from { return .same }
    return Self.isDated(live, changed: changed) && !copy.mayHaveStarted(at: Double(changed)) ? .same : .touched
  }

  /// The earliest that the contents of a file in a backup can be from.
  ///
  /// Its "last opened" date is when they were written there. Skipping the file in later backups or reading it doesn't move
  /// that, unlike its other dates (tested 2026-12-23). Its number gives the latest backup that can have written it.
  static func copiedFrom(_ old: stat, _ history: [Run]) -> Date? {
    let written = Date(timeIntervalSince1970: Double(old.st_atimespec.tv_sec))
    // macOS only moves the date on opening when it isn't later than the last change.
    guard old.st_atimespec.tv_sec > old.st_mtimespec.tv_sec, let i = history.firstIndex(where: { $0.highest >= UInt64(old.st_ino) }),
      written <= history[i].finished.addingTimeInterval(2)
    else { return nil }
    if written >= history[i].started { return history[i].started }
    // It was written by a backup that has since been deleted to make room, so how long that one took isn't known.
    // Before the first on the list it can have been the very first backup, which takes long.
    guard i > 0 else { return written.addingTimeInterval(-86_400) }
    let longest = history.dropFirst().map { $0.finished.timeIntervalSince($0.started) }.max() ?? 0
    return max(history[i - 1].started, written.addingTimeInterval(-max(longest, 600)))
  }

  /// Whether the file's date is also when it last changed. Then no other contents ever had that date.
  private static func isDated(_ st: stat, changed: Int) -> Bool { abs(changed - st.st_mtimespec.tv_sec) <= 2 }

  /// Whether a file still has the contents it had in the snapshot.
  private static func sameContents(_ path: String, _ live: stat, _ oldPath: String, _ old: stat) -> Match {
    guard live.st_ino == old.st_ino else { return .touched }
    if live.st_ctimespec.tv_sec == old.st_ctimespec.tv_sec, live.st_ctimespec.tv_nsec == old.st_ctimespec.tv_nsec { return .same }
    guard let a = edits(path), let b = edits(oldPath) else { return .touched }
    return a == b ? .same : .changed
  }

  /// How often a file's contents have changed. Reading, tagging or renaming it doesn't count, and an edit does even if the old date is put back.
  static func edits(_ path: String) -> UInt32? {
    var ask = attrlist(), answer: [UInt32] = [0, 0, 0, 0]
    ask.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    ask.commonattr = 0x0008_0000  // ATTR_CMN_GEN_COUNT
    guard getattrlist(path, &ask, &answer, 16, UInt32(FSOPT_NOFOLLOW) | UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0, answer[0] >= 8, answer[1] != 0 else { return nil }
    return answer[1]
  }

  private static func target(_ link: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: link) }

  /// Apps mark their own caches inside a package, and those may be missing from a backup. Anything else that's marked matters, such as a
  /// virtual machine's disk.
  private static func isCache(_ sub: String) -> Bool {
    let s = sub.lowercased()
    return s.contains("cache") || s.split(separator: "/").contains { $0 == "tmp" || $0 == "temp" }
  }

  /// Packages and database folders are one item, so everything inside has to match. `left` is the first part that backups leave out.
  private func compare(folder: String, with copy: Copy, _ rel: String, isDatabase: Bool) -> (Match, Int, Int, left: String?) {
    var top = stat()
    if Self.look(copy.root + rel, &top) != 0 { return ([ENOENT, ENOTDIR, ELOOP].contains(errno) ? (isThere(copy) ? .missing : .gone) : .unreadable, 0, 0, nil) }
    guard let parts = packageParts(folder, withFolders: true) else { return (.unreadable, 0, 0, nil) }
    let hasPlaces = leftOut.hasPlaces(in: rel)
    var off = 0, total = 0, worst = Match.same, left: String?, cache: String?
    for p in parts {
      let path = folder + p.sub, inside = rel + p.sub
      if let cache, p.sub.hasPrefix(cache) { continue }
      if !isDatabase, Self.isCache(p.sub), Marks.has(path) {
        if p.isFolder { cache = p.sub + "/" }
        continue
      }
      if p.isFolder { continue }
      total += 1
      let m = compare(p.st, path, with: copy, inside)
      if m == .gone || m == .unreadable { return (m, 0, 0, nil) }
      // A snapshot also has what the backup left out.
      let isFrozen = copy.kind == .snapshot && m != .missing
      let isLeft = hasPlaces && leftOut.covers(inside) || (isFrozen ? marks.isMarked(copy.root + inside, below: copy.root) : m == .missing && marks.isMarked(path))
      if m == .touched, worst == .same { worst = .touched }
      guard m == .changed || m == .missing || isFrozen && isLeft else { continue }
      (off, worst) = (off + 1, .changed)
      if isLeft, m != .changed { left = left ?? (p.sub as NSString).lastPathComponent }
    }
    return total == 0 ? (.unreadable, 0, 0, nil) : (worst, off, total, left)
  }

  /// A file that's missing means something only while the copy itself is still there.
  private func isThere(_ copy: Copy) -> Bool {
    var st = stat()
    return lstat(copy.root + "/Library", &st) == 0 || (try? FileManager.default.contentsOfDirectory(atPath: copy.root))?.isEmpty == false
  }

  /// Closes the snapshots and backups. The scan calls this when it's done, so the drive can be ejected.
  func close() {
    for name in opened { Self.closeSnapshot(name) }
  }
}

/// What's known about drives other than the Mac's own. Asked once for each.
private final class OtherDrives: Sendable {
  private let known = Mutex<[String: (isLeftOut: Bool, showsChanges: Bool)]>([:])

  func isLeftOut(_ mount: String) -> Bool { look(mount).isLeftOut }
  func showChanges(_ mount: String) -> Bool { look(mount).showsChanges }

  private func look(_ mount: String) -> (isLeftOut: Bool, showsChanges: Bool) {
    known.withLock { k in
      if let a = k[mount] { return a }
      let r = run("/usr/bin/tmutil", ["isexcluded", "-X", mount], timeout: 15)
      let list = r.flatMap { (try? PropertyListSerialization.propertyList(from: $0.output, format: nil)) as? [[String: Any]] }
      let a = (list?.first?["IsExcluded"] as? Int == 1, BackupDrive.showsChanges(mount))
      k[mount] = a
      return a
    }
  }
}

/// Folders and files marked "don't back up" by an app or with `tmutil addexclusion`. The mark is only on the item itself.
private final class Marks: Sendable {
  private let known = Mutex<[String: Bool]>([:])

  static func has(_ path: String) -> Bool { getxattr(path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, XATTR_NOFOLLOW) >= 0 }

  /// Whether it, or a folder it's in, is marked.
  func isMarked(_ path: String, below top: String = "") -> Bool {
    if Self.has(path) { return true }
    var folder = (path as NSString).deletingLastPathComponent, passed: [String] = [], answer = false
    while folder.count > max(top.count, 1) {
      if let k = known.withLock({ $0[folder] }) { answer = k; break }
      passed.append(folder)
      if Self.has(folder) { answer = true; break }
      folder = (folder as NSString).deletingLastPathComponent
    }
    // Everything passed on the way up is inside the marked folder, or nothing is.
    known.withLock { k in for p in passed { k[p] = answer } }
    return answer
  }
}

/// Places that backups skip, by path.
struct LeftOut: Sendable, Equatable {
  private var paths: Set<String> = []
  /// Some of it made no sense or couldn't be read, so there may be more.
  var isIncomplete = false

  /// macOS's own list, from the record inside a backup made by macOS 27. `tmutil isexcluded` doesn't mention these.
  static let always = [
    "/.DocumentRevisions-V100", "/.MobileBackups", "/.Spotlight-V100", "/.TemporaryItems", "/.Trashes", "/.fseventsd", "/.vol", "/Library/Caches", "/Library/Logs",
    "/Library/Updates", "/Network", "/System/Library/AssetsV2", "/System/Library/Caches", "/Users/Guest", "/Users/Shared/SC Info", "/Volumes", "/cores", "/dev",
    "/home", "/net", "/private/Network", "/private/tftpboot", "/private/tmp", "/private/var/db", "/private/var/folders", "/private/var/log", "/private/var/run",
    "/private/var/spool", "/private/var/tmp", "/private/var/vm",
  ]
  /// Inside a home folder. Which of these a given macOS skips isn't certain, so they're only ever a reason for doubt.
  private static let maybe = [
    ".Trash", "Library/Application Support/MobileSync", "Library/Application Support/SyncServices", "Library/Biome", "Library/Caches", "Library/CloudStorage",
    "Library/Developer/CoreSimulator", "Library/Logs", "Library/Metadata", "Library/Mirrors", "Library/Mobile Documents", "Library/PubSub", "Library/Safari",
  ]

  init(_ settings: [[String: Any]] = [], home: String = NSHomeDirectory(), always: [String] = Self.always) {
    add(always)
    for s in settings {
      for (key, value) in s where key.contains("Skip") || key.contains("Exclude") {
        guard let list = value as? [Any] else { isIncomplete = isIncomplete || value is [String: Any]; continue }
        let found = list.compactMap { $0 as? String }
        if found.count < list.count { isIncomplete = true }
        add(found.map { $0 == "~" || $0.hasPrefix("~/") ? home + $0.dropFirst() : $0 })
      }
    }
  }

  private mutating func add(_ list: [String]) { for p in list { paths.insert(Self.key(p)) } }

  /// macOS treats names that differ only in case or accents encoding as the same.
  private static func key(_ p: String) -> String {
    var p = p.hasPrefix("/System/Volumes/Data/") ? String(p.dropFirst("/System/Volumes/Data".count)) : p
    while p.count > 1, p.hasSuffix("/") { p.removeLast() }
    return p.precomposedStringWithCanonicalMapping.lowercased()
  }

  func covers(_ path: String) -> Bool {
    var p = Substring(Self.key(path))
    while p.count > 1 {
      if paths.contains(String(p)) { return true }
      guard let slash = p.lastIndex(of: "/") else { return false }
      p = p[..<slash]
    }
    return paths.contains("/")
  }

  /// Whether something inside this folder is on the list.
  func hasPlaces(in folder: String) -> Bool {
    let f = Self.key(folder) + "/"
    return paths.contains { $0.hasPrefix(f) }
  }

  func mayCover(_ path: String, home: String) -> Bool {
    let p = Self.key(path), h = Self.key(home) + "/"
    guard p.hasPrefix(h) else { return false }
    let rel = p.dropFirst(h.count)
    return Self.maybe.contains { let m = $0.lowercased(); return rel == m || rel.hasPrefix(m + "/") } || (rel.hasPrefix("library/") && rel.contains("/caches/"))
  }
}

// MARK: Finding it

extension TimeMachine {
  static let settingsFile = "/Library/Preferences/com.apple.TimeMachine.plist"

  static func find(home: String = NSHomeDirectory()) -> TimeMachine {
    func off(_ note: String) -> TimeMachine { .init(state: .init(source: .timeMachine, isOn: false, note: note)) }
    #if DEBUG
      // The app's own checks can't have Full Disk Access, so they leave the Mac's real backup out of it.
      if ProcessInfo.processInfo.environment["LONEFILE_SCAN"] != nil { return off("Not set up") }
    #endif
    func stuck(_ note: String, _ why: String) -> TimeMachine {
      var t = TimeMachine(state: .init(source: .timeMachine, isOn: true, note: note))
      (t.problem, t.volumes) = (why, mountedVolumes())
      return t
    }
    guard let r = run("/usr/bin/tmutil", ["destinationinfo", "-X"], timeout: 15) else {
      return stuck("Couldn't be read", "Time Machine didn't answer")
    }
    guard let drives = drives(in: r.output, r.errors, status: r.status) else { return stuck("Couldn't be read", "Time Machine's settings couldn't be read") }
    if drives.isEmpty { return off("Not set up") }

    guard let settings = readSettings(settingsFile) else {
      return errno == EPERM || errno == EACCES
        ? stuck("Needs Full Disk Access", "Turn on Full Disk Access for Lonefile to check Time Machine")
        : stuck("Couldn't be read", "Time Machine's settings couldn't be read")
    }
    var t = TimeMachine(state: .init(source: .timeMachine, isOn: true, note: ""))
    t.home = home
    t.volumes = mountedVolumes()
    let known = settings["Destinations"] as? [[String: Any]] ?? []

    // Drives that are connected: read the backups themselves.
    var unreadable = false, away: [String] = []
    defer { if unreadable, t.problem == nil { t.doubts.insert("One of your Time Machine drives couldn't be read", at: 0) } }
    for d in drives {
      guard let id = d["ID"] as? String else { unreadable = true; continue }
      let share = (d["Kind"] as? String) == "Network" ? d["URL"] as? String ?? "" : nil
      // A computer that can't be found is only out of reach. This Mac would have been found.
      let server = share.map { NetworkDrive.server(from: $0, type: "smbfs") }, isOwnShare = server == .thisMac || server == .unknown && d["MountPoint"] != nil
      guard let mount = d["MountPoint"] as? String else {
        // An ejected or locked drive counts as away, unless it's this Mac's own disk.
        let volumes = known.first { $0["DestinationID"] as? String == id }?["DestinationUUIDs"] as? [String] ?? []
        if isOwnShare || volumes.isEmpty || share == nil && volumes.contains(where: { isAttached($0) && isOnThisMac($0) }) { unreadable = true } else { away.append(id) }
        continue
      }
      guard let found = t.newestBackup(on: mount) else { unreadable = true; continue }
      guard let folder = found else { continue }  // it has no finished backup
      var inside = volumesIn(folder, on: mount, drive: id, isOnThisMac: isOwnShare || share == nil && isOnThisMac(mount))
      if inside.isEmpty { unreadable = true }
      // Another drive can hold both its own files and their backup.
      for i in inside.indices where share == nil && !inside[i].isOnThisMac {
        if let top = t.volumes.first(where: { $0.value == inside[i].volume })?.key, top != "/" { inside[i].isOnThisMac = isSameDisk(mount, top) }
      }
      t.copies += inside
    }

    // The snapshot that each drive's newest backup was made from.
    clearLeftovers()
    var old: [[String: Any]] = []
    let there = localSnapshots(), connected = Set(t.copies.map(\.drive))
    for d in known {
      guard let drive = d["DestinationID"] as? String, away.contains(drive) || connected.contains(drive),
        let date = d["ReferenceLocalSnapshotDate"] as? Date, let last = (d["SnapshotDates"] as? [Date])?.max(), last >= date,
        let name = snapshotName(for: date, in: there), let id = t.volumes["/"]
      else { continue }
      guard let root = t.openSnapshot(name, of: "/System/Volumes/Data") else { continue }
      if let s = readSettings(root + settingsFile) {
        old.append(s)
        t.copies.append(.init(kind: .snapshot, drive: drive, root: realPath(root), volume: id, finished: last))
      }
    }
    // Companies and schools can set what's left out for a whole group of Macs.
    let managed = managedSettings()
    t.leftOut = LeftOut([settings] + old + managed.settings, home: home)
    if !managed.isComplete { t.leftOut.isIncomplete = true }

    let finished = away.filter { id in known.contains { $0["DestinationID"] as? String == id && ($0["SnapshotDates"] as? [Date])?.isEmpty == false } }
    let hasFinished = !finished.isEmpty
    if finished.contains(where: { id in !t.copies.contains { $0.drive == id } }) { t.doubts.append("Connect your other Time Machine drive to check it") }
    let newest = { [t] (k: Kind) in t.copies.filter { $0.kind == k && !$0.isOnThisMac }.map(\.finished).max() }
    if let date = newest(.backup) {
      t.state.asOf = date
      t.state.note = "Checked in the backup from \(text(date))"
    } else if t.copies.contains(where: \.isOnThisMac) {
      t.state.note = "The backup is on this Mac's own disk, so it doesn't count"
    } else if let date = newest(.snapshot) {
      t.state.asOf = date
      t.state.isAway = true
      t.state.note = "Last backup \(text(date)). The backup drive isn't connected, so files are compared with how they were then"
    } else if unreadable {
      (t.state.note, t.problem) = ("Couldn't be read", "The Time Machine backup couldn't be read")
    } else if hasFinished {
      (t.state.note, t.problem) = ("Connect your backup drive to check it", "Connect your Time Machine drive, then scan again")
    } else {
      t.state.note = "Set up, but it hasn't finished a backup yet"
    }
    return t
  }

  /// The backup drives in the answer from `tmutil destinationinfo -X`. nil if it makes no sense.
  static func drives(in output: Data, _ errors: Data = Data(), status: Int32) -> [[String: Any]]? {
    if String(decoding: output + errors, as: UTF8.self).contains("No destinations configured") { return [] }
    guard status == 0, let info = (try? PropertyListSerialization.propertyList(from: output, format: nil)) as? [String: Any] else { return nil }
    // With no drives, the answer is an empty dictionary (tested on macOS 27).
    return info.isEmpty ? [] : info["Destinations"] as? [[String: Any]]
  }

  private static func readSettings(_ path: String) -> [String: Any]? {
    let f = open(path, O_RDONLY)
    guard f >= 0 else { return nil }
    let data = FileHandle(fileDescriptor: f, closeOnDealloc: true).readDataToEndOfFile()
    errno = 0
    return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
  }

  private static func managedSettings() -> (settings: [[String: Any]], isComplete: Bool) {
    var out: [[String: Any]] = [], isComplete = true
    for folder in ["", "/" + NSUserName()] {
      for name in ["com.apple.TimeMachine", "com.apple.MCX.TimeMachine"] {
        let path = "/Library/Managed Preferences" + folder + "/" + name + ".plist"
        if let s = readSettings(path) { out.append(s) } else if errno != ENOENT { isComplete = false }
      }
    }
    return (out, isComplete)
  }

  /// nil if it couldn't be read, or .some(nil) if there's no finished backup.
  private mutating func newestBackup(on mount: String) -> String?? {
    // With -m, macOS would open every backup on the drive and leave them open.
    guard let r = run("/usr/bin/tmutil", ["latestbackup", "-d", mount], timeout: 60) else { return nil }
    let answer = String(decoding: r.output, as: UTF8.self).trimmingCharacters(in: .newlines), name = (answer as NSString).lastPathComponent
    if r.status == 0, !answer.isEmpty, !answer.contains("\n") {
      if answer.hasPrefix(mount + "/") { return .some(answer) }  // older drives keep backups in folders
      guard name.hasSuffix(".backup"), let root = openSnapshot("com.apple.TimeMachine." + name, of: mount) else { return nil }
      return .some(root + "/" + name)
    }
    let said = answer + String(decoding: r.errors, as: UTF8.self)
    return said.contains("No machine directory found") || said.contains("No backups found") ? .some(nil) : nil
  }

  /// Each volume in a backup carries the ID of the original. Its name isn't enough: two Macs can use the same drive.
  static func volumesIn(_ backup: String, on mount: String, drive: String, isOnThisMac: Bool) -> [Copy] {
    guard let date = attribute(backup, "com.apple.backupd.SnapshotCompletionDate").flatMap(stamp) else { return [] }
    let list = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: mount + "/backup_manifest.plist")), format: nil)) as? [Any]
    let history = history(list ?? [], until: date)
    return ((try? FileManager.default.contentsOfDirectory(atPath: backup)) ?? []).compactMap { name in
      attribute(backup + "/" + name, "com.apple.backupd.SnapshotVolumeUUID").map {
        Copy(kind: .backup, drive: drive, root: realPath(backup + "/" + name), volume: $0.uppercased(), finished: date, history: history, isOnThisMac: isOnThisMac)
      }
    }
  }

  /// The drive's own list of backups: when each finished, followed by its details. Oldest first here, though macOS 15 writes the newest
  /// first (tested 2026-12-26). Empty unless it makes sense and ends with this backup.
  static func history(_ list: [Any], until newest: Date) -> [Run] {
    var all: [Run] = [], out: [Run] = []
    for i in stride(from: 0, to: list.count - 1, by: 2) {
      guard let finished = list[i] as? Date, let about = list[i + 1] as? [String: Any], let id = (about["maximumFileID"] as? NSNumber)?.uint64Value,
        let started = about["startDate"] as? Date, started <= finished
      else { return [] }
      all.append(Run(started: started, finished: finished, highest: id))
    }
    for r in all.sorted(by: { $0.finished < $1.finished }) {
      guard r.highest >= out.last?.highest ?? 0, r.started >= out.last?.started ?? .distantPast else { return [] }
      if r.finished.timeIntervalSince(newest) > 2 { break }  // one that finished just now
      out.append(r)
    }
    return out.last.map { abs($0.finished.timeIntervalSince(newest)) <= 2 } == true ? out : []
  }

  static func attribute(_ path: String, _ name: String) -> String? {
    var b = [UInt8](repeating: 0, count: 256)
    let n = getxattr(path, name, &b, b.count, 0, XATTR_NOFOLLOW)
    return n > 0 ? String(decoding: b.prefix(n).prefix { $0 != 0 }, as: UTF8.self) : nil
  }

  /// Microseconds since 1970.
  static func stamp(_ s: String) -> Date? {
    guard let n = Double(s), n > 1e15, n < 1e16 else { return nil }
    return Date(timeIntervalSince1970: (n / 1e6).rounded(.down))
  }

  private static func isAttached(_ volume: String) -> Bool { run("/usr/sbin/diskutil", ["info", "-plist", volume], timeout: 20).map { $0.status == 0 } ?? true }

  /// A backup on the same disk would be lost with the Mac. Takes a folder or a volume's ID.
  private static func isOnThisMac(_ volume: String) -> Bool { isSameDisk(volume, "/System/Volumes/Data") }

  private static func isSameDisk(_ backup: String, _ files: String) -> Bool {
    guard let a = disks(backup), let b = disks(files) else { return true }
    return a.isImage || !a.names.isDisjoint(with: b.names)
  }

  static func mountedVolumes() -> [String: String] {
    let session = DASessionCreate(nil)
    var out: [String: String] = [:]
    for (_, path) in mounts() {
      guard path == "/System/Volumes/Data" || path.hasPrefix("/Volumes/"), !path.hasPrefix("/Volumes/.timemachine"), !path.hasPrefix("/Volumes/com.apple.TimeMachine") else { continue }
      if let id = volumeID(URL(fileURLWithPath: path), session) { out[path == "/System/Volumes/Data" ? "/" : path] = id.uppercased() }
    }
    return out
  }

  private static func mounts() -> [(from: String, on: String)] {
    let count = getfsstat(nil, 0, MNT_NOWAIT)
    guard count > 0 else { return [] }
    var list = Array(repeating: statfs(), count: Int(count) + 8)
    let n = getfsstat(&list, Int32(list.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
    func text<T>(_ field: T) -> String { withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
    return list.prefix(Int(max(n, 0))).map { (text($0.f_mntfromname), text($0.f_mntonname)) }
  }

  // MARK: Snapshots

  private static func localSnapshots() -> [String] {
    guard let r = run("/usr/bin/tmutil", ["listlocalsnapshots", "/System/Volumes/Data"], timeout: 15), r.status == 0 else { return [] }
    return String(decoding: r.output, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.hasPrefix("com.apple.TimeMachine.") && $0.hasSuffix(".local") }
  }

  /// Their names hold the local time where the Mac was. After travelling, that's off by some number of quarter hours.
  static func snapshotName(for date: Date, in names: [String], zone: TimeZone = .current) -> String? {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd-HHmmss"
    f.timeZone = zone
    let whole = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    let exact = "com.apple.TimeMachine.\(f.string(from: whole)).local"
    if names.contains(exact) { return exact }
    let near = names.filter {
      guard let d = f.date(from: String($0.dropFirst("com.apple.TimeMachine.".count).dropLast(".local".count))) else { return false }
      let gap = abs(d.timeIntervalSince(whole))
      return gap <= 26 * 3600 && gap.truncatingRemainder(dividingBy: 900) == 0
    }
    return near.count == 1 ? near[0] : nil
  }

  /// Snapshots this app has open, and how many checks use each. The start screen can check while a scan is running.
  private static let inUse = Mutex<[String: (at: String, count: Int)]>([:])

  /// Opens a snapshot in a temporary folder, or finds where it's open already, because macOS won't open one twice.
  private mutating func openSnapshot(_ name: String, of volume: String) -> String? {
    guard let disk = Self.mounts().first(where: { $0.on == volume })?.from else { return nil }
    let name = name + "@" + disk
    let (at, isOurs) = Self.inUse.withLock { inUse -> (String?, Bool) in
      if let now = inUse[name] {
        inUse[name] = (now.at, now.count + 1)
        return (now.at, true)
      }
      if let open = Self.mounts().first(where: { $0.from == name }) { return (open.on, false) }  // by a running backup, for example
      guard let at = Self.mount(name, of: volume) else { return (nil, false) }
      inUse[name] = (at, 1)
      return (at, true)
    }
    if isOurs { opened.append(name) }
    return at
  }

  private static func closeSnapshot(_ name: String) {
    inUse.withLock { inUse in
      guard let now = inUse[name] else { return }
      inUse[name] = now.count > 1 ? (now.at, now.count - 1) : nil
      if now.count == 1 { release(now.at) }
    }
  }

  private static let mountPrefix = "lonefile-snapshot-"

  private static func mount(_ name: String, of volume: String) -> String? {
    let at = NSTemporaryDirectory() + mountPrefix + "\(getpid())-\(UUID().uuidString.prefix(8))"
    guard mkdir(at, 0o700) == 0 else { return nil }
    let r = run("/sbin/mount_apfs", ["-o", "rdonly,nobrowse,nosuid,nodev,noexec", "-s", String(name.prefix { $0 != "@" }), volume, at], timeout: 30)
    var st = statfs()
    // Never trust the folder unless that snapshot is really open there, and can't be changed.
    guard r?.status == 0, statfs(at, &st) == 0, st.f_flags & UInt32(MNT_RDONLY) != 0,
      withUnsafeBytes(of: st.f_mntfromname, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) == name
    else { release(at); return nil }
    return at
  }

  private static func release(_ at: String) {
    if unmount(at, 0) != 0 { _ = unmount(at, MNT_FORCE) }
    rmdir(at)
  }

  /// Left behind if the app was forced to quit during a scan.
  private static func clearLeftovers() {
    let folder = NSTemporaryDirectory()
    for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasPrefix(mountPrefix) {
      if let pid = Int32(name.dropFirst(mountPrefix.count).prefix { $0 != "-" }), kill(pid, 0) != 0, errno == ESRCH { release(folder + name) }
    }
  }
}
