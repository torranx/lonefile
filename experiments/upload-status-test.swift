// Does a cloud folder report "not uploaded" until an upload finishes? (U1, U4)
// Usage: upload-status-test <folder> [size in MB, default 5]
// Creates ONE uniquely named file in the folder, polls its status, then deletes that same file.
import Foundation
guard CommandLine.arguments.count > 1 else { print("usage: upload-status-test <folder> [MB]"); exit(2) }
let mb = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2]) ?? 5 : 5
let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("lonefile-upload-test-\(UUID().uuidString).bin")
func key(_ s: String) -> URLResourceKey { URLResourceKey(rawValue: s) }
let kIs = key("NSURLIsUbiquitousItemKey"), kUp = key("NSURLUbiquitousItemIsUploadedKey")
let kUpping = key("NSURLUbiquitousItemIsUploadingKey"), kErr = key("NSURLUbiquitousItemUploadingErrorKey")
func b(_ v: Any?) -> String { (v as? Bool).map { $0 ? "yes" : "no" } ?? "empty" }
var data = Data(count: mb * 1_048_576)
data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
let t0 = Date()
func elapsed() -> TimeInterval { Date().timeIntervalSince(t0) }
do { try data.write(to: file, options: .withoutOverwriting) } catch { print("couldn't create file: error", (error as NSError).code); exit(1) }
var last = "", uploadedAt: Date?, sawCloud = false, sawNotUploaded = false
while elapsed() < 60 {
  let v = (try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [kIs, kUp, kUpping, kErr]).allValues) ?? [:]  // new URL each time: URLs cache answers
  let err = (v[kErr] as? NSError).map { "\($0.domain) \($0.code)" } ?? "none"
  let line = "cloud item: \(b(v[kIs])) | uploaded: \(b(v[kUp])) | uploading: \(b(v[kUpping])) | error: \(err)"
  if line != last { print(String(format: "%6.2fs  ", elapsed()) + line); last = line }
  if (v[kIs] as? Bool) == true { sawCloud = true }
  if (v[kUp] as? Bool) == false { sawNotUploaded = true }
  if (v[kUp] as? Bool) == true { if uploadedAt == nil { uploadedAt = Date() } } else { uploadedAt = nil }
  if let u = uploadedAt, Date().timeIntervalSince(u) > 5 { break }
  if !sawCloud && elapsed() > 10 { break }
  usleep(50_000)
}
if !sawCloud { print("RESULT: no status from this folder") }
else if uploadedAt == nil { print("RESULT: not uploaded within 60s") }
else { print("RESULT: uploaded; reported \"not uploaded\" first: \(sawNotUploaded ? "yes" : "NO")") }
do { try FileManager.default.removeItem(at: file); print("test file deleted") } catch { print("DELETE FAILED: error", (error as NSError).code); exit(1) }
