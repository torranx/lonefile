import Foundation

/// What a tester can send after a scan. It's made of numbers and words written in this file or in our own lists, so no name can get in:
/// nothing is taken from a path, a note or a reason, because those can hold the names of files, drives and folders.
public struct TestSummary {
  public var app: String
  public var hasFullAccess: Bool
  /// Items marked as done, and copies made with Copy To.
  public var done: Int
  public var copied: Int

  public init(app: String, hasFullAccess: Bool, done: Int, copied: Int) {
    (self.app, self.hasFullAccess, self.done, self.copied) = (app, hasFullAccess, done, copied)
  }

  public func text(_ r: ScanResult) -> String {
    let system = ProcessInfo.processInfo.operatingSystemVersion, english = Locale(identifier: "en_US")
    func n(_ i: Int) -> String { i.formatted(.number.locale(english)) }
    func size(_ i: Int64) -> String { i.formatted(.byteCount(style: .file).locale(english)) }
    func many(_ i: Int, _ what: String) -> String { "\(n(i)) \(what)\(i == 1 ? "" : "s")" }
    func files(_ rows: [Row]) -> String { "\(many(rows.reduce(0) { $0 + $1.count }, "file")), \(size(rows.reduce(0) { $0 + $1.size }))" }
    func most(_ counts: [String: Int]) -> [String] { counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "- \($0.key): \(n($0.value))" } }

    let mine = r.rows.filter { $0.verdict == .onlyHere }, unsure = r.rows.filter { $0.verdict == .cantTell }
    let high = mine.filter { $0.impact == .high }, medium = mine.filter { $0.impact == .medium }, low = mine.filter { $0.impact == .low }
    let what = r.drive == nil ? (r.isPart ? "One folder on a Mac" : "This Mac") : (r.isPart ? "One folder on another drive" : "Another drive")

    var out = [
      "Lonefile test summary", "Counts only, without the names of files, folders, drives or accounts.", "",
      "Lonefile \(app), macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
      "Scanned: \(what), on \(r.started.formatted(.iso8601.year().month().day()))",
      "Full Disk Access now: \(hasFullAccess ? "on" : "off")",
      "Looked at \(n(r.filesSeen)) files in \(n(Int(r.seconds.rounded()))) seconds",
    ]
    if !r.downloadsBlocked { out.append("macOS didn't confirm that cloud downloads were blocked") }

    out += ["", "In the list now"]
    out.append("- Would hurt to lose: \(many(high.count, "item")) (\(files(high)))")
    out.append("- Annoying to replace: \(many(medium.count, "item")) (\(files(medium)))")
    out.append("- Probably fine to lose: \(files(low))")
    out.append("- Couldn't be checked: \(files(unsure))")
    out.append("- With a copy elsewhere: \(many(r.safe.count, "file")), \(size(r.safe.size))")
    out.append("- Skipped as replaceable: \(many(r.skipped.count, "file")), \(size(r.skipped.size))")
    out.append("- In the cloud but not downloaded: \(n(r.notDownloaded))")
    out.append("- Marked as done: \(n(done)). Copied with Lonefile: \(n(copied))")

    if !high.isEmpty { out += ["", "Would hurt to lose, by kind"] + most(Dictionary(high.map { ($0.category.rawValue, 1) }, uniquingKeysWith: +)) }
    if !unsure.isEmpty {
      // A row can have several doubts, but each only once.
      let doubts = unsure.flatMap { row in Set(row.claims.filter { $0.kind == .unknown }.map { "\($0.source.rawValue), \(Self.kind(of: $0.reason))" }).map { ($0, row.count) } }
      out += ["", "Couldn't be checked, by reason (files can have more than one)"] + most(Dictionary(doubts, uniquingKeysWith: +))
    }

    out += ["", "Services"] + r.services.map { "- \($0.source.rawValue): \(Self.state(of: $0))" }
    return out.joined(separator: "\n")
  }

  private static func state(_ on: Bool?, _ text: String) -> String? { on == true ? text : nil }
  private static func state(of s: ServiceState) -> String {
    if !s.isOn { return s.source.isCloud ? "found, but can't be checked" : "off, not set up or not counted" }
    let canBeChecked = s.source.isCloud || [.git, .iCloudPhotos, .timeMachine, .backblaze, .drive, .thisMac].contains(s.source)
    let parts = [state(s.isIgnored, "set aside"), state(s.isStuck, "couldn't be read"), state(s.isAway, "not connected"), canBeChecked ? nil : "installed, but can't be checked"].compactMap { $0 }
    return parts.isEmpty ? "checked" : parts.joined(separator: ", ")
  }

  /// The kind of reason, in fixed words. The reason itself stays here, because many have a name in them.
  /// One that isn't recognised only makes the summary less useful.
  static func kind(of reason: String) -> String {
    let kinds: [(String, [String])] = [
      ("macOS doesn't allow looking", ["macOS doesn't allow looking"]),
      ("a folder on this Mac can't be opened", ["on this Mac can't be opened, so"]),
      ("another disk in a folder", ["Another disk is open"]),
      ("disconnected during the scan", ["disconnected during the scan"]),
      ("changed during the scan", ["It changed while"]),
      ("not supported", ["this version can't check it", "isn't supported here yet", "before the upload has happened"]),
      ("its drive hasn't been added", ["Add its drive"]),
      ("unfamiliar macOS version", ["on this version of macOS"]),
      ("unfamiliar record", ["Lonefile doesn't know"]),
      ("kinds of photos that can't be checked yet", ["slow motion"]),
      ("last contact too long ago", ["last reached iCloud"]),
      ("still uploading or not confirmed", ["still uploading", "hasn't confirmed this upload"]),
      ("no upload status", ["gave no upload status", "status couldn't be read"]),
      ("drive not connected", ["Connect ", "isn't connected"]),
      ("couldn't be read", ["couldn't be read", "Couldn't be read", "can't be opened"]),
    ]
    return kinds.first { $0.1.contains(where: reason.contains) }?.0 ?? "another reason"
  }
}
