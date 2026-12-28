import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Looks for copies on a drive or in a folder that the person pointed out: a clone, a synced folder, or files copied by hand.
///
/// Names, sizes and dates only find a likely copy. They don't prove one, because a tool can put a new date on old contents, as
/// `rsync --size-only` does. So a copy counts only once its contents have been compared with the original. Nothing is ever written to the drive.
///
/// Copies that Lonefile made itself, on a drive or in a cloud folder, are checked the same way. And when it's a drive that's scanned, this Mac
/// is the place to look.
final class BackupDrive: Sendable {
  enum Use { case backups, ownCopies, thisMac }
  private enum State {
    case away, stuck(String), ready(root: String, folder: Int32)
    var isAway: Bool { if case .away = self { true } else { false } }
  }
  enum Match: Equatable {
    case same(Date), different, missing, unreadable, closed, changing, sameDrive, maybeSameDrive, gone, partly, tooMany, notLooked, notDownloaded, stopped
    /// The drive isn't connected. With a date, that's when the contents were compared, and the original hasn't changed since.
    case away(Date?)
  }

  let place: CopyPlace
  private let use: Use
  private let state: State
  private let home: String
  private let compared: Comparisons
  private let options: ScanOptions
  /// Scanned folders that are on this same drive, or may be. A copy beside the original isn't a second copy.
  private let here: [(folder: String, isCertain: Bool)]
  /// Off for formats such as ExFAT, where a file can change without leaving a trace. Files there are compared again in every scan.
  private let showsChanges: Bool
  /// Scanned folders with such a format.
  private let vague: [String]
  /// The folders to look in, when that isn't everything in the place.
  private let folders: [String]
  private let isGone = Atomic<Bool>(false)
  private let checked = Mutex(Date.distantPast)
  /// Set when something that couldn't be read may have held a copy.
  private let isPartial = Atomic(false)

  init(_ place: CopyPlace, options: ScanOptions, clouds: [CloudRoot], roots: [String], home: String, for use: Use = .backups) {
    (self.place, self.use, self.home, self.compared, self.options) = (place, use, home, options.compared, options)
    vague = roots.filter { !(options.filesShowChanges ?? Self.showsChanges($0)) }
    if use == .thisMac {
      folders = Self.ownFolders(home, options)
      (showsChanges, here) = (options.showsChanges ?? Self.showsChanges(home), [])
      let top = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
      state = folders.isEmpty || top < 0 ? .stuck("Lonefile couldn't tell whether this drive is part of this Mac") : .ready(root: "/", folder: top)
      return
    }
    folders = []
    guard let now = options.whereIs(place) else { (state, here, showsChanges) = (.away, [], true); return }
    let root = realPath(now)
    showsChanges = options.showsChanges ?? Self.showsChanges(root)
    if use == .backups, !options.trustsPlaces {
      do { _ = try CopyPlace.checkBackup(root, home: home, clouds: clouds, allowDiskImages: options.allowsDiskImages) } catch {
        (state, here) = (.stuck(error.text), [])
        return
      }
    }
    here = options.trustsPlaces || place.isCloud ? [] : Self.beside(root, roots, home: home)
    let folder = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard folder >= 0, let d = opendir(root) else {
      let isRefused = errno == EPERM || errno == EACCES
      if folder >= 0 { close(folder) }
      state = .stuck(isRefused ? "macOS didn't allow looking at \(place.name). Check Lonefile in System Settings, under Privacy & Security, Files & Folders." : "\(place.name) couldn't be read")
      return
    }
    closedir(d)
    state = .ready(root: root, folder: folder)
  }

  deinit { if case .ready(_, let folder) = state { close(folder) } }

  /// This Mac, for looking there for copies of what's on a drive.
  convenience init(thisMacFor options: ScanOptions, roots: [String], home: String) {
    self.init(CopyPlace(name: "this Mac", path: "/", mount: "/"), options: options, clouds: [], roots: roots, home: home, for: .thisMac)
  }

  /// Where people's files are on this Mac. Not if they may be on the drive that's scanned, because then they'd be lost with it.
  /// Without the home folder there's nothing to go by, so then it's none at all.
  private static func ownFolders(_ home: String, _ options: ScanOptions) -> [String] {
    guard let drive = options.drive else { return [] }
    if options.trustsPlaces { return [home] }
    var known: [dev_t: Bool] = [:]
    let found = [home, "/Users/Shared"].filter { f in
      var st = stat()
      guard lstat(f, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return false }
      let isElsewhere = known[st.st_dev] ?? (isSameDisk(f, drive.path) == false)
      known[st.st_dev] = isElsewhere
      return isElsewhere
    }
    return found.first == home ? found : []
  }

  static func showsChanges(_ folder: String) -> Bool {
    var s = statfs()
    guard statfs(folder, &s) == 0 else { return false }
    let type = withUnsafeBytes(of: s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    return ["apfs", "hfs", "ntfs", "smbfs", "nfs", "afpfs"].contains(type)
  }

  /// Which of these folders are on the same disk as the place. The ones beside the home folder can't be, because a place on that disk is refused.
  private static func beside(_ place: String, _ roots: [String], home: String) -> [(folder: String, isCertain: Bool)] {
    var top = stat(), there = stat(), known: [dev_t: Bool?] = [:], out: [(String, Bool)] = []
    lstat(home, &top)
    guard lstat(place, &there) == 0 else { return roots.map { ($0, false) } }
    for r in roots {
      var st = stat()
      guard lstat(r, &st) == 0 else { out.append((r, false)); continue }
      if st.st_dev == top.st_dev, there.st_dev != top.st_dev { continue }
      let answer = known[st.st_dev] ?? (st.st_dev == there.st_dev ? true : isSameDisk(r, place))
      known[st.st_dev] = .some(answer)
      if answer != false { out.append((r, answer == true)) }
    }
    return out
  }

  /// nil when there's no telling.
  private static func isSameDisk(_ a: String, _ b: String) -> Bool? {
    guard let x = network(a), let y = network(b) else { return nil }
    if x.isNetwork != y.isNetwork { return x.mayBeThisMac || y.mayBeThisMac ? nil : false }
    if x.isNetwork { return x.host != nil && y.host != nil && x.host != y.host ? false : nil }
    guard let p = disks(ofFolder: a), let q = disks(ofFolder: b) else { return nil }
    return !p.names.isDisjoint(with: q.names)
  }

  private var source: Source { use == .thisMac ? .thisMac : .drive }

  var service: ServiceState {
    var s = ServiceState(source: source, isOn: true, note: "Checked")
    if use == .thisMac {
      if case .stuck(let why) = state { (s.isStuck, s.note) = (true, why); return s }
      let n = searched.withLock { $0.refused.count }
      if n > 0 { s.note += ", except \(n) folder\(n == 1 ? "" : "s") that couldn't be opened" }
      return s
    }
    (s.name, s.place) = (place.name, place.id)
    switch state {
    case .away: (s.isAway, s.note) = (true, "Not connected. Files compared with it earlier still count, if they haven't changed")
    case .stuck(let why): (s.isStuck, s.note) = (true, why)
    case .ready where isGone.load(ordering: .relaxed): (s.isStuck, s.note) = (true, "It was disconnected during the scan")
    case .ready where isPartial.load(ordering: .relaxed) || searched.withLock({ $0.hasFailed }): (s.isStuck, s.note) = (true, "Part of it couldn't be read")
    case .ready: break
    }
    return s
  }

  // MARK: Answers

  /// One answer for each file, in the same order.
  func claims(for files: [Walk.File], repos: [String], report: @escaping @Sendable (ScanProgress) -> Void, stop: @escaping @Sendable () -> Bool) -> [Claim] {
    let name = place.name, source = source
    switch state {
    case .stuck(let why): return files.map { _ in Claim(.unknown, source, why) }
    case .away:
      return parallel(files.count) { i, _ in
        self.whenAway(files[i]).map { Claim(.inferred, .drive, "Compared with the copy on \(name) on \(Self.text($0)). It isn't connected, so the copy can't be checked now.", asOf: $0) }
          ?? Claim(.unknown, .drive, "Connect \(name) to check it")
      }
    case .ready(let root, _):
      return zip(files, look(for: files, repos, root, report, stop)).map { f, m in
        switch m {
        case .same(let day): Claim(.confirmed, source, "On \(name). The contents were compared on \(Self.text(day)).", asOf: day)
        case .notLooked: notLooked(f.path)
        case .tooMany: Claim(.unknown, source, "Too many files on \(name) have this name and size to compare them all")
        case .away: Claim(.unknown, source, "Connect \(name) to check it")
        case .different: Claim(.none, source, "The version on \(name) is different")
        case .missing: Claim(.none, source, "Not found on \(name)")
        case .sameDrive: Claim(.none, source, "\(name) is the drive it's on")
        case .maybeSameDrive: Claim(.unknown, source, "\(name) may be the drive it's on")
        case .unreadable: Claim(.unknown, source, "The copy on \(name) couldn't be read")
        case .closed: Claim(.unknown, source, "It couldn't be compared with the copy on \(name), because it can't be opened")
        case .changing: Claim(.unknown, source, "It changed while it was being compared")
        case .partly: Claim(.unknown, source, closed(f.path))
        case .notDownloaded: Claim(.unknown, source, "One of your cloud folders has a file with this name and size, but it isn't downloaded, so it couldn't be compared")
        case .gone, .stopped: Claim(.unknown, source, "\(name) was disconnected during the scan")
        }
      }
    }
  }

  /// Right after a scan the drive isn't looked through again, so the answer is the one from then.
  private func notLooked(_ path: String) -> Claim {
    let rows = options.earlier.filter { path == $0.path || path.hasPrefix($0.path + "/") }
    let nearest = rows.map(\.path.utf8.count).max()
    let known = !rows.isEmpty && rows.filter { $0.path.utf8.count == nearest }.allSatisfy { $0.verdict == .onlyHere }
    return known ? Claim(.none, source, "Not found on \(place.name)") : Claim(.unknown, source, "Scan again to look for it on \(place.name)")
  }

  /// Why something that wasn't found may still be there.
  private func closed(_ path: String) -> String {
    let folder = searched.withLock { [places = expected(path, "/")] in $0.closed(places, isMedia: Self.isMedia(path)) }
    return folder.map { "“\((($0 as NSString).lastPathComponent as NSString).deletingPathExtension)” on this Mac can't be opened, so a copy in there wouldn't be found" } ?? "Part of \(place.name) couldn't be read"
  }
  private static func isMedia(_ path: String) -> Bool { Classifier(home: "/").category(path: path, size: .max) == .media }

  /// Whether the commits a finding is about are in a copy of the repo on the drive.
  func claim(tips: [String], gitFolder: String, remotes: [String], git: Git?) -> Claim {
    let name = place.name, source = source
    switch state {
    case .stuck(let why): return Claim(.unknown, source, why)
    case .away:
      if !tips.isEmpty, let day = compared.seen(tips, on: store) {
        return Claim(.inferred, .drive, "On \(name) on \(Self.text(day)). It isn't connected, so the copy can't be checked now.", asOf: day)
      }
      return Claim(.unknown, .drive, "Connect \(name) to check it")
    case .ready(let root, _):
      if let h = isHere(gitFolder) { return Claim(h ? .none : .unknown, source, "\(name) \(h ? "is" : "may be") the drive it's on") }
      guard let git, !tips.isEmpty else { return Claim(.unknown, source, "This history can't be checked on \(name)") }
      let places = expected(gitFolder, root), found = searched.withLock { $0 }
      var isUnsure = false, own = stat()
      guard lstat(gitFolder, &own) == 0 else { return Claim(.unknown, source, "It changed while it was being checked") }
      for to in places + (found.repos[Self.repoName(gitFolder)] ?? []) {
        // A linked folder could lead back to this Mac.
        guard let st = look(at: to) else {
          if ![ENOENT, ENOTDIR, ELOOP].contains(errno) { isUnsure = true }
          continue
        }
        // A worktree can be on one drive and its repo on the other. That repo isn't its own copy.
        guard st.st_mode & S_IFMT == S_IFDIR, st.st_ino != own.st_ino || st.st_dev != own.st_dev else { continue }
        switch git.holds(tips, in: full(root, to), remotes: remotes) {
        case true?:
          guard isConnected(root) else { break }
          if !isSettled(root) { isUnsure = true; continue }
          compared.add(commits: tips, on: store)
          return Claim(.confirmed, source, "Its history is on \(name)", asOf: Date())
        case nil: isUnsure = true
        case false?: break
        }
      }
      if !isConnected(root) { return Claim(.unknown, source, "\(name) was disconnected during the scan") }
      if options.isQuick, !isUnsure { return notLooked((gitFolder as NSString).deletingLastPathComponent) }
      // Seen there before, but not now.
      compared.forget(commits: tips, on: store)
      if isUnsure { return Claim(.unknown, source, "The copy of this repo on \(name) couldn't be read") }
      return found.mayHide(places) ? Claim(.unknown, source, closed(gitFolder)) : Claim(.none, source, "Not in a copy on \(name)")
    }
  }

  // MARK: Copies Lonefile made

  /// Where what was compared is remembered. The same file can have been copied here twice, so for Lonefile's own copies each is kept apart.
  private var store: String {
    switch use {
    case .backups: place.id
    case .ownCopies: "copies\0" + place.id
    case .thisMac: "mac\0" + (options.drive?.id ?? "")  // two drives can have the same name, and so the same paths
    }
  }
  private func key(_ path: String, _ to: String?) -> String { use == .ownCopies ? path + "\0" + (to ?? "") : path }

  /// Whether each copy is still there, and still the same as its original.
  func matches(_ copies: [(file: Walk.File, to: String)], report: @escaping @Sendable (ScanProgress) -> Void, stop: @escaping @Sendable () -> Bool) -> [Match] {
    switch state {
    case .stuck: return copies.map { _ in .unreadable }
    case .away: return parallel(copies.count) { i, _ in .away(self.whenAway(copies[i].file, copies[i].to)) }
    case .ready(let root, _):
      var answers: [Match?] = parallel(copies.count) { i, _ in
        let (f, to) = copies[i]
        if let h = self.isHere(f.path) { return h ? .sameDrive : .maybeSameDrive }
        var st = stat()
        return !f.isPackage && lstat(f.path, &st) == 0 ? self.known(f.path, st, at: to).map { .same($0.date) } : nil
      }
      let left = answers.indices.filter { answers[$0] == nil }, add = counter(left.reduce(0) { $0 + copies[$1].file.length }, place.name, report)
      let done: [Match] = parallel(left.count, workers: 4) { i, buffers in
        let (f, to) = copies[left[i]]
        if stop() { return .stopped }
        return f.isPackage ? self.compare(package: f.path, to, buffers, add, stop) : self.compare(f.path, to, buffers, add, stop)
      }
      for (i, m) in zip(left, done) { answers[i] = m }
      if !isConnected(root) { return parallel(copies.count) { i, _ in .away(self.whenAway(copies[i].file, copies[i].to)) } }
      for (c, m) in zip(copies, answers) { remember(c.file, m!, c.to) }
      return answers.map { $0! }
    }
  }
  /// Call when all matches are done. A drive can have several records.
  func forgetUnused() {
    if case .ready = state, !options.isQuick { compared.forgetUnused(on: store, under: options.roots.map(realPath)) }
  }

  /// The same for a repo's history, which has no original to compare with. Its hash was noted when it was made.
  func match(history h: CopiedFile, id: String) -> Match {
    guard case .ready(let root, let folder) = state else { return state.isAway ? .away(compared.find(id, on: store)?.date) : .unreadable }
    if let here = isHere(h.path) { return here ? .sameDrive : .maybeSameDrive }
    func answer() -> Match {
      guard let st = look(at: h.to) else { return [ENOENT, ENOTDIR, ELOOP].contains(errno) ? .missing : .unreadable }
      guard st.st_mode & S_IFMT == S_IFREG, st.st_size == h.length else { return .different }
      if let c = compared.find(id, on: store), c.to == h.to, isUnchanged(st, c) { return .same(c.date) }
      guard let hash = h.hash else { return .unreadable }
      let f = openat(folder, h.to, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
      guard f >= 0 else { return .unreadable }
      defer { close(f) }
      _ = fcntl(f, F_NOCACHE, 1)
      guard let now = sha256(f) else { return .unreadable }
      if now != hash { return .different }
      return note(history: id, at: h.to) ? .same(Date()) : .unreadable
    }
    let m = answer()
    if !isConnected(root) { return .away(compared.find(id, on: store)?.date) }
    if case .same = m {} else { compared.forget(id, on: store) }
    return m
  }

  /// Notes a copy that was compared while it was made. False if it isn't there as it should be.
  func note(_ path: String, _ original: stat, edits: UInt32?, at to: String) -> Bool {
    guard let st = look(at: to), st.st_mode & S_IFMT == S_IFREG, st.st_size == original.st_size else { return false }
    compared.add(Compared(file: Fingerprint(original), number: UInt64(original.st_ino), edits: edits ?? 0, to: to, copy: Fingerprint(st), date: Date()), key(path, to), on: store)
    return true
  }
  func note(history id: String, at to: String) -> Bool {
    guard let st = look(at: to), st.st_mode & S_IFMT == S_IFREG else { return false }
    compared.add(Compared(file: Fingerprint(st), number: 0, edits: 0, to: to, copy: Fingerprint(st), date: Date()), id, on: store)
    return true
  }

  /// Whether a copy is as it was, whatever has become of the original. nil when the drive isn't connected.
  func isIntact(_ f: CopiedFile) -> Bool? {
    guard case .ready(let root, _) = state else { return nil }
    let file = Walk.File(path: f.path, dir: 0, repo: -1, cloud: -1, size: f.length, modified: .distantPast, length: f.length, stamp: f.stamp, isPackage: f.isPackage)
    var isThere = false, isHere = true
    if let st = look(at: f.to) {
      if !f.isPackage { (isThere, isHere) = (st.st_mode & S_IFMT == S_IFREG && st.st_size == f.length, !isDataless(st)) } else if let parts = packageParts(full(root, f.to)) {
        // Finder may have added its own notes.
        func size(_ all: [PackagePart]) -> Int64 { all.reduce(0) { $0 + ($1.isLink ? 0 : $1.st.st_size) } }
        isThere = size(parts.filter { !$0.isExtra }) <= f.length && size(parts) >= f.length
      } else { (isThere, isHere) = (place.isCloud, false) }  // it may have been cleared from this Mac to save space
    }
    if isThere, isHere, let now = sourceFile(f.path, isPackage: f.isPackage), now.length == f.length, now.stamp == f.stamp, let m = matches([(file, f.to)], report: { _ in }, stop: { false }).first {
      // Without the original there would be nothing to compare it with.
      isThere = ![.missing, .different, .unreadable].contains(m)
    }
    if !isConnected(root) { return nil }
    if !isThere { remember(file, .missing, f.to) }
    return isThere
  }

  /// Compares a file with one that's in the way of a new copy.
  func isSame(_ path: String, as to: String) -> Bool {
    guard case .ready(let root, _) = state, look(at: to) != nil, place.isCloud || settle(root) == 0, case .same = compare(path, to, Buffers(), { _ in }, { false }) else { return false }
    return isConnected(root)
  }

  /// Something that was seen on the drive before, but not now, mustn't count again once the drive is away.
  private func remember(_ f: Walk.File, _ m: Match, _ to: String? = nil) {
    switch m {
    case .same, .away, .gone, .stopped, .closed, .changing, .sameDrive, .maybeSameDrive: return
    case .notLooked:
      guard !f.isPackage, let c = compared.find(f.path, on: store), look(at: c.to).map({ Fingerprint($0) != c.copy }) ?? true else { return }
      compared.forget(f.path, on: store)
    default:
      compared.forget(key(f.path, to), on: store)
      if f.isPackage { for p in packageParts(f.path) ?? [] { compared.forget(key(f.path + p.sub, to.map { $0 + p.sub }), on: store) } }
    }
  }

  /// A path in the place, from the top of this Mac.
  private func full(_ root: String, _ to: String) -> String { (root == "/" ? "" : root) + "/" + to }
  /// Whether a scanned file can change without leaving a trace. Then an earlier comparison says nothing about it now.
  private func isVague(_ path: String) -> Bool { vague.contains { path == $0 || path.hasPrefix($0 + "/") } }
  /// nil when it's on another drive, false when that's not certain.
  func isHere(_ path: String) -> Bool? { here.first { path == $0.folder || path.hasPrefix($0.folder + "/") }?.isCertain }
  static func text(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .omitted) }
  /// How many names two paths have in common, counted from the end.
  static func shared(_ a: String, _ b: String) -> Int {
    var n = 0
    for (x, y) in zip(a.utf8.reversed(), b.utf8.reversed()) {
      if x != y { return n }
      if x == UInt8(ascii: "/") { n += 1 }
    }
    return n + 1
  }
  private static func folderName(_ path: String) -> String { ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent }
  private static func repoName(_ gitFolder: String) -> String { ((gitFolder as NSString).deletingLastPathComponent as NSString).lastPathComponent }

  // MARK: When the drive is away

  private func whenAway(_ f: Walk.File, _ to: String? = nil) -> Date? {
    func known(_ path: String, _ st: stat, _ to: String?) -> Compared? { compared.find(key(path, to), on: store).flatMap { $0.isStill(path, st) ? $0 : nil } }
    if isHere(f.path) != nil || isVague(f.path) { return nil }
    if !f.isPackage {
      var st = stat()
      return lstat(f.path, &st) == 0 ? known(f.path, st, to)?.date : nil
    }
    // Every part has to have been in one and the same copy.
    guard let parts = packageParts(f.path) else { return nil }
    var top: String?, day = Date()
    for p in parts where !p.isLink && !p.isExtra {
      guard let c = known(f.path + p.sub, p.st, to.map { $0 + p.sub }), c.to.hasSuffix(p.sub), case let t = String(c.to.dropLast(p.sub.count)), t == top ?? t else { return nil }
      (top, day) = (t, min(day, c.date))
    }
    return top == nil || parts.contains { $0.isLink && Double(Fingerprint($0.st).changed) / 1e9 >= day.timeIntervalSince1970 } ? nil : day
  }

  // MARK: Looking through the drive

  /// With no name, it's for copies that were renamed, as Photos does with everything it's given.
  private struct Key: Hashable { var name: String, length: Int64, folder = "" }
  /// From this size on, two different files hardly ever have exactly the same length, so it's worth comparing them whatever they're called.
  static let distinct: Int64 = 64 << 10
  private struct Found {
    var files: [Key: [String]] = [:]
    /// The same, for files in a folder with the same name too. Some names, such as "index.js", are everywhere.
    var near: [Key: [String]] = [:]
    var packages: [String: [String]] = [:]
    /// More files had this name and size than it's worth noting.
    var cut: Set<Key> = []
    var rest = Searched()
  }
  private struct Searched {
    /// Copies of `.git` folders seen on the way, by the name of the folder they're in.
    var repos: [String: [String]] = [:]
    /// The drive failed somewhere, so "not found" proves nothing.
    var hasFailed = false
    /// Folders that couldn't be opened. On a clone there are always some, in macOS's own places and in other people's home folders.
    var refused: [String] = []
    var isClone = false
    /// On this Mac: the folders where people keep things. One closed folder deep in an app's data mustn't cast doubt on everything.
    var main: Set<String>?

    /// On this Mac: a folder that couldn't be opened and that may well have this. A photo can also be in a closed Photos library.
    func closed(_ places: [String], isMedia: Bool) -> String? {
      guard let main else { return nil }
      return refused.first { r in main.contains(r) || isMedia && r.hasSuffix(".photoslibrary") || places.contains { $0 == r || $0.hasPrefix(r + "/") } }
    }

    /// Whether something that wasn't found could be in a part that couldn't be read.
    func mayHide(_ places: [String], isMedia: Bool = false) -> Bool {
      if main != nil { return closed(places, isMedia: isMedia) != nil }
      return hasFailed || refused.contains { r in
        let top = r.prefix { $0 != "/" }
        return r.isEmpty || places.contains { $0 == r || $0.hasPrefix(r + "/") } || !BackupDrive.ownPlaces.contains(String(top)) && !(isClone && top == "Users")
      }
    }
  }
  private let searched = Mutex(Searched())
  /// macOS's own, at the top of a clone.
  private static let ownPlaces: Set<String> = ["private", "Library", "usr", "opt", "System", "Applications", "bin", "sbin", "cores", "dev"]

  /// Where people keep things, in a home folder.
  private static let mainFolders = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Library/Mobile Documents", "Library/CloudStorage"]
  /// What apps clear out by themselves, in ~/Library.
  private static let cleared: Set<String> = ["Caches", "Cache", "tmp", "Temp", "Temporary"]
  /// Parts of macOS and downloaded code. Skipped to save time.
  private static let systemFolders: Set<String> = ["System", "Applications", "bin", "sbin", "cores", "dev"]
  /// How many likely copies of one file to look at. Small files are quick to compare, and their names are the common ones.
  private static func most(_ length: Int64) -> Int { max(20, Int(min(500, (64 << 20) / max(1, length)))) }
  private static let downloaded: Set<String> = ["node_modules", ".build", "DerivedData", "Pods"]

  /// Reads names, sizes and dates only.
  private func search(_ root: String, for files: [Walk.File], _ repos: [String], _ report: (ScanProgress) -> Void, _ stop: () -> Bool) -> Found {
    var out = Found(), names: Set<String> = [], gits: [String: [String]] = [:]
    for f in files {
      let name = (f.path as NSString).lastPathComponent
      if f.isPackage { out.packages[name] = [] } else {
        out.files[Key(name: name, length: f.length)] = []
        names.insert(name)
        if f.length >= Self.distinct { out.files[Key(name: "", length: f.length)] = [] }
      }
    }
    for r in repos { gits[Self.repoName(r)] = [] }
    let isMac = use == .thisMac
    if isMac { out.rest.main = Set(([home] + Self.mainFolders.map { home + "/" + $0 }).map { String($0.dropFirst()) }) }
    var argv: [UnsafeMutablePointer<CChar>?] = (isMac ? folders : [root]).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    guard let tree = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { out.rest.hasFailed = true; return out }
    defer { fts_close(tree) }
    let kinds = Classifier(home: isMac ? home : root + home), top = root == "/" ? 1 : root.utf8.count + 1
    // Only a clone has macOS in these. Anywhere else "dev" is somebody's work.
    let hasSystem = !isMac && look(at: "System") != nil && look(at: "Users") != nil
    /// Folders on this Mac whose contents come and go, or that would have to be downloaded first.
    func isPassing(_ name: String, _ e: FTSENT) -> Bool {
      if let st = e.fts_statp?.pointee, isDataless(st) { return true }
      let path = String(cString: e.fts_path)
      return Self.cleared.contains(name) && path.hasPrefix(home + "/Library/") || kinds.isReplaceableFolder(path)
    }
    var seen = 0
    func inside(_ e: FTSENT) -> String { String(cString: e.fts_path + min(top, Int(e.fts_pathlen))) }
    while let entry = fts_read(tree) {
      let e = entry.pointee, info = Int32(e.fts_info)
      seen += 1
      if seen % 1_000 == 0 {
        if stop() { return out }
        if seen % 5_000 == 0 { report(.looking(files: seen, place: place.name)) }
      }
      switch info {
      case FTS_D where e.fts_level > 0:
        let name = String(cString: e.fts_path + Int(e.fts_pathlen) - Int(e.fts_namelen))
        if name == ".git" {
          let repo = Self.repoName(String(cString: e.fts_path))
          if gits[repo] != nil { gits[repo]!.append(inside(e)) }
          fts_set(tree, entry, FTS_SKIP)
        } else if Classifier.throwaway.contains(name) || name.hasPrefix(Copier.partial) || hasSystem && e.fts_level == 1 && Self.systemFolders.contains(name)
          || (isMac ? isPassing(name, e) : Self.downloaded.contains(name) && kinds.isReplaceableFolder(String(cString: e.fts_path))) {
          fts_set(tree, entry, FTS_SKIP)
        } else if out.packages[name] != nil { out.packages[name]!.append(inside(e)) }
      case FTS_F:
        guard let st = e.fts_statp?.pointee else { continue }
        let name = String(cString: e.fts_path + Int(e.fts_pathlen) - Int(e.fts_namelen))
        if st.st_size >= Self.distinct, !isDataless(st), case let any = Key(name: "", length: st.st_size), let n = out.files[any]?.count, n < 20 { out.files[any]!.append(inside(e)) }
        guard names.contains(name), case var key = Key(name: name, length: st.st_size), let n = out.files[key]?.count else { continue }
        let path = inside(e), most = Self.most(key.length)
        if n < most { out.files[key]!.append(path) } else { out.cut.insert(key) }
        key.folder = Self.folderName(path)
        if out.near[key, default: []].count < 2 * most { out.near[key, default: []].append(path) }
      case FTS_DNR, FTS_ERR, FTS_NS:
        // Something deleted just now isn't a failing drive.
        if e.fts_errno == EPERM || e.fts_errno == EACCES || isMac && e.fts_errno != ENOENT { out.rest.refused.append(inside(e)) } else if e.fts_errno != ENOENT { out.rest.hasFailed = true }
      default: break
      }
    }
    if errno != 0 { out.rest.hasFailed = true }  // it's 0 at a normal end
    out.rest.repos = gits
    out.rest.isClone = look(at: "Users/" + (home as NSString).lastPathComponent) != nil
    searched.withLock { [rest = out.rest] in $0 = rest }
    return out
  }

  /// Where it would be in a clone, a copy of the home folder, or a copy of just one folder.
  private func expected(_ path: String, _ root: String) -> [String] {
    if use == .thisMac {
      // The other way round: the drive can be a clone, or have a copy of the home folder or of folders in it.
      guard let drive = options.drive?.path, path.hasPrefix(drive + "/") else { return [] }
      let rel = String(path.dropFirst(drive.count + 1)), mine = String(home.dropFirst()), parts = rel.split(separator: "/")
      return (rel.hasPrefix(mine + "/") ? [rel] : []) + [mine + "/" + rel] + (parts.count > 1 ? [mine + "/" + parts.dropFirst().joined(separator: "/")] : [])
    }
    var out = [String(path.dropFirst())]
    if path.hasPrefix(home + "/") {
      let rel = String(path.dropFirst(home.count + 1))
      out += [(home as NSString).lastPathComponent + "/" + rel, rel]
    }
    let parts = path.split(separator: "/"), top = (root as NSString).lastPathComponent
    if let i = parts.lastIndex(where: { $0 == top }), i + 1 < parts.count { out.append(parts[(i + 1)...].joined(separator: "/")) }
    return out
  }

  private func look(for files: [Walk.File], _ repos: [String], _ root: String, _ report: @escaping @Sendable (ScanProgress) -> Void, _ stop: @escaping @Sendable () -> Bool) -> [Match] {
    // What was compared before and is still the same on both sides.
    var answers: [Match?] = parallel(files.count) { i, _ in
      let f = files[i]
      if let h = self.isHere(f.path) { return h ? .sameDrive : .maybeSameDrive }
      var st = stat()
      guard !f.isPackage, lstat(f.path, &st) == 0 else { return nil }
      return self.known(f.path, st).map { .same($0.date) }
    }
    let left = answers.indices.filter { answers[$0] == nil }
    let isQuick = options.isQuick
    let found = !isQuick && !(left.isEmpty && repos.isEmpty) ? search(root, for: left.map { files[$0] }, repos, report, stop) : Found()
    if stop() { return files.map { _ in .stopped } }

    // Where it was before or belongs, then everything with its name and size. `near` are those in a folder with the same name.
    let likely: [(first: [String], near: [String], all: [String], renamed: [String], isCut: Bool)] = parallel(left.count) { i, _ in
      let f = files[left[i]], name = (f.path as NSString).lastPathComponent, before = [self.before(f)].compactMap { $0 }
      if f.isPackage { return (before + (isQuick ? self.expected(f.path, root) : []), [], found.packages[name] ?? [], [], false) }
      let all = found.files[Key(name: name, length: f.length)] ?? [], isCommon = all.count >= 20
      let near = isCommon ? found.near[Key(name: name, length: f.length, folder: Self.folderName(f.path))] ?? [] : []
      return (before + (isQuick || isCommon ? self.expected(f.path, root) : []), near, all, found.files[Key(name: "", length: f.length)] ?? [], found.cut.contains(Key(name: name, length: f.length)))
    }
    func hasPlaces(_ i: Int) -> Bool { !likely[i].first.isEmpty || !likely[i].all.isEmpty || !likely[i].renamed.isEmpty }
    // Anything still on its way to the drive has to arrive before it can count.
    if likely.indices.contains(where: hasPlaces), !isSettled(root) { return answers.map { $0 ?? .unreadable } }

    let add = counter(likely.indices.reduce(Int64(0)) { $0 + (hasPlaces($1) ? files[left[$1]].length : 0) }, place.name, report)
    let compared: [Match] = parallel(left.count, workers: 4) { i, buffers in
      let f = files[left[i]]
      if self.isGone.load(ordering: .relaxed) { return .gone }
      var best = Match.missing, isFirst = true, tried: Set<String> = []
      let l = likely[i], steps: [() -> [String]] = [
        { l.first },
        // The more folders they have in common, the likelier.
        { (l.near.isEmpty ? l.all : l.near).map { ($0, Self.shared($0, f.path)) }.max { $0.1 < $1.1 }.map { [$0.0] } ?? [] },
        { l.near + l.all }, { l.renamed },
      ]
      // Hundreds of files can have the same name, so each step is only worked out when the one before it found nothing.
      for to in steps.lazy.flatMap({ $0() }) where tried.insert(to).inserted {
        if stop() { return .stopped }
        var done: Int64 = 0
        let tick: (Int64) -> Void = { n in if isFirst { done += n; add(n) } }
        let m = f.isPackage ? self.compare(package: f.path, to, buffers, tick, stop) : self.compare(f.path, to, buffers, tick, stop)
        if isFirst { add(max(0, f.length - done)) }  // it can stop early
        isFirst = false
        switch m {
        case .missing: continue
        case .different: if best == .missing, f.isPackage { best = .different }
        case .notDownloaded: best = .notDownloaded
        case .unreadable:
          if !self.wasJustConnected(root) { return .gone }
          best = .unreadable
        default: return m
        }
      }
      if best == .unreadable || best == .notDownloaded { return best }
      if isQuick { return .notLooked }
      if likely[i].isCut { return .tooMany }
      let places = self.expected(f.path, root)
      if found.rest.mayHide(places, isMedia: Self.isMedia(f.path)) { return .partly }
      return best == .missing && ([self.before(f)].compactMap { $0 } + places).contains { self.look(at: $0) != nil } ? .different : best
    }
    for (i, m) in zip(left, compared) { answers[i] = m }
    if compared.contains(where: { $0 == .partly || $0 == .unreadable }) { isPartial.store(true, ordering: .relaxed) }
    // A drive that's pulled out looks like one with nothing on it.
    if !isConnected(root) { return answers.map { m in if case .same = m { m! } else { .gone } } }
    if !stop() { for i in left { remember(files[i], answers[i] ?? .missing) } }
    if !stop(), !isQuick { self.compared.forgetUnused(on: store, under: options.roots.map(realPath)) }
    return answers.map { $0 ?? .missing }
  }

  /// Makes sure everything written so far is on the drive itself and not still in memory. Asked once.
  private func isSettled(_ root: String) -> Bool {
    if place.isCloud { return true }
    return settled.withLock { s in
      if s == nil { s = settle(use == .thisMac ? home : root) == 0 }
      return s!
    }
  }
  private let settled = Mutex<Bool?>(nil)

  private func isConnected(_ root: String) -> Bool {
    if use == .thisMac { return true }
    guard case .ready(_, let folder) = state, !isGone.load(ordering: .relaxed) else { return false }
    var st = stat()
    if fstat(folder, &st) == 0, options.whereIs(place).map(realPath) == root, let d = opendir(root) { closedir(d); return true }
    isGone.store(true, ordering: .relaxed)
    return false
  }

  /// For asking after each file. Finding out takes a moment, so that happens four times a second. At the end it's asked properly.
  private func wasJustConnected(_ root: String) -> Bool {
    checked.withLock { last in
      if Date().timeIntervalSince(last) < 0.25 { return !isGone.load(ordering: .relaxed) }
      defer { last = Date() }
      return isConnected(root)
    }
  }

  // MARK: Comparing

  private final class Buffers {
    static let size = 4 << 20
    let a = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384), b = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384)
    deinit { a.deallocate(); b.deallocate() }
  }

  /// Something on the drive, never through a link. On a clone, those can lead back to this Mac.
  private func look(at to: String) -> stat? {
    guard case .ready(_, let folder) = state else { return nil }
    var st = stat()
    return fstatat(folder, to, &st, AT_SYMLINK_NOFOLLOW_ANY) == 0 ? st : nil
  }

  private func known(_ path: String, _ st: stat, at to: String? = nil) -> Compared? {
    if isVague(path), !options.isQuick { return nil }
    guard let c = compared.find(key(path, to), on: store), c.to == to ?? c.to, c.isStill(path, st), let there = look(at: c.to), isUnchanged(there, c) else { return nil }
    return c
  }

  /// FAT keeps dates to two seconds, and cloud services may round them.
  private static let roughly: Int64 = 2_000_000_000

  /// Whether a copy is certainly the one that was compared. Otherwise it's compared again.
  private func isUnchanged(_ now: stat, _ c: Compared) -> Bool {
    let then = c.copy
    if Fingerprint(now) == then { return showsChanges && !then.canHideAnEdit(after: c.date) || options.isQuick }
    // Uploading a file marks it, which looks like a change. One that was cleared from this Mac since then can't be compared.
    return place.isCloud && (options.isQuick || isDataless(now)) && now.st_size == then.length && abs(nanoseconds(now) - then.stamp) <= Self.roughly
  }

  /// Where it was found last time.
  private func before(_ f: Walk.File) -> String? {
    if !f.isPackage { return compared.find(f.path, on: store)?.to }
    guard let p = packageParts(f.path)?.first(where: { !$0.isLink }), let to = compared.find(f.path + p.sub, on: store)?.to, to.hasSuffix(p.sub) else { return nil }
    return String(to.dropLast(p.sub.count))
  }

  private func compare(_ path: String, _ to: String, _ buffers: Buffers, _ tick: (Int64) -> Void, _ stop: () -> Bool) -> Match {
    guard case .ready(_, let folder) = state else { return .gone }
    var before = stat(), after = stat(), there = stat(), later = stat()
    guard let first = look(at: to) else { return errno == ENOENT || errno == ENOTDIR || errno == ELOOP ? .missing : .unreadable }
    guard first.st_mode & S_IFMT == S_IFREG else { return .different }
    if use == .thisMac, isDataless(first) { return .notDownloaded }
    let mine = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard mine >= 0 else { return errno == ENOENT ? .changing : .closed }
    defer { close(mine) }
    let copy = openat(folder, to, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
    guard copy >= 0 else { return .unreadable }
    defer { close(copy) }
    guard fstat(mine, &before) == 0, before.st_mode & S_IFMT == S_IFREG, !isDataless(before) else { return .closed }
    guard fstat(copy, &there) == 0 else { return .unreadable }
    guard there.st_size == before.st_size, there.st_ino != before.st_ino || there.st_dev != before.st_dev, options.trustsPlaces || place.isCloud || there.st_dev != before.st_dev else { return .different }
    let edits = TimeMachine.edits(path)
    // Reads the drive and not memory, and leaves memory to the apps in use.
    _ = fcntl(copy, F_NOCACHE, 1)
    _ = fcntl(mine, F_NOCACHE, 1)
    var left = before.st_size
    while left > 0 {
      if stop() { return .stopped }
      let want = Int(min(left, Int64(Buffers.size))), n = fill(copy, buffers.b, want)
      if n < 0 { return .unreadable }
      let m = fill(mine, buffers.a, want)
      if m < 0 { return .closed }
      if n != want || m != want || memcmp(buffers.a, buffers.b, want) != 0 {
        return lstat(path, &after) == 0 && Fingerprint(after) == Fingerprint(before) ? .different : .changing
      }
      left -= Int64(want)
      tick(Int64(want))
    }
    if let m = compareResources(mine, copy) { return m }
    guard fstat(mine, &after) == 0, Fingerprint(after) == Fingerprint(before), TimeMachine.edits(path) == edits,
      fstat(copy, &later) == 0, Fingerprint(later) == Fingerprint(there)
    else { return .changing }
    let now = Date()
    compared.add(Compared(file: Fingerprint(before), number: UInt64(before.st_ino), edits: edits ?? 0, to: to, copy: Fingerprint(there), date: now), key(path, to), on: store)
    compared.save(ifOlderThan: 60)
    return .same(now)
  }

  /// Some old kinds of files, such as fonts, keep their contents in a second part. nil when there's nothing to object to.
  private func compareResources(_ mine: Int32, _ copy: Int32) -> Match? {
    let name = "com.apple.ResourceFork", size = fgetxattr(mine, name, nil, 0, 0, 0)
    guard size > 0 else { return nil }
    func read(_ fd: Int32) -> [UInt8]? {
      var b = [UInt8](repeating: 0, count: size)
      return fgetxattr(fd, name, &b, size, 0, 0) == size ? b : nil
    }
    guard fgetxattr(copy, name, nil, 0, 0, 0) == size, let a = read(mine), let b = read(copy) else { return .different }
    return a == b ? nil : .different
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

  /// A package is one thing, so all of it has to be there.
  private func compare(package: String, _ to: String, _ buffers: Buffers, _ tick: (Int64) -> Void, _ stop: () -> Bool) -> Match {
    guard case .ready(let root, _) = state else { return .gone }
    guard let there = look(at: to) else { return errno == ENOENT || errno == ENOTDIR || errno == ELOOP ? .missing : .unreadable }
    guard there.st_mode & S_IFMT == S_IFDIR else { return .different }
    guard let parts = packageParts(package) else { return .closed }
    // Sizes first, because that's quick.
    var files: [PackagePart] = []
    for p in parts {
      guard let st = look(at: to + p.sub) else {
        if errno != ENOENT, errno != ENOTDIR, errno != ELOOP { return .unreadable }
        if p.isExtra { continue }
        return .different
      }
      guard st.st_mode & S_IFMT == p.st.st_mode & S_IFMT else { return .different }
      if p.isLink {
        let fm = FileManager.default
        guard (try? fm.destinationOfSymbolicLink(atPath: package + p.sub)) == (try? fm.destinationOfSymbolicLink(atPath: full(root, to + p.sub))) else { return .different }
      } else if st.st_size != p.st.st_size { return .different } else { files.append(p) }
    }
    if files.isEmpty { return .missing }
    var day = Date()
    for p in files {
      if let c = known(package + p.sub, p.st, at: to + p.sub) {
        day = min(day, c.date)
        tick(p.st.st_size)
        continue
      }
      let m = compare(package + p.sub, to + p.sub, buffers, tick, stop)
      guard case .same(let d) = m else { return m == .missing ? .different : m }
      day = min(day, d)
    }
    return .same(day)
  }

  // MARK: Working in parallel

  /// Each worker takes the next one as soon as it's free, so one big file doesn't hold up the rest.
  private func parallel<T: Sendable>(_ count: Int, workers: Int = ProcessInfo.processInfo.activeProcessorCount, _ work: @Sendable (Int, Buffers) -> T) -> [T] {
    let next = Atomic<Int>(0), done = Mutex<[(Int, [T])]>([])
    let step = workers > 4 ? 256 : 1
    DispatchQueue.concurrentPerform(iterations: count == 0 ? 0 : min(workers, count)) { _ in
      let buffers = Buffers()
      while case let from = next.add(step, ordering: .relaxed).oldValue, from < count {
        let part = (from..<min(from + step, count)).map { work($0, buffers) }
        done.withLock { $0.append((from, part)) }
      }
    }
    return done.withLock { $0.sorted { $0.0 < $1.0 }.flatMap(\.1) }
  }
}

/// Reports how much has been compared with a place, a few times a second.
func counter(_ total: Int64, _ name: String, _ report: @escaping @Sendable (ScanProgress) -> Void) -> @Sendable (Int64) -> Void {
  let sofar = Mutex<(bytes: Int64, shown: Date)>((0, .distantPast))
  let add: @Sendable (Int64) -> Void = { n in
    let now = sofar.withLock { s -> Int64? in
      s.bytes += n
      guard Date().timeIntervalSince(s.shown) > 0.2 else { return nil }
      s.shown = Date()
      return s.bytes
    }
    if let now { report(.comparing(bytes: min(total, now), of: total, place: name)) }
  }
  if total > 0 { add(0) }
  return add
}

/// 0 once everything written to a drive has arrived there. Otherwise, what went wrong.
func settle(_ root: String) -> Int32 {
  let e = sync_volume_np(root, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)
  // Some network drives have no way to ask, and on a read-only drive nothing can be on its way.
  return [ENOTSUP, EINVAL, ENOTTY, EROFS].contains(e) ? 0 : e
}

/// The hash of an open file. nil if it can't be read to the end.
func sha256(_ file: Int32) -> String? {
  var hash = SHA256(), buffer = [UInt8](repeating: 0, count: 1 << 20)
  while true {
    let n = read(file, &buffer, buffer.count)
    if n < 0 { return nil }
    if n == 0 { return hash.finalize().map { String(format: "%02x", $0) }.joined() }
    buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<n])) }
  }
}

private func disks(ofFolder path: String) -> (names: Set<String>, isImage: Bool)? {
  var s = statfs()
  guard statfs(path, &s) == 0 else { return nil }
  return disks(withUnsafeBytes(of: s.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
}
