// U1: can a normal process read iCloud upload status?
// Reads file attributes only. Never opens contents, never triggers downloads, prints counts only.
import Foundation
import Darwin

let policy = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
print("downloads blocked for this process:", policy == 0)

func key(_ s: String) -> URLResourceKey { URLResourceKey(rawValue: s) }
let kIs = key("NSURLIsUbiquitousItemKey"), kUp = key("NSURLUbiquitousItemIsUploadedKey")
let kUpping = key("NSURLUbiquitousItemIsUploadingKey"), kErr = key("NSURLUbiquitousItemUploadingErrorKey")
let kExcl = key("NSURLUbiquitousItemIsExcludedFromSyncKey"), kDown = key("NSURLUbiquitousItemDownloadingStatusKey")
let keys: Set<URLResourceKey> = [kIs, kUp, kUpping, kErr, kExcl, kDown]

let home = FileManager.default.homeDirectoryForCurrentUser
let roots: [(String, URL)] = [
  ("iCloud Drive", home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")),
  ("Desktop", home.appendingPathComponent("Desktop")),
  ("Documents", home.appendingPathComponent("Documents")),
]
let limit = 100_000

for (name, root) in roots {
  var c: [String: Int] = [:]
  func bump(_ k: String) { c[k, default: 0] += 1 }
  let start = Date()
  do { _ = try FileManager.default.contentsOfDirectory(atPath: root.path) }
  catch { let e = error as NSError; print("\n[\(name)] can't list: \(e.domain) \(e.code)"); continue }
  if let r = try? root.resourceValues(forKeys: [kIs]).allValues[kIs] as? Bool { print("\n[\(name)] folder itself is an iCloud item:", r) }
  else { print("\n[\(name)] folder itself: no iCloud answer") }

  let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in bump("walk errors"); return true })
  while let u = en?.nextObject() as? URL {
    var st = stat()
    guard lstat(u.path, &st) == 0 else { bump("lstat failed"); continue }
    guard (st.st_mode & S_IFMT) == S_IFREG else { continue }
    bump("files")
    if c["files"]! > limit { bump("hit limit"); break }
    if st.st_flags & 0x40000000 != 0 { bump("not downloaded (contents not on this Mac)") }
    guard let v = try? u.resourceValues(forKeys: keys).allValues else { bump("status unreadable"); continue }
    guard let isCloud = v[kIs] as? Bool else { bump("no iCloud answer"); continue }
    guard isCloud else { bump("not an iCloud item"); continue }
    bump("iCloud item")
    switch v[kUp] as? Bool { case true?: bump("  uploaded"); case false?: bump("  NOT uploaded"); case nil: bump("  upload status missing") }
    if (v[kUpping] as? Bool) == true { bump("  uploading now") }
    if v[kErr] is NSError { bump("  upload error") }
    if (v[kExcl] as? Bool) == true { bump("  excluded from sync") }
    if let d = v[kDown] as? String { bump("  download status: " + d.replacingOccurrences(of: "NSURLUbiquitousItemDownloadingStatus", with: "")) }
  }
  for k in c.keys.sorted(by: { $0.trimmingCharacters(in: .whitespaces) < $1.trimmingCharacters(in: .whitespaces) }) { print("  \(k): \(c[k]!)") }
  print(String(format: "  took %.1fs", Date().timeIntervalSince(start)))
}
