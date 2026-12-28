import Foundation
import Synchronization
import Testing
@testable import ScanCore

/// Uses real disk images and, where they're set up, real cloud folders. Slower, so only on request: scripts/check-places.sh
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LONEFILE_REAL"] != nil)) struct RealPlacesTests {
  private final class Image: @unchecked Sendable {
    let file = NSTemporaryDirectory() + "lonefile-image-" + UUID().uuidString + ".dmg"
    private(set) var mount = ""
    private static let exFAT = NSLock()
    init(_ format: String, megabytes: Int) throws {
      func create() -> Bool { run("/usr/bin/hdiutil", ["create", "-size", "\(megabytes)m", "-fs", format, "-volname", "OCTEST", "-quiet", "-ov", file], timeout: 60)?.status == 0 }
      // ExFAT's ID is the second it was formatted in, and these tests run side by side.
      if format == "ExFAT" { Self.exFAT.lock() }
      defer { if format == "ExFAT" { usleep(1_100_000); Self.exFAT.unlock() } }
      // A busy Mac sometimes answers "Resource busy".
      try #require(create() || (sleep(1) == 0 && create()) || (sleep(3) == 0 && create()))
      try attach("a")
    }
    /// What's really on the disk at this moment, as if the cable had been pulled out now.
    init(unplugging other: Image) throws {
      try #require(clonefile(other.file, file, 0) == 0)
      other.detach()
      try attach("b")
    }
    /// A second drive with the same contents and ID, connected at the same time.
    init(twinOf other: Image) throws {
      other.detach()
      try #require(clonefile(other.file, file, 0) == 0)
      try other.attach("a")
      try attach("twin")
    }
    func attach(_ name: String) throws { try attach(at: realPath(NSTemporaryDirectory()) + "/lonefile-mount-" + name + "-" + UUID().uuidString) }
    func attach(at path: String) throws {
      mount = path
      let r = try #require(run("/usr/bin/hdiutil", ["attach", file, "-nobrowse", "-quiet", "-mountpoint", mount], timeout: 60))
      try #require(r.status == 0)
      // A busy Mac can answer before the disk is mounted, and an empty folder would look like lost files.
      let started = Date()
      while !isMounted, Date().timeIntervalSince(started) < 30 { usleep(50_000) }
      let waited = Date().timeIntervalSince(started)
      if waited > 0.05 { print("REAL disk image: mounted \(isMounted), \(String(format: "%.1f", waited)) s after hdiutil said so") }
      try #require(isMounted)
    }
    private var isMounted: Bool {
      var s = statfs()
      guard statfs(mount, &s) == 0 else { return false }
      return withUnsafeBytes(of: &s.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } == mount
    }
    func detach() { _ = run("/usr/bin/hdiutil", ["detach", mount, "-quiet", "-force"], timeout: 60) }
    deinit {
      detach()
      try? FileManager.default.removeItem(atPath: file)
    }
  }
  private let compared = Comparisons()
  private func options(_ s: Sandbox, _ records: [CopyRecord] = []) -> ScanOptions {
    var o = ScanOptions(roots: [s.home], home: s.home)
    (o.cloudRoots, o.backupTools, o.copies, o.compared) = ([], [], records, compared)
    return o
  }

  /// Looked up once, before any test makes one: these run side by side, and one test's folder isn't the person's.
  private static let foldersBefore = Set(CopyPlace.available().map { $0.path + "/Lonefile" }.filter { FileManager.default.fileExists(atPath: $0) })

  /// A backup drive made by other tools: looked through, compared, unplugged, and connected again.
  @Test(arguments: ["APFS", "ExFAT", "HFS+", "MS-DOS FAT32"]) func aBackupDrive(_ format: String) throws {
    let s = try Sandbox(), image = try Image(format, megabytes: 64)
    #expect(throws: CopyProblem.self) { try CopyPlace.checkBackup(image.mount) }
    let place = try CopyPlace.checkBackup(image.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)
    let names = ["Tax/Return 2025.pdf", "Tax/Ünïcode ✓.pdf", "Tax/swapped.pdf", "Tax/new.pdf", "Old/cut.mov"]
    for n in names { try s.write(n, String(repeating: n, count: n == "Old/cut.mov" ? 400_000 : 1)) }
    try s.write("Trip.photoslibrary/originals/1.jpg", "one"); try s.write("Trip.photoslibrary/database/Photos.sqlite", "two")
    try s.pushedRepo("app"); try s.commit("app", "work.txt")
    setxattr(s.home + "/Tax/Return 2025.pdf", "com.apple.ResourceFork", [UInt8](repeating: 7, count: 300), 300, 0, 0)
    // One tool keeps every folder, the other starts at the home folder.
    for (from, to) in [("", image.mount + s.home), ("/Old", image.mount + "/Old")] {
      try #require(run("/usr/bin/rsync", ["-aE", "--exclude", "new.pdf", s.home + from + "/", to + "/"], timeout: 60)?.status == 0 || {
        try? FileManager.default.createDirectory(atPath: to, withIntermediateDirectories: true)
        return run("/usr/bin/rsync", ["-aE", "--exclude", "new.pdf", s.home + from + "/", to + "/"], timeout: 60)?.status == 0
      }())
    }
    // Other contents with the same name, size and date.
    let swapped = image.mount + s.home + "/Tax/swapped.pdf"
    try Data("tax/SWAPPED.pdf".utf8).write(to: URL(fileURLWithPath: swapped))
    _ = run("/usr/bin/touch", ["-r", s.home + "/Tax/swapped.pdf", swapped], timeout: 5)

    var o = options(s)
    (o.backups, o.allowsDiskImages, o.compared) = ([place], true, Comparisons())
    func left() -> [String: String] { Dictionary(Scanner.scan(o).rows.map { (($0.path as NSString).lastPathComponent, $0.verdict.rawValue) }, uniquingKeysWith: { a, _ in a }) }
    #expect(left() == ["swapped.pdf": "onlyHere", "new.pdf": "onlyHere"], "\(format)")
    // Without its drive, what matched still counts, and the rest can't be told.
    image.detach()
    #expect(left() == ["Tax": "cantTell"] || left() == ["swapped.pdf": "cantTell", "new.pdf": "cantTell"], "\(format): \(left())")
    try image.attach("again")
    // Mounted somewhere else now, with the same ID.
    let bytes = Mutex<Int64>(0)
    o.progress = { if case .comparing(_, let of, _) = $0 { bytes.withLock { $0 = max($0, of) } } }
    #expect(left() == ["swapped.pdf": "onlyHere", "new.pdf": "onlyHere"], "\(format)")
    print("REAL backup drive, \(format): \(bytes.withLock { $0 }) bytes read again after reconnecting")

    // A scanned folder on the same drive isn't saved by a copy beside it. On a Mac that has the files, it is.
    let empty = try Sandbox()
    var beside = ScanOptions(roots: [image.mount + s.home + "/Tax"], home: empty.home)
    (beside.cloudRoots, beside.backupTools, beside.backups, beside.allowsDiskImages) = ([], [], [CopyPlace(name: "OCTEST", path: image.mount, volume: place.volume, mount: image.mount)], true)
    let alone = Scanner.scan(beside)
    #expect(alone.safe.count == 0 && alone.onlyHere.count > 0)
    beside.home = s.home
    #expect(Scanner.scan(beside).safe.count > 0)
  }

  /// A real disk with a made-up Backblaze. On ExFAT an edit can leave no trace, so what was compared before mustn't count there.
  @Test(arguments: ["APFS", "ExFAT", "HFS+"]) func aDriveThatBackblazeHas(_ format: String) throws {
    let s = try Sandbox(), image = try Image(format, megabytes: 64), path = image.mount + "/note.txt"
    var b = FakeBackblaze(s), o = ScanOptions(roots: [image.mount], home: s.home)
    (b.top, b.others) = (image.mount, [(image.mount + "/", FakeBackblaze.driveID)])
    try Data("version 1".utf8).write(to: URL(fileURLWithPath: path))
    try b.upload(path)
    (o.cloudRoots, o.backupTools, o.compared, o.allowsDiskImages) = ([], [], compared, true)
    o.backblaze = try b.write()
    let r = Scanner.scan(o)
    #expect(r.safe.count == 1 && r.rows.isEmpty, "\(format): \(r.rows.map { ($0.path, $0.claims) })")
    try #require(run("/usr/bin/touch", ["-r", path, s.home + "/ref"], timeout: 5)?.status == 0)
    let f = open(path, O_WRONLY)
    #expect(write(f, "VERSION 2", 9) == 9)
    close(f)
    _ = run("/usr/bin/touch", ["-r", s.home + "/ref", path], timeout: 5)
    o.backblaze = try b.write()
    #expect(Scanner.scan(o).safe.count == 0, "\(format)")
  }

  /// The other way round: the drive is scanned, and copies are looked for on this Mac.
  @Test(arguments: ["APFS", "ExFAT", "HFS+", "MS-DOS FAT32"]) func aScannedDrive(_ format: String) throws {
    let s = try Sandbox(), image = try Image(format, megabytes: 64), top = image.mount
    func put(_ rel: String, _ text: String, onMac: String? = nil) throws {
      for to in [top + "/" + rel] + (onMac.map { [s.home + "/" + $0] } ?? []) {
        try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: to))
      }
    }
    try put("Tax/Return 2025.pdf", "return", onMac: "Documents/Tax/Return 2025.pdf")
    try put("Tax/edited.pdf", "version 1", onMac: "Documents/Tax/edited.pdf")
    try put("DCIM/IMG_1.jpg", String(repeating: "photo", count: 20_000), onMac: "Pictures/Trip.photoslibrary/originals/A/9F3A.jpg")
    try put("Tax/new.pdf", "new")
    setxattr(top + "/Tax/new.pdf", "com.apple.metadata:tag", "red", 3, 0, 0)  // a second file on ExFAT and FAT
    var o = options(s)
    (o.roots, o.allowsDiskImages, o.compared) = ([top], true, Comparisons())
    func names(_ r: ScanResult, _ v: Verdict) -> [String] { r.rows.filter { $0.verdict == v }.map { ($0.path as NSString).lastPathComponent }.sorted() }
    let r = Scanner.scan(o)
    #expect(names(r, .onlyHere) == ["new.pdf"] && r.safe.count == 3 && r.cantTell.count == 0, "\(format): \(r.rows.map { ($0.path, $0.claims) }), skipped \(r.skipped)")
    #expect(r.drive?.name == "OCTEST" && r.drive?.path == top && !r.isPart)

    // Changed, but with the old size and date.
    let edited = top + "/Tax/edited.pdf"
    try #require(run("/usr/bin/touch", ["-r", edited, s.home + "/ref"], timeout: 5)?.status == 0)
    let f = open(edited, O_WRONLY)
    #expect(write(f, "VERSION 2", 9) == 9)
    close(f)
    _ = run("/usr/bin/touch", ["-r", s.home + "/ref", edited], timeout: 5)
    #expect(Scanner.scan(o).onlyHere.count == 2, "\(format)")

    // A disk image can be a file on this Mac, so unless a test says so, nothing on this Mac counts.
    var strict = o
    strict.allowsDiskImages = false
    let plain = Scanner.scan(strict)
    #expect(plain.drive == nil && plain.safe.count == 0)

    // Unplugged, nothing on it is gone.
    let before = Scanner.scan(o), row = try #require(before.rows.first)
    image.detach()
    let after = Scanner.recheck(row, in: before, options: o)
    #expect(after.isAway && after.rows.count == before.rows.count)
    try image.attach(at: top)
    #expect(!Scanner.recheck(row, in: before, options: o).isAway)
    FileManager.default.createFile(atPath: top + "/backup_manifest.plist", contents: Data())
    #expect(throws: CopyProblem.self) { try CopyPlace.drive(of: top + "/Tax", home: s.home, allowDiskImages: true) }
    print("REAL scanned drive, \(format): \(before.skipped.count) of macOS's own files left out")
  }

  /// Two volumes on one disk are lost together, even though they look like two drives.
  @Test func aSecondVolumeOnTheMacsDisk() throws {
    let image = try Image("APFS", megabytes: 1_100), home = image.mount + "/me", other = realPath(NSTemporaryDirectory()) + "/lonefile-mount-second-" + UUID().uuidString
    let about = try #require(run("/usr/sbin/diskutil", ["info", "-plist", image.mount], timeout: 20)?.output)
    let info = try #require(PropertyListSerialization.propertyList(from: about, format: nil) as? [String: Any]), container = try #require(info["APFSContainerReference"] as? String)
    try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
    let added = try #require(run("/usr/sbin/diskutil", ["apfs", "addVolume", container, "APFS", "OCSECOND", "-nomount"], timeout: 60)?.output)
    let volume = try #require(String(decoding: added, as: UTF8.self).firstMatch(of: /disk\d+s\d+/)?.output)
    try #require(run("/usr/sbin/diskutil", ["mount", "nobrowse", "-mountPoint", other, String(volume)], timeout: 60)?.status == 0)
    defer { _ = run("/usr/sbin/diskutil", ["unmount", "force", other], timeout: 60) }
    for f in [home, other] { try FileManager.default.createDirectory(atPath: f + "/Documents", withIntermediateDirectories: true); try Data("same".utf8).write(to: URL(fileURLWithPath: f + "/Documents/a.pdf")) }
    #expect(try CopyPlace.drive(of: other, home: home, allowDiskImages: true) == nil)
    var o = ScanOptions(roots: [other], home: home)
    (o.cloudRoots, o.backupTools, o.allowsDiskImages) = ([], [], true)
    #expect(Scanner.scan(o).onlyHere.count == 1)
    // Even if it's taken for another drive somewhere else in the app.
    o.drive = CopyPlace(name: "OCSECOND", path: other, mount: other)
    let r = Scanner.scan(o)
    #expect(r.safe.count == 0 && r.cantTell.count == 1 && r.services.contains { $0.source == .thisMac && $0.isStuck == true }, "\(r.rows.map(\.claims))")
  }

  /// Pulled out during the scan. What was seen until then mustn't look like the whole list.
  @Test func aScannedDrivePulledOut() throws {
    let s = try Sandbox(), image = try Image("APFS", megabytes: 300)
    for i in 1...40 {
      let text = Data(String(repeating: "\(i % 10)", count: 5_000_000).utf8)
      try text.write(to: URL(fileURLWithPath: image.mount + "/\(i).mov")); try text.write(to: URL(fileURLWithPath: s.home + "/\(i).mov"))
    }
    var o = options(s)
    (o.roots, o.allowsDiskImages) = ([image.mount], true)
    let isComparing = Mutex(false), pieces = Mutex(0)
    o.progress = { if case .comparing = $0 { isComparing.withLock { $0 = true } } }
    o.shouldStop = {
      guard isComparing.withLock({ $0 }) else { return false }
      pieces.withLock { $0 += 1; if $0 == 20 { image.detach() } }
      return false
    }
    let r = Scanner.scan(o)
    #expect(r.wasStopped && r.rows.isEmpty && r.problem == "OCTEST was disconnected, so the scan couldn't finish.")
  }

  /// A copy on the disk that the file is on is lost together with it. And a disk that's opened inside a scanned folder isn't scanned, which has to be said.
  @Test func theDiskItsOnIsNoCopy() throws {
    let s = try Sandbox(), image = try Image("APFS", megabytes: 64), work = image.mount + "/Work"
    try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
    try Data("one".utf8).write(to: URL(fileURLWithPath: work + "/a.pdf"))
    var o = options(s)
    (o.roots, o.allowsDiskImages) = ([work], true)
    let place = try CopyPlace.check(image.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)
    let r = Copier(to: place, includesKeys: true, options: o).copy(Scanner.scan(o).rows)
    o.copies = r.records
    #expect(r.records.isEmpty && !r.missed.isEmpty && Scanner.scan(o).onlyHere.count == 1)

    try s.write("other.pdf"); try FileManager.default.createDirectory(atPath: s.home + "/src", withIntermediateDirectories: true)
    image.detach()
    try image.attach(at: s.home + "/src")
    #expect(Scanner.scan(options(s)).rows.first { $0.path.hasSuffix("/src") }?.verdict == .cantTell)
  }

  /// Pulled out while its files are being compared.
  @Test(arguments: [1, 30, 79]) func aBackupDrivePulledOut(_ piece: Int) throws {
    let s = try Sandbox(), image = try Image("APFS", megabytes: 300)
    for i in 1...40 { try s.write("Films/\(i).mov", String(repeating: "\(i % 10)", count: 5_000_000)) }
    try #require(run("/usr/bin/ditto", [s.home + "/Films", image.mount + "/Films"], timeout: 60)?.status == 0)
    try s.write("Films/new.mov", "not copied")
    var o = options(s)
    (o.backups, o.allowsDiskImages) = ([try CopyPlace.checkBackup(image.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)], true)
    // Asked before each piece that's read. The drive goes at the given one, and reading goes on once it's really gone.
    let isComparing = Mutex(false), pieces = Mutex(0)
    o.progress = { if case .comparing = $0 { isComparing.withLock { $0 = true } } }
    o.shouldStop = {
      guard isComparing.withLock({ $0 }) else { return false }
      pieces.withLock { $0 += 1; if $0 == piece { image.detach() } }
      return false
    }
    let r = Scanner.scan(o)
    #expect(!FileManager.default.fileExists(atPath: image.mount + "/Films"))
    #expect(r.onlyHere.count == 0 && r.cantTell.count > 0 && r.safe.count + r.cantTell.count == 41, "safe \(r.safe.count), can't tell \(r.cantTell.count), only here \(r.onlyHere.count)")
    print("REAL backup drive pulled out at piece \(piece): \(r.safe.count) compared before that, \(r.cantTell.count) couldn't be checked")
  }

  @Test(arguments: ["APFS", "ExFAT", "HFS+", "MS-DOS FAT32"]) func aDrive(_ format: String) throws {
    let s = try Sandbox(), image = try Image(format, megabytes: 64)
    #expect(throws: CopyProblem.self) { try CopyPlace.check(image.mount, home: NSHomeDirectory(), clouds: []) }
    let place = try CopyPlace.check(image.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)
    #expect(place.volume != nil && place.name == "OCTEST" && !place.isCloud)

    try s.write("Tax/Return 2025.pdf", "2025"); try s.write("Tax/Ünïcode ✓.pdf", "name"); try s.write("only.p8", "key")
    try s.pushedRepo("app"); try s.commit("app", "work.txt")
    let path = s.home + "/Tax/Return 2025.pdf"
    // The smallest valid one. FAT drives refuse anything malformed, and so does Apple's cp.
    var fork = [UInt8](repeating: 0, count: 286)
    (fork[2], fork[6], fork[15], fork[281], fork[283]) = (1, 1, 30, 28, 30)
    setxattr(path, "com.apple.ResourceFork", fork, fork.count, 0, 0)
    let rows = Scanner.scan(options(s)).rows
    let r = Copier(to: place, includesKeys: true, options: options(s)).copy(rows)
    #expect(r.problem == nil && r.missed.isEmpty, "\(r)")
    #expect(getxattr(image.mount + "/Lonefile/Tax/Return 2025.pdf", "com.apple.ResourceFork", nil, 0, 0, 0) == 286)
    #expect(Scanner.scan(options(s, r.records)).rows.isEmpty)
    #expect(!(try FileManager.default.subpathsOfDirectory(atPath: image.mount)).contains { $0.contains("partial") })

    // Unplugged, then plugged in under another name.
    image.detach()
    #expect(place.current == nil && Scanner.scan(options(s, r.records)).rows.isEmpty)
    try image.attach("b")
    #expect(place.current == image.mount && r.records.allSatisfy { $0.missing(options: options(s)) == 0 })
    // macOS 15 gives FAT sticks a new ID every time in one of the two places to ask.
    #expect(try CopyPlace.check(image.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true).volume == place.volume)
    try FileManager.default.removeItem(atPath: image.mount + "/Lonefile/only.p8")
    #expect(Scanner.scan(options(s, r.records)).rows.map(\.category) == [.keys])

    // Too big.
    try Data(count: 80_000_000).write(to: URL(fileURLWithPath: s.home + "/big.mov"))
    let full = Copier(to: place, includesKeys: true, options: options(s, r.records)).copy(Scanner.scan(options(s, r.records)).rows)
    #expect(full.problem?.contains("enough space") == true && full.records.isEmpty)
  }

  /// LONEFILE_NET is a mounted network drive. If this Mac serves it, it has to be refused, then stands in for one on another computer.
  @Test func aNetworkDrive() throws {
    guard let mount = ProcessInfo.processInfo.environment["LONEFILE_NET"] else { return }
    let s = try Sandbox()
    #expect(throws: CopyProblem.self) { try CopyPlace.check(mount, home: NSHomeDirectory(), clouds: []) }
    let place = try CopyPlace.check(mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)
    try s.write("Tax/Return 2025.pdf", "2025"); try s.write("Tax/Ünïcode ✓.pdf", "name"); try s.write("only.p8", "key")
    try s.pushedRepo("app"); try s.commit("app", "work.txt")
    try Data((0..<8_000_000).map { _ in UInt8.random(in: 0...255) }).write(to: URL(fileURLWithPath: s.home + "/film.mov"))
    let old = try? Data(contentsOf: URL(fileURLWithPath: mount + "/Lonefile/film.mov"))
    let started = Date(), r = Copier(to: place, includesKeys: true, options: options(s)).copy(Scanner.scan(options(s)).rows)
    print("REAL network drive: \(r.records.count) copied, problem \(r.problem ?? "none"), not copied \(r.missed), \(String(format: "%.1f", Date().timeIntervalSince(started))) s, listed again \(Scanner.scan(options(s, r.records)).rows.count)")
    #expect(r.problem == nil && r.missed.isEmpty)
    #expect(Scanner.scan(options(s, r.records)).rows.isEmpty)
    #expect(!(try FileManager.default.subpathsOfDirectory(atPath: mount)).contains { $0.contains("partial") })
    // The drive may hold a film.mov from an earlier run. That one has to survive, and the new one gets another name.
    let films = r.records.flatMap(\.files).filter { $0.path.hasSuffix("/film.mov") }
    #expect(films.count == 1 && films.allSatisfy { FileManager.default.contentsEqual(atPath: $0.path, andPath: mount + "/" + $0.to) })
    #expect(old == nil || (try? Data(contentsOf: URL(fileURLWithPath: mount + "/Lonefile/film.mov"))) == old)
    print("REAL network drive: film saved as \(films.first?.to ?? "nothing"), one was there before: \(old != nil)")

    // The same files, now found by looking through it as a backup drive, without the record of copying them.
    var o = options(s)
    (o.backups, o.allowsDiskImages) = ([try CopyPlace.checkBackup(mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)], true)
    try s.write("Tax/new.pdf", "not there")
    for i in 1...2 {
      let started = Date(), found = Scanner.scan(o)
      print("REAL network drive as a backup, scan \(i): \(found.safe.count) found, \(found.onlyHere.count) not found, \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
      #expect(found.rows.first { $0.path.hasSuffix("new.pdf") }?.verdict == .onlyHere && !found.rows.contains { $0.path.hasSuffix("film.mov") || $0.path.hasSuffix("only.p8") || $0.path.contains("Return") }, "\(found.rows.map { [$0.path, $0.detail] })")
    }
  }

  @Test func pullingTheDriveOutStopsCleanly() throws {
    let s = try Sandbox(), image = try Image("APFS", megabytes: 300)
    let place = try CopyPlace.check(image.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)
    try Data(count: 200_000_000).write(to: URL(fileURLWithPath: s.home + "/big.mov"))
    var c = Copier(to: place, includesKeys: true, options: options(s))
    c.progress = { p in if p.bytes > 20_000_000 { image.detach() } }
    let r = c.copy(Scanner.scan(options(s)).rows)
    #expect(r.problem == "OCTEST was disconnected." && r.records.isEmpty)
    #expect(Scanner.scan(options(s)).rows.count == 1)
  }

  @Test(arguments: [Source.dropbox, .iCloud, .googleDrive]) func aCloudFolder(_ source: Source) throws {
    guard let place = CopyPlace.available().first(where: { $0.cloud == source }) else { print("REAL \(source.rawValue): not set up here"); return }
    let s = try Sandbox(), name = "Lonefile test \(UUID().uuidString).bin"
    let folder = place.path + "/Lonefile", hadFolder = Self.foldersBefore.contains(folder)
    try Data((0..<2_000_000).map { _ in UInt8.random(in: 0...255) }).write(to: URL(fileURLWithPath: s.home + "/" + name))
    defer {
      try? FileManager.default.removeItem(atPath: folder + "/" + name)
      if !hadFolder { rmdir(folder) }  // only if it's empty
    }
    let rows = Scanner.scan(options(s)).rows
    let r = Copier(to: place, includesKeys: false, options: options(s)).copy(rows)
    #expect(r.problem == nil && r.records.count == 1, "\(r)")
    guard var record = r.records.first else { return }
    let started = Date(), atFirst = record.waitingToUpload().count
    while Date().timeIntervalSince(started) < 50, !record.waitingToUpload().isEmpty { usleep(200_000) }
    let seconds = Date().timeIntervalSince(started)
    #expect(record.waitingToUpload().isEmpty)
    #expect(Scanner.scan(options(s, [record])).rows.count == 1)  // not safe until the app has noted the upload
    record.uploaded = Date()
    #expect(Scanner.scan(options(s, [record])).rows.isEmpty)
    // An edit has to stop counting at once, even while the service hasn't noticed it.
    let copy = folder + "/" + name
    try Data((0..<2_000_000).map { _ in UInt8.random(in: 0...255) }).write(to: URL(fileURLWithPath: copy))
    for _ in 0..<20 { #expect(SystemCloudStatus().read(copy) != .item(uploaded: true)); usleep(50_000) }
    print("REAL \(source.rawValue): waiting at first \(atFirst), uploaded after \(String(format: "%.1f", seconds)) s")
  }

  /// Both upload a Pages document as one item, so the files inside have no status of their own.
  @Test(arguments: [Source.dropbox, .iCloud, .googleDrive]) func aPackageInACloudFolder(_ source: Source) throws {
    guard let place = CopyPlace.available().first(where: { $0.cloud == source }) else { return }
    let s = try Sandbox(), name = "Lonefile test \(UUID().uuidString).pages", folder = place.path + "/Lonefile", hadFolder = Self.foldersBefore.contains(folder)
    try s.write(name + "/Index.zip", "index"); try s.write(name + "/Data/a.bin", "data")
    defer { try? FileManager.default.removeItem(atPath: folder + "/" + name); if !hadFolder { rmdir(folder) } }
    guard let record = Copier(to: place, includesKeys: false, options: options(s)).copy(Scanner.scan(options(s)).rows).records.first else { Issue.record("not copied"); return }
    let started = Date(), atFirst = record.waitingToUpload().count
    while Date().timeIntervalSince(started) < 50, !record.waitingToUpload().isEmpty { usleep(200_000) }
    #expect(atFirst > 0 && record.waitingToUpload().isEmpty)
    // A change inside has to upload again. Dropbox and Google Drive don't report that for the files inside, so those must stay unknown.
    let inside = folder + "/" + name + "/Data/a.bin"
    if source != .iCloud { #expect(SystemCloudStatus().read(inside) == .empty) }
    try Data("changed".utf8).write(to: URL(fileURLWithPath: inside))
    var sawWaiting = false
    for _ in 0..<100 where !sawWaiting { sawWaiting = SystemCloudStatus().read(inside) == .item(uploaded: false); usleep(20_000) }
    #expect(sawWaiting || source != .iCloud)
    #expect(SystemCloudStatus().read(inside) != .item(uploaded: true))
    print("REAL package in \(source.rawValue): uploaded after \(String(format: "%.1f", Date().timeIntervalSince(started))) s, change noticed \(sawWaiting)")
  }

  /// Removes a file's contents from this Mac, as macOS does when space runs low. The service keeps the file.
  private func removeDownload(_ path: String) throws -> Bool {
    try FileManager.default.evictUbiquitousItem(at: URL(fileURLWithPath: path))
    for _ in 0..<50 where !isRemoved(path) { usleep(100_000) }
    return isRemoved(path)
  }
  private func isRemoved(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0 && isDataless(st) && st.st_blocks == 0
  }

  /// These services can't prove that a file has uploaded, so nothing in them may ever count as safe.
  @Test(arguments: [Source.oneDrive]) func aCloudThatCannotBeChecked(_ source: Source) throws {
    guard let root = CloudRoot.find(home: realPath(NSHomeDirectory()), status: SystemCloudStatus()).first(where: { $0.source == source }) else { print("REAL \(source.rawValue): not set up here"); return }
    #expect(!root.trusted && !CopyPlace.available().contains { $0.cloud == source })
    let s = try Sandbox(), id = "Lonefile test \(UUID().uuidString)", home = root.path + "/" + id
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: home) }
    let place = try CopyPlace.check(home)
    #expect(place.cloud == source && !place.showsUploads)
    for n in ["a.pdf", "b.pdf"] { try s.write("Trip/" + n, String(repeating: n, count: 40_000)) }
    let r = Copier(to: place, includesKeys: false, options: options(s)).copy(Scanner.scan(options(s)).rows)
    #expect(r.problem == nil && r.records.count == 1 && !(r.records.first?.isWaiting ?? true))
    var o = ScanOptions(roots: [home])
    o.backupTools = []
    for second in [0, 2, 6] {
      sleep(second == 0 ? 0 : second == 2 ? 2 : 4)
      let original = Scanner.scan(options(s, r.records)), copy = Scanner.scan(o)
      #expect(!original.rows.isEmpty && original.rows.allSatisfy { $0.verdict == .cantTell }, "original after \(second) s")
      #expect(!copy.rows.isEmpty && copy.rows.allSatisfy { $0.verdict == .cantTell }, "copy after \(second) s")
      if second == 6 { print("REAL \(source.rawValue): macOS says \(SystemCloudStatus().read(home + "/Lonefile/Trip/a.pdf")), original \(original.rows.map(\.verdict)), reason: \(original.rows.first?.claims.first { $0.source == source }?.reason ?? "none")") }
    }
    let file = home + "/Lonefile/Trip/a.pdf"
    if (try? removeDownload(file)) == true {
      let after = Scanner.scan(o)
      #expect(after.notDownloaded == 1 && isRemoved(file) && r.records[0].missing(options: options(s)) == 0)
      print("REAL \(source.rawValue): not downloaded \(after.notDownloaded), still not downloaded \(isRemoved(file))")
    }
  }

  @Test(arguments: [Source.dropbox, .iCloud, .googleDrive]) func filesThatAreNotDownloaded(_ source: Source) throws {
    guard let place = CopyPlace.available().first(where: { $0.cloud == source }) else { return }
    let s = try Sandbox(), name = "Lonefile test \(UUID().uuidString)", folder = place.path + "/Lonefile", hadFolder = Self.foldersBefore.contains(folder)
    for n in ["a.pdf", "b.pdf"] { try s.write(name + "/" + n, String(repeating: n, count: 40_000)) }
    defer { try? FileManager.default.removeItem(atPath: folder + "/" + name); if !hadFolder { rmdir(folder) } }
    guard var record = Copier(to: place, includesKeys: false, options: options(s)).copy(Scanner.scan(options(s)).rows).records.first else { Issue.record("not copied"); return }
    let started = Date()
    while Date().timeIntervalSince(started) < 50, !record.waitingToUpload().isEmpty { usleep(200_000) }
    #expect(record.waitingToUpload().isEmpty)
    record.uploaded = Date()
    let file = folder + "/" + name + "/a.pdf"
    try #require(try removeDownload(file))

    // A scan of the cloud folder counts it, and must not download it.
    var o = ScanOptions(roots: [folder + "/" + name])
    o.backupTools = []
    let r = Scanner.scan(o)
    #expect(r.notDownloaded == 1 && !r.rows.contains { $0.verdict == .onlyHere })
    // The original on this Mac still has its copy, even though the copy's contents are only in the cloud.
    #expect(record.missing(options: options(s)) == 0 && Scanner.scan(options(s, [record])).rows.isEmpty)
    #expect(isRemoved(file))
    // Copying the same folder again has to work beside it.
    let again = Copier(to: place, includesKeys: false, options: options(s)).copy(Scanner.scan(options(s)).rows)
    #expect(again.problem == nil && again.records.count == 1)
    if let c = again.records.first { for f in c.files { try? FileManager.default.removeItem(atPath: ((folder + "/" + String(f.to.dropFirst("Lonefile/".count))) as NSString).deletingLastPathComponent) } }
    print("REAL not downloaded, \(source.rawValue): counted \(r.notDownloaded), rows \(r.rows.map(\.verdict)), still not downloaded \(isRemoved(file))")
  }

  private static let oddNames = [
    "a:b \\ \"quoted\" 'x' $HOME `id`.pdf", "what? *yes* <no> |x|.pdf", "ends with a dot.", "ends with a space ", " starts with a space.pdf", "CON.pdf", "🎉 party.pdf",
    "Résumé – final (2).pdf", "line\nbreak.pdf", String(repeating: "n", count: 251) + ".pdf", String(repeating: "é", count: 120) + ".pdf", ".hidden.pdf", "#1 100%.pdf",
  ]

  @Test(arguments: ["APFS", "ExFAT", "HFS+", "MS-DOS FAT32", "network"]) func oddNamesOnDrives(_ format: String) throws {
    let net = ProcessInfo.processInfo.environment["LONEFILE_NET"]
    if format == "network", net == nil { return }
    let s = try Sandbox(), image = format == "network" ? nil : try Image(format, megabytes: 64), mount = image?.mount ?? net!
    let place = try CopyPlace.check(mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)
    for n in Self.oddNames { try s.write("Odd/" + n, "text of " + n) }
    defer { if image == nil { try? FileManager.default.removeItem(atPath: mount + "/Lonefile/Odd") } }
    let r = Copier(to: place, includesKeys: true, options: options(s)).copy(Scanner.scan(options(s)).rows)
    let files = r.records.flatMap(\.files)
    print("REAL odd names on \(format): \(files.count) of \(Self.oddNames.count) copied, problem \(r.problem ?? "none"), not copied \(r.missed)")
    // Whatever can't be stored is skipped and stays listed. The rest is copied, and really there.
    #expect(r.problem == nil && files.count + r.missed.values.reduce(0, +) == Self.oddNames.count)
    for f in files { #expect((try? String(contentsOfFile: mount + "/" + f.to, encoding: .utf8)) == "text of " + (f.path as NSString).lastPathComponent) }
    #expect(r.records.allSatisfy { $0.missing(options: options(s)) == 0 })
    #expect(Scanner.scan(options(s, r.records)).rows.reduce(0) { $0 + $1.count } == Self.oddNames.count - files.count)
  }

  /// Found by pulling the cable of a real SSD on 2026-12-23: the last folder was recorded, but its move into place never reached the drive.
  @Test(arguments: ["APFS", "HFS+", "ExFAT", "MS-DOS FAT32"]) func whatIsRecordedSurvivesUnplugging(_ format: String) throws {
    if let only = ProcessInfo.processInfo.environment["LONEFILE_FORMAT"], only != format { return }
    let s = try Sandbox(), image = try Image(format, megabytes: 64)
    let place = try CopyPlace.check(image.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)
    for i in 1...3 { for f in ["a.pdf", "b.pdf"] { try s.write("Trip \(i)/\(f)", String(repeating: "\(i)\(f)", count: 50_000)) } }
    let r = Copier(to: place, includesKeys: true, options: options(s)).copy(Scanner.scan(options(s)).rows)
    let after = try Image(unplugging: image)
    #expect(r.problem == nil && r.records.count == 3)
    let files = r.records.flatMap(\.files), lost = files.filter { !FileManager.default.contentsEqual(atPath: $0.path, andPath: after.mount + "/" + $0.to) }
    print("REAL unplugged right after a copy, \(format): \(files.count) files recorded, not on the drive: \(lost.map { f in f.to + (FileManager.default.fileExists(atPath: after.mount + "/" + f.to) ? " (there, but different)" : " (missing)") }), drive has \((try? FileManager.default.subpathsOfDirectory(atPath: after.mount).filter { $0.contains("Lonefile") }) ?? [])")
    #expect(lost.isEmpty)
  }

  @Test func unfinishedCopiesAreClearedAway() throws {
    let s = try Sandbox(), image = try Image("APFS", megabytes: 64), base = image.mount + "/Lonefile/"
    let place = try CopyPlace.check(image.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)
    try s.write("a.pdf", "a")
    let mine = Copier.partial + Copier.thisMac, id = UUID().uuidString
    let over = [mine + "-\(getpid())-" + id, mine + "-99999999-" + id, Copier.partial + "0000abcd-1-" + id], working = [mine + "-1-" + id, Copier.partial + "0000abcd-2-" + id, "My own folder"]
    for n in over + working {
      try FileManager.default.createDirectory(atPath: base + n + "/copy", withIntermediateDirectories: true)
      // Most of the room on the drive, so a copy only fits once they're gone.
      if n == over[0] { try Data(count: 30_000_000).write(to: URL(fileURLWithPath: base + n + "/copy/half")) }
    }
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100_000)], ofItemAtPath: base + over[2])
    try s.write("big.mov"); try #require(truncate(s.home + "/big.mov", 25_000_000) == 0)
    let r = Copier(to: place, includesKeys: true, options: options(s)).copy(Scanner.scan(options(s)).rows)
    #expect(r.problem == nil && r.records.count == 2)
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: base)) == Set(working + ["a.pdf", "big.mov"]))
    print("REAL unfinished copies: left \(try FileManager.default.contentsOfDirectory(atPath: base).count) of 8 expected 5")
  }

  /// Found on 2026-12-23, when ExFAT drives formatted in the same second got the same ID and the copy went to the other one.
  @Test(arguments: ["ExFAT", "MS-DOS FAT32"]) func aDriveWithTheSameIDIsNotMixedUp(_ format: String) throws {
    func check(_ i: Image) throws -> CopyPlace { try CopyPlace.check(i.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true) }
    func has(_ i: Image, _ n: String) -> Bool { FileManager.default.fileExists(atPath: i.mount + "/Lonefile/" + n) }
    func copy(_ n: String, _ p: CopyPlace) throws -> CopyRecord {
      let one = try Sandbox(); try one.write(n, n)
      return try #require(Copier(to: p, includesKeys: true, options: options(one)).copy(Scanner.scan(options(one)).rows).records.first)
    }
    let first = try Image(format, megabytes: 40), alone = try check(first), twin = try Image(twinOf: first)
    let a = try check(first), b = try check(twin)
    #expect(a.id != b.id && a.current == first.mount && b.current == twin.mount)
    let ra = try copy("a.pdf", a), rb = try copy("b.pdf", b)
    #expect(has(first, "a.pdf") && !has(twin, "a.pdf") && has(twin, "b.pdf") && !has(first, "b.pdf"))
    let o = options(try Sandbox())
    #expect(ra.missing(options: o) == 0 && rb.missing(options: o) == 0)
    // Chosen while it was the only one, and mounted elsewhere since: with two candidates, it must not guess.
    #expect(alone.volume != nil && alone.current == nil)
    twin.detach()
    #expect(alone.current == first.mount && rb.missing(options: o) == nil)
    print("REAL twin drives, \(format): each copy went to its own drive")
  }

  /// macOS can't use paths over 1,023 characters, and a copy's path can be longer than its original's.
  @Test func aPathTooLongForTheDrive() throws {
    let s = try Sandbox(), image = try Image("APFS", megabytes: 64)
    image.detach()
    try image.attach(String(repeating: "d", count: 100))
    let place = try CopyPlace.check(image.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)
    var deep = "Work"
    while s.home.utf8.count + deep.utf8.count < 780 { deep += "/" + String(repeating: "n", count: 200) }
    try #require((s.home + "/" + deep + "/a.pdf").utf8.count < 1_000 && (image.mount + "/Lonefile/" + deep).utf8.count > 1_024)
    try s.write(deep + "/a.pdf", "a"); try s.write("only.p8", "key")
    let r = Copier(to: place, includesKeys: true, options: options(s)).copy(Scanner.scan(options(s)).rows)
    let left = Scanner.scan(options(s, r.records)).rows.reduce(0) { $0 + $1.count }
    print("REAL long path: copied \(r.records.flatMap(\.files).count), problem \(r.problem ?? "none"), not copied \(r.missed), still listed \(left)")
    #expect(r.problem == nil && r.records.flatMap(\.files).count == 1 && r.missed.values.reduce(0, +) == 1 && left == 1)
    #expect(!(try FileManager.default.contentsOfDirectory(atPath: image.mount + "/Lonefile")).contains { $0.contains("partial") })
  }

  /// Turns Wi-Fi off for about 75 seconds, so only with the person's OK: LONEFILE_OFFLINE is the Wi-Fi device, such as en0.
  @Test func beingOffline() throws {
    guard let wifi = ProcessInfo.processInfo.environment["LONEFILE_OFFLINE"] else { return }
    func setWiFi(_ on: Bool) { _ = run("/usr/sbin/networksetup", ["-setairportpower", wifi, on ? "on" : "off"], timeout: 15) }
    let hadFolders = Self.foldersBefore  // has to be looked up before anything is made
    let places = CopyPlace.available().filter(\.isCloud)
    let id = UUID().uuidString
    var made: [String] = []
    defer { setWiFi(true); for f in made { try? FileManager.default.removeItem(atPath: f) }; for p in places where !hadFolders.contains(p.path + "/Lonefile") { rmdir(p.path + "/Lonefile") } }
    func copy(_ name: String, _ place: CopyPlace) throws -> CopyRecord {
      let one = try Sandbox()
      try one.write(name, String(repeating: name, count: 9_000))
      made.append(place.path + "/Lonefile/" + name)
      return try #require(Copier(to: place, includesKeys: false, options: options(one)).copy(Scanner.scan(options(one)).rows).records.first)
    }
    func wait(_ records: [CopyRecord], _ seconds: Double) -> Double? {
      let started = Date()
      while Date().timeIntervalSince(started) < seconds { if records.allSatisfy({ $0.waitingToUpload().isEmpty }) { return Date().timeIntervalSince(started) }; usleep(300_000) }
      return nil
    }
    let before = try places.map { try copy("Lonefile test \(id) before.pdf", $0) }
    try #require(wait(before, 50) != nil)

    setWiFi(false)
    sleep(4)
    for p in places { try Data("edited while offline".utf8).write(to: URL(fileURLWithPath: p.path + "/Lonefile/Lonefile test \(id) before.pdf")) }
    let during = try places.map { try copy("Lonefile test \(id) during.pdf", $0) }
    for second in [1, 35, 68] {
      sleep(second == 1 ? 1 : second == 35 ? 34 : 33)
      for (i, p) in places.enumerated() {
        let edited = SystemCloudStatus().read(p.path + "/Lonefile/Lonefile test \(id) before.pdf"), waiting = during[i].waitingToUpload().count
        print("REAL offline \(second) s, \(p.name): edited file reads \(edited), new copy waiting \(waiting)")
        #expect(edited != .item(uploaded: true) && waiting == 1)
      }
    }
    setWiFi(true)
    // Services wait a while before they try again, so this only has to happen, not quickly.
    let started = Date()
    var finished: [String: Double] = [:]
    while finished.count < places.count, Date().timeIntervalSince(started) < 170 {
      for (i, p) in places.enumerated() where finished[p.name] == nil && during[i].waitingToUpload().isEmpty { finished[p.name] = Date().timeIntervalSince(started) }
      usleep(300_000)
    }
    print("REAL back online: uploaded after \(places.map { p in "\(p.name) " + (finished[p.name].map { String(format: "%.0f s", $0) } ?? "not within 170 s") })")
    #expect(finished.count == places.count)
  }

  /// FAT32, common on USB sticks, can't hold a file of 4 GB or more.
  @Test func aFileTooBigForTheDrive() throws {
    let s = try Sandbox(), image = try Image("MS-DOS FAT32", megabytes: 5_000)
    let place = try CopyPlace.check(image.mount, home: NSHomeDirectory(), clouds: [], allowDiskImages: true)
    try s.write("Trip/small.mov", "small")
    try s.write("Trip/big.mov"); try #require(truncate(s.home + "/Trip/big.mov", 4_300_000_000) == 0)
    let started = Date(), r = Copier(to: place, includesKeys: true, options: options(s)).copy(Scanner.scan(options(s)).rows)
    print("REAL too big for FAT32: problem \(r.problem ?? "none"), not copied \(r.missed), copied \(r.records.flatMap(\.files).count), \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
    #expect(r.problem == nil && r.records.flatMap(\.files).map { ($0.path as NSString).lastPathComponent } == ["small.mov"] && r.missed.values.reduce(0, +) == 1)
    #expect(Scanner.scan(options(s, r.records)).rows.map { $0.count } == [1])  // only the big one is still listed
  }

  @Test func aNameDropboxRefusesSaysWhy() throws {
    guard let place = CopyPlace.available().first(where: { $0.cloud == .dropbox }) else { return }
    let s = try Sandbox(), name = "Lonefile test \\ \(UUID().uuidString).pdf", folder = place.path + "/Lonefile", hadFolder = Self.foldersBefore.contains(folder)
    try s.write(name)
    defer { try? FileManager.default.removeItem(atPath: folder + "/" + name); if !hadFolder { rmdir(folder) } }
    guard let record = Copier(to: place, includesKeys: false, options: options(s)).copy(Scanner.scan(options(s)).rows).records.first else { Issue.record("not copied"); return }
    var trouble: UploadTrouble?
    for _ in 0..<100 where trouble == nil { usleep(200_000); trouble = record.uploadTrouble(record.waitingToUpload()) }
    #expect(trouble?.count == 1 && trouble?.total == 1)
    print("REAL refused name: \(trouble?.reason ?? "no reason given")")
  }

  @Test func placesOnThisMac() {
    let kinds = CopyPlace.available().map { $0.isCloud ? $0.name : "a drive" }
    print("REAL places offered: \(kinds)")
    #expect(throws: CopyProblem.self) { try CopyPlace.check(NSHomeDirectory() + "/Library") }
    #expect(throws: CopyProblem.self) { try CopyPlace.check("/Users/Shared") }
  }
}
