import Darwin
import Foundation
import Synchronization

public struct CloudRoot: Codable, Sendable {
  public var path: String
  public var source: Source
  /// True only for services that passed experiments/upload-status-test.swift.
  public var trusted: Bool

  public init(path: String, source: Source, trusted: Bool) {
    self.path = path
    self.source = source
    self.trusted = trusted
  }

  /// Services that keep a plain folder in the home folder, and what it's called unless the person chose another.
  private static let plainFolders: [(app: String, source: Source, folders: [String])] = [
    ("MEGAsync.app", .mega, ["MEGA", "MEGAsync"]), ("Sync.app", .syncCom, ["Sync"]), ("Nextcloud.app", .nextcloud, ["Nextcloud"]),
    ("ownCloud.app", .ownCloud, ["ownCloud"]), ("Synology Drive Client.app", .synologyDrive, ["SynologyDrive"]),
    ("Seafile Client.app", .seafile, ["Seafile"]), ("Syncthing.app", .syncthing, ["Sync"]), ("Resilio Sync.app", .resilioSync, ["Resilio Sync"]),
  ]

  static func find(home: String, status: CloudStatusReading, apps: Set<String> = installedApps()) -> [CloudRoot] {
    let fm = FileManager.default
    var roots: [CloudRoot] = []
    let iCloud = home + "/Library/Mobile Documents"
    if fm.fileExists(atPath: iCloud) { roots.append(.init(path: iCloud, source: .iCloud, trusted: true)) }
    for name in ["Desktop", "Documents"] {
      let path = home + "/" + name
      let isSynced = switch status.read(path) { case .item, .doubtful: true; default: false }
      if isSynced {
        // Other services can take over these folders too, and their answers can't be trusted like iCloud's.
        let isICloud = status.isICloud(path)
        roots.append(.init(path: path, source: isICloud ? .iCloud : .otherCloud, trusted: isICloud))
      }
    }
    let storage = home + "/Library/CloudStorage"
    for name in (try? fm.contentsOfDirectory(atPath: storage)) ?? [] where !name.hasPrefix(".") {
      let (source, trusted): (Source, Bool) =
        if name.hasPrefix("Dropbox") { (.dropbox, true) }
        else if name.hasPrefix("GoogleDrive") { (.googleDrive, true) }
        else if name.hasPrefix("OneDrive") { (.oneDrive, false) }
        else { (.otherCloud, false) }
      roots.append(.init(path: storage + "/" + name, source: source, trusted: trusted))
    }
    // The older Dropbox layout doesn't report upload status, so it's never trusted.
    let oldDropbox = home + "/Dropbox"
    let isLink = (try? fm.destinationOfSymbolicLink(atPath: oldDropbox)) != nil
    if fm.fileExists(atPath: oldDropbox), !isLink {
      roots.append(.init(path: oldDropbox, source: .dropbox, trusted: false))
    }
    for (app, source, folders) in plainFolders where apps.contains(app) {
      for path in folders.map({ home + "/" + $0 }) where fm.fileExists(atPath: path) && !roots.contains(where: { $0.path == path }) {
        roots.append(.init(path: path, source: source, trusted: false))
      }
    }
    return roots
  }
}

public enum CloudStatus: Sendable, Equatable {
  case item(uploaded: Bool?)
  case notCloudItem
  case empty
  case failed(Int)
  /// It says uploaded, but that can't be relied on right now.
  case doubtful(String)
}

public protocol CloudStatusReading: Sendable {
  func read(_ path: String) -> CloudStatus
  func isICloud(_ path: String) -> Bool
}

extension CloudStatusReading {
  /// macOS gives iCloud's folders a name, and other services' none (tested with OneDrive and Dropbox on 2026-12-23).
  public func isICloud(_ path: String) -> Bool {
    (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.ubiquitousItemContainerDisplayNameKey]))?.ubiquitousItemContainerDisplayName != nil
  }
}

extension Source {
  /// Why a file in this service's folder can't be called safe, for services that aren't trusted.
  public var whyUnchecked: String {
    self == .oneDrive ? "OneDrive says “uploaded” before the upload has happened, so this can't be checked" : "\(rawValue) isn't supported here yet"
  }
}

/// Asks macOS. Reads attributes only.
public struct SystemCloudStatus: CloudStatusReading {
  private static let isItem = URLResourceKey(rawValue: "NSURLIsUbiquitousItemKey")
  private static let isUploaded = URLResourceKey(rawValue: "NSURLUbiquitousItemIsUploadedKey")

  /// For copies Lonefile just made. Dropbox reports a new item's first upload correctly, but is late with later changes, and silent about changes inside packages.
  var isNewCopy = false

  public init() {}
  init(isNewCopy: Bool) { self.isNewCopy = isNewCopy }

  public func read(_ path: String) -> CloudStatus {
    do {
      // A new URL each time, because URLs cache their answers.
      let v = try URL(fileURLWithPath: path).resourceValues(forKeys: [Self.isItem, Self.isUploaded]).allValues
      let item = v[Self.isItem] as? Bool
      if item == false { return .notCloudItem }
      let uploaded = (item == nil ? nil : v[Self.isUploaded] as? Bool) ?? packageAround(path)
      if item == nil, uploaded == nil { return .empty }
      if uploaded == true, !isNewCopy, let doubt = Self.doubt(path) { return .doubtful(doubt) }
      return .item(uploaded: uploaded)
    } catch { return .failed((error as NSError).code) }
  }

  /// Why "uploaded" can't be relied on for this file right now.
  private static func doubt(_ path: String) -> String? {
    let app: Source? = path.contains("/Library/CloudStorage/Dropbox") ? .dropbox : path.contains("/Library/CloudStorage/GoogleDrive") ? .googleDrive : nil
    if app == nil, path.contains("/Library/CloudStorage/") { return nil }  // Not trusted anyway.
    let name = (app ?? .iCloud).rawValue
    var st = stat()
    guard lstat(path, &st) == 0 else { return "\(name) status couldn't be confirmed" }
    let modified = nanoseconds(st), touched = Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec)
    // iCloud can take 1.5 seconds to notice an edit when 400 change at once (tested 2026-12-23), and it's always running.
    guard app != nil else { return recentDoubt(name, modified: modified, touched: touched, now: Date()) }
    return appDoubt(name, modified: modified, touched: touched, now: Date(), isRunning: SyncApp.isRunning(name))
  }

  /// Either date, because a file can be replaced by one with an old date.
  static func recentDoubt(_ service: String, modified: Int64, touched: Int64, now: Date) -> String? {
    now.timeIntervalSince1970 - Double(max(modified, touched)) / 1e9 < 60 ? "Changed or uploaded in the last minute, so \(service)'s answer may be out of date" : nil
  }

  /// For services that need their own app running. After an edit, Dropbox keeps saying "uploaded" for about half a minute (tested 2026-12-22), and for as long as it isn't running. Google Drive takes up to a second (tested 2026-12-23).
  static func appDoubt(_ service: String, modified: Int64, touched: Int64, now: Date, isRunning: Bool) -> String? {
    if !isRunning { return "\(service) isn't running, so it can't say whether the latest version is uploaded. Open it, then check again" }
    if let doubt = recentDoubt(service, modified: modified, touched: touched, now: now) { return doubt }
    // Both services mark a file once it's uploaded, which touches it after its last change.
    if touched - modified < 2_000_000_000 { return "\(service) hasn't confirmed the latest version" }
    return nil
  }

  /// iCloud Drive and Dropbox upload a package, such as a Pages document, as one item. The files inside have no status of their own.
  private func packageAround(_ path: String) -> Bool? {
    if !isNewCopy, path.contains("/Library/CloudStorage/") { return nil }
    var url = URL(fileURLWithPath: path).deletingLastPathComponent()
    while url.path.count > 1, let v = try? url.resourceValues(forKeys: [.isPackageKey, Self.isUploaded]) {
      if let uploaded = v.allValues[Self.isUploaded] as? Bool { return v.isPackage == true ? uploaded : nil }
      url.deleteLastPathComponent()
    }
    return nil
  }

  /// Why the service hasn't uploaded a file, in macOS's words. nil when there's no problem.
  static func uploadError(_ path: String) -> String? {
    (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.ubiquitousItemUploadingErrorKey]))?.ubiquitousItemUploadingError?.localizedDescription
  }
}

func cloudClaim(_ path: String, in root: CloudRoot, status: CloudStatusReading) -> Claim {
  let s = root.source
  guard root.trusted else { return Claim(.unknown, s, s.whyUnchecked) }
  switch status.read(path) {
  case .item(uploaded: true?): return Claim(.confirmed, s, "Uploaded to \(s.rawValue)")
  case .item(uploaded: false?): return Claim(.none, s, "Waiting to upload to \(s.rawValue)")
  case .item(uploaded: nil), .empty: return Claim(.unknown, s, "\(s.rawValue) gave no upload status")
  case .notCloudItem: return Claim(.none, s, "In the \(s.rawValue) folder, but not synced")
  case .doubtful(let why): return Claim(.unknown, s, why)
  case .failed(let code): return Claim(.unknown, s, "\(s.rawValue) status couldn't be read (error \(code))")
  }
}

/// Whether a service's app is open. Looked up at most once every two seconds, because a scan asks for every file.
enum SyncApp {
  private static let names = ["Dropbox", "Google Drive"]
  private static let last = Mutex<(date: Date, running: Set<String>)?>(nil)

  static func isRunning(_ name: String) -> Bool {
    last.withLock { l in
      if let l, Date().timeIntervalSince(l.date) < 2 { return l.running.contains(name) }
      var ids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64), found: Set<String> = []
      let n = Int(proc_listallpids(&ids, Int32(ids.count * MemoryLayout<pid_t>.size)))
      for id in ids.prefix(max(0, n)) {
        var buffer = [CChar](repeating: 0, count: 64)
        if proc_name(id, &buffer, 64) > 0, let n = names.first(where: { strcmp(buffer, $0) == 0 }) { found.insert(n) }
      }
      l = (Date(), found)
      return found.contains(name)
    }
  }
}

/// The same for a `.git` folder. Some keep part of the history in a folder elsewhere, which being in the cloud says nothing about.
func cloudClaim(forGitFolder path: String, in root: CloudRoot, status: CloudStatusReading) -> Claim {
  var st = stat()
  let hasAll = lstat(path + "/objects", &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && lstat(path + "/objects/info/alternates", &st) != 0 && errno == ENOENT
  let links = packageParts(path)?.contains(where: \.isLink)
  if !hasAll || links == true { return Claim(.unknown, root.source, "Part of its history is in another folder") }
  return cloudClaim(forFolder: path, in: root, status: status)
}

/// One claim for a whole folder, such as a package: confirmed only if every file in it is.
func cloudClaim(forFolder path: String, in root: CloudRoot, status: CloudStatusReading) -> Claim {
  var worst: Claim?
  var failed = false
  let files = FileManager.default.enumerator(
    at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isRegularFileKey],
    errorHandler: { _, _ in failed = true; return true })
  while let url = files?.nextObject() as? URL {
    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
    let c = cloudClaim(url.path, in: root, status: status)
    if c.kind == .none { return c }
    if c.kind == .unknown || worst == nil { worst = c }
  }
  if failed || worst == nil { return Claim(.unknown, root.source, "Some files couldn't be checked") }
  return worst!
}
