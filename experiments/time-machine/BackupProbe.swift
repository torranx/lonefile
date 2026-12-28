import CryptoKit
import Foundation
import ScanCore

/// Added to a copy of the app by run.sh: a terminal can't read a Time Machine backup, but the app can.
/// Scans the throwaway test folder, or the home folder with counts only, and writes down the answers. Changes nothing.
nonisolated enum BackupProbe {
  static let testFolder = "/Users/Shared/Lonefile Test"

  static func runIfAsked() {
    let env = ProcessInfo.processInfo.environment
    guard let out = env["LONEFILE_PROBE"] else { return }
    let text = env["LONEFILE_PROBE_HOME"] == nil ? test() : home()
    try? text.write(toFile: out, atomically: true, encoding: .utf8)
    exit(0)
  }

  private static func about(_ r: ScanResult) -> [String] {
    r.services.filter { $0.source == .timeMachine }.map { "Time Machine: on \($0.isOn), used \($0.asOf != nil), \($0.note)" }
      + [String(format: "%.2f s", r.seconds), "safe \(r.safe.count), only here \(r.onlyHere.count), can't tell \(r.cantTell.count)"]
  }

  private static func home() -> String {
    let r = Scanner.scan(ScanOptions())
    var reasons: [String: Int] = [:]
    for row in r.rows { for c in row.claims where c.source == .timeMachine { reasons["\(row.verdict.rawValue) | \(c.kind.rawValue) | \(row.kind.rawValue) | \(c.reason.prefix { !$0.isNumber })", default: 0] += row.count } }
    return (about(r) + reasons.sorted { $0.key < $1.key }.map { "\($0.value) × \($0.key)" }).joined(separator: "\n") + "\n"
  }

  private static func test() -> String {
    // One place per item, so every file gets its own answer instead of a folder's.
    let fm = FileManager.default
    let top = ((try? fm.contentsOfDirectory(atPath: testFolder)) ?? []).sorted()
    var o: [String] = [], safe: [String] = []
    for name in top {
      let r = Scanner.scan(ScanOptions(roots: [testFolder + "/" + name]))
      if o.isEmpty { o += about(r).prefix(1) }
      o.append("\(name): " + about(r).dropFirst().joined(separator: ", "))
      for row in r.rows {
        let tm = row.claims.first { $0.source == .timeMachine }
        o.append("   \(row.verdict.rawValue)  \(row.path.dropFirst(testFolder.count + 1))\(row.isFolder ? "/ (\(row.count))" : "") [\(row.kind.rawValue)]: \(tm.map { "\($0.kind.rawValue): \($0.reason)" } ?? "no answer")")
      }
      guard r.rows.allSatisfy({ $0.path.hasPrefix(testFolder) }) else { continue }
      var isFolder: ObjCBool = false
      fm.fileExists(atPath: testFolder + "/" + name, isDirectory: &isFolder)
      let files = isFolder.boolValue ? (fm.enumerator(atPath: testFolder + "/" + name)?.compactMap { testFolder + "/" + name + "/" + ($0 as! String) } ?? []) : [testFolder + "/" + name]
      safe += files.filter { f in !r.rows.contains { f == $0.path || f.hasPrefix($0.path + "/") } && !f.contains("/.git/") }
    }
    // What it calls safe has to be in the backup, byte for byte.
    func tool(_ path: String, _ args: [String]) -> Data {
      let p = Process(), pipe = Pipe()
      (p.executableURL, p.arguments, p.standardOutput, p.standardError) = (URL(fileURLWithPath: path), args, pipe, FileHandle.nullDevice)
      try? p.run()
      defer { p.waitUntilExit() }
      return pipe.fileHandleForReading.readDataToEndOfFile()
    }
    func views() -> [Substring] { String(decoding: tool("/sbin/mount", []), as: UTF8.self).split(separator: "\n").filter { $0.contains("/Volumes/.timemachine/") || $0.contains("lonefile-snapshot-") } }
    o.append("LEFT OPEN by the scans: \(views().count)")
    let info = (try? PropertyListSerialization.propertyList(from: tool("/usr/bin/tmutil", ["destinationinfo", "-X"]), format: nil)) as? [String: Any]
    let drive = (info?["Destinations"] as? [[String: Any]])?.lazy.compactMap { $0["MountPoint"] as? String }.first ?? ""
    let before = views(), backup = drive.isEmpty ? "" : String(decoding: tool("/usr/bin/tmutil", ["latestbackup", "-d", drive, "-m"]), as: UTF8.self).trimmingCharacters(in: .newlines)
    defer { for v in views() where !before.contains(v) { if let a = v.range(of: " on /"), let b = v.range(of: " (", options: .backwards) { _ = tool("/usr/sbin/diskutil", ["unmount", String(v[v.index(before: a.upperBound)..<b.lowerBound])]) } } }
    guard backup.hasPrefix("/Volumes/") else { return (o + ["\(safe.count) called safe. No backup connected to compare with"]).joined(separator: "\n") + "\n" }
    var same = 0, wrong: [String] = [], folders = 0, elsewhere = 0, all: Set<SHA256.Digest> = []
    for case let rel as String in fm.enumerator(atPath: backup + "/Data" + testFolder)! { if let d = fm.contents(atPath: backup + "/Data" + testFolder + "/" + rel) { all.insert(SHA256.hash(data: d)) } }
    for f in safe {
      var isFolder: ObjCBool = false
      guard fm.fileExists(atPath: f, isDirectory: &isFolder), !isFolder.boolValue else { folders += 1; continue }
      let a = fm.contents(atPath: f), b = fm.contents(atPath: backup + "/Data" + f)
      if let a, let b, SHA256.hash(data: a) == SHA256.hash(data: b) { same += 1 } else if let a, all.contains(SHA256.hash(data: a)) { elsewhere += 1 } else { wrong.append(String(f.dropFirst(testFolder.count + 1))) }
    }
    o.append("CONTENTS: \(same) called safe and identical in the backup, \(elsewhere) in it at another place, \(wrong.count) called safe but NOT IN IT \(wrong.prefix(20)), \(folders) folders")
    return o.joined(separator: "\n") + "\n"
  }
}
