// When a cloud folder says "uploaded", does the service really have that version? (U4)
// Usage: upload-honesty-test <cloud folder> [seconds to wait for each upload, default 45]
// Makes ONE uniquely named folder, and deletes it at the end. For new and changed files it notes what macOS says every 20 ms.
// The moment it says "uploaded", it removes the contents from this Mac, downloads them again and compares.
import Foundation
setvbuf(stdout, nil, _IONBF, 0)
guard CommandLine.arguments.count > 1 else { print("usage: upload-honesty-test <folder> [seconds]"); exit(2) }
let limit = CommandLine.arguments.count > 2 ? Double(CommandLine.arguments[2]) ?? 45 : 45
let folder = CommandLine.arguments[1] + "/Lonefile test " + UUID().uuidString, fm = FileManager.default
func key(_ s: String) -> URLResourceKey { URLResourceKey(rawValue: s) }
func status(_ p: String) -> Bool? { (try? URL(fileURLWithPath: p).resourceValues(forKeys: [key("NSURLUbiquitousItemIsUploadedKey")]).allValues)?[key("NSURLUbiquitousItemIsUploadedKey")] as? Bool }
func isCloud(_ p: String) -> Bool { ((try? URL(fileURLWithPath: p).resourceValues(forKeys: [key("NSURLIsUbiquitousItemKey")]).allValues)?[key("NSURLIsUbiquitousItemKey")] as? Bool) == true }
func noise(_ n: Int) -> Data { var d = Data(count: n); d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }; return d }
func removed(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 && st.st_flags & UInt32(SF_DATALESS) != 0 }

struct Case: Sendable { var name: String; var watch: String; var content: String; var change: @Sendable (String) throws -> Data }
let lock = NSLock()
func say(_ s: String) { lock.withLock { print(s) } }

/// Watches one change until it's uploaded, then fetches it back.
func follow(_ label: String, watch: String, content: String, expected: Data) {
  let t0 = Date(); var log: [String] = [], last = "?", first: Double?, sawFalse = false
  while Date().timeIntervalSince(t0) < limit {
    let s = status(watch), now = Date().timeIntervalSince(t0), text = s.map { $0 ? "uploaded" : "not uploaded" } ?? (isCloud(watch) ? "no answer" : "not a cloud item")
    if text != last { log.append(String(format: "%.2f s %@", now, text)); last = text }
    if s == false { sawFalse = true }
    if s == true { first = first ?? now; if sawFalse || now > 5 { break } } else { first = nil }
    usleep(20_000)
  }
  var proof = "not uploaded in time"
  if status(watch) == true {
    do {
      try fm.evictUbiquitousItem(at: URL(fileURLWithPath: watch))
      for _ in 0..<100 where !removed(content) { usleep(50_000) }
      if removed(content) {
        let back = fm.contents(atPath: content)
        proof = back == expected ? "downloaded again: SAME" : back == nil ? "couldn't be downloaded again" : "downloaded again: DIFFERENT (\(back!.count) of \(expected.count) bytes)"
      } else { proof = "contents weren't removed" }
    } catch { proof = "couldn't remove it: \((error as NSError).domain) \((error as NSError).code) \((error as NSError).localizedDescription)" }
  }
  say("\(label): \(log.joined(separator: " → ")) | \(proof)")
}

let cases: [Case] = [
  Case(name: "edited in place", watch: "a.txt", content: "a.txt") { p in let h = try FileHandle(forWritingTo: URL(fileURLWithPath: p)); try h.seekToEnd(); try h.write(contentsOf: noise(2000)); try h.close(); return fm.contents(atPath: p)! },
  Case(name: "saved the usual way (replaced)", watch: "b.txt", content: "b.txt") { p in let d = noise(5000); try d.write(to: URL(fileURLWithPath: p), options: .atomic); return d },
  Case(name: "same size, old date kept", watch: "c.txt", content: "c.txt") { p in
    var st = stat(); lstat(p, &st); let d = noise(4000); let h = try FileHandle(forWritingTo: URL(fileURLWithPath: p)); try h.write(contentsOf: d); try h.close()
    var t = [st.st_atimespec, st.st_mtimespec]; utimensat(AT_FDCWD, p, &t, 0); return d },
  Case(name: "10 MB", watch: "d.bin", content: "d.bin") { p in let d = noise(10_000_000); try d.write(to: URL(fileURLWithPath: p), options: .atomic); return d },
  Case(name: "inside a package", watch: "Note.rtfd", content: "Note.rtfd/TXT.rtf") { p in let d = Data("{\\rtf1 \(UUID())}".utf8); try d.write(to: URL(fileURLWithPath: p)); return d },
]
do {
  try fm.createDirectory(atPath: folder + "/Note.rtfd", withIntermediateDirectories: true)
  defer { try? fm.removeItem(atPath: folder); print(fm.fileExists(atPath: folder) ? "TEST FOLDER LEFT BEHIND" : "test folder deleted") }
  for round in ["new file", "changed file"] {
    DispatchQueue.concurrentPerform(iterations: cases.count) { i in
      let c = cases[i], p = folder + "/" + c.content
      do {
        let expected: Data
        if round == "new file" { expected = c.name == "10 MB" ? noise(10_000_000) : c.content.hasSuffix("rtf") ? Data("{\\rtf1 first}".utf8) : noise(4000); try expected.write(to: URL(fileURLWithPath: p)) } else { expected = try c.change(p) }
        follow("\(round), \(c.name)", watch: folder + "/" + c.watch, content: p, expected: expected)
      } catch { say("\(round), \(c.name): error \(error)") }
    }
  }
}
