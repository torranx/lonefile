import Foundation

extension Row {
  /// What the person can do about it. Copies outside iCloud Drive, Dropbox, Google Drive and git can't be seen, so those end in "mark it as done".
  public var advice: String {
    switch kind {
    case .unpushedCommits:
      return impact == .low
        ? "Check that this branch was merged, then mark it as done."
        : "Push the branch, then check again. If you don't need the work, mark it as done."
    case .repoWithoutRemote: return "Create a private repo on GitHub or a similar service, add it as the remote, then push. Or copy it, which saves the whole history as one file."
    case .uncommitted: return "Commit what you want to keep, then push it."
    case .stashes: return "Apply each stash you still want, commit it and push. Drop the rest."
    case .looseCommits: return "You can usually leave these. If you want them, put them on a branch and push it."
    case .unreadableRepo:
      if command != nil { return "Run this command. It asks the remote what it really has. Then check again." }
      return detail.hasPrefix("Git isn't installed") ? "Run xcode-select --install in Terminal to install git, then check again." : "Run git status in this folder. The error usually says what to fix."
    case .blockedFolder:
      if isOtherDisk { return "Choose this folder on the start screen to scan that disk. If you don't need it scanned, mark it as done." }
      return "Turn on Full Disk Access, then check again. Some folders stay closed to every app."
    case .database:
      return impact == .low
        ? "Nothing here looks like yours, so you can leave it."
        : "Save a dump, keep that file somewhere else, then mark this as done."
    case .file, .package: break
    }
    if verdict == .cantTell, claims.first(where: { $0.kind == .unknown })?.source == .timeMachine {
      return "Connect your Time Machine drive and check that Lonefile has Full Disk Access, then check again. Or save a copy yourself."
    }
    if verdict == .cantTell, claims.first(where: { $0.kind == .unknown })?.source == .drive { return "Connect your backup drive, then scan again. Or save a copy yourself." }
    if verdict == .cantTell, let c = claims.first(where: { $0.kind == .unknown }), c.source == .thisMac {
      if isNotDownloaded { return "Download that file from your cloud folder, then check again. Or save a copy yourself." }
      return isAboutAccess ? "Turn on Full Disk Access, then check again. Or save a copy yourself." : "Check again. Or save a copy yourself."
    }
    if verdict == .cantTell, claims.first(where: { $0.kind == .unknown })?.source == .iCloudPhotos {
      return "Look in Photos. It shows the upload status at the end of All Photos. If you don't use iCloud Photos, save a copy yourself."
    }
    if verdict == .onlyHere, claims.contains(where: { $0.source == .iCloudPhotos && $0.reason.hasSuffix("uploaded to iCloud Photos yet") }) {
      return "Open Photos and let it finish uploading, then check again. Or copy the library to another drive."
    }
    if verdict == .cantTell { return "Look in that service to see if it has a copy, or save one yourself." }
    if impact == .low { return "You can probably leave this. If something in it matters, copy it." }
    switch category {
    case .keys: return "Save it in your password manager, then mark it as done. Don't put it in git."
    case .code: return "Put it in a git repo and push it, or copy it somewhere safe."
    default:
      let here = claims.contains { $0.source == .thisMac } ? " Or drag it to a folder on this Mac, then check again." : ""
      return "Copy it to iCloud Drive, Dropbox, Google Drive or another drive." + here
    }
  }

  /// A disk that's open inside a scanned folder. Full Disk Access makes no difference to it.
  public var isOtherDisk: Bool { kind == .blockedFolder && detail.hasPrefix("Another disk") }
  private var isNotDownloaded: Bool { claims.contains { $0.source == .thisMac && $0.reason.contains("isn't downloaded") } }

  /// Whether turning on Full Disk Access could settle it.
  public var isAboutAccess: Bool {
    !isOtherDisk && claims.contains { $0.kind == .unknown && ([.system, .timeMachine].contains($0.source) || $0.source == .thisMac && $0.reason.contains("can't be opened, so")) }
  }

  /// The advice as a heading and the rest: "Push the branch" and "Then check again."
  public var advicePair: (first: String, rest: String) { Self.pair(advice) }

  static func pair(_ advice: String) -> (first: String, rest: String) {
    // The list of places reads better under a heading than cut in half.
    if let places = advice.wholeMatch(of: /Copy it to (.+)/) { return ("Copy it somewhere else", String(places.1)) }
    guard let cut = advice.firstMatch(of: #/[,.] /#) else { return (advice.hasSuffix(".") ? String(advice.dropLast()) : advice, "") }
    let rest = advice[cut.range.upperBound...]
    return (String(advice[..<cut.range.lowerBound]), rest.prefix(1).uppercased() + rest.dropFirst())
  }

  /// Something marked as done comes back when its files change later, because a copy made before then is out of date.
  /// Databases and app folders change all the time by themselves, so those stay done.
  public func isStillDone(_ mark: DoneMark?) -> Bool {
    guard let mark else { return false }
    if impact == .low || [.database, .blockedFolder, .unreadableRepo].contains(kind) { return true }
    // A file moved into a folder keeps its old date, but there's more in the folder then. Marks made before 0.7 don't say how much there was.
    guard let n = mark.count, let s = mark.size else { return !(isFolder && kind == .file) && modified ?? .distantPast <= mark.date }
    if count > n || size > s { return false }
    return (modified ?? .distantPast) <= mark.date
  }

  /// What this row is called when the answer about it is another one. That changes when a backup drive is connected, for example.
  public var otherIDs: [ID] {
    [Verdict.onlyHere, .cantTell].filter { $0 != verdict }.map { id.dropLast(id.hasSuffix(verdict.rawValue) ? verdict.rawValue.count : 0) + $0.rawValue }
  }
}

/// When something was marked as done, and how much there was then.
public struct DoneMark: Sendable, Equatable {
  public var date: Date
  /// nil for marks made before 0.7.
  public var count: Int?
  public var size: Int64?
  public init(date: Date, count: Int? = nil, size: Int64? = nil) { (self.date, self.count, self.size) = (date, count, size) }
}

public enum RecheckOutcome: Equatable, Sendable {
  case hasCopy
  case gone
  /// Something is left, but not the same as before. Holds the row to show.
  case changed(Row.ID)
  case same
  /// The scanned drive isn't connected.
  case away
}

extension Scanner {
  public static func outcome(of row: Row, before: ScanResult, after: ScanResult) -> RecheckOutcome {
    if after.isAway { return .away }
    let fresh = after.rows.filter { after.look?.rows.contains($0.id) ?? true }
    if let now = fresh.first(where: { $0.id == row.id }) {
      return now.count == row.count && now.detail == row.detail ? .same : .changed(now.id)
    }
    let old = Dictionary(before.rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    func isNew(_ r: Row) -> Bool { old[r.id].map { $0.count != r.count || $0.detail != r.detail } ?? true }
    if let new = fresh.first(where: { isNew($0) && ($0.path == row.path || $0.path.hasPrefix(row.path + "/")) }) { return .changed(new.id) }
    guard FileManager.default.fileExists(atPath: row.path) else { return .gone }
    // It has no row of its own any more, but that doesn't mean it has a copy. Its repo's row can speak for it now.
    if !row.isRepo {
      let isLeft = after.look?.spokenFor ?? 1 > 0
      if let repo = fresh.first(where: { $0.isRepo && row.path.hasPrefix($0.path + "/") && (isLeft || $0.kind == .uncommitted && isNew($0)) }) { return .changed(repo.id) }
      if isLeft { return .same }
    }
    return .hasCopy
  }
}

extension ScanResult {
  /// The last look at something found that the scanned drive isn't connected.
  public var isAway: Bool { look?.isAway == true }

  /// Reads a saved scan, including ones from before a scan could cover several places.
  public static func load(_ data: Data) throws -> ScanResult {
    var data = data
    if var old = try JSONSerialization.jsonObject(with: data) as? [String: Any], old["roots"] == nil, let root = old["root"] {
      old["roots"] = [root]
      old["filesSeen"] = 0
      data = try JSONSerialization.data(withJSONObject: old)
    }
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return try d.decode(ScanResult.self, from: data)
  }
}
