import Foundation

/// One git finding, with what the impact rules need to know about it.
struct RepoFinding: Sendable {
  var item: Item
  var newFiles: Int?  // files whose latest version isn't on any remote; nil when that couldn't be worked out
  var isSideFolder = false
  var branch: String?
  var command: String?
  /// The commits this is about. A copy whose history includes them covers it.
  var tips: [String] = []
  /// For commits on no branch: whether they're what's checked out now, so they aren't leftovers.
  var isCurrent = false
}

/// Safe to paste into a shell, whatever the name contains.
func shellQuoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// Everything git can tell us about one working folder. Positive evidence only: a file is safe because it's in
/// `pushed`, never because nothing was found wrong with it.
struct Repo: Sendable {
  enum State: Sendable, Equatable {
    case checked
    case noRemote(String)
    case unreadable(String)
  }
  var root: String
  var state: State
  var gitFolder = ""
  var remotes: [String] = []
  var pushed: Set<String> = []
  var changed: Set<String> = []
  var unpushed: Set<String> = []
  var uncheckable: Set<String> = []  // files that a filter changes before they're committed, such as Git LFS, and files git was told to ignore changes in
  /// Files that would count as pushed, if git's note of what's on the remote could be relied on. `doubt` says why it can't.
  var doubtful: Set<String> = []
  var doubt = ""
  var asOf: Date?
  var findings: [RepoFinding] = []
  var ignoredFiles: Set<String> = []
  var ignoredFolders: Set<String> = []
  var isSideFolder = false  // a linked worktree, usually a temporary second copy
  var head: String?
  /// Set when Lonefile saved the history that the committed files are in.
  var historyCopy: Claim?

  func relative(_ path: String) -> String { String(path.dropFirst(root.count + 1)) }

  /// A repo that can't be looked into. It's still listed, or everything in it would vanish without a word.
  static func unread(_ root: String, _ why: String) -> Repo {
    var repo = Repo(root: root, state: .unreadable(why), gitFolder: root + "/.git")
    repo.findings = [.init(item: Item(path: root, kind: .unreadableRepo, category: .code, size: 0, modified: nil, detail: why))]
    return repo
  }

  func context(for f: Walk.File) -> RepoContext {
    let c = context(for: f.path)
    return c == .new && f.isPackage && tracksSomething(in: relative(f.path)) ? .changed : c
  }

  private func context(for path: String) -> RepoContext {
    let rel = relative(path)
    if changed.contains(rel) { return .changed }
    if ignoredFiles.contains(rel) { return .ignored }
    if !ignoredFolders.isEmpty {
      var folder = rel
      while let slash = folder.lastIndex(of: "/") {
        folder = String(folder[..<slash])
        if ignoredFolders.contains(folder) { return .ignored }
      }
    }
    return .new
  }

  /// Committed files are spoken for by the finding about their commits or their repo.
  func isCoveredByFinding(_ f: Walk.File) -> Bool {
    if !f.isPackage { return isCommitted(relative(f.path)) }
    guard tracksSomething(in: relative(f.path)), let parts = parts(of: f.path) else { return false }
    return parts.allSatisfy { isCommitted($0) || pushed.contains($0) }
  }

  private func isCommitted(_ rel: String) -> Bool {
    (unpushed.contains(rel) || doubtful.contains(rel)) && !changed.contains(rel) && !(historyCopy != nil && uncheckable.contains(rel))
  }

  private func tracksSomething(in folder: String) -> Bool { [pushed, unpushed, doubtful, uncheckable, changed].contains { $0.contains { $0.hasPrefix(folder + "/") } } }

  /// The files in a package, from the top of the repo. nil if some of it can't be read.
  private func parts(of package: String) -> [String]? {
    guard let all = packageParts(package)?.filter({ !$0.isExtra }), !all.isEmpty else { return nil }
    return all.map { relative(package) + $0.sub }
  }

  /// A package is one item, but git tracks the files inside it, so the worst of those speaks for all.
  func claim(for f: Walk.File) -> Claim {
    guard f.isPackage, tracksSomething(in: relative(f.path)) else { return claim(for: f.path) }
    guard let parts = parts(of: f.path) else { return Claim(.unknown, .git, "Part of it couldn't be read") }
    let claims = parts.map { claim(for: root + "/" + $0) }
    return claims.first { $0.kind == .none } ?? claims.first { $0.kind == .unknown } ?? claims[0]
  }

  func claim(for path: String) -> Claim {
    let rel = relative(path)
    if let historyCopy, historyCopy.kind != .none, isCommitted(rel) { return historyCopy }
    switch state {
    case .unreadable(let why): return Claim(.unknown, .git, why)
    case .noRemote(let why): return Claim(.none, .git, why)
    case .checked: break
    }
    if uncheckable.contains(rel) { return Claim(.unknown, .git, "Git can't confirm this file's contents were pushed") }
    if pushed.contains(rel) { return Claim(.inferred, .git, "Pushed, as of your last push or fetch", asOf: asOf) }
    if changed.contains(rel) { return Claim(.none, .git, "Changed since your last commit") }
    if unpushed.contains(rel) { return Claim(.none, .git, "Committed but not pushed") }
    if doubtful.contains(rel) { return Claim(.unknown, .git, doubt) }
    return Claim(.none, .git, "Not tracked by git")
  }
}

struct Git: Sendable {
  let program: String
  let environment: [String: String]
  var timeout: Double = 60
  var stop: (@Sendable () -> Bool)?

  /// nil when git isn't installed. /usr/bin/git alone proves nothing: without Apple's tools it opens an installer.
  static func find() -> Git? {
    var env = fixedEnvironment
    env["GIT_OPTIONAL_LOCKS"] = "0"  // never write to the repo
    env["GIT_TERMINAL_PROMPT"] = "0"
    // Never contact a remote. Older versions don't know the first of these, and a repo can name a program to contact it with.
    env["GIT_NO_LAZY_FETCH"] = "1"
    env["GIT_ALLOW_PROTOCOL"] = "none"
    if let r = run("/usr/bin/xcode-select", ["-p"], timeout: 10), r.status == 0 {
      return Git(program: "/usr/bin/git", environment: env)
    }
    for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git"] where FileManager.default.isExecutableFile(atPath: path) {
      return Git(program: path, environment: env)
    }
    return nil
  }

  struct Failure: Error { var why: String }

  /// Settings a repo could use to make git run a program, switched off.
  private static let safeSettings = [
    "core.fsmonitor=false", "core.hooksPath=/dev/null", "core.pager=cat", "log.showSignature=false",
    "log.showRoot=true", "diff.external=", "core.quotePath=false", "diff.relative=false",
    // Without these, git can miss an edit that keeps the size and date.
    "core.trustctime=true", "core.checkStat=default",
  ]

  /// `allowFailure` is for questions where failing is an answer too. With `isFine`, only that one exit code is.
  private func git(_ root: String, _ extra: [String], _ args: [String], allowFailure: Bool = false, isFine code: Int32? = nil, reading protocols: String? = nil) throws -> [String] {
    var full = ["-C", root], env = environment
    for s in Self.safeSettings + extra { full += ["-c", s] }
    if let protocols { env["GIT_ALLOW_PROTOCOL"] = protocols }
    guard let r = run(program, full + args, environment: env, timeout: timeout, stop: stop) else {
      throw Failure(why: "it didn't start or took too long")
    }
    if r.status != 0 {
      if allowFailure || r.status == code { return [] }
      let said = String(decoding: r.errors, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? ""
      throw Failure(why: String(said.replacingOccurrences(of: "fatal: ", with: "").prefix(200)))
    }
    return r.output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
  }

  private func lines(_ root: String, _ extra: [String], _ args: [String], allowFailure: Bool = false) throws -> [String] {
    try git(root, extra, args, allowFailure: allowFailure).joined(separator: "\0")
      .split(separator: "\n").map(String.init)
  }

  func inspect(_ root: String) -> Repo {
    do { return try read(root) } catch {
      let reason = (error as? Failure)?.why ?? ""
      return .unread(root, "Git couldn't read this repo" + (reason.isEmpty ? "" : ": " + reason))
    }
  }

  /// Settings that switch off filters, which are programs that change files on their way into git. The files they're for can't be checked anyway.
  private func filtersOff(_ root: String) throws -> [String] {
    var off: [String] = []
    for key in try git(root, [], ["config", "--includes", "--name-only", "-z", "--get-regexp", "^filter\\."], isFine: 1) {
      // Git cuts a setting at the first "=", so this one would stay on.
      if key.contains("=") { throw Failure(why: "it has a filter that can't be switched off") }
      if key.hasSuffix(".required") { off.append(key + "=false") }
      else if key.hasSuffix(".clean") || key.hasSuffix(".smudge") || key.hasSuffix(".process") { off.append(key + "=") }
    }
    return off
  }

  // MARK: Remotes

  private struct Remote {
    var name: String
    /// Why git's own note of what's on it can't be relied on.
    var doubt: String?
    /// With a doubt: commits that are certain to be at the address it has now.
    var proven: [String] = []
  }

  /// The remotes that aren't on this Mac. Git keeps a note of what each one had at the last push or fetch, but that note says
  /// nothing about which address it came from, and it stays when the address is changed.
  private func realRemotes(_ root: String, _ off: [String], _ folder: String) throws -> (real: [Remote], why: String?) {
    var real: [(remote: Remote, addresses: [String])] = [], isDrive = false, isServer = false, all: [String] = []
    for name in try lines(root, off, ["remote"]) {
      let to = try lines(root, off, ["remote", "get-url", "--all", name], allowFailure: true) + lines(root, off, ["remote", "get-url", "--push", "--all", name], allowFailure: true)
      let elsewhere = to.filter { !Self.isLocal($0) }
      all += to + (try lines(root, off, ["config", "--get-all", "remote.\(name).url"], allowFailure: true))
      if elsewhere.isEmpty {
        if to.contains(where: { $0.contains("/Volumes/") }) { isDrive = true } else if to.contains(where: { Self.address($0) != nil }) { isServer = true }
        continue
      }
      var r = Remote(name: name)
      if elsewhere.count < to.count { r.doubt = "Its remote “\(name)” also uses a folder on this Mac, so git can't tell what was pushed" }
      real.append((r, elsewhere))
    }
    if real.isEmpty {
      if isDrive { throw Failure(why: "Its remote is on another drive, which wasn't checked") }
      return ([], all.isEmpty ? "This repo has no remote" : isServer ? "Its only remote is on this Mac" : "Its only remote is a folder on this Mac")
    }
    // Where it was cloned from. If no remote has that address now, one of them was given another.
    func cloned(_ log: String) -> String? {
      let lines = ((try? String(contentsOfFile: folder + "/logs/" + log, encoding: .utf8)) ?? "").split(separator: "\n")
      return lines.lazy.compactMap { line in line.range(of: "\tclone: from ").map { String(line[$0.upperBound...]) } }.first
    }
    let known = Set(all.map(Self.plainAddress))
    let origins = real.map { cloned("refs/remotes/\($0.remote.name)/HEAD") }
    for i in real.indices {
      let from = origins[i] ?? (origins.allSatisfy { $0 == nil } ? cloned("HEAD") : nil)
      let hasMoved = from.map { !known.contains(Self.plainAddress($0)) } ?? false
      let isMixed = real[i].remote.doubt != nil
      if hasMoved, !isMixed { real[i].remote.doubt = "The address of “\(real[i].remote.name)” was changed after this repo was cloned, so git can't tell what's there" }
      if real[i].remote.doubt != nil { real[i].remote.proven = try proven(root, off, folder, real[i].remote.name, real[i].addresses, isOnlyAddress: !isMixed) }
    }
    return (real.map(\.remote), nil)
  }

  /// Commits that a remote had at its present address: what the last fetch from there brought, and what was pushed or fetched since
  /// the address can last have changed.
  private func proven(_ root: String, _ off: [String], _ folder: String, _ name: String, _ addresses: [String], isOnlyAddress: Bool) throws -> [String] {
    let here = Set(addresses.map(Self.plainAddress))
    var fetched: Set<String> = [], since = Double.infinity
    func changed(_ file: String) -> Double? { var st = stat(); return lstat(folder + "/" + file, &st) == 0 ? Double(st.st_mtimespec.tv_sec) : nil }
    for line in ((try? String(contentsOfFile: folder + "/FETCH_HEAD", encoding: .utf8)) ?? "").split(separator: "\n") {
      guard let r = line.range(of: " of ", options: .backwards), here.contains(Self.plainAddress(String(line[r.upperBound...]))), let id = line.split(separator: "\t").first else { continue }
      fetched.insert(String(id))
      since = changed("FETCH_HEAD") ?? .infinity
    }
    if let c = changed("config") { since = min(since, c + 1) }
    var out: [String] = []
    for line in try lines(root, off, ["for-each-ref", "--format=%(objectname) %(refname)", "refs/remotes/" + name]) {
      let p = line.split(separator: " ", maxSplits: 1).map(String.init)
      guard p.count == 2 else { continue }
      if fetched.contains(p[0]) { out.append(p[0]); continue }
      // "<old> <new> <name> <<address>> <time> <zone>\t<what>"
      guard isOnlyAddress, let last = (try? String(contentsOfFile: folder + "/logs/" + p[1], encoding: .utf8))?.split(separator: "\n").last, last.split(separator: " ").dropFirst().first.map(String.init) == p[0],
        let time = last.prefix(while: { $0 != "\t" }).split(separator: " ").dropLast().last.flatMap({ Double($0) }), time >= since
      else { continue }
      out.append(p[0])
    }
    return Array(Set(out)).sorted()
  }

  /// The same for every way of writing an address, such as "https://github.com/me/app.git" and "git@github.com:me/app".
  static func plainAddress(_ url: String) -> String {
    var path = address(url).map { $0.host + "/" + $0.path.drop { $0 == "/" } } ?? url
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    return (path.hasSuffix(".git") ? String(path.dropLast(4)) : path).lowercased()
  }

  private func read(_ root: String) throws -> Repo {
    let off = try filtersOff(root)

    // With a broken or copied .git, git answers for another folder.
    var mine = stat(), found = stat()
    guard let top = try lines(root, off, ["rev-parse", "--show-toplevel"]).first, stat(top, &found) == 0, stat(root, &mine) == 0, found.st_ino == mine.st_ino, found.st_dev == mine.st_dev
    else { throw Failure(why: "its .git folder is broken, or belongs to another folder") }
    guard let folder = try lines(root, off, ["rev-parse", "--path-format=absolute", "--git-common-dir"]).first else {
      throw Failure(why: "")
    }
    var repo = Repo(root: root, state: .checked, gitFolder: folder)
    let ownFolder = try lines(root, off, ["rev-parse", "--path-format=absolute", "--git-dir"]).first
    repo.isSideFolder = ownFolder != folder && folder.hasSuffix("/.git")
    for f in try git(root, off, ["ls-files", "-o", "-i", "--exclude-standard", "--directory", "-z"]) {
      if f.hasSuffix("/") { repo.ignoredFolders.insert(String(f.dropLast())) } else { repo.ignoredFiles.insert(f) }
    }
    repo.head = try lines(root, off, ["rev-parse", "--verify", "--quiet", "HEAD"], allowFailure: true).first
    let hasCommits = repo.head != nil

    // Remotes on this Mac don't count, and neither do those on a drive, which we can't vouch for.
    let (real, noRemote) = try realRemotes(root, off, folder)

    let stashes = try stashes(root, off)
    if !stashes.isEmpty {
      repo.findings.append(
        .init(
          item: Item(
            path: root, kind: .stashes, category: .code, size: 0, modified: Self.newest(stashes.map(\.time)),
            detail: "\(stashes.count) stash\(stashes.count == 1 ? "" : "es")"),
          command: "git -C \(shellQuoted(root)) stash list", tips: stashes.map(\.id)))
    }

    // Commits on no branch, leaving out the ones that make up stashes.
    func addLoose(_ known: [String]) throws {
      let loose = try looseCommits(root, off, known)
      if loose.isEmpty { return }
      let item = Item(path: root, kind: .looseCommits, category: .code, size: 0, modified: Self.newest(loose.map(\.time)), detail: "\(loose.count) commit\(loose.count == 1 ? "" : "s") on no branch")
      repo.findings.append(.init(item: item, tips: Self.tips(loose), isCurrent: loose.contains { $0.id == repo.head }))
    }

    if let why = noRemote {
      let commits = try lines(root, off, ["rev-list", "--count", "--all"]).first ?? "0"
      repo.state = .noRemote(why)
      // With no commits there's no history to lose. Its files are listed as uncommitted.
      if commits != "0" { repo.findings.insert(
        .init(
          item: Item(
            path: root, kind: .repoWithoutRemote, category: .code, size: 0,
            modified: Self.newest(try lines(root, off, ["log", "-1", "--all", "--format=%ct"])),
            detail: "\(why) (\(commits) commit\(commits == "1" ? "" : "s"))"),
          tips: try refs(root, off).map(\.id)), at: 0) }
      // The finding above is about branches and tags, so a copy of those says nothing about the rest.
      try addLoose(["--not", "--tags", "--glob=refs/notes/*"])
      repo.changed = try changedFiles(root, off)
      repo.uncheckable = try uncheckableFiles(root, off)
      if hasCommits { repo.unpushed = Set(try git(root, off, ["ls-files", "-z"])).subtracting(repo.changed) }
      return repo
    }

    let trusted = real.filter { $0.doubt == nil }.map { "--remotes=\($0.name)" }
    repo.remotes = real.filter { $0.doubt == nil }.map(\.name)
    let notPushed = ["--not"] + real.map { "--remotes=\($0.name)" }
    repo.asOf = Self.lastContact(folder, real.map(\.name))

    // Commits on branches, grouped by branch. There can be some even while nothing is checked out.
    var branches: [String: (count: Int, newest: Date)] = [:]
    for line in try lines(root, off, ["log", "--source", "--format=%ct %S", "--branches"] + notPushed) {
      let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
      guard parts.count == 2, let t = Double(parts[0]) else { continue }
      let name = parts[1].hasPrefix("refs/heads/") ? String(parts[1].dropFirst(11)) : parts[1]
      let old = branches[name] ?? (0, .distantPast)
      branches[name] = (old.count + 1, max(old.newest, Date(timeIntervalSince1970: t)))
    }
    let onRemote = branches.isEmpty || trusted.isEmpty ? [] : objectsOnRemote(root, off, trusted)
    for (name, b) in branches.sorted(by: { $0.key < $1.key }) {
      repo.findings.append(
        .init(
          item: Item(
            path: root, kind: .unpushedCommits, category: .code, size: 0, modified: b.newest,
            detail: "\(b.count) unpushed commit\(b.count == 1 ? "" : "s") on \(name)"),
          newFiles: onRemote.isEmpty ? nil : try? newFiles(root, off, branch: name, notPushed: notPushed, onRemote: onRemote),
          branch: name, command: "git -C \(shellQuoted(root)) push -u \(shellQuoted(real[0].name)) \(shellQuoted(name))",
          tips: try lines(root, off, ["rev-parse", "--verify", "--quiet", "refs/heads/" + name], allowFailure: true)))
    }
    try addLoose(notPushed)
    func files(since known: [String]) throws -> Set<String> {
      guard hasCommits else { return [] }
      return Set(try git(root, off, ["log", "-m", "--name-only", "--no-renames", "--no-ext-diff", "-z", "--format=", "HEAD"] + known).map { $0.trimmingCharacters(in: .newlines) })
    }
    repo.unpushed = try files(since: notPushed)
    repo.changed = try changedFiles(root, off)

    // This must be allowed to fail the whole repo: missing files here would make them look pushed.
    repo.uncheckable = try uncheckableFiles(root, off)
    if hasCommits { repo.pushed = Set(try git(root, off, ["ls-files", "-z"])).subtracting(repo.uncheckable).subtracting(repo.changed).subtracting(repo.unpushed) }

    // What only an unreliable note says is on a remote.
    if let r = real.first(where: { $0.doubt != nil }) {
      let solid = ["--not"] + trusted + real.flatMap(\.proven), command = "git -C \(shellQuoted(root)) fetch \(shellQuoted(r.name))"
      func count(_ known: [String]) throws -> Int { Int(try lines(root, off, ["rev-list", "--count", "--branches"] + (hasCommits ? ["HEAD"] : []) + known).first ?? "0") ?? 0 }
      repo.doubt = r.doubt!
      repo.doubtful = try files(since: solid).intersection(repo.pushed)
      repo.pushed.subtract(repo.doubtful)
      if try count(solid) > count(notPushed) {
        let tips = try refs(root, off).map(\.id) + [repo.head].compactMap { $0 }
        repo.findings.append(.init(item: Item(path: root, kind: .unreadableRepo, category: .code, size: 0, modified: nil, detail: repo.doubt), command: command, tips: Array(Set(tips))))
      }
    }
    return repo
  }

  private func uncheckableFiles(_ root: String, _ off: [String]) throws -> Set<String> {
    // A filter changes files on their way into git, so what was pushed isn't what's here.
    var out = Set(try git(root, off, ["ls-files", "-z"])).subtracting(try git(root, off, ["ls-files", "-z", "--", ":(attr:!filter)", ":(attr:-filter)"]))
    // "H" means tracked and normal. Anything else hides changes from `git status`.
    for entry in try git(root, off, ["ls-files", "-v", "-z"]) {
      if !entry.hasPrefix("H ") { out.insert(String(entry.dropFirst(2))) }
    }
    return out
  }

  private struct Commit { var id: String; var time: String; var parents: [String] = [] }

  private func stashes(_ root: String, _ off: [String]) throws -> [Commit] {
    try lines(root, off, ["stash", "list", "--format=%ct %H"], allowFailure: true).compactMap {
      let p = $0.split(separator: " ").map(String.init)
      return p.count == 2 ? Commit(id: p[1], time: p[0]) : nil
    }
  }

  /// Commits on no branch, leaving out the ones that make up stashes.
  private func looseCommits(_ root: String, _ off: [String], _ notPushed: [String]) throws -> [Commit] {
    let stashParts = Set(
      try lines(root, off, ["rev-list", "-g", "--parents", "refs/stash"], allowFailure: true)
        .flatMap { $0.split(separator: " ").map(String.init) })
    return try lines(root, off, ["rev-list", "--timestamp", "--parents", "--all", "--reflog"] + notPushed + ["--branches"]).compactMap {
      let p = $0.split(separator: " ").map(String.init)
      return p.count >= 2 && !stashParts.contains(p[1]) ? Commit(id: p[1], time: p[0], parents: Array(p.dropFirst(2))) : nil
    }
  }

  /// The newest commit of each line of work. The rest are its history.
  private static func tips(_ commits: [Commit]) -> [String] {
    let parents = Set(commits.flatMap(\.parents))
    return commits.map(\.id).filter { !parents.contains($0) }
  }

  /// Branches, tags and the like. Not what's on remotes, and not stashes, which need every entry and not just the newest.
  private func refs(_ root: String, _ off: [String]) throws -> [(id: String, name: String)] {
    try lines(root, off, ["for-each-ref", "--format=%(objectname) %(refname)"]).compactMap {
      let p = $0.split(separator: " ", maxSplits: 1).map(String.init)
      guard p.count == 2, !["refs/remotes/", "refs/replace/"].contains(where: p[1].hasPrefix), p[1] != "refs/stash" else { return nil }
      return (p[0], p[1])
    }
  }

  // MARK: A copy of the history somewhere else

  /// Whether a copy of a `.git` folder has these commits and everything they need, apart from what's on `remotes`. nil if there's no telling.
  func holds(_ tips: [String], in folder: String, remotes: [String]) -> Bool? {
    var st = stat()
    guard lstat(folder, &st) == 0 else { return errno == ENOENT || errno == ENOTDIR ? false : nil }
    // Objects borrowed from another folder would be found on this Mac, not in the copy.
    guard lstat(folder + "/objects", &st) == 0, st.st_mode & S_IFMT == S_IFDIR, lstat(folder + "/objects/info/alternates", &st) != 0, errno == ENOENT else { return nil }
    let here = ["--git-dir=.", "--no-replace-objects"]
    for t in tips {
      guard let found = try? git(folder, [], here + ["cat-file", "-t", t], allowFailure: true) else { return nil }
      if found.isEmpty { return false }
    }
    let known = remotes.isEmpty ? [] : ["--not"] + remotes.map { "--remotes=\($0)" }
    return (try? git(folder, [], here + ["rev-list", "--objects", "--quiet"] + tips + known)) == nil ? nil : true
  }

  // MARK: Saving the history

  struct Saved {
    var tips: [String]
    var summary: String
  }

  /// Writes everything that's only in this repo's `.git` folder to one file, then restores that file to prove it works.
  /// The repo itself is only read: the extra names for stashes and loose commits go in a temporary repo that borrows its objects.
  func saveHistory(_ root: String, to bundle: String, scratch: String) throws -> Saved {
    let off = try filtersOff(root)
    guard let folder = try lines(root, off, ["rev-parse", "--path-format=absolute", "--git-common-dir"]).first else { throw Failure(why: "") }
    if try lines(root, off, ["rev-parse", "--is-shallow-repository"]).first != "false" { throw Failure(why: "it's a shallow clone, so part of its history isn't here. Push it instead") }
    var isFolder: ObjCBool = false
    if try !git(root, off, ["ls-files", "-z", "--", ":(attr:filter=lfs)"]).isEmpty || FileManager.default.fileExists(atPath: folder + "/lfs/objects", isDirectory: &isFolder) {
      throw Failure(why: "it uses Git LFS, which a history file can't hold. Push it instead")
    }

    let branches = try refs(root, off), stashes = try stashes(root, off)
    let loose = Self.tips(try looseCommits(root, off, ["--not", "--remotes", "--tags"]))
    var names = branches.map { ($0.name, $0.id) }
    for (i, s) in stashes.enumerated() { names.append(("refs/heads/lonefile/stash-\(i + 1)", s.id)) }
    for id in loose { names.append(("refs/heads/lonefile/loose-" + id.prefix(10), id)) }
    guard !names.isEmpty else { throw Failure(why: "it has no commits") }

    let format = try lines(root, off, ["rev-parse", "--show-object-format"]).first ?? "sha1"
    let temporary = scratch + "/names.git"
    _ = try git(scratch, ["init.defaultRefFormat=files"], ["init", "-q", "--bare", "--template=", "--object-format=" + format, temporary])
    try Data((folder + "/objects\n").utf8).write(to: URL(fileURLWithPath: temporary + "/objects/info/alternates"))
    let list = names.sorted { $0.0.utf8.lexicographicallyPrecedes($1.0.utf8) }.map { $0.1 + " " + $0.0 }.joined(separator: "\n")
    try Data((list + "\n").utf8).write(to: URL(fileURLWithPath: temporary + "/packed-refs"))
    if let current = try lines(root, off, ["symbolic-ref", "--quiet", "HEAD"], allowFailure: true).first {
      try Data("ref: \(current)\n".utf8).write(to: URL(fileURLWithPath: temporary + "/HEAD"))
    }
    _ = try git(temporary, [], ["bundle", "create", "--quiet", bundle, "--all"])

    let restored = scratch + "/restored.git"
    _ = try git(scratch, ["init.defaultRefFormat=files"], ["clone", "-q", "--mirror", "--template=", bundle, restored], reading: "file")
    _ = try git(restored, [], ["fsck", "--connectivity-only", "--no-dangling", "--no-progress"])
    let back = Set(try lines(restored, [], ["for-each-ref", "--format=%(objectname) %(refname)"]))
    guard names.allSatisfy({ back.contains($0.1 + " " + $0.0) }) else { throw Failure(why: "the saved file didn't restore everything") }

    let count = branches.count { $0.name.hasPrefix("refs/heads/") }
    func plural(_ n: Int, _ one: String, _ many: String) -> String? { n == 0 ? nil : "\(n) \(n == 1 ? one : many)" }
    let parts = [plural(count, "branch", "branches"), plural(stashes.count, "stash", "stashes"), plural(loose.count, "loose commit", "loose commits")].compactMap { $0 }
    return Saved(tips: Array(Set(names.map(\.1))), summary: parts.isEmpty ? "Full history" : "History with " + parts.joined(separator: ", "))
  }

  private func changedFiles(_ root: String, _ off: [String]) throws -> Set<String> {
    let status = try git(
      root, off, ["status", "--porcelain=v1", "-z", "--untracked-files=no", "--ignore-submodules=all", "--no-renames"])
    return Set(status.filter { $0.count > 3 }.map { String($0.dropFirst(3)) })
  }

  /// Every file version reachable from a remote. Empty if git can't say.
  private func objectsOnRemote(_ root: String, _ off: [String], _ remotes: [String]) -> Set<String> {
    let all = try? lines(root, off, ["rev-list", "--objects"] + remotes)
    return Set((all ?? []).map { String($0.prefix { $0 != " " }) })
  }

  /// Files touched on a branch whose latest version isn't on any remote. A squash-merged branch has none.
  private func newFiles(_ root: String, _ off: [String], branch: String, notPushed: [String], onRemote: Set<String>) throws -> Int {
    let ref = "refs/heads/" + branch
    let touched = Set(
      try git(root, off, ["log", "-m", "--name-only", "--no-renames", "--no-ext-diff", "-z", "--format=", ref] + notPushed)
        .map { $0.trimmingCharacters(in: .newlines) })
    var missing = 0
    for entry in try git(root, off, ["ls-tree", "-r", "-z", ref]) {  // "mode type id<TAB>path"
      guard let tab = entry.firstIndex(of: "\t") else { continue }
      let id = entry[..<tab].split(separator: " ").last.map(String.init) ?? ""
      if touched.contains(String(entry[entry.index(after: tab)...])), !onRemote.contains(id) { missing += 1 }
    }
    return missing
  }

  /// Whether a remote is on this Mac: a folder, or a server that runs here.
  static func isLocal(_ url: String) -> Bool {
    return address(url).map { NetworkDrive.isThisMac($0.host) } ?? true
  }

  /// The computer and the path in an address. nil for a folder, and for a program that stands in for a server.
  static func address(_ url: String) -> (host: String, path: String)? {
    var s = Substring(url)
    // "helper::address"
    if let r = s.range(of: "::"), !s[..<r.lowerBound].contains(where: { "/[:@".contains($0) }) {
      if ["ext", "fd"].contains(s[..<r.lowerBound]) { return nil }
      s = s[r.upperBound...]
    }
    if s.hasPrefix("file:") { return nil }
    var host: Substring, path: Substring
    if let r = s.range(of: "://") {
      host = s[r.upperBound...].prefix { $0 != "/" }
      path = s[host.endIndex...]
    } else {
      // "me@host:path" is a server, "./odd:name" isn't. An IPv6 address has brackets around it.
      let from = s.firstIndex(of: "]") ?? s.startIndex
      guard let colon = s[from...].firstIndex(of: ":"), !s[..<colon].contains("/") else { return nil }
      (host, path) = (s[..<colon], s[s.index(after: colon)...])
    }
    if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
    host = host.hasPrefix("[") ? host.dropFirst().prefix { $0 != "]" } : host.prefix { $0 != ":" }
    return host.isEmpty ? nil : (host.lowercased(), String(path))
  }

  private static func newest(_ stamps: [String]) -> Date? {
    stamps.compactMap(Double.init).max().map(Date.init(timeIntervalSince1970:))
  }

  private static func lastContact(_ folder: String, _ remotes: [String]) -> Date? {
    let fm = FileManager.default
    var paths = [folder + "/FETCH_HEAD"]
    for r in remotes {
      let base = folder + "/logs/refs/remotes/" + r
      paths += ((try? fm.subpathsOfDirectory(atPath: base)) ?? []).map { base + "/" + $0 }
    }
    return paths.compactMap { (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }.max()
  }
}
