import CryptoKit
import Foundation
import Testing
@testable import ScanCore

/// A folder like the one Backblaze keeps, for the files in a sandbox. Everything in it can be changed before it's written.
struct FakeBackblaze {
  let s: Sandbox
  var data: String { s.home + "/bzdata" }
  var response = ["result": "true", "safety_frozen": "not_frozen", "bzlicense_status": "expires_20990108120000", "expunge_before_date_time": "d20261224_m120000", "bzserver_time": String(Int(Date().timeIntervalSince1970 * 1000))]
  /// Where another drive is mounted, and the ID it has in the settings and on the drive itself.
  var top: String?, others: [(path: String, id: String)] = [], note: String? = Self.driveID, driveListAge = 0.0
  static let driveID = "v0fedcba9876543210"
  var drive = "/", isClean = "true", sentIndex = "4134", version = "5"
  var lines: [[String]] = []
  var listed: [String] = []
  var listAge = 0.0, checkAge = 0.0, growsBy = ""

  static let id = "4_h0123456789abcdef01234567_f0000000000000003_d20261224_m120500_c000_v0000000_t0015"
  static func sha(_ d: Data) -> String { Insecure.SHA1.hash(data: d).map { String(format: "%02x", $0) }.joined() }

  init(_ s: Sandbox) { self.s = s }

  func line(_ path: String, sign: String = "+", chunk: String = "k0_n00000", hash: String, size: Int, time: String = "20261224120500") throws -> [String] {
    let changed = try #require(try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)
    let ms = String(Int((changed.timeIntervalSince1970 * 1000).rounded(.down)), radix: 16)
    let flags = sign == "=" ? "d--" : chunk.hasPrefix("k0") ? "m--" : "---"
    return [version, sign, flags, time, sign == "!" ? "r_h0123456789abcdef01234567_f----------------_d--------_m------_c000_v-------_t----" : Self.id, "u00", "0000000000000003", chunk, hash, ms, ms, chunk.hasPrefix("k5") ? "cf0000000000000003" : "-", String(size), path]
  }
  mutating func upload(_ path: String, sign: String = "+") throws {
    let d = try Data(contentsOf: URL(fileURLWithPath: path))
    lines.append(try line(path, sign: sign, hash: Self.sha(d), size: d.count))
    listed.append(path)
  }
  mutating func uploadInPieces(_ path: String) throws {
    let d = try Data(contentsOf: URL(fileURLWithPath: path)), piece = Int(Backblaze.piece), n = (d.count + piece - 1) / piece
    for i in 0..<n { lines.append(try line(path, chunk: String(format: "k5_n%05x", i), hash: Self.sha(d[(i * piece)..<min(d.count, (i + 1) * piece)]), size: piece)) }
    lines.append(try line(path, sign: "!", chunk: String(format: "k1_n%05x", n), hash: String(repeating: "-", count: 40), size: d.count))
    listed.append(path)
  }

  func write() throws -> Backblaze {
    func put(_ name: String, _ text: String, ago: Double) throws {
      let p = try s.write("bzdata/" + name, text)
      try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -ago)], ofItemAtPath: p)
    }
    func element(_ name: String, _ a: [String: String]) -> String { "<\(name) " + a.map { "\($0)=\"\($1)\"" }.joined(separator: " ") + " />" }
    let record = lines.map { $0.joined(separator: "\t") + "\n" }.joined(), started = Int(Date(timeIntervalSinceNow: -300 - listAge).timeIntervalSince1970 * 1000)
    try put("bzinfo.xml", "<contents><hard_drives_to_backup><bzvolume mountPointPath=\"\(drive)\" />\(others.map { "<bzvolume bzVolumeGuid=\"\($0.id)\" mountPointPath=\"\($0.path)\" />" }.joined())</hard_drives_to_backup></contents>", ago: 400)
    try put("bzbackup/bzdatacenter/bz_done_20261223_0.dat", record + growsBy, ago: 200)
    try put("bzbackup/bzdatacenter/bz_sent/bz_done_20261223_1_stats.xml", "<contents>" + element("verify", ["numbytesorig": String(record.utf8.count), "numbytesbzcf": sentIndex]) + "</contents>", ago: 100)
    try put("bzreports/bzdc_filecheck.xml", "<r>" + element("metainfo", ["file_check_is_clean": isClean, "safety_frozen": "not_frozen"]) + "</r>", ago: 50 + checkAge)
    try put("bzreports/bzdc_synchostinfo.xml", "<content>" + element("response", response) + "</content>", ago: 50)
    func list(_ name: String, _ started: Int, _ paths: [String]) throws {
      try put("bzfilelists/" + name, "# GmtMillisThisListWasStarted: \(String(started, radix: 16)), GmtDateTime: x\n" + paths.map { "f\t0\t0\t\($0)\n" }.joined(), ago: 250)
    }
    let onDrive = listed.filter { p in top.map { p.hasPrefix($0 + "/") } ?? false }
    try list("v0123_root_filelist.dat", started, listed.filter { !onDrive.contains($0) })
    guard let top else { return Backblaze(data) }
    try list(Self.driveID + "______filelist.dat", started - Int(driveListAge * 1000), onDrive)
    let file = top + "/.bzvol/bzvol_id.xml"
    try? FileManager.default.removeItem(atPath: top + "/.bzvol")
    if let note {
      try FileManager.default.createDirectory(atPath: top + "/.bzvol", withIntermediateDirectories: true)
      try Data("<contents>\(element("bzvolume", ["vguid": note]))</contents>".utf8).write(to: URL(fileURLWithPath: file))
    }
    // A folder in the sandbox stands in for a drive. A real one is used as it is.
    return top.hasPrefix(s.home) ? Backblaze(data, mount: { ($0 + "/").hasPrefix(top + "/") ? top : "/System/Volumes/Data" }) : Backblaze(data)
  }
  func scan(_ compared: Comparisons = Comparisons(), ignored: Set<Source> = []) throws -> ScanResult {
    var o = ScanOptions(roots: [s.home + "/files"], home: s.home)
    (o.cloudRoots, o.cloudStatus, o.backupTools, o.compared, o.ignored) = ([], FakeCloud(), [], compared, ignored)
    o.backblaze = try write()
    return Scanner.scan(o)
  }
}

struct BackblazeTests {
  @Test func whatItHasIsSafe() throws {
    let s = try Sandbox(), compared = Comparisons()
    var b = FakeBackblaze(s)
    try b.upload(s.write("files/note.txt", "hello"))
    try b.upload(s.write("files/Año.txt", "same"), sign: "=")
    let big = try s.write("files/big.bin", String(repeating: "abcdefg", count: 1_500_000))  // a second piece that's shorter
    try b.uploadInPieces(big)
    b.lines.append(b.lines[0])  // said twice
    (b.lines[b.lines.count - 1][1], b.lines[b.lines.count - 1][2]) = ("=", "dp-")
    try s.write("files/new.txt", "not uploaded")
    let r = try b.scan(compared)
    #expect(r.safe.count == 3 && r.cantTell.count == 0 && r.rows.map(\.path) == [s.home + "/files/new.txt"])
    #expect(r.services.first { $0.source == .backblaze }?.note == "Checked")
    #expect(compared.find(big, on: Backblaze.store) != nil)
    // Not counted, when the person said so.
    let out = try b.scan(ignored: [.backblaze])
    #expect(out.onlyHere.count == 4 && out.services.first { $0.source == .backblaze }?.isIgnored == true)
  }

  /// Each of these must end in "can't tell".
  @Test(arguments: [
    "index not sent", "record grew", "server not asked since", "server found a problem", "frozen", "no answer", "licence ended", "other licence", "answer is old", "deleted from server",
    "other drive", "settings changed", "left out now", "still sending", "marked as deleted", "piece missing", "other flags", "repeats something else", "other format", "hidden edit",
  ])
  func doubt(_ what: String) throws {
    let s = try Sandbox(), compared = Comparisons()
    let path = try s.write("files/note.txt", "hello")
    var b = FakeBackblaze(s)
    try b.upload(path)
    #expect(try b.scan(compared).safe.count == 1)
    switch what {
    case "index not sent": b.sentIndex = "0"
    case "record grew": b.growsBy = try b.line(s.write("other.txt"), hash: String(repeating: "a", count: 40), size: 1).joined(separator: "\t") + "\n"
    case "server not asked since": b.checkAge = 100
    case "server found a problem": b.isClean = "false"
    case "frozen": b.response["safety_frozen"] = "frozen"
    case "no answer": b.response["result"] = "false"
    case "licence ended": b.response["bzlicense_status"] = "expires_20200108120000"
    case "other licence": b.response["bzlicense_status"] = "licensed_problem"
    case "answer is old": b.response["bzserver_time"] = String(Int(Date(timeIntervalSinceNow: -15 * 86_400).timeIntervalSince1970 * 1000))
    case "deleted from server": b.response["expunge_before_date_time"] = "d20261225_m000000"
    case "other drive": b.drive = "/Volumes/Other/"
    case "settings changed": b.listAge = 200
    case "left out now": b.listed = []
    case "still sending": b.lines[0][4] = "f0000000000000003"
    case "marked as deleted": b.lines.append(try b.line(path, sign: "-", hash: String(repeating: "-", count: 40), size: 0, time: "20261225120500"))
    case "piece missing":
      b.lines = []
      try b.uploadInPieces(path)
      b.lines[1][7] = "k1_n00002"
    case "repeats something else":
      b.lines.append(b.lines[0])
      (b.lines[1][1], b.lines[1][2], b.lines[1][4]) = ("=", "dp-", FakeBackblaze.id.replacingOccurrences(of: "f0000000000000003", with: "f0000000000000004"))
    case "other flags": b.lines[0][2] = "-e-"
    case "other format": b.lines[0][0] = "6"
    default:
      // The size and date stay the same, so Backblaze doesn't notice.
      let date = try #require(try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)
      try s.write("files/note.txt", "jello")
      try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }
    let r = try b.scan(compared)
    #expect(r.safe.count == 0 && r.cantTell.count == 1, "\(r.rows.map(\.detail))")
  }

  /// As Backblaze describes them. Not seen here, because it deletes an older version only after 30 days.
  @Test(arguments: ["x", "z"]) func anExpiredVersionSaysNothingAboutANewerOne(_ sign: String) throws {
    let s = try Sandbox(), path = try s.write("files/note.txt", "hello"), old = FakeBackblaze.id.replacingOccurrences(of: "f0000000000000003", with: "f0000000000000001")
    var b = FakeBackblaze(s)
    try b.upload(path)
    func expired(_ id: String, _ of: String) throws -> [String] {
      var l = try b.line(path, sign: sign, hash: String(repeating: "-", count: 40), size: 5, time: "20270124120500")
      (l[2], l[4], l[9], l[10], l[13]) = ("---", id, String(repeating: "-", count: 16), String(repeating: "-", count: 16), of)
      return l
    }
    let before = b.lines
    b.lines = try before + [expired(old, path)]
    #expect(try b.scan().safe.count == 1)
    // This one is the only copy, even when it was sent for another file with the same contents.
    for of in [path, s.home + "/files/deleted.txt"] {
      b.lines = try before + [expired(FakeBackblaze.id, of)]
      let r = try b.scan()
      #expect(r.safe.count == 0 && r.cantTell.count == 1)
    }
    // Half a line, or another kind of ID.
    b.lines = try before + [expired("r_h0123", path)]
    #expect(try b.scan().cantTell.count == 1)
  }

  @Test func aFileThatCameBackHasToBeSentAgain() throws {
    let s = try Sandbox(), path = try s.write("files/note.txt", "hello")
    var b = FakeBackblaze(s)
    try b.upload(path)
    var gone = try b.line(path, sign: "-", chunk: "k-_n-----", hash: String(repeating: "-", count: 40), size: 0, time: "20261225120500")
    (gone[2], gone[4], gone[9], gone[10]) = ("---", "r_h0123456789abcdef01234567_f----------------_d--------_m------_c000_v-------_t----", String(repeating: "-", count: 16), String(repeating: "-", count: 16))
    b.lines.append(gone)
    #expect(try b.scan().rows.map(\.detail) == ["Backblaze has deleted its copy, or will soon"])
    try b.lines.append(b.line(path, sign: "=", hash: FakeBackblaze.sha(Data("hello".utf8)), size: 5, time: "20261226120500"))
    #expect(try b.scan().safe.count == 1)
  }

  /// A renamed or duplicated large file. The server has its pieces already, under the names it gave them then.
  @Test func piecesThatWereSentBefore() throws {
    let s = try Sandbox()
    var b = FakeBackblaze(s)
    try b.uploadInPieces(s.write("files/big.bin", String(repeating: "abcdefg", count: 1_500_000)))
    for i in b.lines.indices.dropLast() { (b.lines[i][1], b.lines[i][2], b.lines[i][11]) = ("=", "d--", "cf0000000000000009") }
    #expect(try b.scan().safe.count == 1)
    // One of the pieces was deleted from the server.
    let id = FakeBackblaze.id.replacingOccurrences(of: "f0000000000000003", with: "f0000000000000004")
    b.lines[1][4] = id
    #expect(try b.scan().safe.count == 1)
    let dashes = String(repeating: "-", count: 16)
    b.lines.append(["5", "x", "---", "20270124120500", id, "u--", "0000000000000003", "k5_n00001", String(repeating: "-", count: 40), dashes, dashes, "-", "10485760", "/Users/x/gone.bin"])
    #expect(try b.scan().cantTell.count == 1)
  }

  @Test func anOlderVersionIsNoCopy() throws {
    let s = try Sandbox(), compared = Comparisons()
    var b = FakeBackblaze(s)
    let small = try s.write("files/a.txt", "hello"), big = try s.write("files/b.bin", String(repeating: "abcdefg", count: 1_500_000))
    try b.upload(small)
    try b.uploadInPieces(big)
    #expect(try b.scan(compared).safe.count == 2)
    for p in [small, big] {
      let d = try #require(FileHandle(forUpdatingAtPath: p))
      try d.write(contentsOf: Data("J".utf8))
      try d.close()
      try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: p)
    }
    let r = try b.scan(compared)
    #expect(r.onlyHere.count == 2 && r.rows.allSatisfy { $0.detail == "Backblaze has an older version" })
  }

  @Test func aPackageHasToBeThereInFull() throws {
    let s = try Sandbox()
    var b = FakeBackblaze(s)
    let parts = try ["Contents/a", "Contents/b"].map { try s.write("files/Film.fcpbundle/" + $0, $0) }
    try b.upload(parts[0])
    #expect(try b.scan().onlyHere.count == 1)
    try b.upload(parts[1])
    #expect(try b.scan().safe.count == 1)
    try FileManager.default.createSymbolicLink(atPath: s.home + "/files/Film.fcpbundle/link", withDestinationPath: "Contents/a")
    #expect(try b.scan().cantTell.count == 1)
  }

  /// Only when all of the repo's own files are there as they are now.
  @Test func historyCountsWhenAllOfItIsThere() throws {
    let s = try Sandbox()
    try s.pushedRepo("files/repo")
    try s.commit("files/repo", "new.txt")
    func verdict(_ b: FakeBackblaze) throws -> Verdict? { try b.scan().rows.first { $0.kind == .unpushedCommits }?.verdict }
    var b = FakeBackblaze(s)
    #expect(try verdict(b) == .onlyHere)
    let git = s.home + "/files/repo/.git", parts = try #require(packageParts(git))
    for p in parts { try b.upload(git + p.sub) }
    #expect(try verdict(b) == nil)
    var part = b
    part.lines.removeLast()
    #expect(try verdict(part) == .cantTell)
    try s.commit("files/repo", "newer.txt")
    #expect(try verdict(b) == .cantTell)
  }

  @Test(arguments: [
    ("as it should be", Verdict.safe), ("not chosen", .onlyHere), ("not chosen, and this Mac's backup has a problem", .onlyHere), ("chosen once, but not now", .onlyHere),
    ("another drive with the same name", .cantTell), ("no ID on it", .cantTell), ("renamed", .cantTell), ("two with this name", .cantTell), ("away for long", .cantTell),
    ("settings changed", .cantTell), ("left out now", .cantTell), ("this Mac's backup has a problem", .cantTell), ("older version", .onlyHere), ("hidden edit", .cantTell),
  ])
  func aDrive(_ what: String, _ expected: Verdict) throws {
    let s = try Sandbox(), top = s.home + "/files", compared = Comparisons()
    var b = FakeBackblaze(s)
    (b.top, b.others) = (top, [(top + "/", FakeBackblaze.driveID)])
    let path = try s.write("files/note.txt", "hello")
    try b.upload(path)
    try b.upload(s.write("on this Mac.txt", "other"))
    #expect(try b.scan(compared).safe.count == 1)
    func rewrite(_ text: String, _ date: Date) throws {
      try s.write("files/note.txt", text)
      try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }
    let date = try #require(try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)
    switch what {
    case "not chosen": (b.others, b.note) = ([], nil)
    case "not chosen, and this Mac's backup has a problem": (b.others, b.note, b.isClean) = ([], nil, "false")
    case "chosen once, but not now": b.others = [("/Volumes/Other/", "v0aaaaaaaaaaaaaaaa")]
    case "another drive with the same name": b.note = "v0aaaaaaaaaaaaaaaa"
    case "no ID on it": b.note = nil
    case "renamed": b.others = [("/Volumes/Old name/", FakeBackblaze.driveID)]
    case "two with this name": b.others.append((top + "/", "v0aaaaaaaaaaaaaaaa"))
    case "away for long": b.driveListAge = 15 * 86_400
    case "settings changed": b.driveListAge = 200
    case "left out now": b.listed.removeFirst()
    case "this Mac's backup has a problem": b.isClean = "false"
    case "older version": try rewrite("jello", Date(timeIntervalSinceNow: 5))
    case "hidden edit": try rewrite("jello", date)
    default: break
    }
    let r = try b.scan(compared)
    // Its note on the drive is listed too here, because a folder isn't taken for a drive.
    #expect(r.rows.first { $0.path == path }?.verdict ?? .safe == expected && r.safe.count == (expected == .safe ? 1 : 0), "\(r.rows.map(\.claims))")
  }
}
