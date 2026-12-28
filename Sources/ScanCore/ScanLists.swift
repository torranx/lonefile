import CryptoKit
import Foundation

extension ScanResult {
  /// What this list is about. A new scan of the same thing has the same one. Empty for this Mac.
  public var listID: String { Self.listID(folder: roots.count == 1 && roots[0] != home ? roots[0] : nil, drive: drive) }

  /// Drives go by their ID, because two sticks can have the same name, and one can come back under another.
  public static func listID(folder: String?, drive: CopyPlace?) -> String {
    guard let folder else { return "" }
    guard let drive, folder == drive.path || folder.hasPrefix(drive.path + "/") else { return folder }
    return drive.id + "\n" + folder.dropFirst(drive.path.count)
  }
}

/// The latest list for each thing that was scanned. They hold file names, so they stay on this Mac, readable only by this user.
public struct ScanLists: Sendable {
  private let folder: URL
  private var others: URL { folder.appendingPathComponent("lists") }

  public init(folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Lonefile")) { self.folder = folder }

  /// Until 0.9 there was one file for whatever was scanned last. This Mac's list still has that name, so an earlier version finds it.
  private var first: URL { folder.appendingPathComponent("last-scan.json") }
  private func file(_ id: String) -> URL {
    id.isEmpty ? first : others.appendingPathComponent(SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".json")
  }

  public func load() -> [ScanResult] {
    func read(_ f: URL) -> ScanResult? { (try? Data(contentsOf: f)).flatMap { try? ScanResult.load($0) } }
    var all = ((try? FileManager.default.contentsOfDirectory(at: others, includingPropertiesForKeys: nil)) ?? []).compactMap { f in
      read(f).flatMap { file($0.listID).lastPathComponent == f.lastPathComponent ? $0 : nil }
    }
    guard let r = read(first) else { return all }
    if r.listID.isEmpty { return [r] + all }
    // An earlier version left a drive's or folder's list here. It moves to its own file, unless there's a newer one.
    if let i = all.firstIndex(where: { $0.listID == r.listID }) {
      if all[i].started >= r.started { try? FileManager.default.removeItem(at: first); return all }
      all.remove(at: i)
    }
    if (try? save(r)) != nil { try? FileManager.default.removeItem(at: first) }
    return all + [r]
  }

  public func save(_ r: ScanResult) throws {
    let to = file(r.listID), fm = FileManager.default
    for d in [folder, to.deletingLastPathComponent()] { try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
    try Data(try r.json().utf8).write(to: to, options: .atomic)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
  }

  public func delete(_ id: String) throws { try remove(file(id)) }
  public func deleteAll() throws { for f in [first, others] { try remove(f) } }
  private func remove(_ f: URL) throws { if FileManager.default.fileExists(atPath: f.path) { try FileManager.default.removeItem(at: f) } }
}
