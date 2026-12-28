import Darwin
import Foundation

/// Folders that are somebody's home: the one on this Mac, and on a scanned drive also those in a clone or an old backup.
/// Many rules depend on where in a home folder something is.
struct Homes: Sendable {
  let all: [String]
  /// The top of the drive that's scanned. nil for a scan of this Mac.
  let drive: String?
  /// The drive has macOS on it, or had.
  let isClone: Bool

  init(home: String, drive: String? = nil) {
    self.drive = drive
    guard let drive else { (all, isClone) = ([home], false); return }
    isClone = isFolder(drive + "/Users") && isFolder(drive + "/Library") && (isFolder(drive + "/System") || isFolder(drive + "/private"))
    all = [home] + (!isClone && isFolder(drive + "/Library/Preferences") ? [drive] : Self.find(on: drive))
  }

  /// Looks three folders deep, and not in folders with very many things in them.
  private static func find(on drive: String) -> [String] {
    var out: [String] = [], level = [drive], left = 2_000
    for _ in 0..<3 {
      var next: [String] = []
      for folder in level {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder), names.count < 500 else { continue }
        for n in names where !n.hasPrefix(".") {
          left -= 1
          if left < 0 { return out }
          let path = folder + "/" + n
          guard isFolder(path) else { continue }
          if isFolder(path + "/Library/Preferences") { out.append(path) } else { next.append(path) }
        }
      }
      level = next
    }
    return out
  }

  /// The home folder that something is in.
  func home(of path: String) -> String? { all.first { path == $0 || path.hasPrefix($0 + "/") } }

  /// The path from the top of the home folder it's in.
  func relative(_ path: String) -> String? { home(of: path).map { String(path.dropFirst($0.count + 1)) } }

  /// For judging what something is. At the top of a drive, folders mean the same as at the top of a home folder. Not "Library", though: there it can be a collection of books.
  func place(_ path: String) -> String {
    if let rel = relative(path) { return rel }
    guard let drive, path.hasPrefix(drive + "/"), case let rel = path.dropFirst(drive.count + 1), !rel.hasPrefix("Library/") else { return path }
    return String(rel)
  }
}

private func isFolder(_ path: String) -> Bool {
  var st = stat()
  return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
}

/// "~/Documents", or "LaCie/Photos" on another drive.
public func shortPath(_ path: String, home: String) -> String {
  if path == home { return "~" }
  if !home.isEmpty, path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
  return path.hasPrefix("/Volumes/") ? String(path.dropFirst(9)) : path
}
