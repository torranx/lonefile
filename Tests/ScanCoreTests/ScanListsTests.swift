import Foundation
import Testing
@testable import ScanCore

/// One list for each thing that was scanned.
@Suite struct ScanListsTests {
  private func list(_ roots: [String], drive: CopyPlace? = nil, day: Double = 0) -> ScanResult {
    ScanResult(roots: roots, home: "/Users/sam", started: Date(timeIntervalSince1970: 1_800_000_000 + day * 86_400), seconds: 1, downloadsBlocked: true, services: [], drive: drive)
  }
  private func stick(_ id: String, at mount: String = "/Volumes/NO NAME") -> CopyPlace { CopyPlace(name: "NO NAME", path: mount, volume: id, mount: mount) }

  @Test func eachThingHasItsOwn() throws {
    let s = try Sandbox(), store = ScanLists(folder: URL(fileURLWithPath: s.home + "/app"))
    let mac = list(["/Users/sam", "/Users/Shared"]), folder = list(["/Users/sam/Documents"])
    // Two sticks with one name, and one of them again after it was mounted somewhere else.
    let a = list(["/Volumes/NO NAME"], drive: stick("A")), b = list(["/Volumes/NO NAME"], drive: stick("B")), part = list(["/Volumes/NO NAME/DCIM"], drive: stick("A"))
    let again = list(["/Volumes/NO NAME 1"], drive: stick("A", at: "/Volumes/NO NAME 1"), day: 1)
    #expect(mac.listID.isEmpty && Set([mac, folder, a, b, part].map(\.listID)).count == 5 && again.listID == a.listID)
    for r in [mac, folder, a, b, part, again] { try store.save(r) }
    let all = store.load()
    #expect(all.count == 5 && all.first { $0.listID == a.listID }?.started == again.started)
    let modes = try (FileManager.default.subpathsOfDirectory(atPath: s.home + "/app")).map { try FileManager.default.attributesOfItem(atPath: s.home + "/app/" + $0)[.posixPermissions] as? Int }
    #expect(modes.allSatisfy { $0 == 0o600 || $0 == 0o700 })
    try store.delete(a.listID)
    #expect(Set(store.load().map(\.listID)) == Set([mac, folder, b, part].map(\.listID)))
    try store.deleteAll()
    let left = try FileManager.default.subpathsOfDirectory(atPath: s.home + "/app")
    #expect(store.load().isEmpty && left.isEmpty)
  }

  /// Until 0.9 there was one file for whatever was scanned last.
  @Test func theOldFileMovesOver() throws {
    let s = try Sandbox(), folder = URL(fileURLWithPath: s.home), old = folder.appendingPathComponent("last-scan.json"), store = ScanLists(folder: folder)
    func write(_ r: ScanResult) throws { try Data(r.json().utf8).write(to: old) }
    try write(list(["/Volumes/NO NAME"], drive: stick("A")))
    #expect(store.load().count == 1 && !FileManager.default.fileExists(atPath: old.path) && store.load().count == 1)
    // An earlier version was opened again, and scanned the same stick.
    try write(list(["/Volumes/NO NAME"], drive: stick("A"), day: 2))
    #expect(store.load().map(\.started) == [list([], day: 2).started])
    try write(list(["/Volumes/NO NAME"], drive: stick("A"), day: 1))
    #expect(store.load().map(\.started) == [list([], day: 2).started] && store.load().count == 1)
    // This Mac's own stays where it was. A file that can't be read doesn't take the others with it.
    try write(list(["/Users/sam", "/Users/Shared"]))
    try s.write("lists/broken.json", "{")
    #expect(store.load().count == 2 && FileManager.default.fileExists(atPath: old.path))
  }
}
