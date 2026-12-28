import Darwin
import Foundation

/// Finds files. Reads names and attributes only, never contents.
struct Walk {
  struct Dir {
    var path: String
    var parent: Int
    var isRepoRoot = false
  }
  struct File {
    var path: String
    var dir: Int
    var repo: Int  // -1 when not in a repo
    var cloud: Int  // -1 when not in a cloud folder
    var size: Int64
    var modified: Date
    /// Exact size and time of the last change, to recognise a version that was copied.
    var length: Int64 = 0
    var stamp: Int64 = 0
    var isPackage = false
    var database: Database?
    var isPhotosLibrary: Bool { isPackage && path.lowercased().hasSuffix(".photoslibrary") }
  }
  /// Recorded in `blocked` for a disk that's open inside a scanned folder.
  static let otherDisk = EXDEV
  struct Tally: Codable, Sendable {
    var files = 0
    var bytes: Int64 = 0
    mutating func add(_ size: Int64) {
      files += 1
      bytes += size
    }
  }

  var dirs: [Dir] = []
  var files: [File] = []
  var repoRoots: [String] = []
  var blocked: [(path: String, code: Int32)] = []
  var skipped = Tally()
  var skippedFolders: [String: Tally] = [:]
  var notDownloaded = Tally()
  var links = 0
  var stopped = false
  var filesSeen = 0
}

private let datalessFlag: UInt32 = 0x4000_0000  // SF_DATALESS

func isDataless(_ st: stat) -> Bool { st.st_flags & datalessFlag != 0 }

/// Stops this process from ever causing a cloud file to download. Also keeps the "last opened" dates of files as they are.
func forbidCloudDownloads() -> Bool {
  setiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_PROCESS, IOPOL_ATIME_UPDATES_OFF)
  return setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0
}

func walk(
  roots: [String], classifier: Classifier, cloudRoots: [CloudRoot], rootsAreItems: Bool = false, progress: (Int) -> Void = { _ in },
  shouldStop: () -> Bool = { false }
) -> Walk {
  var out = Walk()
  var seen = 0, steps = 0
  var argv: [UnsafeMutablePointer<CChar>?] = roots.map { strdup($0) } + [nil]
  defer { argv.forEach { free($0) } }
  guard let tree = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
    out.blocked.append((roots.first ?? "", errno))
    return out
  }
  defer { fts_close(tree) }

  var disk: dev_t?
  var dirStack: [Int] = []
  var repoStack: [(path: String, index: Int)] = []
  var cloudStack: [(path: String, index: Int)] = []
  var skipping: String?  // inside a replaceable folder
  var package: (path: String, size: Int64, modified: Date, length: Int64, stamp: Int64, database: Database?)?

  /// Each place starts clean, but may itself sit inside a cloud folder or a repo.
  func enter(_ root: String) {
    (dirStack, repoStack, cloudStack) = ([], [], [])
    if let i = cloudRoots.firstIndex(where: { root.hasPrefix($0.path + "/") }) { cloudStack.append(("", i)) }
    // Not everywhere: Homebrew's folder is a repo too, and it ignores the databases inside it.
    guard classifier.relativeToHome(root) != nil || classifier.homes.drive != nil else { return }
    var above = (root as NSString).deletingLastPathComponent
    while above.count > 1 {
      var st = stat()
      if lstat(above + "/.git", &st) == 0 {
        // Several places can be in one repo, which only needs reading once.
        let known = out.repoRoots.firstIndex(of: above)
        repoStack.append(("", known ?? out.repoRoots.count))
        if known == nil { out.repoRoots.append(above) }
        return
      }
      above = (above as NSString).deletingLastPathComponent
    }
  }

  func addParent(of path: String) {
    dirStack.append(out.dirs.count)
    out.dirs.append(.init(path: (path as NSString).deletingLastPathComponent, parent: -1))
  }

  while let entry = fts_read(tree) {
    steps += 1
    if steps % 1_000 == 0, shouldStop() {
      out.stopped = true
      return out
    }
    let e = entry.pointee
    let path = String(cString: e.fts_path)
    let info = Int32(e.fts_info)
    let isRoot = e.fts_level == 0
    if isRoot, info == FTS_D || info == FTS_F {
      disk = e.fts_statp?.pointee.st_dev
      enter(path)
    }

    switch info {
    case FTS_D:
      if skipping != nil || package != nil { continue }
      let name = (path as NSString).lastPathComponent
      if name == ".git" {
        fts_set(tree, entry, FTS_SKIP)
        continue
      }
      if let st = e.fts_statp?.pointee, let disk, st.st_dev != disk {
        // Another computer's files aren't on this Mac to lose, and neither are those on an iPhone that Xcode is connected to. Anything else could be, and it wasn't looked at.
        if !isXcodeDevices(path), network(path).map({ !$0.isNetwork || $0.mayBeThisMac }) ?? true { out.blocked.append((path, Walk.otherDisk)) }
        fts_set(tree, entry, FTS_SKIP)
        continue
      }
      if let st = e.fts_statp?.pointee, isDataless(st) {
        out.notDownloaded.add(0)
        fts_set(tree, entry, FTS_SKIP)
        continue
      }
      if !isRoot, classifier.isReplaceableFolder(path) {
        skipping = path
        continue
      }
      if let i = cloudRoots.firstIndex(where: { $0.path == path }) { cloudStack.append((path, i)) }
      // In a cloud folder every file has its own upload status, so packages are opened up there.
      if !isRoot || rootsAreItems, cloudStack.isEmpty, classifier.isPackage(name) {
        package = (path, 0, .distantPast, 0, 0, nil)
        continue
      }
      if cloudStack.isEmpty, let db = classifier.database(at: path) {
        package = (path, 0, .distantPast, 0, 0, db)
        continue
      }
      if isRoot, rootsAreItems { addParent(of: path) }  // so it can still be shown as one row
      var dir = Walk.Dir(path: path, parent: dirStack.last ?? -1)
      var st = stat()
      if lstat(path + "/.git", &st) == 0 {
        dir.isRepoRoot = true
        repoStack.append((path, out.repoRoots.count))
        out.repoRoots.append(path)
      }
      dirStack.append(out.dirs.count)
      out.dirs.append(dir)

    case FTS_DP:
      if skipping == path {
        skipping = nil
      } else if let p = package, p.path == path {
        package = nil
        // Nothing was in it, not even a link. macOS makes some of these for itself. Looks again, so that one that can't be read stays listed.
        if p.modified == .distantPast, p.database == nil, packageParts(path)?.isEmpty == true { continue }
        if dirStack.isEmpty { addParent(of: path) }
        out.files.append(
          .init(
            path: path, dir: dirStack.last ?? 0, repo: repoStack.last?.index ?? -1, cloud: -1, size: p.size,
            modified: p.modified, length: p.length, stamp: p.stamp, isPackage: true, database: p.database))
      } else if skipping == nil, package == nil, let d = dirStack.last, out.dirs[d].path == path {
        dirStack.removeLast()
        if repoStack.last?.path == path { repoStack.removeLast() }
        if cloudStack.last?.path == path { cloudStack.removeLast() }
      }

    case FTS_F:
      seen += 1
      out.filesSeen = seen
      if seen % 5_000 == 0 { progress(seen) }
      guard let st = e.fts_statp?.pointee else { continue }
      let size = Int64(st.st_blocks) * 512
      if isDataless(st) {
        out.notDownloaded.add(st.st_size)
        continue
      }
      if let s = skipping {
        out.skipped.add(size)
        out.skippedFolders[(s as NSString).lastPathComponent, default: .init()].add(size)
        continue
      }
      if dirStack.isEmpty, package == nil { addParent(of: path) }  // the scan was given a single file
      let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
      if let p = package {
        package = (p.path, p.size + size, max(p.modified, modified), p.length + st.st_size, max(p.stamp, nanoseconds(st)), p.database)
        continue
      }
      let name = (path as NSString).lastPathComponent
      if name == ".git" { continue }  // worktree or submodule pointer
      if classifier.isReplaceableFile(path) {
        out.skipped.add(size)
        continue
      }
      out.files.append(
        .init(
          path: path, dir: dirStack.last ?? 0, repo: repoStack.last?.index ?? -1, cloud: cloudStack.last?.index ?? -1,
          size: size, modified: modified, length: st.st_size, stamp: nanoseconds(st)))

    case FTS_DNR, FTS_ERR, FTS_NS:
      if skipping == nil { out.blocked.append((path, e.fts_errno)) }
      // An unreadable folder gets no FTS_DP, so undo what FTS_D recorded for it.
      if info == FTS_DNR {
        if skipping == path { skipping = nil }
        if package?.path == path { package = nil }
        if let d = dirStack.last, out.dirs[d].path == path {
          dirStack.removeLast()
          if repoStack.last?.path == path { repoStack.removeLast() }
          if cloudStack.last?.path == path { cloudStack.removeLast() }
        }
      }

    case FTS_SL, FTS_SLNONE:
      if skipping == nil, package == nil { out.links += 1 }

    default: break
    }
  }
  // It's 0 at a normal end. Otherwise the list stops halfway, and that has to show.
  let code = errno
  if code != 0 { out.blocked.append((roots.first ?? "", code)) }
  return out
}

/// Something inside a package or database folder.
struct PackagePart {
  /// From the top of the package, starting with "/".
  var sub: String
  var st: stat
  var isLink: Bool
  var isFolder = false
  /// Finder's own notes. Many tools leave them out.
  var isExtra: Bool { sub.hasSuffix("/.DS_Store") || sub.hasSuffix("/.localized") }
}

/// Everything in a package or database folder. nil if some of it can't be seen or isn't downloaded, because then it would look smaller than it is.
func packageParts(_ folder: String, withFolders: Bool = false) -> [PackagePart]? {
  var argv: [UnsafeMutablePointer<CChar>?] = [strdup(folder), nil], out: [PackagePart] = [], disk: dev_t?
  defer { argv.forEach { free($0) } }
  guard let tree = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
  defer { fts_close(tree) }
  while let entry = fts_read(tree) {
    let info = Int32(entry.pointee.fts_info)
    if [FTS_DNR, FTS_ERR, FTS_NS].contains(info) { return nil }
    guard let st = entry.pointee.fts_statp?.pointee else { return nil }
    if info == FTS_D, st.st_dev != disk ?? st.st_dev || isDataless(st) { return nil }
    disk = disk ?? st.st_dev
    guard [FTS_F, FTS_SL, FTS_SLNONE].contains(info) || withFolders && info == FTS_D && entry.pointee.fts_level > 0 else { continue }
    if isDataless(st) { return nil }
    out.append(PackagePart(sub: String(String(cString: entry.pointee.fts_path).dropFirst(folder.count)), st: st, isLink: info == FTS_SL || info == FTS_SLNONE, isFolder: info == FTS_D))
  }
  return errno == 0 ? out : nil
}
