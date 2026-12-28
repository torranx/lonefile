import Foundation
import Synchronization

/// Counts only, so showing progress never reveals a file name.
public enum ScanProgress: Sendable, Equatable {
  case finding(files: Int)
  case repos(done: Int, of: Int)
  case checking(files: Int)
  /// Looking through a backup drive, then comparing what was found there.
  case looking(files: Int, place: String)
  case comparing(bytes: Int64, of: Int64, place: String)
}

public struct ScanOptions: Sendable {
  public var roots: [String]
  public var home: String
  public var cloudStatus: any CloudStatusReading = SystemCloudStatus()
  /// Set in tests. Otherwise found on this Mac.
  public var cloudRoots: [CloudRoot]?
  public var backupTools: [ServiceState]?
  var timeMachine: TimeMachine?
  var backblaze: Backblaze?
  /// Copies Lonefile made earlier. They count as copies while the files are unchanged.
  public var copies: [CopyRecord] = []
  var whereIs: @Sendable (CopyPlace) -> String? = { $0.current }
  /// Backup drives and folders the person added, to look for files that nothing else has.
  public var backups: [CopyPlace] = []
  public var compared = Comparisons()
  /// Backup tools the person said not to count on.
  public var ignored: Set<Source> = []
  /// Set right after a scan: uses what's known about the backup drives and doesn't look through them again.
  var isQuick = false
  /// With that: what the scan found, for files the drives aren't asked about again.
  var earlier: [Row] = []
  /// The drive that's scanned. Found by itself for a new scan, and set for another look at something in it.
  public var drive: CopyPlace?
  /// Set in tests. Otherwise it depends on how a drive is formatted: the one with the copies, and the one that's scanned.
  var showsChanges: Bool?
  var filesShowChanges: Bool?
  /// Only while testing, where a disk image or a folder stands in for a drive.
  public var allowsDiskImages = false
  var trustsPlaces = false
  /// Can be called from any thread.
  public var progress: (@Sendable (ScanProgress) -> Void)?
  /// Set when re-checking one item, so a folder that was one row stays one row.
  var rootsAreItems = false
  /// Return true to give up. The result then has `wasStopped` set and nothing else worth showing.
  public var shouldStop: (@Sendable () -> Bool)?

  public init(roots: [String]? = nil, home: String = NSHomeDirectory()) {
    self.roots = roots ?? Scanner.defaultPlaces(home: home)
    self.home = home
  }
}

public struct Row: Codable, Sendable, Identifiable {
  /// Stays the same between scans, so a dismissed row stays dismissed.
  public var id: String
  public var kind: Item.Kind
  public var path: String
  public var verdict: Verdict
  public var category: Category
  public var isFolder: Bool
  public var count: Int
  public var size: Int64
  public var modified: Date?
  /// Why it isn't safe.
  public var detail: String
  public var claims: [Claim]
  public var impact: Impact
  /// What losing it would mean.
  public var why: String
  /// Other copies on this Mac, such as the same file in several worktrees.
  public var copies = 0
  /// Where those are.
  public var others: [String]?
  /// A command that would help. Shown for copying, never run.
  public var command: String?
  /// The git repo it's in.
  public var project: String?
  var order = 0.0
}

public struct Total: Codable, Sendable, Equatable {
  public var count = 0
  public var size: Int64 = 0
}

public struct ScanResult: Codable, Sendable {
  public struct Skipped: Codable, Sendable {
    public var name: String
    public var files: Int
    public var size: Int64
  }
  public var roots: [String]
  public var home: String
  public var started: Date
  public var seconds: Double
  public var downloadsBlocked: Bool
  public var services: [ServiceState]
  public var safe = Total()
  public var onlyHere = Total()
  public var cantTell = Total()
  public var rows: [Row] = []
  public var skipped = Total()
  public var skippedFolders: [Skipped] = []
  public var notDownloaded = 0
  public var links = 0
  public var filesSeen = 0
  public var wasStopped = false
  /// Set when this is about another drive and not this Mac.
  public var drive: CopyPlace?
  /// Why the scan couldn't finish.
  public var problem: String?
  /// What the last look at one item found.
  struct Look: Codable, Sendable {
    var rows: Set<Row.ID>
    /// Files without a copy that have no row, because their repo's row speaks for them.
    var spokenFor: Int
    /// The scanned drive isn't connected, so nothing was looked at.
    var isAway: Bool?
  }
  var look: Look?
}

public enum Scanner {
  public static func scan(_ options: ScanOptions) -> ScanResult {
    var none: [Row.ID: [SourceFile]]?, r = scan(options, files: &none)
    r.look = nil
    return r
  }

  /// With `lists` set, also says which files each row stands for.
  static func scan(_ given: ScanOptions, files lists: inout [Row.ID: [SourceFile]]?) -> ScanResult {
    let started = Date()
    let blockedDownloads = forbidCloudDownloads()
    let roots = given.roots.map(canonical), home = canonical(given.home), options = withDrive(given, roots, home)
    let homes = Homes(home: home, drive: options.drive?.path), classifier = Classifier(homes)
    let clouds = options.cloudRoots ?? CloudRoot.find(home: home, status: options.cloudStatus)
    let tools = marked(options.backupTools ?? detectBackupTools(), options), countsPhotos = !options.ignored.contains(.iCloudPhotos)
    let timeMachine = options.timeMachine ?? (options.backupTools == nil ? TimeMachine.find(home: home) : nil)
    defer { timeMachine?.close() }
    let backblaze = options.backblaze ?? (options.backupTools == nil ? Backblaze.find() : nil), countsBackblaze = !options.ignored.contains(.backblaze)
    let git = Git.find()

    let report = options.progress ?? { _ in }
    let stop = options.shouldStop ?? { false }
    report(.finding(files: 0))
    let found = walk(roots: roots, classifier: classifier, cloudRoots: clouds, rootsAreItems: options.rootsAreItems, progress: { report(.finding(files: $0)) }, shouldStop: stop)

    // Repos, a few at a time.
    var repos = found.repoRoots.map { Repo.unread($0, "Git isn't installed, so this repo couldn't be checked") }
    if let git {
      let done = Mutex<[Int: Repo]>([:])
      let limit = DispatchSemaphore(value: 6)
      DispatchQueue.concurrentPerform(iterations: repos.count) { i in
        limit.wait()
        defer { limit.signal() }
        if stop() { return }
        let r = git.inspect(found.repoRoots[i])
        let n = done.withLock { $0[i] = r; return $0.count }
        report(.repos(done: n, of: found.repoRoots.count))
      }
      done.withLock { d in for (i, r) in d { repos[i] = r } }
    }

    // A backup tool we can't read could hold a copy of anything.
    let doubts = tools.filter { $0.isOn && $0.isIgnored != true }.map { Claim(.unknown, $0.source, $0.note) }

    report(.checking(files: found.files.count))

    // Files, in parallel slices.
    let slice = 2_000
    let slices = (found.files.count + slice - 1) / slice
    let judged = Mutex<[Int: [[Claim]]]>([:])
    let copies = CopyIndex(options.copies, for: found.files, options: options, clouds: clouds, roots: roots, home: home, report: report, stop: stop)
    for i in repos.indices { if let head = repos[i].head { repos[i].historyCopy = copies.claim(tips: [head]) } }
    let repoList = repos
    DispatchQueue.concurrentPerform(iterations: slices) { s in
      if stop() { return }
      let part = found.files[(s * slice)..<min((s + 1) * slice, found.files.count)].map { f -> [Claim] in
        var claims: [Claim] = []
        if f.repo >= 0 { claims.append(repoList[f.repo].claim(for: f)) }
        if f.cloud >= 0 { claims.append(cloudClaim(f.path, in: clouds[f.cloud], status: options.cloudStatus)) }
        if let c = copies.claim(path: f.path) { claims.append(c) }
        if countsPhotos, f.isPhotosLibrary, Verdict.resolve(claims) != .safe { claims.append(PhotosLibrary(path: f.path).claim()) }
        // Looking in a backup is slower than the rest, so only ask about files that nothing else has.
        if Verdict.resolve(claims) != .safe, !stop(), let c = timeMachine?.claim(for: f, inCloud: f.cloud >= 0) { claims.append(c) }
        return claims
      }
      judged.withLock { $0[s] = part }
    }
    var claims = judged.withLock { d in (0..<slices).flatMap { d[$0] ?? [] } }

    // Backup drives come last, because looking there is slowest. Each is only asked about files that still have no copy.
    // For files on a drive, this Mac is the first place to look, and the drive itself is no place at all.
    let own = options.drive.map { _ in BackupDrive(thisMacFor: options, roots: roots, home: home) }
    let others = options.backups.filter { p in options.drive.map { d in options.whereIs(p).map { !(realPath($0) + "/").hasPrefix(d.path + "/") } ?? true } ?? true }
    let drives = [own].compactMap { $0 } + others.map { BackupDrive($0, options: options, clouds: clouds, roots: roots, home: home) }
    if claims.count == found.files.count {
      let unsaved = repos.filter { !$0.findings.isEmpty }.map(\.gitFolder)
      if let backblaze, countsBackblaze, !stop() {
        let left = claims.indices.filter { Verdict.resolve(claims[$0]) != .safe }
        for (i, c) in zip(left, backblaze.claims(for: left.map { found.files[$0] }, repos: Array(Set(unsaved)), compared: options.compared, isQuick: options.isQuick, report: report, stop: stop)) { claims[i].append(c) }
        if !stop(), !options.isQuick, backblaze.problem == nil { options.compared.forgetUnused(on: Backblaze.store, under: roots) }
      }
      for d in drives where !stop() {
        let left = claims.indices.filter { Verdict.resolve(claims[$0]) != .safe }
        for (i, c) in zip(left, d.claims(for: left.map { found.files[$0] }, repos: unsaved, report: report, stop: stop)) { claims[i].append(c) }
      }
      for i in claims.indices where !doubts.isEmpty { claims[i] += doubts }
    }
    defer { options.compared.save() }
    // In steps, because the Swift in Xcode 26.3 gives up on one long expression.
    var services = [ServiceState(source: .git, isOn: git != nil, note: git == nil ? "Not installed" : "\(repos.count) repos found")]
    for c in clouds { services.append(ServiceState(source: c.source, isOn: c.trusted, note: c.trusted ? "Checked" : c.source.whyUnchecked)) }
    if let t = timeMachine?.state { services.append(t) }
    if let b = backblaze?.service { services += marked([b], options) }
    services += drives.map(\.service)
    services += tools
    let libraries = found.files.indices.filter { found.files[$0].isPhotosLibrary }
    if !libraries.isEmpty {
      if !countsPhotos { services += marked([ServiceState(source: .iCloudPhotos, isOn: true, note: "")], options) }
      else if let p = PhotosLibrary.service(saying: libraries.flatMap { claims[$0] }) { services.append(p) }
    }
    var result = ScanResult(
      roots: roots, home: home, started: started, seconds: 0, downloadsBlocked: blockedDownloads,
      services: services)
    result.drive = options.drive
    /// A drive that's pulled out looks like one with nothing on it.
    func isLost() -> Bool {
      guard let d = options.drive, options.whereIs(d).map(realPath) != d.path else { return false }
      (result.wasStopped, result.problem, result.rows) = (true, "\(d.name) was disconnected, so the scan couldn't finish.", [])
      return true
    }
    if isLost() { return result }
    if found.stopped || claims.count != found.files.count || stop() {
      result.wasStopped = true
      return result
    }
    result.skipped = Total(count: found.skipped.files, size: found.skipped.bytes)
    result.skippedFolders = found.skippedFolders.map { .init(name: $0.key, files: $0.value.files, size: $0.value.bytes) }
      .sorted { $0.size > $1.size }
    result.notDownloaded = found.notDownloaded.files
    result.links = found.links
    result.filesSeen = found.filesSeen

    func count(_ v: Verdict, _ size: Int64) {
      switch v {
      case .safe: result.safe.count += 1; result.safe.size += size
      case .onlyHere: result.onlyHere.count += 1; result.onlyHere.size += size
      case .cantTell: result.cantTell.count += 1; result.cantTell.size += size
      }
    }
    let rules = ImpactRules(homes)
    func row(_ item: Item, _ v: Verdict, _ claims: [Claim], _ a: Assessment, isFolder: Bool = false, count n: Int = 1, branch: String = "", project: String? = nil) -> Row {
      Row(
        id: [item.path, item.kind.rawValue, branch, v.rawValue].joined(separator: "|"), kind: item.kind, path: item.path, verdict: v, category: item.category, isFolder: isFolder, count: n, size: item.size,
        modified: item.modified, detail: item.detail, claims: claims, impact: a.impact,
        why: v == .cantTell ? a.why.replacing("with no other copy", with: "that may have no other copy") : a.why, project: project,
        order: a.strength * (a.agesWell ? 1 : recency(item.modified, now: started)))
    }

    // Git findings, once per repo even when several worktrees share it.
    var seenGitFolders: Set<String> = []
    for repo in repos.sorted(by: { !$0.isSideFolder && $1.isSideFolder }) where seenGitFolders.insert(repo.gitFolder).inserted {
      for finding in repo.findings {
        let item = finding.item
        var c = [Claim(item.kind == .unreadableRepo ? .unknown : .none, .git, item.detail)]
        if let cloud = clouds.first(where: { repo.gitFolder.hasPrefix($0.path + "/") }) {
          c.append(cloudClaim(forGitFolder: repo.gitFolder, in: cloud, status: options.cloudStatus))
        }
        if let copy = copies.claim(tips: finding.tips) { c.append(copy) }
        if Verdict.resolve(c) != .safe, let t = timeMachine?.claim(tips: finding.tips, gitFolder: repo.gitFolder, remotes: repo.remotes, git: git) { c.append(t) }
        for d in drives where Verdict.resolve(c) != .safe { c.append(d.claim(tips: finding.tips, gitFolder: repo.gitFolder, remotes: repo.remotes, git: git)) }
        if let backblaze, countsBackblaze, Verdict.resolve(c) != .safe { c.append(backblaze.claim(history: repo.gitFolder)) }
        c += doubts
        let v = Verdict.resolve(c)
        count(v, 0)
        if v != .safe {
          var r = row(item, v, c, rules.assess(finding: item, git: finding, now: started), branch: finding.branch ?? "", project: repo.root)
          r.command = finding.command
          result.rows.append(r)
        }
      }
    }

    // Everything small is gathered up: folders we couldn't read, low-impact files, uncommitted files, copies of a key.
    var gathered: [Gathered.Key: Gathered] = [:]
    for b in found.blocked {
      let why = b.code == EPERM || b.code == EACCES ? "macOS doesn't allow looking here" : b.code == Walk.otherDisk ? "Another disk is open in this folder, and it wasn't scanned" : "Couldn't be read (error \(b.code))"
      count(.cantTell, 0)
      gathered[.init(.blocked, area(b.path, repo: nil, roots: roots, homes: homes), .cantTell), default: .init()]
        .add(path: b.path, size: 0, modified: nil, claims: [Claim(.unknown, .system, why)], reason: why)
    }

    var folders = [Folder](repeating: Folder(), count: found.dirs.count)
    var loose: [(file: Int, item: Item, verdict: Verdict, assessment: Assessment)] = []
    var versions: [String: [String]] = [:], spokenFor = 0
    /// The same key in several worktrees is one row, but only if it really is the same. Git allows different secrets in each.
    func version(_ group: String, _ path: String) -> String {
      let i = versions[group]?.firstIndex { FileManager.default.contentsEqual(atPath: $0, andPath: path) } ?? versions[group]?.count ?? 0
      if i == versions[group]?.count ?? 0 { versions[group, default: []].append(path) }
      return "\(group)\0\(i)"
    }
    for (i, f) in found.files.enumerated() {
      let v = Verdict.resolve(claims[i])
      count(v, f.size)

      let repo = f.repo >= 0 ? repos[f.repo] : nil
      var covered = v == .safe
      if let repo { if case .unreadable = repo.state { covered = true } else if repo.isCoveredByFinding(f) { covered = true } }
      if covered {
        if v != .safe { spokenFor += 1 }
        folders[f.dir].others += 1
        continue
      }
      let item = Item(
        path: f.path, kind: f.isPackage ? .package : .file, category: classifier.category(path: f.path, size: f.size),
        size: f.size, modified: f.modified, detail: reason(claims[i], v))
      if let db = f.database {
        let a = rules.assess(database: db)
        var r = row(
          Item(path: f.path, kind: .database, category: .databases, size: f.size, modified: f.modified, detail: "\(db.engine) databases"), v,
          claims[i], a)
        r.command = db.dumpCommand
        result.rows.append(r)
        folders[f.dir].others += 1
        continue
      }
      let context = repo?.context(for: f) ?? .outside
      let a = rules.assess(path: f.path, category: item.category, size: f.size, repo: context)

      let key: Gathered.Key?
      if a.impact == .low { key = .init(.low, area(f.path, repo: repo?.root, roots: roots, homes: homes), v) }
      else if item.category == .keys { key = .init(.key, repo.map { version($0.gitFolder + "\0" + $0.relative(f.path), f.path) } ?? f.path, v) }
      else if let repo, context == .new || context == .changed { key = .init(.uncommitted, repo.root, v) }
      else { key = nil }
      if let key {
        folders[f.dir].others += 1
        gathered[key, default: .init()].add(
          index: i, path: f.path, size: f.size, modified: f.modified, claims: claims[i], reason: item.detail, assessment: a,
          category: item.category, isSide: repo?.isSideFolder ?? false, project: repo?.root)
      } else {
        folders[f.dir].add(item, v, a, sample: i)
        loose.append((i, item, v, a))
      }
    }

    func list(_ id: Row.ID, _ indices: some Sequence<Int>) {
      lists?[id] = indices.map { let f = found.files[$0]; return SourceFile(path: f.path, length: f.length, stamp: f.stamp, isPackage: f.isPackage) }
    }
    for (key, g) in gathered {
      var item = Item(path: g.path, kind: .file, category: g.category, size: g.size, modified: g.newest, detail: g.reason)
      switch key.kind {
      case .blocked:
        item.path = key.group
        item.kind = .blockedFolder
        result.rows.append(row(item, key.verdict, g.claims, .init(impact: .medium, why: g.reason), isFolder: true, count: g.count))
      case .low:
        // Marked, because the same folder can also have a row for what matters in it.
        item.path = key.group
        result.rows.append(row(item, key.verdict, g.claims, .init(impact: .low, why: g.mainReason), isFolder: true, count: g.count, branch: "low", project: g.project == key.group ? g.project : nil))
        list(result.rows.last!.id, g.files)
      case .uncommitted:
        item.path = key.group
        item.kind = .uncommitted
        item.category = .code
        item.detail = "\(g.count) new or changed file\(g.count == 1 ? "" : "s"), not committed"
        let a = rules.assess(finding: item, git: .init(item: item, isSideFolder: g.isSide), now: started)
        var r = row(item, key.verdict, g.claims, a, isFolder: true, count: g.count, project: key.group)
        r.command = "git -C \(shellQuoted(key.group)) status"
        result.rows.append(r)
        list(r.id, g.files)
      case .key:
        item.size = g.firstSize
        var r = row(item, key.verdict, g.claims, g.assessment, project: g.project)
        r.copies = g.count - 1
        if r.copies > 0 { r.others = g.files.map { found.files[$0].path }.filter { $0 != g.path } }
        result.rows.append(r)
        list(r.id, g.files)
      }
    }

    // The rest fold up into folders that share one verdict.
    for d in found.dirs.indices.reversed() where found.dirs[d].parent >= 0 {
      folders[found.dirs[d].parent].merge(folders[d], repoBelow: found.dirs[d].isRepoRoot)
    }
    var foldInto = [Int](repeating: -1, count: found.dirs.count)  // topmost folder that can stand for this one
    for d in found.dirs.indices {
      let parent = found.dirs[d].parent
      if parent >= 0, foldInto[parent] >= 0 { foldInto[d] = foldInto[parent] }
      else if parent >= 0, folders[d].canFold, !isContainer(found.dirs[d].path, homes: homes) { foldInto[d] = d }
    }
    var folded: Set<Int> = []
    for entry in loose {
      let d = foldInto[found.files[entry.file].dir]
      let inRepo = found.files[entry.file].repo
      let project = inRepo >= 0 ? repos[inRepo].root : nil
      if d < 0 {
        result.rows.append(row(entry.item, entry.verdict, claims[entry.file], entry.assessment, project: project))
        list(result.rows.last!.id, [entry.file])
      } else if folded.insert(d).inserted {
        let info = folders[d]
        let c = claims[info.sample]
        let item = Item(
          path: found.dirs[d].path, kind: .file, category: info.mainCategory, size: info.size, modified: info.newest,
          detail: reason(c, info.verdict))
        var a = info.top
        if info.topCount < info.total { a.why = "\(info.topCount.formatted()) of \(info.total.formatted()): \(a.why)" }
        result.rows.append(row(item, info.verdict, c, a, isFolder: true, count: info.total, project: project))
        if lists != nil {
          // The whole folder, including files that are safe elsewhere, so the copy makes sense by itself.
          list(result.rows.last!.id, found.files.indices.filter { found.files[$0].path.hasPrefix(item.path + "/") && found.files[$0].repo == inRepo && found.files[$0].database == nil })
        }
      }
    }

    if isLost() { return result }
    sort(&result.rows)
    result.look = .init(rows: Set(result.rows.map(\.id)), spokenFor: spokenFor)
    result.seconds = Date().timeIntervalSince(started)
    return result
  }

  /// Notes which drive it is that's scanned, if it's another one than this Mac's own.
  private static func withDrive(_ options: ScanOptions, _ roots: [String], _ home: String) -> ScanOptions {
    var o = options
    if o.drive == nil, roots.count == 1 { o.drive = (try? CopyPlace.drive(of: roots[0], home: home, allowDiskImages: o.allowsDiskImages)) ?? nil }
    if let d = o.drive, !roots.allSatisfy({ $0 == d.path || $0.hasPrefix(d.path + "/") }) { o.drive = nil }
    return o
  }

  static func sort(_ rows: inout [Row]) {
    rows.sort {
      if $0.impact != $1.impact { return $0.impact > $1.impact }
      if $0.order != $1.order { return $0.order > $1.order }
      if $0.modified != $1.modified { return ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
      return $0.path < $1.path
    }
  }

  /// Home, plus the places outside it where people's own files often live.
  public static func defaultPlaces(home: String = NSHomeDirectory()) -> [String] {
    [home] + ["/Users/Shared", "/opt/homebrew/var", "/usr/local/var"].filter { FileManager.default.fileExists(atPath: $0) }
  }

  /// Notes which tools the person set aside. Those that copy to a drive don't matter once there's a drive to look at.
  private static func marked(_ tools: [ServiceState], _ options: ScanOptions) -> [ServiceState] {
    tools.map { t in
      var t = t
      if t.isOn, t.source.copiesToDrives, !options.backups.isEmpty { (t.isOn, t.note) = (false, "Its copies are looked for on your backup drive") }
      else if t.isOn, options.ignored.contains(t.source) { (t.isIgnored, t.note) = (true, "Not counted, as you chose") }
      return t
    }
  }

  /// What a scan would check on this Mac. Quick.
  /// `drive` is set when that's what would be scanned.
  public static func services(home: String = NSHomeDirectory(), backups: [CopyPlace] = [], ignored: Set<Source> = [], drive: CopyPlace? = nil) -> [ServiceState] {
    var options = ScanOptions(roots: [], home: home)
    (options.backups, options.ignored) = (backups, ignored)
    let mac = drive.map { _ in ServiceState(source: .thisMac, isOn: true, note: "Files on the drive are looked for here, and compared") }
    let drives = backups.filter { $0.id != drive?.id }.map { p in
      let isAway = p.current == nil
      var s = ServiceState(source: .drive, isOn: true, note: isAway ? "Not connected. Files compared with it earlier still count, if they haven't changed" : "Files that nothing else has are looked for here")
      (s.name, s.place, s.isAway) = (p.name, p.id, isAway)
      return s
    }
    let clouds = CloudRoot.find(home: home, status: SystemCloudStatus())
    let timeMachine = TimeMachine.find(home: home)
    timeMachine.close()
    return [mac].compactMap { $0 } + [ServiceState(source: .git, isOn: Git.find() != nil, note: Git.find() == nil ? "Not installed" : "Checked")]
      + clouds.map { ServiceState(source: $0.source, isOn: $0.trusted, note: $0.trusted ? "Checked" : $0.source.whyUnchecked) }
      + [timeMachine.state] + drives + marked([Backblaze.find()?.service].compactMap { $0 } + detectBackupTools() + [PhotosLibrary.service(home: home)], options)
  }

  /// Looks at one row's place again and updates the result. Use after the person has fixed something.
  public static func recheck(_ row: Row, in result: ScanResult, options: ScanOptions) -> ScanResult {
    var o = options
    o.rootsAreItems = true
    return recheck(path: row.path, in: result, options: o)
  }

  /// Looks at a whole folder again.
  public static func recheck(path: String, in result: ScanResult, options: ScanOptions) -> ScanResult { recheck(paths: [path], in: result, options: options) }

  /// Looks at several items again, after copying them.
  public static func recheck(_ rows: [Row], in result: ScanResult, options: ScanOptions) -> ScanResult {
    var o = options
    (o.rootsAreItems, o.isQuick, o.earlier) = (true, true, result.rows)
    return recheck(paths: topPaths(rows.map(\.path)), in: result, options: o)
  }

  private static func recheck(paths all: [String], in result: ScanResult, options: ScanOptions, isWider: Bool = false) -> ScanResult {
    // The original of a copy can be somewhere that this scan didn't cover.
    let paths = all.filter(result.covers), places = Set(paths)
    // With the drive away, everything on it would seem to be gone.
    func isAway() -> Bool { result.drive.map { options.whereIs($0).map(realPath) != $0.path } ?? false }
    func unchanged() -> ScanResult {
      var r = result
      r.look = .init(rows: [], spokenFor: 0, isAway: true)
      return r
    }
    if isAway() { return unchanged() }
    func isUnder(_ p: String) -> Bool { places.contains(p) || paths.contains { p.hasPrefix($0 + "/") } }
    var fresh: [Row] = [], around: [Row] = [], safeNow = 0, look = ScanResult.Look(rows: [], spokenFor: 0)
    let there = paths.filter { FileManager.default.fileExists(atPath: $0) }
    if !there.isEmpty {
      var o = options
      (o.roots, o.drive) = (there, result.drive)
      var none: [Row.ID: [SourceFile]]?
      let r = scan(o, files: &none)
      if isAway() { return unchanged() }
      if r.wasStopped { return result }
      (fresh, around) = (r.rows.filter { isUnder($0.path) }, r.rows.filter { !isUnder($0.path) })
      // A file that has become part of a repo is listed with the other files there, so those have to be counted again too.
      let repos = around.filter { $0.kind == .uncommitted }.map(\.path)
      if !repos.isEmpty, !isWider { return recheck(paths: topPaths(paths + repos), in: result, options: options, isWider: true) }
      (safeNow, look) = (r.safe.count, r.look ?? look)
    }
    let old = Dictionary(result.rows.filter { isUnder($0.path) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    for i in fresh.indices {
      fresh[i].copies = max(fresh[i].copies, old[fresh[i].id]?.copies ?? 0)
      fresh[i].others = fresh[i].others ?? old[fresh[i].id]?.others
    }
    var out = result
    out.look = look
    out.rows = result.rows.filter { !isUnder($0.path) }
    // What was looked at can be part of something bigger now, which has its own row.
    for r in around {
      if let i = out.rows.firstIndex(where: { $0.id == r.id }), r.kind == .file, r.isFolder {
        out.rows[i].count += r.count
        out.rows[i].size += r.size
        out.rows[i].modified = [out.rows[i].modified, r.modified].compactMap { $0 }.max()
      } else if !out.rows.contains(where: { $0.id == r.id || r.otherIDs.contains($0.id) }) { out.rows.append(r) }
    }
    out.rows += fresh
    func count(_ rows: [Row], _ v: Verdict) -> Int { rows.filter { $0.verdict == v }.reduce(0) { $0 + $1.count } }
    out.onlyHere.count = max(0, out.onlyHere.count + count(out.rows, .onlyHere) - count(result.rows, .onlyHere))
    out.cantTell.count = max(0, out.cantTell.count + count(out.rows, .cantTell) - count(result.rows, .cantTell))
    func files(_ rows: [Row]) -> Int { rows.filter { !$0.isRepo }.reduce(0) { $0 + $1.count } }
    out.safe.count = max(0, out.safe.count + min(safeNow, files(result.rows) - files(out.rows)))
    sort(&out.rows)
    return out
  }

  private static func canonical(_ path: String) -> String { realPath(path) }

  private static func reason(_ claims: [Claim], _ v: Verdict) -> String {
    let wanted: Claim.Kind = v == .cantTell ? .unknown : .none
    return claims.first { $0.kind == wanted }?.reason ?? "Not in any service checked"
  }

  private static func recency(_ date: Date?, now: Date) -> Double {
    guard let date else { return 0.6 }
    let days = now.timeIntervalSince(date) / 86_400
    return days < 30 ? 1 : days < 365 ? 0.8 : 0.6
  }

  /// The place a low-impact file is summarised under.
  private static func area(_ path: String, repo: String?, roots: [String], homes: Homes) -> String {
    guard let home = homes.home(of: path), path != home else { return repo ?? roots.first { path.hasPrefix($0 + "/") } ?? path }
    let parts = path.dropFirst(home.count + 1).split(separator: "/")
    if parts.first == "Library", parts.count > 2 { return home + "/" + parts.prefix(2).joined(separator: "/") }
    if parts.first?.hasPrefix(".") == true || repo == nil { return home + "/" + (parts.first ?? "") }
    return repo!
  }

  /// Folders too broad to be useful as one row.
  private static func isContainer(_ path: String, homes: Homes) -> Bool {
    guard let rel = homes.relative(path) else { return homes.drive != nil && homes.all.contains { $0.hasPrefix(path + "/") } }
    return ["", "Library", "Library/Application Support", "Library/Containers", "Library/Group Containers", "Library/Mobile Documents", "Library/CloudStorage"].contains(rel)
  }
}

/// Many small things that become one row.
private struct Gathered {
  enum Kind { case blocked, low, uncommitted, key }
  struct Key: Hashable {
    var kind: Kind
    var group: String
    var verdict: Verdict
    init(_ kind: Kind, _ group: String, _ verdict: Verdict) {
      self.kind = kind
      self.group = group
      self.verdict = verdict
    }
  }
  var count = 0
  var size: Int64 = 0
  var firstSize: Int64 = 0
  var newest: Date?
  var path = ""
  var isSide = false
  var project: String?
  var claims: [Claim] = []
  var reason = ""
  var category = Category.other
  var assessment = Assessment(impact: .low, why: "")
  var reasons: [String: Int] = [:]
  var files: [Int] = []

  var mainReason: String { reasons.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? "" }

  mutating func add(
    index: Int? = nil, path p: String, size s: Int64, modified: Date?, claims c: [Claim], reason r: String,
    assessment a: Assessment = .init(impact: .low, why: ""), category cat: Category = .other, isSide side: Bool = false, project root: String? = nil
  ) {
    // Show the copy in the main folder, not the one in a temporary worktree.
    if count == 0 || (isSide && !side) || (isSide == side && p.count < path.count) {
      (path, isSide, claims, reason, assessment, category, firstSize, project) = (p, side, c, r, a, cat, s, root)
    }
    if let index { files.append(index) }
    count += 1
    size += s
    newest = [newest, modified].compactMap { $0 }.max()
    reasons[a.why, default: 0] += 1
  }
}

private struct Folder {
  var total = 0
  var others = 0  // files here that are safe, or listed some other way
  var size: Int64 = 0
  var newest: Date?
  var sample = -1
  var verdict = Verdict.safe
  var mixed = false
  var repoBelow = false
  var categories: [Category: Int] = [:]
  var top = Assessment(impact: .low, why: "")
  var topCount = 0

  var canFold: Bool { !mixed && !repoBelow && total > 1 && total > others }
  var mainCategory: Category {
    categories.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }?.key ?? .other
  }

  mutating func add(_ item: Item, _ v: Verdict, _ a: Assessment, sample i: Int) {
    var one = Folder()
    one.total = 1
    one.size = item.size
    one.newest = item.modified
    one.sample = i
    one.verdict = v
    one.categories = [item.category: 1]
    one.top = a
    one.topCount = 1
    merge(one, repoBelow: false)
  }

  mutating func merge(_ o: Folder, repoBelow below: Bool) {
    repoBelow = repoBelow || o.repoBelow || below
    others += o.others
    guard o.total > 0 else { return }
    if total == 0 {
      (verdict, sample) = (o.verdict, o.sample)
    } else if verdict != o.verdict {
      mixed = true
    }
    mixed = mixed || o.mixed
    if total == 0 || o.top.impact > top.impact {
      (top, topCount) = (o.top, o.topCount)
    } else if o.top.impact == top.impact {
      if o.topCount > topCount, o.top.why != top.why { top = o.top }
      topCount += o.topCount
    }
    total += o.total
    size += o.size
    newest = [newest, o.newest].compactMap { $0 }.max()
    categories.merge(o.categories, uniquingKeysWith: +)
  }
}
