import Foundation

extension ScanResult {
  public func json() throws -> String {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    e.dateEncodingStrategy = .iso8601
    return String(decoding: try e.encode(self), as: UTF8.self)
  }

  /// `limit` is rows per group; nil shows all. `showPaths: false` prints totals only.
  public func text(limit: Int? = 20, showPaths: Bool = true) -> String {
    var out: [String] = []
    func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    func items(_ n: Int) -> String { "\(n.formatted()) item\(n == 1 ? "" : "s")" }
    // File names can contain control characters that would rewrite the terminal.
    func clean(_ s: String) -> String {
      String(String.UnicodeScalarView(s.unicodeScalars.map { $0.properties.generalCategory == .control ? "?" : $0 }))
    }
    func short(_ p: String) -> String {
      clean(p == home ? "~" : p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p)
    }

    func when(_ d: Date?) -> String { d.map { ", last changed " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "" }
    let mine = rows.filter { $0.verdict == .onlyHere }
    let unsure = rows.filter { $0.verdict == .cantTell }
    let levels: [(Impact, String, String)] = [
      (.high, "WOULD HURT TO LOSE", "would hurt to lose"), (.medium, "ANNOYING TO REPLACE", "would be annoying to replace"),
    ]

    if isPart { out += ["Only \(roots.map(short).joined(separator: ", ")) was scanned, not the whole \(drive == nil ? "Mac" : "drive")", ""] }
    let place = clean(drive?.name ?? "this Mac")
    if onlyHere.count == 0 {
      out.append("Nothing found that exists only on \(place)")
    } else {
      out.append("Only on \(place):")
      for (impact, _, phrase) in levels { out.append("  \(mine.filter { $0.impact == impact }.count.formatted()) \(phrase)") }
      out.append("  \(items(mine.filter { $0.impact == .low }.reduce(0) { $0 + $1.count })) probably fine to lose")
    }
    if cantTell.count > 0 { out.append("\(items(cantTell.count)) couldn't be checked") }
    out.append("\(items(safe.count)) with a copy elsewhere")
    out += ["", "Services"]
    for s in services { out.append("  \(s.title): \(s.note)") }

    func list(_ group: [Row]) {
      for r in group.prefix(limit ?? .max) {
        let many = r.isFolder && r.count > 1 ? " (\(items(r.count)), \(size(r.size)))" : ""
        out.append("  \(short(r.path))\(r.isFolder ? "/" : "")\(many)")
        let isGit = r.claims.first?.source == .git && !r.detail.hasPrefix("Not tracked")
        out.append("      \(isGit ? clean(r.detail) + ". " : "")\(clean(r.why))\(when(r.modified))")
        if r.copies > 0 { out.append("      Also in \(r.copies) other worktree\(r.copies == 1 ? "" : "s") of this repo") }
      }
      if let limit, group.count > limit { out.append("  … and \(group.count - limit) more. Use --all to see them.") }
    }
    for (impact, title, _) in levels {
      let group = mine.filter { $0.impact == impact }
      if group.isEmpty { continue }
      out += ["", "\(title): \(group.count.formatted())"]
      if showPaths { list(group) }
    }
    for (group, title) in [(mine.filter { $0.impact == .low }, "PROBABLY FINE TO LOSE"), (unsure, "COULDN'T BE CHECKED")] where !group.isEmpty {
      out += ["", "\(title): \(items(group.reduce(0) { $0 + $1.count })), \(size(group.reduce(0) { $0 + $1.size }))"]
      guard showPaths else { continue }
      let sorted = group.sorted { ($0.size, $0.count) > ($1.size, $1.count) }
      for r in sorted.prefix(limit ?? .max) { out.append("  \(short(r.path)): \(items(r.count)), \(size(r.size)). \(clean(r.why))") }
      if let limit, sorted.count > limit { out.append("  … and \(sorted.count - limit) more places. Use --all to see them.") }
    }

    out.append("")
    out.append("Skipped as replaceable: \(skipped.count.formatted()) files, \(size(skipped.size))")
    if showPaths {
      for s in skippedFolders.prefix(limit ?? .max) { out.append("  \(clean(s.name)): \(s.files.formatted()) files, \(size(s.size))") }
    }
    if notDownloaded > 0 { out.append("In the cloud but not downloaded, so not on \(here) to lose: \(items(notDownloaded))") }
    if !downloadsBlocked { out.append("Warning: macOS didn't confirm that cloud downloads were blocked during this scan") }
    out.append(String(format: "Scanned in %.1f seconds. Nothing was changed.", seconds))
    return out.joined(separator: "\n")
  }
}
