import CryptoKit
import Darwin
import Foundation
import Synchronization

public struct CopyProgress: Sendable, Equatable {
  public var name = ""
  public var files = 0
  public var totalFiles = 0
  public var bytes: Int64 = 0
  public var totalBytes: Int64 = 0
  public init(name: String = "", files: Int = 0, totalFiles: Int = 0, bytes: Int64 = 0, totalBytes: Int64 = 0) {
    (self.name, self.files, self.totalFiles, self.bytes, self.totalBytes) = (name, files, totalFiles, bytes, totalBytes)
  }
}

public struct CopyReport: Sendable {
  public var records: [CopyRecord] = []
  /// Files that couldn't be copied, counted by reason. They stay in the list.
  public var missed: [String: Int] = [:]
  public var keysLeftOut = 0
  /// Why it ended early. Anything in `records` is still complete.
  public var problem: String?
  public var wasStopped = false
  public init() {}
}

/// A file as the scanner saw it.
struct SourceFile: Sendable {
  var path: String
  var length: Int64
  var stamp: Int64
  var isPackage = false
}

extension Row {
  /// Databases need a dump, and folders that can't be read can't be copied.
  public var canCopy: Bool { ![.database, .blockedFolder, .unreadableRepo].contains(kind) }
}

/// Copies items to another place. Only reads the originals. Never replaces, renames or deletes anything it didn't just create.
public struct Copier: Sendable {
  public var place: CopyPlace
  /// Keys go to a cloud service only when the person has said yes to that.
  public var includesKeys: Bool
  public var options: ScanOptions
  public var progress: @Sendable (CopyProgress) -> Void = { _ in }
  public var shouldStop: @Sendable () -> Bool = { false }

  public init(to place: CopyPlace, includesKeys: Bool, options: ScanOptions) {
    (self.place, self.includesKeys, self.options) = (place, includesKeys, options)
  }

  private struct Stopped: Error {}
  /// Something about one original. The rest can carry on.
  private struct Missed: Error { var why: String }

  /// One file that was copied, as it was when that started.
  private struct Part { var path: String, sub: String, st: stat, edits: UInt32? }

  private struct Unit {
    var row: Row
    var files: [SourceFile]
    var hasHistory = false
    /// Identical copies of the same key elsewhere on this Mac.
    var twins: [SourceFile] = []
  }

  public func copy(_ rows: [Row]) -> CopyReport {
    var report = CopyReport()
    guard let root = options.whereIs(place).map(realPath) else {
      report.problem = "\(place.name) isn't connected."
      return report
    }
    // Another drive with the same name has other files at the same paths.
    if let d = options.drive, options.whereIs(d).map(realPath) != d.path {
      report.problem = "\(d.name), the drive with the originals, isn't connected."
      return report
    }
    // Knows which originals are on that same drive, and remembers what was compared.
    let drive = BackupDrive(place, options: options, clouds: [], roots: topPaths(rows.map { realPath($0.path) }), home: realPath(options.home), for: .ownCopies)
    do {
      let units = plan(rows.filter(\.canCopy), &report)
      if shouldStop() { throw Stopped() }
      var p = CopyProgress(totalFiles: units.reduce(0) { $0 + $1.files.count + ($1.hasHistory ? 1 : 0) }, totalBytes: units.reduce(0) { $0 + $1.files.reduce(0) { $0 + $1.length } })
      clearLeftovers(isInside(root) ? root : root + "/" + Self.folder)
      try checkSpace(p.totalBytes, root)
      for u in units {
        p.name = (u.row.path as NSString).lastPathComponent
        progress(p)
        let before = report.missed
        do { if let r = try copy(u, root, drive, &p, &report) { report.records.append(r) } } catch let m as Missed {
          // The item as a whole can't be stored here, such as when one of its folders has a name the drive doesn't take.
          report.missed = before
          report.missed[m.why, default: 0] += max(1, u.files.count)
        }
      }
    } catch is Stopped { report.wasStopped = true } catch let e as CopyProblem {
      var isGone = options.whereIs(place) == nil
      // When a drive is pulled out, writing fails a moment before macOS stops listing it.
      for _ in 0..<15 where !isGone && e.isDriveError { usleep(100_000); isGone = options.whereIs(place) == nil }
      report.problem = isGone ? "\(place.name) was disconnected." : e.text
    } catch { report.problem = error.localizedDescription }
    return report
  }

  // MARK: What to copy

  /// Looks at the items again, so what gets copied is what's there now and not what was there at the last scan.
  private func plan(_ rows: [Row], _ report: inout CopyReport) -> [Unit] {
    var o = options
    o.roots = topPaths(rows.map(\.path))
    (o.rootsAreItems, o.isQuick, o.earlier) = (true, true, rows)
    o.progress = nil
    o.shouldStop = shouldStop
    var lists: [Row.ID: [SourceFile]]? = [:]
    let fresh = Scanner.scan(o, files: &lists).rows
    let kinds = Classifier(home: realPath(options.home), drive: options.drive?.path)
    func files(_ r: Row) -> [SourceFile] { lists?[r.id] ?? [] }

    var units: [Unit] = []
    var repos: Set<String> = [], keys: Set<String> = []
    defer { report.keysLeftOut = keys.count }
    for row in rows {
      if row.isRepo {
        // One copy of a repo covers all of its rows.
        guard repos.insert(row.path).inserted else { continue }
        let now = fresh.filter { $0.path == row.path && $0.isRepo && $0.canCopy }
        guard !now.isEmpty else { continue }
        units.append(Unit(row: row, files: now.flatMap(files), hasHistory: now.contains { $0.kind != .uncommitted }))
        continue
      }
      if row.category == .keys, !includesKeys { keys.formUnion([row.path] + (row.others ?? [])); continue }
      var found = fresh.filter { $0.id == row.id }
      if found.isEmpty { found = fresh.filter { !$0.isRepo && $0.canCopy && ($0.path == row.path || $0.path.hasPrefix(row.path + "/")) } }
      var list = found.flatMap(files)
      if row.category == .keys, row.kind == .file, !row.isFolder {
        // The same key in several places is one row. It's copied once, and any that differ by now are copied too.
        var seen: Set<String> = []
        list = (list + (row.others ?? []).compactMap { sourceFile($0) }).filter { seen.insert($0.path).inserted }
        guard let main = list.first(where: { $0.path == row.path }) ?? list.first else { continue }
        func alone(_ f: SourceFile) -> Unit {
          var r = row
          if f.path != row.path { (r.path, r.copies, r.others) = (f.path, 0, nil) }
          return Unit(row: r, files: [f])
        }
        var unit = alone(main), others: [Unit] = []
        for f in list where f.path != main.path { if f.length == main.length, same(f.path, main.path) { unit.twins.append(f) } else { others.append(alone(f)) } }
        units += [unit] + others
        continue
      }
      if !includesKeys {
        let left = list.filter { !$0.isPackage && kinds.category(path: $0.path, size: $0.length) == .keys }.map(\.path)
        keys.formUnion(left)
        list.removeAll { left.contains($0.path) }
      }
      if !list.isEmpty { units.append(Unit(row: row, files: list)) }
    }
    return units
  }

  // MARK: Copying one item

  private func copy(_ u: Unit, _ root: String, _ drive: BackupDrive, _ p: inout CopyProgress, _ report: inout CopyReport) throws -> CopyRecord? {
    if drive.isHere(u.row.path) == true { throw Missed(why: "on \(place.name) already, so a copy there would be lost with the original") }
    let fm = FileManager.default, now = Date()
    let inside = isInside(root) ? "" : Self.folder + "/"
    let source = u.row.path, name = (source as NSString).lastPathComponent
    let isSingle = !u.row.isRepo && u.files.count == 1 && u.files[0].path == source
    let spot = placeInCopy(source)
    var target = inside + spot
    if u.row.isRepo { target += "/Repo " + Self.stamp(now) }

    // The same version may be there already.
    if isSingle, !u.files[0].isPackage, drive.isSame(source, as: target), let still = sourceFile(source), still.length == u.files[0].length, still.stamp == u.files[0].stamp {
      p.files += 1
      p.bytes += still.length
      progress(p)
      return record(u, now, top: target, files: [(u.files[0], target)], wasThere: true)
    }

    // Built out of sight, then moved in when complete, so a half-finished copy never looks like a whole one.
    let stage = try makeStage(root, inside.isEmpty ? "" : Self.folder)
    // Shows another Mac that this is still going on.
    let clock = DispatchSource.makeTimerSource(queue: .global())
    clock.schedule(deadline: .now() + 600, repeating: 600)
    clock.setEventHandler { utimes(stage, nil) }
    clock.resume()
    defer {
      clock.cancel()
      try? fm.removeItem(atPath: stage)
      Self.stages.withLock { _ = $0.remove((stage as NSString).lastPathComponent) }
    }
    let box = stage + "/" + (isSingle ? name : "copy")
    if !isSingle { try makeFolder(box) }

    var done: [(file: SourceFile, sub: String, parts: [Part])] = []  // where each ends up, inside the box
    for f in u.files {
      let sub = isSingle ? "" : "/" + (u.row.isRepo ? "Uncommitted files/" : "") + String(f.path.dropFirst(source.count + 1))
      do {
        let parts = try copyItem(f, to: box + sub, &p)
        done.append((f, sub, parts.map { Part(path: $0.path, sub: sub + $0.sub, st: $0.st, edits: $0.edits) }))
      } catch let m as Missed {
        report.missed[m.why, default: 0] += 1
        try? fm.removeItem(atPath: box + sub)
      }
      p.files += 1
      progress(p)
    }
    var history: CopiedFile?, tips: [String] = [], summary = ""
    if u.hasHistory {
      do {
        let (file, saved) = try saveHistory(source, name, box, stage, &p)
        (history, tips, summary) = (file, saved.tips, saved.summary)
      } catch let m as Missed { report.missed[m.why, default: 0] += 1 }
      p.files += 1
    }
    guard !done.isEmpty || history != nil else { return nil }
    if u.row.isRepo { try writeGuide(box, name, now, history: summary, files: done.count) }
    // First the contents, so a folder in its final place is never half empty. Then the move itself, or pulling out the drive could undo it.
    try flush(root)
    target = try moveIn(box, root, target, now)
    try flush(root)
    // Another Mac that uses this drive could have been in here too, so make sure that every file has arrived.
    var lost = done.count
    done.removeAll { d in !d.parts.allSatisfy { drive.note($0.path, $0.st, edits: $0.edits, at: target + $0.sub) } }
    if let h = history { history?.to = target + "/" + h.to }
    var r = record(u, now, top: target, files: done.map { ($0.file, target + $0.sub) })
    lost -= done.count
    if let h = history, !drive.note(history: r.historyID, at: h.to) { (history, tips, summary, lost) = (nil, [], "", lost + 1) }
    if lost > 0 { report.missed["didn't arrive on \(place.name)", default: 0] += lost }
    guard !done.isEmpty || history != nil else { return nil }
    (r.history, r.tips) = (history, tips)
    if let history { r.size += history.length }
    if u.row.isRepo {
      let files = done.isEmpty ? "" : "\(done.count) uncommitted file\(done.count == 1 ? "" : "s")"
      r.row.detail = [summary, files].filter { !$0.isEmpty }.joined(separator: " and ")
      r.row.count = max(1, done.count)
    }
    return r
  }

  private func record(_ u: Unit, _ now: Date, top: String, files: [(SourceFile, String)], wasThere: Bool? = nil) -> CopyRecord {
    var list = files.map { CopiedFile(path: $0.0.path, length: $0.0.length, stamp: $0.0.stamp, isPackage: $0.0.isPackage, to: $0.1, wasThere: wasThere) }
    if let to = list.first?.to { list += u.twins.map { CopiedFile(path: $0.path, length: $0.length, stamp: $0.stamp, to: to, wasThere: wasThere) } }
    return CopyRecord(row: u.row, date: now, place: place, top: top, files: list, size: files.reduce(0) { $0 + $1.0.length })
  }

  /// Keeps the folders it was in, so 20 files called ".env" don't collide and it's clear where each came from.
  private func placeInCopy(_ path: String) -> String {
    let home = realPath(options.home)
    return path.hasPrefix(home + "/") ? String(path.dropFirst(home.count + 1)) : "Outside home" + path
  }

  private static func stamp(_ d: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH.mm.ss"
    return f.string(from: d)
  }

  // MARK: Files

  private func copyItem(_ f: SourceFile, to: String, _ p: inout CopyProgress) throws -> [Part] {
    try makeFolder((to as NSString).deletingLastPathComponent)
    var out: [Part] = []
    func copy(_ from: String, _ sub: String) throws {
      let (st, edits) = try copyFile(from, to + sub, &p)
      out.append(Part(path: from, sub: sub, st: st, edits: edits))
    }
    if !f.isPackage { try copy(f.path, "") } else {
      // A package is one thing: all of it or none of it.
      try makeFolder(to)
      guard let all = packageParts(f.path, withFolders: true) else { throw Missed(why: "partly closed to this app, or not on this Mac in full") }
      for part in all {
        if part.isFolder { try makeFolder(to + part.sub) } else if part.isLink {
          guard let link = try? FileManager.default.destinationOfSymbolicLink(atPath: f.path + part.sub) else { throw Missed(why: "couldn't be read") }
          if symlink(link, to + part.sub) != 0 { throw Missed(why: "has links this place can't store") }
        } else { try copy(f.path + part.sub, part.sub) }
      }
    }
    guard let after = sourceFile(f.path, isPackage: f.isPackage), after.length == f.length, after.stamp == f.stamp else { throw Missed(why: "changed while being copied") }
    return out
  }

  /// Copies one file, then reads the copy back and compares it with the original. Returns the original as it was all that time.
  private func copyFile(_ from: String, _ to: String, _ p: inout CopyProgress) throws -> (stat, UInt32?) {
    let input = open(from, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard input >= 0 else { throw Missed(why: errno == EPERM || errno == EACCES ? "macOS didn't allow reading it" : "couldn't be read") }
    defer { close(input) }
    var st = stat()
    guard fstat(input, &st) == 0, !isDataless(st) else { throw Missed(why: "couldn't be read") }
    let edits = TimeMachine.edits(from)
    func unchanged() throws -> (stat, UInt32?) {
      var now = stat()
      guard fstat(input, &now) == 0, Fingerprint(now) == Fingerprint(st), TimeMachine.edits(from) == edits else { throw Missed(why: "changed while being copied") }
      return (st, edits)
    }

    // On the same disk, as with cloud folders, a clone takes no time or space and can't differ.
    if place.isCloud, fclonefileat(input, AT_FDCWD, to, 0) == 0 {
      plain(to, st)
      p.bytes += st.st_size
      if shouldStop() { throw Stopped() }
      return try unchanged()
    }
    let output = open(to, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard output >= 0 else { throw failed(errno) }
    defer { close(output) }
    // FAT32 can't hold 4 GB. Better to know before writing that much.
    let bits = fpathconf(output, _PC_FILESIZEBITS)
    if bits > 1, bits < 64, st.st_size >= Int64(1) << (bits - 1) { throw failed(EFBIG) }
    _ = fcntl(output, F_NOCACHE, 1)  // so that comparing reads the drive, not memory
    let size = 4 << 20
    let a = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384), b = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384)
    defer { a.deallocate(); b.deallocate() }
    while true {
      if shouldStop() { throw Stopped() }
      let n = read(input, a, size)
      if n < 0 { throw Missed(why: "couldn't be read") }
      if n == 0 { break }
      var sent = 0
      while sent < n {
        let w = write(output, a + sent, n - sent)
        if w <= 0 { throw failed(errno) }
        sent += w
      }
      p.bytes += Int64(n)
      progress(p)
    }
    if fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_XATTR)) != 0, getxattr(from, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW) > 0 {
      throw Missed(why: "has parts this place can't store")
    }
    if fsync(output) != 0 { throw failed(errno) }
    lseek(input, 0, SEEK_SET)
    lseek(output, 0, SEEK_SET)
    while true {
      if shouldStop() { throw Stopped() }
      let n = fill(input, a, size), m = fill(output, b, size)
      if m < 0 { throw failed(errno) }
      if n < 0 { throw Missed(why: "couldn't be read") }
      if n != m || memcmp(a, b, n) != 0 {
        _ = try unchanged()
        throw CopyProblem("A copy didn't match its original, so copying stopped. \(place.name) may be failing.")
      }
      if n == 0 { break }
    }
    plain(to, st)
    return try unchanged()
  }

  /// Keeps the dates and permissions, without locks or rules that would stop the person from deleting the copy.
  private func plain(_ path: String, _ st: stat) {
    if let none = acl_init(1) {
      acl_set_file(path, ACL_TYPE_EXTENDED, none)
      acl_free(UnsafeMutableRawPointer(none))
    }
    chflags(path, st.st_flags & UInt32(UF_HIDDEN))
    chmod(path, (st.st_mode & 0o777) | 0o600)
    var times = [st.st_atimespec, st.st_mtimespec]
    utimensat(AT_FDCWD, path, &times, 0)
  }

  private func fill(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ size: Int) -> Int {
    var got = 0
    while got < size {
      let n = read(fd, buffer + got, size - got)
      if n < 0 { return -1 }
      if n == 0 { break }
      got += n
    }
    return got
  }

  // MARK: Git

  private func saveHistory(_ repo: String, _ name: String, _ box: String, _ stage: String, _ p: inout CopyProgress) throws -> (CopiedFile, Git.Saved) {
    guard var git = Git.find() else { throw Missed(why: "git isn't installed") }
    git.timeout = 3_600
    git.stop = shouldStop
    let scratch = FileManager.default.temporaryDirectory.path + "/lonefile-git-" + UUID().uuidString
    try makeFolder(scratch)
    defer { try? FileManager.default.removeItem(atPath: scratch) }
    let bundle = scratch + "/history.bundle"
    let saved: Git.Saved
    do { saved = try git.saveHistory(repo, to: bundle, scratch: scratch) } catch {
      if shouldStop() { throw Stopped() }
      throw Missed(why: (error as? Git.Failure).flatMap { $0.why.isEmpty ? nil : $0.why } ?? "git couldn't save its history")
    }
    let file = open(bundle, O_RDONLY | O_CLOEXEC)
    defer { if file >= 0 { close(file) } }
    guard let f = sourceFile(bundle), file >= 0, let hash = sha256(file) else { throw Missed(why: "git couldn't save its history") }
    p.totalBytes += f.length
    _ = try copyFile(bundle, box + "/" + name + ".bundle", &p)
    return (CopiedFile(path: repo, length: f.length, stamp: 0, to: name + ".bundle", hash: hash), saved)
  }

  private func writeGuide(_ box: String, _ name: String, _ now: Date, history: String, files: Int) throws {
    var text = "\(name), saved by Lonefile on \(now.formatted(date: .long, time: .shortened))\n"
    if !history.isEmpty {
      text += """

        "\(name).bundle" holds this repo's history: \(history).
        To get it back, open Terminal in this folder and run:

            git clone \(shellQuoted(name + ".bundle")) \(shellQuoted(name))

        Your other branches are in the clone too. To list them: git branch -r
        Stashes and commits that were on no branch are saved as branches that start with "lonefile/".

        """
    }
    if files > 0 { text += "\n\"Uncommitted files\" holds new and changed files that weren't committed. Copy them over the clone.\n" }
    text += "\nFiles that git ignores, such as .env, aren't in this folder. Lonefile lists those separately.\n"
    do { try Data(text.utf8).write(to: URL(fileURLWithPath: box + "/How to restore.txt")) } catch { throw failed(errno) }
  }

  // MARK: Folders

  /// Where copies go in a place.
  public static let folder = "Lonefile"
  static let partial = ".lonefile-partial-"
  /// Unfinished copies this app is working on right now.
  private static let stages = Mutex<Set<String>>([])
  /// Tells this Mac's unfinished copies from another Mac's on the same drive.
  static let thisMac: String = {
    var id = [UInt8](repeating: 0, count: 16), wait = timespec(tv_sec: 1, tv_nsec: 0)
    guard gethostuuid(&id, &wait) == 0 else { return "unknown" }
    return SHA256.hash(data: id).prefix(4).map { String(format: "%02x", $0) }.joined()
  }()

  private func isInside(_ root: String) -> Bool { (root as NSString).lastPathComponent == Self.folder }

  /// Removes unfinished copies, left behind only if the drive was pulled out or the app crashed. They can be large, and they're hidden.
  private func clearLeftovers(_ base: String) {
    var top = stat()
    guard lstat(base, &top) == 0, top.st_mode & S_IFMT == S_IFDIR else { return }  // through a link it would be some other folder
    for name in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] where name.hasPrefix(Self.partial) {
      let parts = name.dropFirst(Self.partial.count).split(separator: "-", maxSplits: 2)
      var isOver = false
      if parts.count == 3, parts[0] == Self.thisMac, Self.thisMac != "unknown", let pid = pid_t(parts[1]), pid > 0 {
        isOver = pid == getpid() ? !Self.stages.withLock { $0.contains(name) } : kill(pid, 0) != 0 && errno == ESRCH
      }
      // Another Mac may still be working on its own, unless it's a day old.
      var st = stat()
      if !isOver { isOver = lstat(base + "/" + name, &st) == 0 && Date().timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec) > 86_400 }
      if isOver { try? FileManager.default.removeItem(atPath: base + "/" + name) }
    }
  }

  /// Makes sure everything written so far is on the drive itself and not still in memory. Nothing may be recorded as copied before that.
  private func flush(_ root: String) throws {
    guard !place.isCloud else { return }
    let e = settle(root)
    if e != 0 { throw failed(e) }
  }

  private func makeStage(_ root: String, _ inside: String) throws -> String {
    try allowingDownloads { try makeFolder(inside, in: root) }
    let base = root + "/" + inside, temporary = FileManager.default.temporaryDirectory.path
    var a = stat(), b = stat()
    // In a cloud folder, the service would start uploading a half-finished copy.
    let isNear = place.isCloud && stat(temporary, &a) == 0 && stat(base, &b) == 0 && a.st_dev == b.st_dev
    let name = (isNear ? "lonefile-" : Self.partial + Self.thisMac + "-\(getpid())-") + UUID().uuidString
    Self.stages.withLock { _ = $0.insert(name) }
    let stage = (isNear ? temporary : base) + "/" + name
    try makeFolder(stage)
    return stage
  }

  private func makeFolder(_ path: String) throws {
    do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) } catch {
      let under = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
      throw failed(under?.domain == NSPOSIXErrorDomain ? Int32(under!.code) : EIO)
    }
  }

  /// Makes a folder in the place, one level at a time and never through a link. A link could lead back to this Mac, and the copy would be lost with it.
  private func makeFolder(_ sub: String, in root: String) throws {
    var at = root
    for name in sub.split(separator: "/") {
      at += "/" + name
      if mkdir(at, 0o777) == 0 { continue }
      let code = errno
      var st = stat()
      guard lstat(at, &st) == 0 else { throw failed(code) }
      if st.st_mode & S_IFMT == S_IFLNK { throw Missed(why: "“\(name)” on \(place.name) is a link to another folder") }
      if st.st_mode & S_IFMT != S_IFDIR { throw Missed(why: "a file called “\(name)” is in the way on \(place.name)") }
    }
  }

  /// Moves the finished copy into place. If something is there already, the new one gets the date in its name.
  private func moveIn(_ from: String, _ root: String, _ target: String, _ now: Date) throws -> String {
    try allowingDownloads {
      try makeFolder((target as NSString).deletingLastPathComponent, in: root)
      let name = target as NSString, ext = fileExtension(name.lastPathComponent)
      let stem = String(target.dropLast(ext.count)), dated = " (" + Self.stamp(now) + ")"
      for n in 0..<100 {
        let to = n == 0 ? target : stem + dated + (n == 1 ? "" : " \(n)") + ext
        var st = stat()
        if lstat(root + "/" + to, &st) == 0 { continue }
        if errno != ENOENT { throw failed(errno) }  // no answer doesn't mean that nothing is there
        var code = renamex_np(from, root + "/" + to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
        if code == ENOTSUP || code == EINVAL { code = Self.moveWithoutReplacing(from, root + "/" + to) }
        if code == 0 { return to }
        if ![EEXIST, ENOTEMPTY, ENOTDIR, EISDIR].contains(code) { throw failed(code) }
      }
      throw CopyProblem("There are too many copies of this already.")
    }
  }

  /// For drive formats that can't promise not to replace anything. Returns 0 or an error. A folder can't take the place of a file, or of a
  /// folder with something in it. For a file, its place is taken with an empty one first, which only works if nothing is there.
  static func moveWithoutReplacing(_ from: String, _ to: String) -> Int32 {
    var st = stat()
    guard lstat(from, &st) == 0 else { return errno }
    if st.st_mode & S_IFMT == S_IFDIR { return rename(from, to) == 0 ? 0 : errno }
    let taken = open(to, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard taken >= 0 else { return errno }
    close(taken)
    if rename(from, to) == 0 { return 0 }
    let code = errno
    unlink(to)
    return code
  }

  private func fileExtension(_ name: String) -> String {
    let e = (name as NSString).pathExtension
    return e.isEmpty || name.hasPrefix(".") && name.dropFirst().firstIndex(of: ".") == nil ? "" : "." + e
  }

  /// The copy folder itself may have been moved to the cloud. Opening it only fetches its list of names.
  private func allowingDownloads<T>(_ work: () throws -> T) rethrows -> T {
    let old = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_ON)
    defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(old, 0)) }
    return try work()
  }

  private func checkSpace(_ needed: Int64, _ root: String) throws {
    var s = statfs()
    guard !place.isCloud, statfs(root, &s) == 0, s.f_blocks > 0 else { return }  // Some network drives don't report their size.
    let free = Int64(s.f_bavail) * Int64(s.f_bsize)
    if free < needed + 10_000_000 {
      let f = ByteCountFormatStyle(style: .file, spellsOutZero: false)
      throw CopyProblem("There isn't enough space on \(place.name). This needs \(needed.formatted(f)) and \(free.formatted(f)) is free.")
    }
  }

  /// A size or name the place can't store is about one file, so the rest carries on. Anything else stops the copy.
  private func failed(_ code: Int32) -> any Error {
    switch code {
    case EFBIG: Missed(why: "too big for the way \(place.name) is formatted")
    case ENAMETOOLONG, EILSEQ: Missed(why: "\(place.name) can't store a name that long or with those characters")
    case ENOSPC, EDQUOT: CopyProblem("\(place.name) is full.")
    case EROFS: CopyProblem("\(place.name) is read-only.")
    case EPERM, EACCES: CopyProblem("macOS didn't allow writing to \(place.name). Check Lonefile in System Settings, under Privacy & Security, Files & Folders.")
    default: CopyProblem("Writing to \(place.name) failed: \(String(cString: strerror(code))).", isDriveError: true)
    }
  }
}

func nanoseconds(_ st: stat) -> Int64 { Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec) }

/// Sizes and dates the way the walker adds them up. nil if it isn't a file or package that's here in full.
func sourceFile(_ path: String, isPackage: Bool = false) -> SourceFile? {
  var st = stat()
  guard lstat(path, &st) == 0 else { return nil }
  if !isPackage { return st.st_mode & S_IFMT == S_IFREG && !isDataless(st) ? SourceFile(path: path, length: st.st_size, stamp: nanoseconds(st)) : nil }
  guard let parts = packageParts(path)?.filter({ !$0.isLink }) else { return nil }
  return SourceFile(path: path, length: parts.reduce(0) { $0 + $1.st.st_size }, stamp: parts.map { nanoseconds($0.st) }.max() ?? 0, isPackage: true)
}

private func same(_ a: String, _ b: String) -> Bool { FileManager.default.contentsEqual(atPath: a, andPath: b) }

/// Leaves out paths that are inside another one.
func topPaths(_ paths: [String]) -> [String] {
  var out: [String] = []
  for p in Set(paths).sorted(by: { $0.utf8.count < $1.utf8.count }) where !out.contains(where: { p.hasPrefix($0 + "/") }) { out.append(p) }
  return out.sorted()
}
