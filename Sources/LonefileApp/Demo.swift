import ScanCore
import SwiftUI

/// Made-up results for screenshots, shown when LONEFILE_DEMO is set. Real file names never end up in pictures of the app.
enum Demo {
  static let services = [
    ServiceState(source: .git, isOn: true, note: "Checked"), ServiceState(source: .iCloud, isOn: true, note: "Checked"),
    ServiceState(source: .dropbox, isOn: true, note: "Checked"), ServiceState(source: .timeMachine, isOn: false, note: "Not set up"),
    drive("Samsung T7", isAway: false), ServiceState(source: .iCloudPhotos, isOn: true, note: ""),
  ]
  static func drive(_ name: String, isAway: Bool) -> ServiceState {
    var s = ServiceState(source: .drive, isOn: true, note: "")
    (s.name, s.place, s.isAway) = (name, name, isAway)
    return s
  }

  static let drives = [CopyPlace(name: "Samsung T7", path: "/Volumes/Samsung T7", volume: "T7", mount: "/Volumes/Samsung T7")]
  static let places = [
    CopyPlace(name: "iCloud Drive", path: "/demo/iCloud", cloud: .iCloud, showsUploads: true), CopyPlace(name: "Dropbox", path: "/demo/Dropbox", cloud: .dropbox, showsUploads: true),
    CopyPlace(name: "Samsung T7", path: "/demo/T7", mount: "/demo/T7"),
  ]

  /// A second list, about a drive.
  static var driveResult: ScanResult? {
    guard var r = result else { return nil }
    let drive = CopyPlace(name: "LaCie", path: "/Volumes/LaCie", volume: "LaCie", mount: "/Volumes/LaCie")
    (r.roots, r.drive, r.started) = ([drive.path], drive, Date().addingTimeInterval(-3 * 86_400))
    r.rows = r.rows.filter { !$0.isRepo && [.media, .documents].contains($0.category) }.map { row in
      var n = row
      n.path = drive.path + row.path.dropFirst("/Users/sam".count)
      n.id = n.path + row.kind.rawValue
      return n
    }
    return r
  }

  /// Pretends to copy. Nothing is read or written.
  static func copy(_ q: CopyRequest) async -> CopyReport {
    var r = CopyReport()
    try? await Task.sleep(for: .seconds(0.3))
    for row in q.rows where !r.records.contains(where: { $0.row.path == row.path && row.isRepo }) {
      if row.category == .keys, q.place.isCloud, !q.includesKeys { r.keysLeftOut += 1; continue }
      var kept = row
      if row.isRepo { kept.detail = "History with 4 branches and \(max(4, row.count)) uncommitted files" }
      r.records.append(CopyRecord(row: kept, date: Date(), place: q.place, top: Copier.folder + row.path.dropFirst("/Users/sam".count), size: max(row.size, 4_096)))
    }
    return r
  }

  /// What a second look would find: finished copies are gone from the list.
  static func refresh(_ result: ScanResult, _ copies: [CopyRecord]) -> ScanResult {
    var r = result
    r.rows.removeAll { row in copies.contains { !$0.isWaiting && $0.row.path == row.path && $0.row.isRepo == row.isRepo } }
    return r
  }

  /// Pretends that pushing worked.
  static func recheck(_ entry: ListEntry, in result: ScanResult) async -> ScanResult {
    try? await Task.sleep(for: .seconds(0.8))
    var r = result
    for row in entry.rows where row.kind == .unpushedCommits { r.rows.removeAll { $0.id == row.id } }
    return r
  }

  /// Drawings that stand in for the previews.
  static func pictures(_ r: Row) -> [CGImage] {
    func draw(_ w: Double, _ h: Double, _ art: @escaping @Sendable (Pen) -> Void) -> CGImage? {
      let r = ImageRenderer(content: Canvas { @Sendable c, _ in art(Pen(c: c)) }.frame(width: w, height: h))
      r.scale = 3
      return r.cgImage
    }
    if r.category == .documents {
      return [draw(250, 324) { p in
        p.box(0, 0, 250, 324, 0, 0xFFFFFF)
        p.box(28, 26, 110, 11, 3, 0x33474B)
        p.box(28, 48, 84, 5, 2, 0xD5DDDB)
        for (y, w) in [(74.0, 194.0), (86, 182), (98, 190), (110, 116), (134, 194), (146, 176), (158, 188), (170, 90)] { p.box(28, y, w, 5, 2, 0xD5DDDB) }
      }].compactMap { $0 }
    }
    return [
      draw(160, 104) { p in
        p.box(0, 0, 160, 104, 0, 0xCFDDE2)
        p.box(0, 52, 160, 52, 0, 0xA9C1C9)
        p.fill("M0 78L26 62L52 78V104H0ZM44 84L74 64L104 84V104H44ZM98 80L126 60L160 82V104H98Z", 0xE3CFA9)
        p.fill("M14 84h9v11h-9zM66 86h9v11h-9zM120 82h9v13h-9z", 0xFFFFFF, 0.6)
      },
      draw(160, 104) { p in
        p.box(0, 0, 160, 104, 0, 0xDDE3DC)
        p.fill("M0 70Q40 44 84 64Q124 82 160 54V104H0Z", 0xB7C6BB)
        p.box(46, 56, 66, 36, 5, 0xE9C98B)
        p.fill("M53 63h14v12h-14zM72 63h14v12h-14zM91 63h14v12h-14z", 0xFFFFFF, 0.75)
        p.box(0, 91, 160, 4, 0, 0x8FA9A6)
      },
      draw(160, 104) { p in
        p.box(0, 0, 160, 104, 0, 0xE6DCC8)
        p.dot(118, 34, 13, 0xF3E9D2)
        p.box(0, 58, 160, 46, 0, 0x9FB4BC)
        p.fill("M34 74H84L76 86H42ZM58 70V34L82 70Z", 0xFFFFFF, 0.85)
      },
    ].compactMap { $0 }
  }

  static var result: ScanResult? {
    let h = "/Users/sam", now = Date()
    func row(
      _ path: String, _ kind: Item.Kind, _ c: ScanCore.Category, _ impact: Impact, _ detail: String, _ why: String, days: Double,
      count: Int = 1, size: Int64 = 0, copies: Int = 0, command: String? = nil, claims: [Claim]? = nil, verdict: Verdict = .onlyHere
    ) -> [String: Any] {
      let isGit = kind != .file && kind != .blockedFolder
      let list = claims ?? (isGit ? [Claim(.none, .git, detail)] : [])
      var d: [String: Any] = [
        "id": path + kind.rawValue + detail, "kind": kind.rawValue, "path": path.hasPrefix("/../../") ? String(path.dropFirst(6)) : h + path, "verdict": verdict.rawValue, "category": c.rawValue,
        "isFolder": count > 1, "count": count, "size": size, "detail": detail, "impact": impact.rawValue, "why": why, "copies": copies, "order": 1,
        "modified": now.addingTimeInterval(-days * 86_400).ISO8601Format(),
        "claims": list.map { ["kind": $0.kind.rawValue, "source": $0.source.rawValue, "reason": $0.reason] },
      ]
      if let command { d["command"] = command }
      if path.hasPrefix("/Code/") { d["project"] = h + path.split(separator: "/").prefix(2).map { "/" + $0 }.joined() }
      return d
    }
    let ignored = [Claim(.none, .git, "Not tracked by git")]
    let rows = [
      row("/Keys/AuthKey_7F3K.p8", .file, .keys, .high, "Not in any service checked", "If this is an Apple key, it can only be downloaded once", days: 420, size: 4_096),
      row("/Code/invoice-tool", .repoWithoutRemote, .code, .high, "This repo has no remote (148 commits)", "The whole history exists only here", days: 6),
      row("/Code/shop-app", .unpushedCommits, .code, .high, "3 unpushed commits on checkout-redesign", "11 files in it aren't on the remote", days: 1, command: "git -C '/Users/sam/Code/shop-app' push -u 'origin' 'checkout-redesign'"),
      row("/Code/shop-app", .unpushedCommits, .code, .high, "1 unpushed commit on invoice-emails", "4 files in it aren't on the remote", days: 9, command: "git -C '/Users/sam/Code/shop-app' push -u 'origin' 'invoice-emails'"),
      row("/Code/shop-app", .uncommitted, .code, .high, "4 new or changed files, not committed", "Work you haven't committed", days: 0.2, count: 4, size: 24_000, command: "git -C '/Users/sam/Code/shop-app' status"),
      row("/Code/portfolio", .uncommitted, .code, .high, "7 new or changed files, not committed", "Work you haven't committed", days: 2, count: 7, size: 86_000, command: "git -C '/Users/sam/Code/portfolio' status"),
      row("/Pictures/Lisbon 2019", .file, .media, .high, "Not in any service checked", "Photos, video or audio with no other copy", days: 2_300, count: 412, size: 3_400_000_000),
      row("/Documents/Lease 2026.pdf", .file, .documents, .high, "Not in any service checked", "A document with no other copy", days: 95, size: 780_000),
      row("/Documents/Passport scan.pdf", .file, .documents, .high, "Not in any service checked", "A document with no other copy", days: 610, size: 2_400_000),
      row("/Documents/Tax/Return 2025.pdf", .file, .documents, .high, "Not in any service checked", "A document with no other copy", days: 250, size: 1_100_000),
      row("/Documents/Thesis final.docx", .file, .documents, .high, "Not in any service checked", "A document with no other copy", days: 1_900, size: 8_600_000),
      row("/Code/shop-app/.env", .file, .keys, .medium, "Not tracked by git", "This project's secrets. You'd have to collect them again.", days: 12, size: 4_096, copies: 2, claims: ignored),
      row("/../../opt/homebrew/var/mysql", .database, .databases, .medium, "MySQL databases", "3 databases you created. Copying its files isn't enough. You need a dump.", days: 0, size: 214_000_000, command: "mysqldump -u root -p --all-databases > mysql-backup.sql", claims: []),
      row("/.ssh/id_ed25519", .file, .keys, .medium, "Not in any service checked", "You can make a new key, but every server needs updating", days: 800, size: 4_096),
      row("/.zshrc", .file, .other, .medium, "Not in any service checked", "Your settings", days: 40, size: 4_096),
      row("/Library/Application Support", .file, .appData, .low, "Not in any service checked", "Data an app keeps for itself", days: 0, count: 48_211, size: 17_200_000_000),
      row("/Downloads", .file, .other, .low, "Not in any service checked", "Downloaded or sent to you, so you may be able to get it again", days: 1, count: 384, size: 1_800_000_000),
      row("/Library/Containers", .blockedFolder, .other, .medium, "macOS doesn't allow looking here", "macOS doesn't allow looking here", days: 0, count: 214, claims: [Claim(.unknown, .system, "macOS doesn't allow looking here")], verdict: .cantTell),
    ]
    let all: [String: Any] = [
      "roots": [h], "filesSeen": 957_437, "home": h, "started": now.ISO8601Format(), "seconds": 61, "downloadsBlocked": true, "services": [], "rows": rows,
      "safe": ["count": 96_410, "size": 5_100_000_000], "onlyHere": ["count": 49_027, "size": 22_400_000_000], "cantTell": ["count": 214, "size": 0],
      "skipped": ["count": 812_000, "size": 61_000_000_000], "skippedFolders": [["name": "node_modules", "files": 604_112, "size": 21_000_000_000], ["name": "Xcode build output", "files": 98_300, "size": 31_000_000_000], ["name": "Caches", "files": 109_588, "size": 9_000_000_000]], "notDownloaded": 0, "links": 0, "wasStopped": false,
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: all) else { return nil }
    return try? ScanResult.load(data)
  }
}
