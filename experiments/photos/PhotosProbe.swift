import Foundation
import ScanCore
import SQLite3

/// Added to a copy of the app by run.sh: a terminal can't open the Photos library, but the app can.
/// Asks its database the given questions again and again, and writes down each answer that's different from the last one.
/// Read-only. The questions must only be about totals and the test pictures (LonefileTest-….png), never other photos.
nonisolated enum PhotosProbe {
  static func runIfAsked() {
    let env = ProcessInfo.processInfo.environment
    guard let out = env["LONEFILE_PHOTOS_OUT"], let asked = env["LONEFILE_PHOTOS_SQL"], let text = try? String(contentsOfFile: asked, encoding: .utf8) else { return }
    let seconds = env["LONEFILE_PHOTOS_SECONDS"].flatMap(Double.init) ?? 0
    FileManager.default.createFile(atPath: out, contents: nil)
    guard let log = FileHandle(forWritingAtPath: out) else { exit(1) }
    func say(_ s: String) { log.write(Data(String(format: "%.2f %@\n", Date().timeIntervalSince1970, s).utf8)) }

    let pictures = NSHomeDirectory() + "/Pictures"
    let libraries = ((try? FileManager.default.contentsOfDirectory(atPath: pictures)) ?? []).filter { $0.hasSuffix(".photoslibrary") }
    guard libraries.count == 1 else { say("libraries: \(libraries.count)"); exit(1) }
    var db: OpaquePointer?
    let file = URL(fileURLWithPath: "\(pictures)/\(libraries[0])/database/Photos.sqlite").absoluteString + "?mode=ro&readonly_shm=1"
    guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { say("can't open: \(String(cString: sqlite3_errmsg(db)))"); exit(1) }
    sqlite3_busy_timeout(db, 500)

    func answer(_ sql: String) -> String {
      var q: OpaquePointer?, rows: [String] = []
      defer { sqlite3_finalize(q) }
      guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK, sqlite3_stmt_readonly(q) != 0 else { return "error: \(String(cString: sqlite3_errmsg(db)))" }
      while sqlite3_step(q) == SQLITE_ROW {
        rows.append((0..<sqlite3_column_count(q)).map { "\(String(cString: sqlite3_column_name(q, $0)))=\(sqlite3_column_text(q, $0).map { String(cString: $0) } ?? "null")" }.joined(separator: " "))
      }
      return rows.isEmpty ? "nothing" : rows.joined(separator: " ; ")
    }
    /// "LIST <folder>" and "PLIST <file>", in the library or from "~/". Never prints text values, only whether one is this library.
    let library = "\(pictures)/\(libraries[0])"
    func path(_ p: Substring) -> String { p.hasPrefix("~/") ? NSHomeDirectory() + p.dropFirst() : library + "/" + p }
    func shown(_ v: Any) -> String {
      switch v {
      case let d as Date: "date \(d.ISO8601Format())"
      case let n as NSNumber: "\(n)"
      case let t as String: t == library || URL(string: t)?.path == library ? "THIS LIBRARY" : "text(\(t.count))"
      case let d as [String: Any]: "{" + d.sorted { $0.key < $1.key }.map { "\($0.key): \(shown($0.value))" }.joined(separator: ", ") + "}"
      case let l as [Any]: "[\(l.count)]"
      case let d as Data: "data(\(d.count))"
      default: "?"
      }
    }
    func look(_ q: String) -> String {
      // The app's own answer about this library, without any other row.
      if q == "SCAN" {
        let r = Scanner.scan(ScanOptions(roots: [pictures])), rows = r.rows.filter { $0.path == library }
        let about = rows.flatMap(\.claims).filter { $0.source == .iCloudPhotos }.map { "\($0.kind.rawValue): \($0.reason)" }
        return "\(rows.map(\.verdict.rawValue)), in Pictures: safe \(r.safe.count), only here \(r.onlyHere.count), can't tell \(r.cantTell.count), blocked \(r.rows.filter { $0.kind == .blockedFolder }.count), \(String(format: "%.2f", r.seconds)) s | \(about) | \(rows.map(\.advice)) | start screen: \(Scanner.services().filter { $0.source == .iCloudPhotos }.map { "on \($0.isOn), stuck \($0.isStuck == true), ignored \($0.isIgnored == true)" })"
      }
      let p = path(q.split(separator: " ", maxSplits: 1)[1])
      if q.hasPrefix("PLIST ") {
        guard let d = FileManager.default.contents(atPath: p), let v = try? PropertyListSerialization.propertyList(from: d, format: nil) else { return "no plist" }
        return shown(v)
      }
      guard let names = try? FileManager.default.contentsOfDirectory(atPath: p) else { return "no folder" }
      return names.sorted().prefix(60).map { n in
        let a = try? FileManager.default.attributesOfItem(atPath: p + "/" + n)
        return "\(n) \(a?[.type] as? FileAttributeType == .typeDirectory ? "folder" : "\(a?[.size] ?? "?")") \((a?[.modificationDate] as? Date)?.ISO8601Format() ?? "")"
      }.joined(separator: " ; ")
    }

    let questions = text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    var last = [String](repeating: "", count: questions.count)
    let end = Date().addingTimeInterval(seconds)
    repeat {
      for (i, q) in questions.enumerated() { let a = q == "SCAN" || q.hasPrefix("LIST ") || q.hasPrefix("PLIST ") ? look(q) : answer(q); if a != last[i] { say("[\(i)] \(a)"); last[i] = a } }
      if seconds > 0 { usleep(100_000) }
    } while Date() < end && !FileManager.default.fileExists(atPath: out + ".stop")
    say("end")
    exit(0)
  }
}
