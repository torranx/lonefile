import Darwin
import Foundation
import Synchronization

/// One file or package as it was when it was copied. If its size or date is different now, the copy is out of date.
public struct CopiedFile: Codable, Sendable, Equatable {
  public var path: String
  var length: Int64
  var stamp: Int64  // when it was last changed, in nanoseconds
  var isPackage = false
  /// Where the copy is, inside the place.
  public var to: String
  /// For a repo's history, which has no original to compare it with later.
  var hash: String?
  /// Set when this version was in the place already. In a cloud folder it may have changed just now, so "uploaded" needs more care.
  var wasThere: Bool?
}

/// A copy Lonefile made when asked. Compared with the original at the time.
public struct CopyRecord: Codable, Sendable, Identifiable {
  public var id = UUID()
  /// The item as it was listed.
  public var row: Row
  public var date: Date
  public var place: CopyPlace
  /// What to show in Finder, inside the place.
  public var top: String
  public var files: [CopiedFile]
  public var size: Int64
  /// For repos: the history file, and every branch, tag, stash and loose commit in it.
  public var history: CopiedFile?
  public var tips: [String] = []
  /// When every file had finished uploading. nil while waiting, and for places that aren't in the cloud.
  public var uploaded: Date?

  public var isWaiting: Bool { place.showsUploads && uploaded == nil }

  public init(row: Row, date: Date, place: CopyPlace, top: String, files: [CopiedFile] = [], size: Int64 = 0, history: CopiedFile? = nil, tips: [String] = [], uploaded: Date? = nil) {
    (self.row, self.date, self.place, self.top, self.files, self.size) = (row, date, place, top, files, size)
    (self.history, self.tips, self.uploaded) = (history, tips, uploaded)
  }

  /// Copies that haven't finished uploading. `left` is what was still waiting last time, so finished files aren't asked about again.
  public func waitingToUpload(_ left: [String]? = nil, status: (any CloudStatusReading)? = nil) -> [String] {
    let fresh = status ?? SystemCloudStatus(isNewCopy: true), usual = status ?? SystemCloudStatus()
    guard let source = place.cloud, let folder = place.current else { return left ?? [] }
    let root = CloudRoot(path: place.path, source: source, trusted: place.showsUploads)
    let packages = Set(files.filter(\.isPackage).map(\.to)), older = Set(files.filter { $0.wasThere == true }.map(\.to))
    return (left ?? Array(Set((files + [history].compactMap { $0 }).map(\.to)))).filter { to in
      let path = folder + "/" + to, status = older.contains(to) ? usual : fresh
      let c = packages.contains(to) ? cloudClaim(forFolder: path, in: root, status: status) : cloudClaim(path, in: root, status: status)
      return c.kind != .confirmed
    }
  }

  /// Files the service says it can't upload, such as ones with a name it doesn't allow.
  public func uploadTrouble(_ left: [String]) -> UploadTrouble? {
    guard place.showsUploads, let folder = place.current else { return nil }
    let stuck = left.prefix(200).compactMap { to in SystemCloudStatus.uploadError(folder + "/" + to).map { (name: (to as NSString).lastPathComponent, reason: $0) } }
    return stuck.first.map { UploadTrouble(count: stuck.count, total: Set((files + [history].compactMap { $0 }).map(\.to)).count, name: $0.name, reason: $0.reason) }
  }

  /// How many files are no longer in the copy, or are different now. nil when its drive isn't connected.
  /// Those are also forgotten in the list of compared files, so they don't count again once the drive is away.
  public func missing(options: ScanOptions) -> Int? {
    defer { options.compared.save() }
    var o = options
    (o.isQuick, o.progress, o.shouldStop) = (true, nil, nil)
    let home = realPath(o.home), roots = topPaths((files.isEmpty ? [row.path] : files.map(\.path)).map { ($0 as NSString).deletingLastPathComponent })
    let drive = BackupDrive(place, options: o, clouds: [], roots: roots, home: home, for: .ownCopies)
    var n = 0
    for f in files {
      guard let isIntact = drive.isIntact(f) else { return nil }
      if !isIntact { n += 1 }
    }
    if let history {
      switch drive.match(history: history, id: historyID) {
      case .same: break
      case .away: return nil
      case .unreadable where history.hash == nil: break  // made before hashes were noted, so there's no telling
      default: n += 1
      }
    }
    return n
  }

  var historyID: String { "history\0" + id.uuidString }

  /// Whether nothing would be forgotten if this took the place of an older record.
  public func replaces(_ old: CopyRecord) -> Bool {
    old.row.path == row.path && old.row.isRepo == row.isRepo && old.place.id == place.id && (old.history == nil || history != nil)
      && Set(files.map(\.path)).isSuperset(of: old.files.map(\.path))
  }

  /// Items whose originals no longer match any copy of them. Quick, so it can run each time the app opens.
  /// Only a reason to check them again, not an answer. A file that can't be read counts as changed, and one that's gone doesn't.
  /// It doesn't see new files in a copied folder, or new commits in a repo.
  public static func changed(_ records: [CopyRecord]) -> [Row] {
    let known = Dictionary(grouping: records.flatMap(\.files), by: \.path)
    let changed = Set(known.filter { path, copies in
      var st = stat()
      if lstat(path, &st) != 0, errno == ENOENT || errno == ENOTDIR { return false }
      return !copies.contains { c in sourceFile(path, isPackage: c.isPackage).map { $0.length == c.length && $0.stamp == c.stamp } ?? false }
    }.keys)
    var seen = Set<Row.ID>()
    return records.filter { $0.files.contains { changed.contains($0.path) } }.map(\.row).filter { seen.insert($0.id).inserted }
  }
}

public struct UploadTrouble: Sendable, Equatable {
  public var count: Int
  public var total: Int
  /// The first file that's stuck, and what macOS says about it.
  public var name: String
  public var reason: String
}

/// Answers "did we copy exactly this version of this file, and is the copy still there?"
final class CopyIndex: Sendable {
  private let records: [CopyRecord]
  private let drives: [CopyPlace: BackupDrive]
  private let files: [String: Claim]
  private let histories = Mutex<[Int: Claim]>([:])

  /// Looks up all of these files at once. A copy that wasn't compared before, or may have changed since, is compared now.
  init(
    _ records: [CopyRecord], for found: [Walk.File], options: ScanOptions, clouds: [CloudRoot] = [], roots: [String], home: String,
    report: @escaping @Sendable (ScanProgress) -> Void = { _ in }, stop: @escaping @Sendable () -> Bool = { false }
  ) {
    self.records = records
    var drives: [CopyPlace: BackupDrive] = [:], known: [String: [(record: Int, file: CopiedFile)]] = [:]
    for (i, r) in records.enumerated() {
      if drives[r.place] == nil { drives[r.place] = BackupDrive(r.place, options: options, clouds: clouds, roots: roots, home: home, for: .ownCopies) }
      for f in r.files { known[f.path, default: []].append((i, f)) }
    }
    var ask: [CopyPlace: [(record: Int, file: Walk.File, to: String)]] = [:], out: [String: Claim] = [:]
    for f in found where !known.isEmpty {
      for k in known[f.path] ?? [] where k.file.length == f.length && k.file.stamp == f.stamp { ask[records[k.record].place, default: []].append((k.record, f, k.file.to)) }
    }
    for (place, list) in ask {
      for (a, m) in zip(list, drives[place]!.matches(list.map { ($0.file, $0.to) }, report: report, stop: stop)) {
        out[a.file.path] = Self.best(out[a.file.path], Self.claim(records[a.record], m))
      }
    }
    if !stop() { for d in drives.values { d.forgetUnused() } }
    (self.drives, files) = (drives, out)
  }

  func claim(path: String) -> Claim? { files[path] }

  /// A commit's id stands for its whole history, so having the tips means having everything.
  func claim(tips: [String]) -> Claim? {
    guard !tips.isEmpty else { return nil }
    var best: Claim?
    for (i, r) in records.enumerated() {
      guard let h = r.history, Set(r.tips).isSuperset(of: tips) else { continue }
      best = Self.best(best, histories.withLock { known in
        if let c = known[i] { return c }
        let c = Self.claim(r, drives[r.place]!.match(history: h, id: r.historyID))
        known[i] = c
        return c
      })
    }
    return best
  }

  private static func claim(_ r: CopyRecord, _ m: BackupDrive.Match) -> Claim {
    let day = BackupDrive.text(r.date), source = r.place.cloud ?? .drive, name = r.place.name
    func no(_ s: String) -> Claim { Claim(.none, source, s, asOf: r.date) }
    func unsure(_ s: String) -> Claim { Claim(.unknown, source, s, asOf: r.date) }
    switch m {
    case .same, .away(_?):
      if r.place.isCloud, !r.place.showsUploads { return unsure("Copied on \(day). " + source.whyUnchecked) }
      if r.place.isCloud, r.uploaded == nil { return no("Copied on \(day), waiting to upload") }
      if case .away = m { return Claim(.inferred, source, "Copied to \(name) on \(day). It isn't connected, so the copy can't be checked now.", asOf: r.date) }
      return r.place.isCloud ? Claim(.confirmed, source, "Copied on \(day) and uploaded", asOf: r.uploaded) : Claim(.confirmed, source, "Copied to \(name) on \(day)", asOf: r.date)
    case .away(nil): return unsure("Copied to \(name) on \(day). Connect it so the copy can be checked")
    case .missing: return no("The copy on \(name) is gone")
    case .different: return no("The copy on \(name) is different now")
    case .sameDrive: return no("\(name) is the drive it's on")
    case .maybeSameDrive: return unsure("\(name) may be the drive it's on")
    case .closed: return unsure("It couldn't be compared with the copy on \(name), because it can't be opened")
    case .changing: return unsure("It changed while it was being compared")
    case .gone, .stopped: return unsure("\(name) was disconnected during the scan")
    case .unreadable, .partly, .tooMany, .notLooked, .notDownloaded: return unsure("The copy on \(name) couldn't be read")
    }
  }

  private static func best(_ a: Claim?, _ b: Claim) -> Claim {
    let order: [Claim.Kind] = [.confirmed, .inferred, .unknown, .none]
    guard let a else { return b }
    return order.firstIndex(of: a.kind)! <= order.firstIndex(of: b.kind)! ? a : b
  }
}

/// The list of copies made. It holds file names, so it stays on this Mac, readable only by this user.
public enum CopyLog {
  public static func file(home: String = NSHomeDirectory()) -> URL { URL(fileURLWithPath: home + "/Library/Application Support/Lonefile/copies.json") }

  /// An unreadable list means files show up as "only here" again, which is the safe way to be wrong.
  public static func load(from url: URL = file()) -> [CopyRecord] {
    (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([CopyRecord].self, from: $0) } ?? []
  }

  public static func save(_ records: [CopyRecord], to url: URL = file()) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try JSONEncoder().encode(records).write(to: url, options: .atomic)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }
}
