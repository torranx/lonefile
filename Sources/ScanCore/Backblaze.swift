import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Whether Backblaze has a file, from the records it keeps on this Mac. Nothing is ever written there.
///
/// Backblaze doesn't document them, so this goes only by what was measured (SPEC.md 5.4). Anything else can't be checked.
/// "You are backed up" in its window proves nothing: it said so while new and changed files were still missing.
final class Backblaze: Sendable {
  /// Backblaze deletes what it thinks is gone from the Mac after 30 days. So what it had this recently is still there.
  static let maxDays = 14
  /// Files over 100 MB are sent in pieces of this size, each with its own hash.
  static let piece: Int64 = 10_485_760
  /// The name under which compared files are remembered.
  static let store = "backblaze"

  private let data: String
  /// Why nothing can be said about any file. nil when everything is as it was while testing.
  let problem: String?
  /// When Backblaze's server last answered.
  private let asOf: Date
  /// When it last agreed that its list of files is the same as the one here.
  private let agreed: Int64
  /// What was uploaded before this is gone from the server.
  private let expunged: Int
  /// The disks it's set to back up. nil when that can't be read.
  private let volumes: [Volume]?
  /// Where the disk is mounted that something is on. Another one in tests.
  private let mount: @Sendable (String) -> String?
  /// What was found out about each disk, by where it's mounted.
  private let disks = Mutex<[String: Disk]>([:])
  /// What it said about each repo's history.
  private let histories = Mutex<[String: Claim]>([:])

  static func find() -> Backblaze? { FileManager.default.fileExists(atPath: "/Library/Backblaze.bzpkg") ? Backblaze() : nil }

  init(_ data: String = "/Library/Backblaze.bzpkg/bzdata", now: Date = Date(), mount: @escaping @Sendable (String) -> String? = Backblaze.mount) {
    (self.data, self.mount) = (data, mount)
    var last = (Date.distantPast, Int64(0), 0), why: String?
    do throws(Doubt) {
      last = try Self.lastAnswer(data, now)
      try Self.checkSettings(data, now)
    } catch { why = error.why }
    ((asOf, agreed, expunged), problem) = (last, why)
    volumes = Self.volumes(data)
  }

  var service: ServiceState {
    var s = ServiceState(source: .backblaze, isOn: true, note: problem ?? "Checked", asOf: problem == nil ? asOf : nil)
    if problem != nil { s.isStuck = true }
    return s
  }

  // MARK: Whether Backblaze can be trusted now

  private struct Doubt: Error {
    var why: String
    static let unreadable = Doubt(why: "Backblaze's record of what it has uploaded couldn't be read")
  }

  /// The server's last word about this Mac.
  private static func lastAnswer(_ data: String, _ now: Date) throws(Doubt) -> (Date, Int64, Int) {
    let reports = data + "/bzreports/"
    guard let all = attributes(reports + "bzdc_synchostinfo.xml", "response"), all.count == 1, case let r = all[0], r["result"] == "true", let ms = r["bzserver_time"].flatMap(Double.init),
      let expunged = r["expunge_before_date_time"].flatMap(moment), let checks = attributes(reports + "bzdc_filecheck.xml", "metainfo"), checks.count == 1, let checked = modified(reports + "bzdc_filecheck.xml")
    else { throw .unreadable }
    guard r["safety_frozen"] == "not_frozen", checks[0]["safety_frozen"] == "not_frozen" else { throw Doubt(why: "Backblaze reports a problem with this backup. Open Backblaze to see what it is") }
    // Its own window doesn't mention this one. Without Full Disk Access it can't send its record, and that's the only cause seen so far.
    guard checks[0]["file_check_is_clean"] == "true" else { throw Doubt(why: "Backblaze's server says this backup isn't complete. Check that Backblaze has Full Disk Access, then back up again") }
    // Only a trial was measured. What it says for other licences isn't known yet.
    guard let l = r["bzlicense_status"], l.hasPrefix("expires_"), l.count == 22, let end = Int(l.dropFirst(8)) else { throw Doubt(why: "Lonefile doesn't know this kind of Backblaze licence yet") }
    if end <= digits(now) { throw Doubt(why: "Your Backblaze licence has ended, so what it still has isn't known") }
    let last = Date(timeIntervalSince1970: ms / 1000), days = Int(now.timeIntervalSince(last) / 86_400)
    if last > now.addingTimeInterval(86_400) { throw .unreadable }
    if days >= maxDays { throw Doubt(why: "Backblaze last reached its servers \(days) days ago, so what's there now isn't known") }
    return (last, checked, expunged)
  }

  /// Its list of files shows what it backs up now. That includes all of its own rules, so they don't have to be known here.
  private static func checkSettings(_ data: String, _ now: Date) throws(Doubt) {
    guard let volumes = volumes(data) else { throw .unreadable }
    guard volumes.contains(where: { $0.path == "/" }) else { throw Doubt(why: "Backblaze isn't set to back up this Mac's own disk") }
    try checkList(list(data, "_root_filelist.dat"), data, now, "your files")
  }
  private static func checkList(_ list: String?, _ data: String, _ now: Date, _ what: String) throws(Doubt) {
    guard let list, let changed = modified(data + "/bzinfo.xml"), let started = started(list) else { throw .unreadable }
    let rules = ["mandatory", "editable"].compactMap { modified(data + "/bzexcluderules_\($0).xml") }
    if ([changed] + rules).contains(where: { $0 >= started }) { throw Doubt(why: "Backblaze's settings were changed, and it hasn't looked through \(what) since") }
    let days = Int((now.timeIntervalSince1970 - Double(started) / 1e9) / 86_400)
    if days < -1 { throw .unreadable }
    if days >= maxDays { throw Doubt(why: "Backblaze last looked through \(what) \(days) days ago") }
  }

  /// A disk it's set to back up: where it was mounted, and the ID that Backblaze also keeps on the disk itself.
  private struct Volume { var path: String, id: String }
  private static func volumes(_ data: String) -> [Volume]? {
    let all = attributes(data + "/bzinfo.xml", "hard_drives_to_backup/bzvolume")?.map { Volume(path: $0["mountPointPath"] ?? "", id: $0["bzVolumeGuid"] ?? "") } ?? []
    return all.isEmpty ? nil : all
  }

  /// What Backblaze does with the disk that something is on.
  private enum Disk {
    case mac
    /// It backs up this drive, and its list of what's there is up to date.
    case drive(list: String, showsChanges: Bool)
    case leftOut
    case unsure(String)
  }

  static func mount(_ path: String) -> String? {
    var s = statfs()
    guard statfs(path, &s) == 0 else { return nil }
    return withUnsafeBytes(of: &s.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
  }

  private func disk(_ path: String) -> Disk {
    guard let top = mount(path) else { return .unsure("It changed while it was being checked") }
    if top == "/System/Volumes/Data" { return .mac }
    return disks.withLock { d in
      if let known = d[top] { return known }
      let found = look(at: top)
      d[top] = found
      return found
    }
  }

  private func look(at top: String) -> Disk {
    guard let volumes else { return .unsure(Doubt.unreadable.why) }
    // The record goes by name only, and two drives can have the same one. The ID on the drive shows which it is.
    let note = top + "/.bzvol/bzvol_id.xml", id = Self.attributes(note, "bzvolume")?.first?["vguid"] ?? "", named = volumes.filter { $0.path == top + "/" }
    if named.isEmpty, id.isEmpty ? !FileManager.default.fileExists(atPath: note) : !volumes.contains(where: { $0.id == id }) { return .leftOut }
    guard named.count == 1, named[0].id == id, id.count > 8 else { return .unsure("Backblaze's settings don't match this drive. It may have been renamed") }
    let list = Self.list(data, "_filelist.dat", startingWith: id)
    do throws(Doubt) { try Self.checkList(list, data, Date(), "this drive") } catch { return .unsure(error.why) }
    return .drive(list: list!, showsChanges: BackupDrive.showsChanges(top))
  }

  /// Each disk has a list of its own.
  private static func list(_ data: String, _ end: String, startingWith id: String = "") -> String? {
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: data + "/bzfilelists")) ?? []).filter { $0.hasPrefix(id) && $0.hasSuffix(end) }
    return names.count == 1 ? data + "/bzfilelists/" + names[0] : nil
  }
  /// In nanoseconds, like all times of files here.
  private static func started(_ list: String) -> Int64? {
    var out: Int64?
    _ = lines(of: list) { l in
      let words = String(decoding: l, as: UTF8.self).split(whereSeparator: { " ,\n".contains($0) })
      if words.count > 2, words[1] == "GmtMillisThisListWasStarted:" { out = Int64(words[2], radix: 16).map { $0 * 1_000_000 } }
      return false
    }
    return out
  }

  // MARK: Reading its records

  /// The newest thing its record says about a file.
  private struct Version {
    enum State { case sent, sending, unconfirmed, removed, strange }
    var state: State
    var time: Int
    /// What the server calls it, or each of its pieces.
    var ids: [String] = []
    var hashes: [String] = []
    var isInPieces = false
    var size: Int64 = 0
    /// When the contents were last changed, in milliseconds.
    var stamp: Int64 = 0
    var contents: String { isInPieces ? "pieces " + hex(Insecure.SHA1.hash(data: Data(hashes.joined().utf8))) : hashes.first ?? "" }
  }
  private struct Pieces {
    var time = 0
    var hashes: [Int: String] = [:]
    var ids: [Int: String] = [:]
    var state = Version.State.sent
  }

  /// What its record and its lists of files say about these paths. nil if there's something in them that was never seen while testing.
  private func read(_ paths: Set<String>, _ lists: Set<String>, _ stop: () -> Bool) -> (versions: [String: Version], listed: Set<String>)? {
    let folder = data + "/bzbackup/bzdatacenter/"
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
    var versions: [String: Version] = [:], pieces: [String: Pieces] = [:], gone: Set<Int> = []
    for name in names.filter({ $0.hasPrefix("bz_done") }).sorted() {
      guard name.count == 22, name.hasSuffix("_0.dat"), Int(name.dropFirst(8).prefix(8)) != nil else { return nil }
      var before = stat(), after = stat(), rows: [(path: String, line: [String])] = []
      guard stat(folder + name, &before) == 0 else { return nil }
      let isRead = Self.lines(of: folder + name) { l in
        // Always 14 columns, with the path last. The first is the version of the format.
        guard !stop(), l.starts(with: [UInt8(ascii: "5"), 9]), let path = Self.column(l, 13) else { return false }
        // From any path, because files with the same contents share one copy on the server.
        if l[2] == UInt8(ascii: "x") || l[2] == UInt8(ascii: "z") { gone.insert(Self.number(l.split(separator: 9, maxSplits: 5, omittingEmptySubsequences: false)[4])) }
        if paths.contains(path) { rows.append((path, String(decoding: l, as: UTF8.self).split(separator: "\t", maxSplits: 13, omittingEmptySubsequences: false).map(String.init))) }
        return true
      }
      guard isRead, stat(folder + name, &after) == 0 else { return nil }
      let isConfirmed = Fingerprint(before) == Fingerprint(after) && hasServer(name, after)
      for (path, c) in rows {
        let time = Int(c[3]) ?? .max
        func add(_ v: Version) { if v.time >= versions[path]?.time ?? 0 { versions[path] = v } }
        // Known from Backblaze's own description of this file (SPEC.md 5.4). An "x" is one copy that was deleted from the server, which is usually an
        // older version, so it says nothing about a newer one. A "z" is the same for people who keep old versions longer. A "-" is a file that was deleted here.
        switch (c[1], c[2], c[7].prefix(2)) {
        case ("x", "---", "k0"), ("x", "---", "k5"), ("z", "---", "k0"), ("z", "---", "k5"), ("z", "---", "k-"): if c[3].count == 14, Self.uploaded(c[4]) != nil { continue }
        case ("-", "---", "k-"): if c[3].count == 14 { add(Version(state: .removed, time: time)); continue }
        default: break
        }
        guard c[3].count == 14, let size = Int64(c[12]), let stamp = Int64(c[10], radix: 16), let n = c[7].split(separator: "_n").last.flatMap({ Int($0, radix: 16) })
        else { add(Version(state: .strange, time: time)); continue }
        let uploaded = Self.uploaded(c[4])
        let state: Version.State = !Self.isHash(c[8]) || uploaded ?? .max < expunged ? .strange : uploaded == nil ? .sending : isConfirmed ? .sent : .unconfirmed
        // Only the combinations that were seen. "m" is for small files that are sent together, and "=" means that the server had these contents already.
        switch (c[1], c[2], c[7].prefix(2), c[11]) {
        case ("+", "---", "k0", "-"), ("+", "m--", "k0", "-"), ("=", "d--", "k0", "-"): add(Version(state: n == 0 ? state : .strange, time: time, ids: [c[4]], hashes: [c[8]], size: size, stamp: stamp))
        // Backblaze went through its list twice, and says the same thing again.
        case ("=", "dp-", "k0", "-"):
          let v = versions[path], isSame = v.map { $0.ids == [c[4]] && $0.hashes == [c[8]] && $0.size == size } ?? false
          add(Version(state: isSame && state == .sent ? v!.state : isSame ? state : .strange, time: time, ids: [c[4]], hashes: [c[8]], size: size, stamp: stamp))
        // A piece, with the number that's also in its ID. One that the server had already keeps the ID it got then.
        case ("+", "---", "k5", let own) where own.hasPrefix("cf") && c[4].contains("_" + own.dropFirst()) || uploaded == nil,
          ("=", "d--", "k5", let own) where own.hasPrefix("cf"):
          var p = pieces[path] ?? Pieces()
          (p.time, p.hashes[n], p.ids[n]) = (max(p.time, time), c[8], c[4])
          if state != .sent, p.state != .strange { p.state = state }
          pieces[path] = p
        // The end of a large file, with the number of pieces.
        case ("!", "---", "k1", "-"):
          let p = pieces.removeValue(forKey: path) ?? Pieces(), hashes = (0..<max(0, min(n, p.hashes.count))).compactMap { p.hashes[$0] }
          let isWhole = n > 0 && hashes.count == n && p.hashes.count == n
          add(Version(state: !isWhole ? .strange : p.state == .sent && !isConfirmed ? .unconfirmed : p.state, time: time, ids: Array(p.ids.values), hashes: hashes, isInPieces: true, size: size, stamp: stamp))
        default: add(Version(state: .strange, time: time))
        }
      }
    }
    for (path, p) in pieces where p.time >= versions[path]?.time ?? 0 { versions[path] = Version(state: .sending, time: p.time) }
    if !gone.isEmpty { for (path, v) in versions where v.ids.contains(where: { gone.contains(Self.number($0.utf8)) }) { versions[path]!.state = .removed } }

    var listed: Set<String> = []
    for list in lists {
      let isRead = Self.lines(of: list) { l in
        if l.first == UInt8(ascii: "#") { return true }
        guard !stop(), let path = Self.column(l, 3) else { return false }
        if paths.contains(path) { listed.insert(path) }
        return true
      }
      if !isRead { return nil }
    }
    return (versions, listed)
  }

  /// Whether the server has this part of the record. Without it, the contents are there but not which file they belong to.
  /// The receipt says how long the record was and how much was sent for it. That was 0 when macOS had kept Backblaze from making it.
  private func hasServer(_ record: String, _ st: stat) -> Bool {
    let receipt = data + "/bzbackup/bzdatacenter/bz_sent/" + record.dropLast(6) + "_1_stats.xml"
    guard let all = Self.attributes(receipt, "verify"), all.count == 1, let made = Self.modified(receipt) else { return false }
    return all[0]["numbytesorig"] == String(st.st_size) && all[0]["numbytesbzcf"].flatMap(Int.init) ?? 0 > 0 && made >= nanoseconds(st) && agreed >= made
  }

  /// When the server got it, from the ID it gave, such as 4_h…_f…_d20261224_m120500_c000_v0000000_t0015. nil while it's still being sent.
  private static func uploaded(_ id: String) -> Int? {
    let p = id.split(separator: "_", omittingEmptySubsequences: false)
    guard p.count == 8, p[0] == "4", zip(p.dropFirst(), "hfdmcvt").allSatisfy({ $0.first == $1 }), p[3].count == 9, p[4].count == 7 else { return nil }
    return Int(p[3].dropFirst() + p[4].dropFirst())
  }
  /// From d20261224_m120000.
  private static func moment(_ s: String) -> Int? {
    let p = s.split(separator: "_")
    return p.count == 2 && p[0].count == 9 && p[0].first == "d" && p[1].count == 7 && p[1].first == "m" ? Int(p[0].dropFirst() + p[1].dropFirst()) : nil
  }
  /// A name on the server as a number, because there can be millions of them.
  private static func number(_ id: some Sequence<UInt8>) -> Int {
    var h = Hasher()
    for b in id { h.combine(b) }
    return h.finalize()
  }
  private static func isHash(_ s: String) -> Bool { s.count == 40 && s.allSatisfy(\.isHexDigit) }

  /// A moment as 14 digits in GMT, as Backblaze writes them.
  private static func digits(_ d: Date) -> Int {
    var t = time_t(d.timeIntervalSince1970), g = tm()
    gmtime_r(&t, &g)
    return [g.tm_mon + 1, g.tm_mday, g.tm_hour, g.tm_min, g.tm_sec].reduce(Int(g.tm_year) + 1900) { $0 * 100 + Int($1) }
  }

  private static func modified(_ file: String) -> Int64? {
    var st = stat()
    return stat(file, &st) == 0 ? nanoseconds(st) : nil
  }

  private static func attributes(_ file: String, _ element: String) -> [[String: String]]? {
    guard let d = FileManager.default.contents(atPath: file), let doc = try? XMLDocument(data: d, options: .nodeLoadExternalEntitiesNever), let found = try? doc.nodes(forXPath: "//" + element) else { return nil }
    return found.map { n in Dictionary(((n as? XMLElement)?.attributes ?? []).map { ($0.name ?? "", $0.stringValue ?? "") }, uniquingKeysWith: { a, _ in a }) }
  }

  /// Everything after so many tabs. A name can have a tab in it too.
  private static func column(_ line: UnsafeBufferPointer<UInt8>, _ n: Int) -> String? {
    var tabs = 0
    guard let i = line.firstIndex(where: { if $0 == 9 { tabs += 1 }; return tabs == n }) else { return nil }
    return String(decoding: line[(i + 1)...], as: UTF8.self)
  }

  /// Line by line, because these can be bigger than memory. False when it can't be read to the end, or when `each` stops it.
  private static func lines(of file: String, _ each: (UnsafeBufferPointer<UInt8>) -> Bool) -> Bool {
    guard let f = fopen(file, "r") else { return false }
    defer { fclose(f) }
    var line: UnsafeMutablePointer<CChar>?, room = 0
    defer { free(line) }
    while case let n = getline(&line, &room, f), n > 0, let l = line {
      // A last line without an end is still being written.
      if l[n - 1] != 10 { return true }
      if !l.withMemoryRebound(to: UInt8.self, capacity: n, { each(UnsafeBufferPointer(start: $0, count: n - 1)) }) { return false }
    }
    return ferror(f) == 0
  }

  // MARK: Answers

  /// One answer for each file, in the same order. A file counts only once its contents have been compared with the hash in the record,
  /// because Backblaze doesn't notice an edit that keeps the size and date.
  func claims(for files: [Walk.File], repos: [String], compared: Comparisons, isQuick: Bool = false, report: @escaping @Sendable (ScanProgress) -> Void, stop: @escaping @Sendable () -> Bool) -> [Claim] {
    // Whatever is wrong with it, it has nothing from a drive that it was never told to back up.
    func all(_ why: String) -> [Claim] { files.map { isLeftOut($0.path) ? Self.leftOut : Self.doubt(why) } }
    if let problem { return all(problem) }
    let parts = files.map { $0.isPackage ? packageParts($0.path) : nil }, gits = repos.map { ($0, packageParts($0)) }
    var paths: Set<String> = []
    for (f, p) in zip(files, parts) { if f.isPackage { for x in p ?? [] { paths.insert(f.path + x.sub) } } else { paths.insert(f.path) } }
    for (folder, p) in gits { for x in p ?? [] { paths.insert(folder + x.sub) } }
    guard let own = Self.list(data, "_root_filelist.dat") else { return all(Doubt.unreadable.why) }
    var lists: Set = [own]
    for path in files.map(\.path) + repos { if case .drive(let list, _) = disk(path) { lists.insert(list) } }
    guard let (versions, listed) = read(paths, lists, stop) else { return all(Doubt.unreadable.why) }

    let add = counter(files.reduce(0) { $0 + (versions[$1.path]?.state == .sent ? $1.length : 0) }, "Backblaze", report)
    @Sendable func one(_ path: String) -> Claim { claim(path, versions[path], isListed: listed.contains(path), compared, isQuick, add, stop) }
    for (folder, p) in gits where !stop() {
      let c = history(folder, p, versions, one)
      histories.withLock { $0[folder] = c }
    }
    let next = Atomic(0), out = Mutex([Claim](repeating: Self.doubt("It wasn't checked"), count: files.count))
    DispatchQueue.concurrentPerform(iterations: min(4, files.count)) { _ in
      while case let i = next.add(1, ordering: .relaxed).oldValue, i < files.count, !stop() {
        let c = files[i].isPackage ? package(parts[i], files[i].path, one) : one(files[i].path)
        out.withLock { $0[i] = c }
      }
    }
    return out.withLock { $0 }
  }

  /// A package is one thing, so all of it has to be there.
  private func package(_ parts: [PackagePart]?, _ path: String, _ one: (String) -> Claim) -> Claim {
    guard let parts, !parts.isEmpty else { return Self.doubt("It can't be opened, so it couldn't be compared with Backblaze") }
    var unsure: Claim?, isLinked = false, sure: Claim?
    for p in parts where !p.isExtra {
      if p.isLink { isLinked = true; continue }
      let c = one(path + p.sub)
      switch c.kind {
      case .none: return Claim(.none, .backblaze, "Backblaze doesn't have all of it")
      case .unknown: unsure = unsure ?? c
      default: sure = c
      }
    }
    if let unsure { return unsure }
    // Backblaze's record leaves out links.
    if isLinked { return Self.doubt("It has links inside, and Backblaze doesn't say whether it keeps those") }
    return sure ?? Self.doubt("It's empty")
  }

  /// A repo's history is in its `.git` folder. When Backblaze has every file in there as it is now, it has the history too.
  private func history(_ folder: String, _ parts: [PackagePart]?, _ versions: [String: Version], _ one: (String) -> Claim) -> Claim {
    if let c = elsewhere(folder) { return c }
    guard let parts else { return Self.doubt("It can't be opened, so it couldn't be compared with Backblaze") }
    let files = parts.filter { !$0.isLink && !$0.isExtra }.map { folder + $0.sub }
    if !files.contains(where: { versions[$0] != nil }) { return Claim(.none, .backblaze, "Not in Backblaze") }
    // With this file, part of the history is in another repo.
    let isWhole = !parts.contains { $0.isLink || $0.sub == "/objects/info/alternates" } && files.allSatisfy { versions[$0]?.state == .sent }
    return isWhole && files.allSatisfy { one($0).kind == .confirmed } ? Claim(.confirmed, .backblaze, "Its history is in Backblaze", asOf: asOf) : Self.doubt("Backblaze has only part of this repo as it is now")
  }
  /// Call after `claims`, for the same repos.
  func claim(history folder: String) -> Claim { histories.withLock { $0[folder] } ?? (isLeftOut(folder) ? Self.leftOut : nil) ?? Self.doubt(problem ?? "It wasn't checked") }

  private static let leftOut = Claim(.none, .backblaze, "Backblaze doesn't back up this drive")
  private func isLeftOut(_ path: String) -> Bool { if case .leftOut = disk(path) { true } else { false } }
  /// The answer for anything on a disk that Backblaze doesn't keep an up to date list of. nil when it does.
  private func elsewhere(_ path: String) -> Claim? {
    switch disk(path) {
    case .mac, .drive: nil
    case .leftOut: Self.leftOut
    case .unsure(let why): Self.doubt(why)
    }
  }

  private static func doubt(_ why: String) -> Claim { Claim(.unknown, .backblaze, why) }

  private func claim(_ path: String, _ version: Version?, isListed: Bool, _ compared: Comparisons, _ isQuick: Bool, _ tick: (Int64) -> Void, _ stop: () -> Bool) -> Claim {
    var st = stat(), after = stat(), isVague = false
    if let c = elsewhere(path) { return c }
    guard lstat(path, &st) == 0 else { return Self.doubt("It changed while it was being checked") }
    guard st.st_mode & S_IFMT == S_IFREG, !isDataless(st) else { return Self.doubt("It isn't on this Mac in full, so it couldn't be compared with Backblaze") }
    guard let v = version else { return Claim(.none, .backblaze, isListed ? "Backblaze hasn't uploaded it yet" : "Not in Backblaze") }
    // Its record doesn't change when something is left out, but its copy is deleted after a while.
    if !isListed { return Self.doubt("Backblaze doesn't back this up any more, so its copy will be deleted") }
    switch v.state {
    case .sent: break
    case .sending: return Self.doubt("Backblaze is still uploading it")
    case .unconfirmed: return Self.doubt("Backblaze hasn't confirmed this upload yet")
    case .removed: return Self.doubt("Backblaze has deleted its copy, or will soon")
    case .strange: return Self.doubt("Backblaze's record has something about this file that Lonefile doesn't know")
    }
    let older = Claim(.none, .backblaze, "Backblaze has an older version")
    func yes(_ day: Date) -> Claim { Claim(.confirmed, .backblaze, "Backblaze has it. The contents were compared on \(BackupDrive.text(day)).", asOf: asOf) }
    if v.size != st.st_size { compared.forget(path, on: Self.store); return older }
    if getxattr(path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW) > 0 { return Self.doubt("Part of it is kept in a way that Backblaze's record doesn't mention") }
    // On ExFAT an edit can leave no trace, so files there are compared again in every scan.
    if case .drive(_, showsChanges: false) = disk(path) { isVague = !isQuick }
    if !isVague, let c = compared.find(path, on: Self.store), c.to == v.contents, c.isStill(path, st) { tick(st.st_size); return yes(c.date) }

    let f = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard f >= 0 else { return Self.doubt("It can't be opened, so it couldn't be compared with Backblaze") }
    defer { close(f) }
    guard fstat(f, &st) == 0 else { return Self.doubt("It couldn't be read") }
    let edits = TimeMachine.edits(path), now = Self.hashes(f, inPieces: v.isInPieces, tick, stop)
    guard let now else { return Self.doubt("It couldn't be read") }
    guard fstat(f, &after) == 0, Fingerprint(after) == Fingerprint(st), TimeMachine.edits(path) == edits else { return Self.doubt("It changed while it was being compared") }
    guard now == v.hashes else {
      compared.forget(path, on: Self.store)
      // With the same date, either an edit was hidden or the record means something else than it did while testing.
      return nanoseconds(st) / 1_000_000 == v.stamp ? Self.doubt("Its contents don't match Backblaze's record") : older
    }
    let day = Date()
    compared.add(Compared(file: Fingerprint(st), number: UInt64(st.st_ino), edits: edits ?? 0, to: v.contents, copy: Fingerprint(stat()), date: day), path, on: Self.store)
    compared.save(ifOlderThan: 60)
    return yes(day)
  }

  /// SHA-1 is what Backblaze uses. nil if the file can't be read to the end.
  private static func hashes(_ file: Int32, inPieces: Bool, _ tick: (Int64) -> Void, _ stop: () -> Bool) -> [String]? {
    _ = fcntl(file, F_NOCACHE, 1)
    var out: [String] = [], hash = Insecure.SHA1(), inHash: Int64 = 0, buffer = [UInt8](repeating: 0, count: 1 << 20)
    while !stop() {
      let want = inPieces ? min(buffer.count, Int(piece - inHash)) : buffer.count, n = Darwin.read(file, &buffer, want)
      if n < 0 { return nil }
      if n == 0 { return inPieces && inHash == 0 ? out : out + [hex(hash.finalize())] }
      buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<n])) }
      inHash += Int64(n)
      tick(Int64(n))
      if inPieces, inHash == piece { out.append(hex(hash.finalize())); (hash, inHash) = (Insecure.SHA1(), 0) }
    }
    return nil
  }
}

private func hex(_ d: Insecure.SHA1.Digest) -> String { d.map { String(format: "%02x", $0) }.joined() }
