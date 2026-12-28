import Foundation

/// What happens if this is lost.
public enum Impact: Int, Codable, Sendable, CaseIterable, Comparable {
  case low = 1  // a tool made it, or you can get it again
  case medium = 2  // you'd have to redo or re-request it
  case high = 3  // it can't be recreated
  public static func < (a: Impact, b: Impact) -> Bool { a.rawValue < b.rawValue }
}

struct Assessment: Equatable {
  var impact: Impact
  var why: String
  /// Order within one impact level, 0 to 1. Dates adjust it later.
  var strength = 0.5
  var agesWell = false  // true when an old one matters as much as a new one
}

/// Where a file sits in relation to git.
enum RepoContext { case outside, ignored, new, changed }

/// Judges from names, places, dates and git. Doesn't open files.
struct ImpactRules: Sendable {
  let homes: Homes

  init(_ homes: Homes) { self.homes = homes }
  init(home: String) { self.init(Homes(home: home)) }

  /// Subfolders of a tool's own folder that people fill in by hand.
  private static let handMade: Set<String> = [
    "skills", "agents", "commands", "prompts", "workflows", "hooks", "rules", "memory", "snippets", "templates", "themes",
  ]
  private static let settingsExtensions: Set<String> = ["toml", "json", "yaml", "yml", "md", "sh", "zsh", "conf", "lua", "vim"]
  private static let toolState: Set<String> = [
    "tmp", "temp", "cache", "caches", "Cache", "Caches", "logs", "log", "sessions", "jobs", "daemon", "plugins",
    "extensions", "file-history", "shell-snapshots", "telemetry", "versions", "backups",
  ]
  /// Places in ~/Library that hold things a person made.
  private static let personalLibrary: [(String, String)] = [
    ("Application Support/MobileSync/Backup", "An iPhone or iPad backup"), ("Messages", "Your message history"),
    ("Mail", "Mail stored on this Mac"), ("Group Containers/group.com.apple.notes", "Your notes"),
    ("Group Containers/group.com.apple.VoiceMemos.shared", "Your voice memos"),
    ("Application Support/com.apple.voicememos", "Your voice memos"),
    ("Application Support/AddressBook", "Your contacts"), ("Calendars", "Your calendars"),
    ("Developer/Xcode/Archives", "Builds you archived, needed to read crash reports"),
  ]
  private static let signingKeys: Set<String> = ["p8", "p12", "pfx", "jks", "keystore"]
  private static let testWords: Set<String> = ["test", "tests", "__tests__", "fixtures", "fixture", "example", "examples", "testdata", "spec"]

  func assess(path: String, category: Category, size: Int64, repo: RepoContext) -> Assessment {
    let name = (path as NSString).lastPathComponent
    let ext = (name as NSString).pathExtension.lowercased()
    let rel = homes.place(path)
    let parts = rel.split(separator: "/").map(String.init)
    let folders = parts.dropLast()

    if name == "debug.keystore" { return .init(impact: .low, why: "Android recreates this by itself") }
    if folders.contains("site-packages") || folders.contains("node_modules") || ["cacert.pem", "ca-bundle.pem"].contains(name) {
      return .init(impact: .low, why: "Part of an installed package")
    }
    if path.hasPrefix("/opt/homebrew/var/") || path.hasPrefix("/usr/local/var/"), category != .databases {
      return .init(impact: .low, why: "Files Homebrew keeps for itself")
    }
    if path.hasPrefix("/Users/Shared/"), ![.documents, .media, .databases, .keys].contains(category) {
      return .init(impact: .low, why: "Left in the shared folder, usually by an app")
    }
    if let known = personal(parts) { return known }
    if let tool = toolFolder(parts, ext: ext) {
      // Signing keys are often kept in a hidden folder, and they can't be made again.
      if tool.impact == .low, Self.signingKeys.contains(ext), !folders.contains(where: Self.toolState.contains) { return key(name, ext, folders: Set(folders), rel: rel) }
      return tool
    }
    if category == .keys { return key(name, ext, folders: Set(folders), rel: rel) }

    switch repo {
    case .ignored:
      if category == .databases { return .init(impact: .medium, why: "A local database that git is told to ignore", strength: 0.4) }
      return .init(impact: .low, why: "Git is told to ignore this, so it's probably generated")
    case .new, .changed: return .init(impact: .medium, why: "Not committed yet")
    case .outside: break
    }

    let fromWeb = getxattr(path, "com.apple.metadata:kMDItemWhereFroms", nil, 0, 0, XATTR_NOFOLLOW) > 0
    if parts.first == "Downloads" || fromWeb {
      return .init(impact: .low, why: "Downloaded or sent to you, so you may be able to get it again")
    }
    switch category {
    case .documents where ["md", "txt", "csv"].contains(ext) && !["Documents", "Desktop"].contains(parts.first ?? ""):
      return .init(impact: .medium, why: "A loose text file", strength: 0.5)
    case .documents: return .init(impact: .high, why: "A document with no other copy", strength: 0.5)
    case .media: return .init(impact: .high, why: "Photos, video or audio with no other copy", strength: 0.5)
    case .databases: return .init(impact: .medium, why: "A database with no other copy", strength: 0.6)
    case .code: return .init(impact: .medium, why: "Code that isn't in a git repo", strength: 0.6)
    default: return .init(impact: .medium, why: "A file type this app doesn't recognise", strength: 0.2)
    }
  }

  func assess(database db: Database) -> Assessment {
    let advice = "Copying its files isn't enough. You need a dump."
    switch db.own {
    case 0? where db.engine != "PostgreSQL": return .init(impact: .low, why: "Only the databases it came with")
    case 0?: return .init(impact: .medium, why: "Only the default database, which may still hold your data. \(advice)", strength: 0.9)
    case let n?: return .init(impact: .medium, why: "\(n) database\(n == 1 ? "" : "s") you created. \(advice)", strength: 1)
    case nil: return .init(impact: .medium, why: advice, strength: 1)
    }
  }

  func assess(finding: Item, git: RepoFinding, now: Date) -> Assessment {
    let parts = homes.place(finding.path).split(separator: "/").map(String.init)
    // Deeper in a hidden folder it's usually a plugin. Right at the top it can be someone's own settings, such as ~/.dotfiles or ~/.config.
    if parts.count > 1, toolFolder(parts + ["x"], ext: "")?.impact == .low { return .init(impact: .low, why: "A repo a tool downloaded") }
    let old = finding.modified.map { now.timeIntervalSince($0) > 365 * 86_400 } ?? false
    switch finding.kind {
    case .unpushedCommits:
      guard let n = git.newFiles else { return .init(impact: .high, why: "Work that was never pushed", strength: 0.8) }
      if n == 0 { return .init(impact: .low, why: "Looks already merged: every file in it is on the remote") }
      return .init(impact: old ? .medium : .high, why: "\(n) file\(n == 1 ? "" : "s") in it \(n == 1 ? "isn't" : "aren't") on the remote", strength: 0.8)
    case .repoWithoutRemote: return .init(impact: .high, why: "The whole history exists only here", strength: 0.9)
    case .stashes: return .init(impact: .medium, why: "Unfinished work you set aside", strength: 0.7)
    case .looseCommits:
      if git.isCurrent { return .init(impact: old ? .medium : .high, why: "The commits you're working on aren't on any branch", strength: 0.8) }
      return .init(impact: .low, why: "Usually left over from amending or rebasing")
    case .uncommitted:
      return .init(impact: git.isSideFolder || old ? .medium : .high, why: "Work you haven't committed", strength: 0.7)
    default: return .init(impact: .medium, why: finding.detail)
    }
  }

  // MARK: Pieces

  private func personal(_ parts: [String]) -> Assessment? {
    guard parts.first == "Library", parts.count > 1 else { return nil }
    let rest = parts.dropFirst().joined(separator: "/")
    for (place, what) in Self.personalLibrary where rest == place || rest.hasPrefix(place + "/") {
      return .init(impact: .high, why: what, strength: 0.6)
    }
    return nil
  }

  private func toolFolder(_ parts: [String], ext: String) -> Assessment? {
    guard let first = parts.first, parts.count > 1 else {
      return parts.first?.hasPrefix(".") == true ? .init(impact: .medium, why: "Your settings", strength: 0.3) : nil
    }
    if first == "Library" {
      if parts[1] == "Mobile Documents" || parts[1] == "CloudStorage" { return nil }
      if parts[1] == "Fonts" { return .init(impact: .medium, why: "Fonts you installed", strength: 0.2) }
      return .init(impact: .low, why: "Data an app keeps for itself")
    }
    // Real credentials live in these, so the key rules decide.
    guard first.hasPrefix("."), ![".ssh", ".gnupg", ".aws", ".kube", ".docker"].contains(first) else { return nil }
    let inside = parts.dropFirst().dropLast()
    if !inside.contains(where: Self.toolState.contains) {
      if first == ".config" || inside.contains(where: Self.handMade.contains) {
        return .init(impact: .medium, why: "Settings you may have written", strength: 0.3)
      }
      if parts.count == 2, Self.settingsExtensions.contains(ext) { return .init(impact: .medium, why: "Your settings", strength: 0.3) }
    }
    return .init(impact: .low, why: "Made by a tool for its own use")
  }

  private func key(_ name: String, _ ext: String, folders: Set<String>, rel: String) -> Assessment {
    if !folders.isDisjoint(with: Self.testWords) { return .init(impact: .low, why: "Looks like a test file") }
    if name.hasPrefix(".env") {
      return name.contains("prod")
        ? .init(impact: .high, why: "Production secrets", strength: 0.9, agesWell: true)
        : .init(impact: .medium, why: "This project's secrets. You'd have to collect them again.", strength: 0.9)
    }
    switch ext {
    case "keystore", "jks": return .init(impact: .high, why: "Signs an Android app. Without it you may not be able to update the app.", strength: 1, agesWell: true)
    case "p8": return .init(impact: .high, why: "If this is an Apple key, it can only be downloaded once", strength: 1, agesWell: true)
    case "p12", "pfx": return .init(impact: .high, why: "A certificate with its private key", strength: 0.95, agesWell: true)
    case "mobileprovision": return .init(impact: .low, why: "You can download this from Apple again")
    default: break
    }
    if rel.hasPrefix(".gnupg/") { return .init(impact: .high, why: "Without it, anything encrypted to you can't be opened", strength: 1, agesWell: true) }
    if rel.hasPrefix(".ssh/") { return .init(impact: .medium, why: "You can make a new key, but every server needs updating", strength: 0.8, agesWell: true) }
    return .init(impact: .medium, why: "A key or password file. You'd have to get a new one.", strength: 0.7, agesWell: true)
  }
}
