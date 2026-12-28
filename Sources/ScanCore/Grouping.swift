import Foundation

/// Rows that belong to one place, shown as a folder.
public struct RowGroup: Identifiable, Sendable {
  public var path: String
  public var isRepo: Bool
  /// In the order they came in, so the first is the worst one.
  public var rows: [Row]
  public var id: String { "folder|" + path }
  public var size: Int64 { rows.reduce(0) { $0 + $1.size } }
}

public enum ListEntry: Identifiable, Sendable {
  case row(Row)
  case folder(RowGroup)

  public var id: String {
    switch self { case .row(let r): r.id; case .folder(let g): g.id }
  }
  public var rows: [Row] {
    switch self { case .row(let r): [r]; case .folder(let g): g.rows }
  }
}

extension Row {
  /// True for rows about a repo's history or uncommitted work, whose path is the repo itself.
  public var isRepo: Bool {
    [.uncommitted, .unpushedCommits, .stashes, .looseCommits, .repoWithoutRemote, .unreadableRepo].contains(kind)
  }

  /// Everything in one repo belongs together. Outside repos, the folder it's in decides.
  var home: String { project ?? (isRepo ? path : parent(of: path)) }
}

private func parent(of path: String) -> String { (path as NSString).deletingLastPathComponent }

extension [Row] {
  /// Gathers rows from the same repo or folder. A folder with only one row joins the folder above it, until it has company.
  /// Rows with nothing in common but the home folder stay on their own. Order is kept: a folder sits where its first row was.
  public func groupedByFolder(home: String) -> [ListEntry] {
    let tops: Set<String> = [home, "/", ""]
    func depth(_ p: String) -> Int { p.utf8.count { $0 == UInt8(ascii: "/") } }
    var folders: [String: [Int]] = [:]
    for (i, r) in enumerated() { folders[r.home, default: []].append(i) }
    for level in stride(from: folders.keys.map(depth).max() ?? 0, to: 0, by: -1) {
      for f in folders.keys.filter({ depth($0) == level && !tops.contains($0) }) where folders[f]?.count == 1 {
        let above = parent(of: f)
        if !tops.contains(above) { folders[above, default: []] += folders.removeValue(forKey: f) ?? [] }
      }
    }
    var entries: [(first: Int, entry: ListEntry)] = []
    for (path, unsorted) in folders {
      let places = unsorted.sorted(), rows = places.map { self[$0] }
      if rows.count == 1 {
        entries.append((places[0], .row(rows[0])))
      } else {
        entries.append((places[0], .folder(RowGroup(path: path, isRepo: rows.contains { $0.home == path && ($0.project != nil || $0.isRepo) }, rows: rows))))
      }
    }
    return entries.sorted { $0.first < $1.first }.map(\.entry)
  }
}
