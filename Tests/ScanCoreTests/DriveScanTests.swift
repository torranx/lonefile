import Darwin
import Foundation
import Testing
@testable import ScanCore

/// Scans of a drive, with this Mac as the place to look for copies. Two folders stand in for them. Real drives are in RealPlacesTests.
@Suite struct DriveScanTests {
  final class Setup {
    let mac = try! Sandbox(), drive = try! Sandbox(), compared = Comparisons()
    var place: CopyPlace { CopyPlace(name: "LaCie", path: drive.home, volume: "TEST", mount: drive.home) }
    func options(quick: Bool = false) -> ScanOptions {
      var o = ScanOptions(roots: [drive.home], home: mac.home)
      let now = drive.home
      (o.cloudRoots, o.backupTools, o.cloudStatus, o.drive) = ([], [], FakeCloud(), place)
      (o.compared, o.whereIs, o.trustsPlaces, o.isQuick) = (compared, { _ in now }, true, quick)
      return o
    }
    func scan(_ change: (inout ScanOptions) -> Void = { _ in }) -> ScanResult {
      var o = options()
      change(&o)
      return Scanner.scan(o)
    }
    /// The same file on both, with the same date.
    func both(_ onDrive: String, _ onMac: String, _ text: String = "same") throws {
      try drive.write(onDrive, text)
      let to = mac.home + "/" + onMac
      try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      try FileManager.default.copyItem(atPath: drive.home + "/" + onDrive, toPath: to)
    }
  }
  private func names(_ r: ScanResult, _ v: Verdict? = nil) -> Set<String> { Set(r.rows.filter { v == nil || $0.verdict == v }.map { ($0.path as NSString).lastPathComponent }) }
  /// Changes the contents but keeps the size and the date.
  private func swap(_ path: String, _ text: String) throws {
    var st = stat()
    lstat(path, &st)
    let f = open(path, O_WRONLY)
    try #require(f >= 0 && write(f, text, text.utf8.count) == text.utf8.count)
    close(f)
    var times = [st.st_atimespec, st.st_mtimespec]
    utimensat(AT_FDCWD, path, &times, 0)
  }

  @Test func copiesOnThisMacCount() throws {
    let s = Setup(), photo = String(repeating: "photo ", count: 20_000)
    try s.both("Papers/a.pdf", "Documents/Papers/a.pdf")
    try s.both("DCIM/IMG_1.jpg", "Pictures/Library/9F3A.jpg", photo)  // renamed, as Photos does
    try s.drive.write("Papers/only.pdf"); try s.drive.write("DCIM/IMG_2.jpg", photo.replacingOccurrences(of: "o", with: "0"))
    let r = s.scan()
    #expect(names(r) == ["only.pdf", "IMG_2.jpg"] && r.safe.count == 2 && r.onlyHere.count == 2, "\(r.rows.map(\.path)) \(r.safe)")
    #expect(r.drive?.name == "LaCie" && !r.isPart && r.here == "this drive" && r.services.contains { $0.source == .thisMac && $0.note == "Checked" })
    #expect(r.text().contains("Only on LaCie:") && r.html().contains("What exists only on LaCie<") && !r.html().contains("this Mac<"))
    #expect(r.rows.allSatisfy { $0.claims.contains(Claim(.none, .thisMac, "Not found on this Mac")) })
  }

  /// Another stick with the same name has other files at the same paths.
  @Test func nothingIsCopiedFromTheWrongDrive() throws {
    let s = Setup(), other = try Sandbox()
    try s.drive.write("a.pdf")
    let rows = s.scan().rows
    var o = s.options()
    let (top, elsewhere) = (s.drive.home, other.home)
    o.whereIs = { $0.name == "LaCie" ? elsewhere + "/somewhere" : elsewhere }
    let r = Copier(to: CopyPlace(name: "Other", path: other.home, volume: "OTHER", mount: other.home), includesKeys: true, options: o).copy(rows)
    #expect(rows.count == 1 && r.records.isEmpty && r.problem == "LaCie, the drive with the originals, isn't connected.")
    o.whereIs = { $0.name == "LaCie" ? top : elsewhere }
    #expect(Copier(to: CopyPlace(name: "Other", path: other.home, volume: "OTHER", mount: other.home), includesKeys: true, options: o).copy(rows).records.count == 1)
  }

  /// Everything here is on this Mac by name, size and date, and isn't a copy to count on.
  @Test func lookalikesOnThisMacDontCount() throws {
    let s = Setup()
    for (n, to) in [
      ("trash.pdf", ".Trash/trash.pdf"), ("cache.pdf", "Library/Caches/x/cache.pdf"), ("tmp.pdf", "Library/Containers/x/Data/tmp/tmp.pdf"), ("chrome.pdf", "Library/Application Support/x/Cache/chrome.pdf"),
      ("module.js", "Code/web/node_modules/x/module.js"), ("swapped.pdf", "Documents/swapped.pdf"),
    ] { try s.both("Work/" + n, to, "contents of it") }
    try s.mac.write("Code/web/package.json")
    try swap(s.mac.home + "/Documents/swapped.pdf", "CONTENTS OF IT")
    // A link leads back to the drive.
    try s.drive.write("Work/linked.pdf"); try s.mac.write("Documents/x")
    try FileManager.default.createSymbolicLink(atPath: s.mac.home + "/Documents/linked.pdf", withDestinationPath: s.drive.home + "/Work/linked.pdf")
    try FileManager.default.createSymbolicLink(atPath: s.mac.home + "/Work", withDestinationPath: s.drive.home + "/Work")
    let r = s.scan()
    #expect(r.safe.count == 0 && r.onlyHere.count == 7, "\(r.safe) \(r.rows.map { ($0.path, $0.claims) })")
  }

  /// Folders on this Mac that can't be opened: a main one could hold anything, but one deep in an app's data mustn't cast doubt on everything.
  @Test func closedFoldersOnThisMac() throws {
    let s = Setup()
    try s.drive.write("a.pdf"); try s.drive.write("DCIM/b.jpg"); try s.mac.write("Documents/c.pdf"); try s.mac.write("Library/x/private/d"); try s.mac.write("Pictures/My Photos.photoslibrary/e")
    chmod(s.mac.home + "/Library/x/private", 0)
    #expect(names(s.scan(), .onlyHere) == ["a.pdf", "b.jpg"])
    // A photo can be in the Photos library, but a document can't.
    chmod(s.mac.home + "/Pictures/My Photos.photoslibrary", 0)
    #expect(names(s.scan(), .onlyHere) == ["a.pdf"] && names(s.scan(), .cantTell) == ["b.jpg"])
    chmod(s.mac.home + "/Documents", 0)
    let r = s.scan(), row = r.rows.first { $0.path.hasSuffix("a.pdf") }
    #expect(row?.verdict == .cantTell && row?.isAboutAccess == true && row?.advice.contains("Full Disk Access") == true, "\(r.rows)")
    #expect(row?.detail == "“Documents” on this Mac can't be opened, so a copy in there wouldn't be found")
  }

  /// On ExFAT a file can change without leaving a trace, so what was compared before says nothing about it now.
  @Test func anEditThatLeavesNoTrace() throws {
    let s = Setup()
    try s.both("a.pdf", "Documents/a.pdf", "version 1")
    #expect(s.scan { $0.filesShowChanges = false }.safe.count == 1)
    // As if nothing had happened: the note about the last comparison fits the file as it is now.
    try swap(s.drive.home + "/a.pdf", "VERSION 2")
    var st = stat(); lstat(s.drive.home + "/a.pdf", &st)
    let store = "mac\0" + s.place.id
    var c = try #require(s.compared.find(s.drive.home + "/a.pdf", on: store))
    c.file = Fingerprint(st)
    s.compared.add(c, s.drive.home + "/a.pdf", on: store)
    #expect(s.scan { $0.filesShowChanges = false }.onlyHere.count == 1)

    // The same goes for a copy on a drive that's away.
    let other = CopyPlace(name: "Other", path: "/nowhere", volume: "OTHER", mount: "/nowhere"), here = s.drive.home
    s.compared.add(c, s.drive.home + "/a.pdf", on: other.id)
    func away(_ shows: Bool) -> Verdict? {
      s.scan { ($0.filesShowChanges, $0.backups, $0.whereIs) = (shows, [other], { $0.name == "Other" ? nil : here }) }.rows.first?.verdict
    }
    #expect(away(true) == nil && away(false) == .cantTell)
  }

  @Test func reposOnADrive() throws {
    let s = Setup()
    for n in ["copied", "alone"] { try s.drive.write(n + "/a.txt"); try s.drive.git(n, "init", "-q", "-b", "main"); try s.drive.git(n, "add", "."); try s.drive.git(n, "commit", "-qm", "one") }
    try s.mac.write("Code/x")
    try FileManager.default.copyItem(atPath: s.drive.home + "/copied", toPath: s.mac.home + "/Code/copied")
    let r = s.scan()
    #expect(names(r) == ["alone"], "\(r.rows.map { ($0.path, $0.detail, $0.claims) })")
  }

  /// A worktree on the drive whose repo is on this Mac. That repo is the only one there is, and not a copy of itself.
  @Test func aRepoIsNotItsOwnCopy() throws {
    let s = Setup()
    try s.mac.write("Code/site/a.txt"); try s.mac.git("Code/site", "init", "-q", "-b", "main"); try s.mac.git("Code/site", "add", "."); try s.mac.git("Code/site", "commit", "-qm", "one")
    try s.mac.git("Code/site", "worktree", "add", "-q", s.drive.home + "/site-two")
    let r = s.scan()
    #expect(r.rows.contains { $0.isRepo && $0.verdict == .onlyHere }, "\(r.rows.map { ($0.path, $0.kind, $0.claims) })")
  }

  /// What the drive's own formats and systems leave on it, a clone, and somebody's old home folder.
  @Test func whatsOnADrive() throws {
    let s = Setup()
    for n in [".Trashes/501/x.pdf", "$RECYCLE.BIN/y.pdf", ".Spotlight-V100/z", "Photos/._a.jpg", "Photos/Thumbs.db", ".VolumeIcon.icns"] { try s.drive.write(n) }
    try s.drive.write("Photos/a.jpg"); try s.drive.write("Library/novel.epub"); try s.drive.write("Applications/tool.dmg")
    try s.drive.write("Old Mac/anna/Library/Preferences/x.plist"); try s.drive.write("Old Mac/anna/Library/Application Support/y.bin"); try s.drive.write("Old Mac/anna/letter.pdf")
    var r = s.scan()
    func impact(_ n: String) -> Impact? { r.rows.first { $0.path.hasSuffix(n) || $0.isFolder && (s.drive.home + "/" + n).hasPrefix($0.path + "/") }?.impact }
    #expect(r.skipped.count == 6 && r.onlyHere.count == 6, "\(r.skipped) \(r.rows.map(\.path))")
    #expect(impact("Photos/a.jpg") == .high && impact("Library/novel.epub") == .high && impact("anna/letter.pdf") == .high && impact("Old Mac/anna/Library/Application Support") == .low, "\(r.rows.map { ($0.path, $0.impact) })")

    // A clone: macOS and its apps aren't anyone's work.
    try s.drive.write("System/Library/x"); try s.drive.write("private/var/x"); try s.drive.write("Users/me/Library/Preferences/x.plist"); try s.drive.write("Users/me/thesis.pdf")
    r = s.scan()
    #expect(impact("Users/me/thesis.pdf") == .high && !r.rows.contains { $0.path.contains("/System") || $0.path.contains("/private/var/x") || $0.path.hasSuffix("tool.dmg") }, "\(r.rows.map(\.path))")
  }

  /// A drive that's away, or was pulled out halfway, looks like one with nothing on it.
  @Test func aDriveThatsAway() throws {
    let s = Setup()
    try s.drive.write("a.pdf"); try s.drive.write("Work/b.pdf")
    let r = s.scan(), row = try #require(r.rows.first { $0.path.hasSuffix("a.pdf") })
    var o = s.options()
    try FileManager.default.removeItem(atPath: s.drive.home + "/a.pdf")
    o.whereIs = { _ in nil }
    for after in [Scanner.recheck(row, in: r, options: o), Scanner.recheck(path: s.drive.home + "/Work", in: r, options: o), Scanner.recheck(r.rows, in: r, options: o)] {
      #expect(after.isAway && after.rows.map(\.id) == r.rows.map(\.id) && after.onlyHere == r.onlyHere && Scanner.outcome(of: row, before: r, after: after) == .away)
    }
    #expect(Scanner.outcome(of: row, before: r, after: Scanner.recheck(row, in: r, options: s.options())) == .gone)
    let lost = Scanner.scan(o)
    #expect(lost.wasStopped && lost.rows.isEmpty && lost.problem == "LaCie was disconnected, so the scan couldn't finish.")
  }

  /// The list of copies is for everything, but a scan only lists what it covered.
  @Test func anotherLookStaysInsideTheScan() throws {
    let s = Setup()
    try s.drive.write("a.pdf"); try s.mac.write("Documents/mine.pdf")
    let r = s.scan(), mac = Scanner.scan({ var o = s.options(); (o.roots, o.drive) = ([s.mac.home], nil); return o }())
    let mine = try #require(mac.rows.first { $0.path.hasSuffix("mine.pdf") })
    #expect(mac.drive == nil && names(Scanner.recheck([mine], in: r, options: s.options())) == ["a.pdf"])
    #expect(names(Scanner.recheck(r.rows, in: mac, options: s.options())) == names(mac))
  }
}
