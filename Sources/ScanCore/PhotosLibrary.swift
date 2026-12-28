import Foundation
import SQLite3

/// Whether iCloud Photos has everything in a Photos library, from the records that Photos keeps in it.
/// Apple doesn't document those, so this goes only by what was measured (SPEC.md 5.9). Anything else can't be checked.
struct PhotosLibrary {
  var path: String

  /// Photos in iCloud that are deleted, on any device, stay there for 30 days. So a copy seen this recently is still there.
  static let maxDays = 14
  /// The databases of macOS 27, the only ones measured. 15 and 26 have other numbers.
  static let knownVersions = 270_000_000..<280_000_000

  private var sync: String { path + "/resources/cpl/cloudsync.noindex" }
  /// Photos makes this file when iCloud Photos is turned on.
  private var isOn: Bool { FileManager.default.fileExists(atPath: sync + "/cpl_enabled_marker") }

  func claim(now: Date = Date()) -> Claim {
    func doubt(_ why: String) -> Claim { Claim(.unknown, .iCloudPhotos, why) }
    guard let db = PhotosDatabase(path), let version = db.version else { return doubt("Photos' record of what's in iCloud couldn't be read") }
    guard Self.knownVersions.contains(version) else { return doubt("Lonefile can't read Photos' record of what's in iCloud on this version of macOS yet") }
    guard let c = db.numbers(Self.counts), let known = db.texts("SELECT ZUUID FROM ZASSET") else { return doubt("Photos' record of what's in iCloud couldn't be read") }
    let (all, left, odd, untested, seen) = (c[0], c[1], c[2], c[3], c[4])

    guard isOn else { return seen == 0 ? Claim(.none, .iCloudPhotos, "iCloud Photos is off for this library") : doubt("iCloud Photos is off now, so what it still has isn't known") }
    let waiting = left - odd
    if waiting > 0 { return Claim(.none, .iCloudPhotos, "\(waiting.formatted()) of \(all.formatted()) photos and videos \(waiting == 1 ? "hasn't" : "haven't") been uploaded to iCloud Photos yet") }
    if odd > 0 { return doubt("Photos' record of what's in iCloud has something Lonefile doesn't know") }
    guard let status = NSDictionary(contentsOfFile: sync + "/syncstatus.plist"), let last = status["lastSyncDate"] as? Date,
      status["iCloudLibraryExists"] as? Bool == true, status["iCloudLibraryClientIsNotAuthenticated"] as? Bool == false, last < now.addingTimeInterval(86_400)
    else { return doubt("Photos doesn't say when it last reached iCloud") }
    let days = Int(now.timeIntervalSince(last) / 86_400)
    if days >= Self.maxDays { return doubt("Photos last reached iCloud \(days) days ago, so what's there now isn't known") }
    if untested > 0 { return doubt("\(untested.formatted()) of \(all.formatted()) are slow motion or of another kind that Lonefile can't check in iCloud Photos yet") }
    guard all > 0, let files = originals(), files.isSubset(of: known) else { return doubt("The library has files that Photos doesn't list") }
    return Claim(.confirmed, .iCloudPhotos, "iCloud Photos has all \(all.formatted()) photos and videos", asOf: last)
  }

  /// How many there are, how many aren't uploaded, how many have a state that was never seen while testing, how many are of a kind
  /// that wasn't tested, and how many iCloud Photos ever knew about.
  ///
  /// Goes by each file, because the record of the whole picture (`ZCLOUDMASTER`) still says "uploaded" while an edit waits.
  /// States: 3 is uploaded, 0 and 1 are waiting. Files of version 3 are small ones that Photos makes for itself.
  /// Tested: photos, videos and Live Photos, also edited (2). An edited video or Live Photo has an edited film besides the picture.
  /// Panoramas (1), screenshots (10), time-lapses (102) and screen recordings (103) are the same kinds of files with a label.
  /// Not tested: slow motion, other kinds of edits, and edits without a film where one belongs, such as a Live Photo with Live turned off.
  /// Left out: items from shared albums (4), whose files aren't here, and what's in Recently Deleted.
  private static let counts = """
    WITH file AS (SELECT ZASSET AS asset, total(ZCLOUDLOCALSTATE IS NOT 3) AS waiting, total(coalesce(ZCLOUDLOCALSTATE, 0) NOT IN (0, 1, 3)) AS odd,
        total(ZVERSION = 0 AND ZDATASTORESUBTYPE = 1) AS originals, total(ZVERSION = 0 AND ZRESOURCETYPE = 3 AND ZDATASTORESUBTYPE = 18) AS films,
        total(ZVERSION = 2 AND ZDATASTORESUBTYPE = 2) AS edits,
        total(ZVERSION = 2 AND ((ZRESOURCETYPE = 1 AND ZDATASTORESUBTYPE = 16) OR (ZRESOURCETYPE = 3 AND ZDATASTORESUBTYPE = 19))) AS editedfilms
      FROM ZINTERNALRESOURCE WHERE ZVERSION IS NOT 3 GROUP BY ZASSET)
    SELECT count(*),
      total(m.ZCLOUDLOCALSTATE IS NOT 3 OR coalesce(waiting, 1) > 0 OR originals = 0
        OR (a.ZKINDSUBTYPE IS 2 AND films = 0) OR (a.ZADJUSTMENTSSTATE IS NOT 0 AND edits = 0)),
      total(coalesce(m.ZCLOUDLOCALSTATE, 0) NOT IN (0, 1, 3) OR coalesce(odd, 0) > 0),
      total(coalesce(a.ZKIND, -1) NOT IN (0, 1) OR coalesce(a.ZKINDSUBTYPE, -1) NOT IN (0, 1, 2, 10, 102, 103)
        OR coalesce(a.ZADJUSTMENTSSTATE, -1) NOT IN (0, 2)
        OR (a.ZADJUSTMENTSSTATE IS NOT 0 AND (a.ZKIND IS NOT 0 OR a.ZKINDSUBTYPE IS 2) AND coalesce(editedfilms, 0) = 0)),
      total(a.ZMASTER IS NOT NULL)
    FROM ZASSET a LEFT JOIN ZCLOUDMASTER m ON m.Z_PK = a.ZMASTER LEFT JOIN file ON asset = a.Z_PK
    WHERE a.ZTRASHEDSTATE IS NOT 1 AND a.ZSAVEDASSETTYPE IS NOT 4
    """

  /// What the originals are called: each file's name starts with the ID of its photo. nil when a folder can't be read.
  private func originals() -> Set<String>? {
    let fm = FileManager.default, top = path + "/originals"
    guard let folders = try? fm.contentsOfDirectory(atPath: top) else { return nil }
    var out: Set<String> = []
    for folder in folders where !folder.hasPrefix(".") {
      guard let names = try? fm.contentsOfDirectory(atPath: top + "/" + folder) else { return nil }
      for name in names where !name.hasPrefix(".") { out.insert(String(name.prefix(36))) }
    }
    return out
  }

  /// What a scan found out. nil when no library was asked about.
  static func service(saying claims: [Claim]) -> ServiceState? {
    let about = claims.filter { $0.source == .iCloudPhotos }, doubt = about.first { $0.kind == .unknown }
    guard let c = doubt ?? about.first else { return nil }
    var s = ServiceState(source: .iCloudPhotos, isOn: true, note: c.reason, asOf: c.asOf)
    if doubt != nil { s.isStuck = true }
    return s
  }

  /// For the start screen, from the libraries in Pictures. Without Full Disk Access it doesn't look inside, or macOS would ask about Photos.
  static func service(home: String) -> ServiceState {
    let pictures = realPath(home) + "/Pictures", names = (try? FileManager.default.contentsOfDirectory(atPath: pictures)) ?? []
    let libraries = hasFullDiskAccess(home: home) ? names.filter { $0.lowercased().hasSuffix(".photoslibrary") }.map { PhotosLibrary(path: pictures + "/" + $0) } : []
    let readable = libraries.filter { PhotosDatabase($0.path)?.version.map(knownVersions.contains) == true }
    if readable.contains(where: \.isOn) { return ServiceState(source: .iCloudPhotos, isOn: true, note: "Checked") }
    if !libraries.isEmpty, readable.count == libraries.count { return ServiceState(source: .iCloudPhotos, isOn: false, note: "Off") }
    var s = ServiceState(source: .iCloudPhotos, isOn: true, note: "It may have your Photos library, but it couldn't be checked")
    s.isStuck = true
    return s
  }
}

/// macOS has no way to ask, so this tries folders that only Full Disk Access opens. Trying also adds the app to the list in System Settings.
public func hasFullDiskAccess(home: String = NSHomeDirectory()) -> Bool {
  ["Library/Safari", "Library/Mail"].contains { name in
    guard let d = opendir(home + "/" + name) else { return false }
    closedir(d)
    return true
  }
}

/// Reads the library's database as it was at one moment, also while Photos is using it.
private final class PhotosDatabase {
  private var db: OpaquePointer?

  init?(_ library: String) {
    // Nothing may be written to the library. With "mode=ro" alone, SQLite still adds an index for the journal when there is none.
    // The library that uses iCloud Photos always has one, because macOS keeps it open.
    let address = URL(fileURLWithPath: library + "/database/Photos.sqlite").absoluteString + "?mode=ro&readonly_shm=1"
    guard sqlite3_open_v2(address, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { return nil }
    sqlite3_busy_timeout(db, 2_000)
    guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { return nil }
  }
  deinit { sqlite3_close(db) }

  /// Which version of macOS made it, such as 270010300.
  var version: Int? {
    guard let d = rows("SELECT Z_PLIST FROM Z_METADATA", { q in sqlite3_column_blob(q, 0).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(q, 0))) } })?.first ?? nil else { return nil }
    return ((try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any])?["PLModelVersion"] as? Int
  }
  func numbers(_ sql: String) -> [Int]? { rows(sql) { q in (0..<sqlite3_column_count(q)).map { Int(sqlite3_column_int64(q, $0)) } }?.first }
  func texts(_ sql: String) -> Set<String>? { rows(sql) { q in sqlite3_column_text(q, 0).map { String(cString: $0) } ?? "" }.map(Set.init) }

  /// nil when anything goes wrong, also halfway.
  private func rows<T>(_ sql: String, _ read: (OpaquePointer?) -> T) -> [T]? {
    var q: OpaquePointer?, out: [T] = []
    defer { sqlite3_finalize(q) }
    guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK else { return nil }
    while true {
      switch sqlite3_step(q) {
      case SQLITE_ROW: out.append(read(q))
      case SQLITE_DONE: return out
      default: return nil
      }
    }
  }
}
