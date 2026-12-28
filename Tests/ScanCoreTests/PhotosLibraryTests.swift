import Foundation
import SQLite3
import Testing
@testable import ScanCore

/// A made-up library with three uploaded photos, kept open the way macOS does.
final class FakeLibrary {
  let s: Sandbox, path: String
  private var db: OpaquePointer?

  init(version: Int = 270_010_300) throws {
    s = try Sandbox()
    path = s.home + "/Pictures/My.photoslibrary"
    try s.write("Pictures/My.photoslibrary/database/x")
    sqlite3_open(path + "/database/Photos.sqlite", &db)
    try sql("""
      PRAGMA journal_mode=WAL; CREATE TABLE Z_METADATA (Z_PLIST BLOB);
      CREATE TABLE ZASSET (Z_PK INTEGER PRIMARY KEY, ZUUID VARCHAR, ZKIND INTEGER, ZKINDSUBTYPE INTEGER, ZADJUSTMENTSSTATE INTEGER, ZMASTER INTEGER, ZTRASHEDSTATE INTEGER, ZSAVEDASSETTYPE INTEGER);
      CREATE TABLE ZCLOUDMASTER (Z_PK INTEGER PRIMARY KEY, ZCLOUDLOCALSTATE INTEGER);
      CREATE TABLE ZINTERNALRESOURCE (ZASSET INTEGER, ZVERSION INTEGER, ZRESOURCETYPE INTEGER, ZDATASTORESUBTYPE INTEGER, ZCLOUDLOCALSTATE INTEGER);
      """)
    let plist = try PropertyListSerialization.data(fromPropertyList: ["PLModelVersion": version], format: .binary, options: 0)
    try sql("INSERT INTO Z_METADATA VALUES (x'\(plist.map { String(format: "%02x", $0) }.joined())')")
    for i in 1...3 { try add(i) }
    try setStatus()
    try s.write("Pictures/My.photoslibrary/resources/cpl/cloudsync.noindex/cpl_enabled_marker")
  }
  deinit { sqlite3_close(db) }

  /// The second item with everything uploaded, listed the way Photos did in the tests.
  static let editedVideo = "UPDATE ZASSET SET ZKIND = 1, ZADJUSTMENTSSTATE = 2 WHERE Z_PK = 2; INSERT INTO ZINTERNALRESOURCE VALUES (2, 2, 0, 2, 3), (2, 2, 1, 16, 3)"
  static let editedLivePhoto = "UPDATE ZASSET SET ZKINDSUBTYPE = 2, ZADJUSTMENTSSTATE = 2 WHERE Z_PK = 2; INSERT INTO ZINTERNALRESOURCE VALUES (2, 0, 3, 18, 3), (2, 2, 0, 2, 3), (2, 2, 3, 19, 3)"

  func sql(_ text: String) throws { try #require(sqlite3_exec(db, text, nil, nil, nil) == SQLITE_OK, "\(String(cString: sqlite3_errmsg(db)))") }
  /// With the small file that Photos makes for itself, which never uploads.
  func add(_ i: Int, saved: Int = 3) throws {
    let id = String(format: "%036d", i)
    try sql("INSERT INTO ZASSET VALUES (\(i), '\(id)', 0, 0, 0, \(i), 0, \(saved)); INSERT INTO ZCLOUDMASTER VALUES (\(i), 3); INSERT INTO ZINTERNALRESOURCE VALUES (\(i), 0, 0, 1, 3), (\(i), 3, 0, 0, 0)")
    try s.write("Pictures/My.photoslibrary/originals/\(i)/\(id).heic")
  }
  func setStatus(_ changes: [String: Any] = [:], days: Double = 0) throws {
    let all: [String: Any] = ["lastSyncDate": Date(timeIntervalSinceNow: -days * 86_400), "iCloudLibraryExists": 1, "iCloudLibraryClientIsNotAuthenticated": 0]
    let d = try PropertyListSerialization.data(fromPropertyList: all.merging(changes) { $1 }, format: .binary, options: 0)
    let folder = path + "/resources/cpl/cloudsync.noindex"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try d.write(to: URL(fileURLWithPath: folder + "/syncstatus.plist"))
  }
  func remove(_ rel: String) throws { try FileManager.default.removeItem(atPath: path + "/" + rel) }
  var claim: Claim { PhotosLibrary(path: path).claim() }
}

struct PhotosLibraryTests {
  @Test func safeOnceEverythingIsUploaded() throws {
    let l = try FakeLibrary()
    #expect(l.claim.kind == .confirmed && l.claim.reason.contains("all 3") && l.claim.asOf != nil)
    let r = l.s.scan(); #expect(r.safe.count == 1 && r.services.last?.note == l.claim.reason)
    var o = ScanOptions(roots: [l.s.home], home: l.s.home); (o.cloudRoots, o.backupTools, o.ignored) = ([], [], [.iCloudPhotos])
    #expect(Scanner.scan(o).onlyHere.count == 1)
    // Neither a friend's photo in a shared album nor a deleted one has to be there.
    try l.add(4, saved: 4); try l.add(5)
    try l.sql("UPDATE ZCLOUDMASTER SET ZCLOUDLOCALSTATE = 1 WHERE Z_PK > 3; UPDATE ZASSET SET ZTRASHEDSTATE = 1 WHERE Z_PK = 5")
    #expect(l.claim.reason.contains("all 3"))
  }

  /// A video, a Live Photo, an edited photo, a screenshot, an edited video and an edited Live Photo.
  @Test(arguments: [
    "UPDATE ZASSET SET ZKIND = 1 WHERE Z_PK = 2; UPDATE ZINTERNALRESOURCE SET ZRESOURCETYPE = 1 WHERE ZASSET = 2 AND ZVERSION = 0",
    "UPDATE ZASSET SET ZKINDSUBTYPE = 2 WHERE Z_PK = 2; INSERT INTO ZINTERNALRESOURCE VALUES (2, 0, 3, 18, 3)",
    "UPDATE ZASSET SET ZADJUSTMENTSSTATE = 2 WHERE Z_PK = 2; INSERT INTO ZINTERNALRESOURCE VALUES (2, 2, 0, 2, 3)", "UPDATE ZASSET SET ZKINDSUBTYPE = 10 WHERE Z_PK = 2",
    FakeLibrary.editedVideo, FakeLibrary.editedLivePhoto,
  ]) func otherKindsThatWereTested(_ change: String) throws {
    let l = try FakeLibrary(); try l.sql(change)
    #expect(l.claim.kind == .confirmed, "\(l.claim)")
  }

  @Test(arguments: [
    "UPDATE ZINTERNALRESOURCE SET ZCLOUDLOCALSTATE = 1 WHERE ZASSET = 2 AND ZVERSION = 0", "UPDATE ZINTERNALRESOURCE SET ZCLOUDLOCALSTATE = NULL WHERE ZASSET = 2",
    "UPDATE ZCLOUDMASTER SET ZCLOUDLOCALSTATE = 1 WHERE Z_PK = 2", "UPDATE ZASSET SET ZMASTER = NULL WHERE Z_PK = 2", "DELETE FROM ZINTERNALRESOURCE WHERE ZASSET = 2",
    // Only the thumbnail is there.
    "UPDATE ZINTERNALRESOURCE SET ZDATASTORESUBTYPE = 5 WHERE ZASSET = 2 AND ZVERSION = 0",
    // An edit: its file is waiting, or isn't listed yet. The picture itself still says it's uploaded.
    "UPDATE ZASSET SET ZADJUSTMENTSSTATE = 2 WHERE Z_PK = 2; INSERT INTO ZINTERNALRESOURCE VALUES (2, 2, 0, 2, 0)", "UPDATE ZASSET SET ZADJUSTMENTSSTATE = 2 WHERE Z_PK = 2",
    // An edited film that's waiting, while its picture is uploaded.
    FakeLibrary.editedVideo + "; UPDATE ZINTERNALRESOURCE SET ZCLOUDLOCALSTATE = 1 WHERE ZDATASTORESUBTYPE = 16", FakeLibrary.editedLivePhoto + "; UPDATE ZINTERNALRESOURCE SET ZCLOUDLOCALSTATE = 0 WHERE ZDATASTORESUBTYPE = 19",
    // An edited video that lists only the film.
    FakeLibrary.editedVideo + "; DELETE FROM ZINTERNALRESOURCE WHERE ZVERSION = 2 AND ZDATASTORESUBTYPE = 2",
    // A Live Photo without its film.
    "UPDATE ZASSET SET ZKINDSUBTYPE = 2 WHERE Z_PK = 2",
  ]) func waiting(_ change: String) throws {
    let l = try FakeLibrary(); try l.sql(change)
    #expect(l.claim.kind == .none && l.claim.reason.hasPrefix("1 of 3 photos and videos hasn't"))
    let row = l.s.scan().rows.first
    #expect(row?.verdict == .onlyHere && row?.impact == .high && row?.advice.hasPrefix("Open Photos") == true)
  }

  @Test(arguments: [
    "UPDATE ZINTERNALRESOURCE SET ZCLOUDLOCALSTATE = 7 WHERE ZASSET = 2 AND ZVERSION = 0", "UPDATE ZCLOUDMASTER SET ZCLOUDLOCALSTATE = 2 WHERE Z_PK = 2",
    // Edited videos and Live Photos without an edited film, other kinds of edits, slow motion, and kinds that don't exist yet.
    FakeLibrary.editedVideo + "; DELETE FROM ZINTERNALRESOURCE WHERE ZDATASTORESUBTYPE = 16", FakeLibrary.editedLivePhoto + "; DELETE FROM ZINTERNALRESOURCE WHERE ZDATASTORESUBTYPE = 19",
    "UPDATE ZASSET SET ZADJUSTMENTSSTATE = 3 WHERE Z_PK = 2; INSERT INTO ZINTERNALRESOURCE VALUES (2, 2, 0, 2, 3)", "UPDATE ZASSET SET ZADJUSTMENTSSTATE = NULL WHERE Z_PK = 2; INSERT INTO ZINTERNALRESOURCE VALUES (2, 2, 0, 2, 3)",
    "UPDATE ZASSET SET ZKIND = 1, ZKINDSUBTYPE = 101 WHERE Z_PK = 2", "UPDATE ZASSET SET ZKIND = 7 WHERE Z_PK = 2", "UPDATE ZASSET SET ZKIND = NULL WHERE Z_PK = 2", "UPDATE ZASSET SET ZKINDSUBTYPE = NULL WHERE Z_PK = 2",
    "DROP TABLE ZINTERNALRESOURCE", "DELETE FROM Z_METADATA", "DELETE FROM ZASSET", "DELETE FROM ZASSET WHERE Z_PK = 2",
  ]) func whatIsNotKnownIsNotSafe(_ change: String) throws {
    let l = try FakeLibrary(); try l.sql(change)
    #expect(l.claim.kind == .unknown, "\(l.claim)")
    #expect(l.s.scan().services.last?.isStuck == true)
  }

  @Test func oldOrMissingRecordsAreNotSafe() throws {
    #expect(try FakeLibrary(version: 180_010_000).claim.kind == .unknown)
    let l = try FakeLibrary()
    for days in [14.5, 400, -3] { try l.setStatus(days: days); #expect(l.claim.kind == .unknown, "\(days) days") }
    for (key, value) in [("lastSyncDate", "x"), ("iCloudLibraryExists", 0), ("iCloudLibraryClientIsNotAuthenticated", 1)] as [(String, Any)] { try l.setStatus([key: value]); #expect(l.claim.kind == .unknown, "\(key)") }
    try l.setStatus(days: 13); #expect(l.claim.kind == .confirmed)
    try l.remove("resources/cpl/cloudsync.noindex/syncstatus.plist"); #expect(l.claim.kind == .unknown)
    try l.setStatus(); try l.remove("originals"); #expect(l.claim.kind == .unknown)
  }

  @Test func turnedOff() throws {
    let l = try FakeLibrary(); try l.remove("resources/cpl/cloudsync.noindex/cpl_enabled_marker")
    #expect(l.claim.kind == .unknown)
    try l.sql("DELETE FROM ZCLOUDMASTER; UPDATE ZASSET SET ZMASTER = NULL")
    #expect(l.claim.kind == .none && l.claim.reason.contains("off"))
  }

  /// A copied library can have a journal without its index, and SQLite would add one.
  @Test func writesNothing() throws {
    let l = try FakeLibrary(), copy = l.s.home + "/Copy.photoslibrary"
    try FileManager.default.copyItem(atPath: l.path, toPath: copy)
    try FileManager.default.removeItem(atPath: copy + "/database/Photos.sqlite-shm")
    #expect(PhotosLibrary(path: copy).claim().kind == .unknown)
    #expect(try FileManager.default.contentsOfDirectory(atPath: copy + "/database").sorted() == ["Photos.sqlite", "Photos.sqlite-wal", "x"])
  }

  @Test func startScreen() throws {
    let l = try FakeLibrary()
    #expect(PhotosLibrary.service(home: l.s.home).isStuck == true)  // No Full Disk Access
    try l.s.write("Library/Safari/x"); #expect(PhotosLibrary.service(home: l.s.home).isOn && PhotosLibrary.service(home: l.s.home).isStuck == nil)
    let link = l.s.home + "/link"; symlink(l.s.home, link); #expect(PhotosLibrary.service(home: link).isStuck == nil)
    try l.remove("resources/cpl/cloudsync.noindex/cpl_enabled_marker"); #expect(!PhotosLibrary.service(home: l.s.home).isOn)
    try l.s.write("Pictures/Old.photoslibrary/x"); #expect(PhotosLibrary.service(home: l.s.home).isStuck == true)
  }
}
