import Foundation
import Synchronization
import Testing
@testable import ScanCore

@Suite struct ScannerTests {
  @Test func verdictOrder() {
    func c(_ k: Claim.Kind) -> Claim { Claim(k, .git, "") }
    #expect(Verdict.resolve([c(.none), c(.unknown), c(.confirmed)]) == .safe)
    #expect(Verdict.resolve([c(.none), c(.unknown)]) == .cantTell)
    #expect(Verdict.resolve([c(.none)]) == .onlyHere)
    #expect(Verdict.resolve([]) == .onlyHere)
  }

  @Test func cloudAnswers() throws {
    let s = try Sandbox()
    for n in ["up.txt", "waiting.txt", "empty.txt", "never.txt", "error.txt", "half.txt"] { try s.write("Cloud/" + n) }
    let cloud = FakeCloud(answers: [
      "up.txt": .item(uploaded: true), "waiting.txt": .item(uploaded: false), "never.txt": .notCloudItem,
      "error.txt": .failed(1), "half.txt": .item(uploaded: nil),
    ])
    let r = s.scan(cloud: cloud, roots: [.init(path: s.home + "/Cloud", source: .dropbox, trusted: true)])
    #expect(r.row("Cloud/up.txt") == nil && r.safe.count == 1)
    #expect(r.row("Cloud/waiting.txt")?.verdict == .onlyHere)
    #expect(r.row("Cloud/never.txt")?.verdict == .onlyHere)
    for n in ["empty.txt", "error.txt", "half.txt"] { #expect(r.row("Cloud/" + n)?.verdict == .cantTell) }
  }

  @Test func untestedCloudIsNeverSafe() throws {
    let s = try Sandbox(); try s.write("Cloud/a.docx")
    let r = s.scan(
      cloud: FakeCloud(answers: ["a.docx": .item(uploaded: true)]),
      roots: [.init(path: s.home + "/Cloud", source: .oneDrive, trusted: false)])
    #expect(r.row("Cloud/a.docx")?.verdict == .cantTell)
    #expect(r.row("Cloud/a.docx")?.why == "A document that may have no other copy")  // it may well have one
  }

  @Test func fileOutsideCloudFolderIgnoresCloudAnswer() throws {
    let s = try Sandbox(); try s.write("a.txt")
    #expect(s.scan(cloud: FakeCloud(answers: ["a.txt": .item(uploaded: true)])).safe.count == 0)
  }

  @Test func backupToolWeCannotReadMeansCantTell() throws {
    let s = try Sandbox(); try s.write("a.txt")
    let r = s.scan(tools: [.init(source: .timeMachine, isOn: true, note: "Can't check")])
    #expect(r.row("a.txt")?.verdict == .cantTell && r.onlyHere.count == 0)
  }

  @Test func folderWithoutPermission() throws {
    let s = try Sandbox(); try s.write("ok.txt"); try s.write("locked/secret.txt")
    _ = run("/bin/chmod", ["000", s.home + "/locked"], timeout: 5)
    let r = s.scan()
    #expect(r.row("locked")?.verdict == .cantTell)
    #expect(r.row("ok.txt")?.verdict == .onlyHere)
  }

  @Test func replaceableFoldersAreCountedNotHidden() throws {
    let s = try Sandbox()
    try s.write("app/package.json"); try s.write("app/node_modules/x/index.js"); try s.write("app/node_modules/y.js")
    try s.write("keep/node_modules/mine.js"); try s.write("notrust/target/report.pdf")
    let r = s.scan()
    #expect(r.skipped.count == 2)
    #expect(r.skippedFolders.map(\.name) == ["node_modules"])
    #expect(r.row("keep/node_modules/mine.js") != nil && r.row("notrust/target/report.pdf") != nil)
  }

  @Test func downloadedPackagesAndBuildOutputAreSkipped() throws {
    let s = try Sandbox()
    try s.write("php/composer.json"); try s.write("php/vendor/composer/installed.json"); try s.write("php/vendor/lib/a.php")
    try s.write("rb/Gemfile"); try s.write("rb/vendor/bundle/ruby/a.rb"); try s.write("js/vendor/mine.js")
    try s.write("pk/workspace-state.json"); try s.write("pk/checkouts/lib/a.swift")
    try s.write("out/ModuleCache.noindex/a.pcm"); try s.write("out/Build/x.o")
    try s.write("rn/ios/Podfile"); try s.write("rn/ios/build/generated/a.h")
    try s.write("own/vendor/patched.php"); try s.write("own/checkouts/a.txt"); try s.write("own/build/thesis.pdf")
    // Build output put inside the project. Only that is replaceable.
    try s.write("ios/ModuleCache.noindex/a.pcm"); try s.write("ios/Build/Intermediates.noindex/b.o"); try s.write("ios/Build/Products/App.txt"); try s.write("ios/Main.swift")
    let r = s.scan()
    for p in ["php/vendor/lib/a.php", "rb/vendor/bundle/ruby/a.rb", "pk/checkouts/lib/a.swift", "out/Build/x.o", "rn/ios/build/generated/a.h", "ios/Build/Products/App.txt"] {
      #expect(r.row(p) == nil, "\(p)")
    }
    for p in ["js/vendor/mine.js", "own/vendor/patched.php", "own/checkouts/a.txt", "own/build/thesis.pdf", "ios/Main.swift"] {
      #expect(r.row(p)?.verdict == .onlyHere, "\(p)")
    }
    #expect(r.skipped.count == 10)
  }

  @Test func oldKeysStillComeFirst() throws {
    let s = try Sandbox(); try s.write("a/fresh.swift"); try s.write("a/note.txt")
    let key = try s.write("z/release.keystore")
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_500_000_000)], ofItemAtPath: key)
    #expect(s.scan().rows.first?.path == key)
  }

  @Test func foldersFoldButKeysStayVisible() throws {
    let s = try Sandbox()
    for i in 0..<20 { try s.write("Photos/2024/\(i).jpg") }
    try s.write("Photos/server.pem")
    let r = s.scan()
    #expect(r.rows.count == 2)
    #expect(r.rows.last?.category == .keys)
    let folder = r.rows.first
    #expect(folder?.path == s.home + "/Photos" && folder?.count == 20 && folder?.category == .media)
    #expect(r.onlyHere.count == 21)
  }

  @Test func folderRowCountsOnlyWhatIsNotSafe() throws {
    let s = try Sandbox(); try s.write("Cloud/up.txt"); try s.write("Cloud/a.txt"); try s.write("Cloud/b.txt")
    let cloud = FakeCloud(answers: ["up.txt": .item(uploaded: true), "a.txt": .notCloudItem, "b.txt": .notCloudItem])
    let r = s.scan(cloud: cloud, roots: [.init(path: s.home + "/Cloud", source: .iCloud, trusted: true)])
    #expect(r.rows.count == 1 && r.rows.first?.count == 2 && r.safe.count == 1)
  }

  @Test func packageIsOneItem() throws {
    let s = try Sandbox(); try s.write("My.photoslibrary/a/1.heic"); try s.write("My.photoslibrary/b/2.heic")
    let r = s.scan()
    #expect(r.cantTell.count == 1 && r.rows.first?.category == .media)
  }

  /// iCloud Photos may have a Photos library, but not other photos or films.
  @Test func photosLibrariesMayBeInTheCloud() throws {
    let s = try Sandbox(); let library = try s.write("Pictures/My.photoslibrary/a/1.heic").components(separatedBy: "/a/")[0]
    try s.write("Pictures/Lisbon/2.heic"); try s.write("Movies/Cut.fcpbundle/c")
    let r = s.scan(), row = r.rows.first { $0.path == library }
    #expect(row?.verdict == .cantTell && row?.impact == .high && row?.advice.hasPrefix("Look in Photos") == true && r.onlyHere.count == 2)
    var o = ScanOptions(roots: [s.home], home: s.home); (o.cloudRoots, o.backupTools, o.ignored) = ([], [], [.iCloudPhotos])
    #expect(Scanner.scan(o).onlyHere.count == 3)
  }

  @Test func categories() {
    let c = Classifier(home: "/h")
    #expect(c.category(path: "/h/.ssh/id_ed25519", size: 400) == .keys)
    #expect(c.category(path: "/h/.ssh/id_ed25519.pub", size: 100) == .other)
    #expect(c.category(path: "/h/p/.env.local", size: 10) == .keys)
    #expect(c.category(path: "/h/p/.env.example", size: 10) == .code)
    #expect(c.category(path: "/h/server.key", size: 1_700) == .keys)
    #expect(c.category(path: "/h/Talk.key", size: 5_000_000) == .documents)
    #expect(c.category(path: "/h/Library/Application Support/X/data.sqlite", size: 10) == .appData)
    #expect(c.category(path: "/h/Library/CloudStorage/Dropbox/a.pdf", size: 10) == .documents)
  }

  @Test func namesCannotControlTheTerminal() throws {
    let s = try Sandbox(); try s.write("bad\u{1B}[2Jname.txt")
    #expect(!s.scan().text().contains("\u{1B}"))
  }

  @Test func reportsProgress() throws {
    let s = try Sandbox(); try s.pushedRepo()
    let seen = Mutex<[ScanProgress]>([])
    var o = ScanOptions(roots: [s.home], home: s.home)
    o.cloudRoots = []; o.backupTools = []; o.progress = { p in seen.withLock { $0.append(p) } }
    _ = Scanner.scan(o)
    #expect(seen.withLock { $0 } == [.finding(files: 0), .repos(done: 1, of: 1), .checking(files: 1)])
  }

  @Test func stoppingReturnsNothingToShow() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.write("a.pdf")
    var o = ScanOptions(roots: [s.home], home: s.home)
    o.cloudRoots = []; o.backupTools = []; o.shouldStop = { true }
    let r = Scanner.scan(o)
    #expect(r.wasStopped && r.rows.isEmpty)
  }

  @Test func rowsAreStableAndSurviveSaving() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", "n.txt", "unique"); try s.write("repo/wip.txt"); try s.write("repo/.env")
    try s.write("a.pdf"); try s.write(".tool/x")
    let r = s.scan(), again = s.scan()
    #expect(Set(r.rows.map(\.id)).count == r.rows.count)
    #expect(r.rows.map(\.id) == again.rows.map(\.id))
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
    #expect(try d.decode(ScanResult.self, from: Data(r.json().utf8)).rows.map(\.id) == r.rows.map(\.id))
  }

  @Test func suggestedCommandIsSafeToPaste() throws {
    #expect(shellQuoted("it's $(x)") == "'it'\\''s $(x)'")
    let s = try Sandbox(); try s.pushedRepo("my repo"); try s.commit("my repo", "n.txt", "unique")
    #expect(s.scan().finding("unpushed")?.command == "git -C '\(s.home)/my repo' push -u 'origin' 'main'")
  }

  @Test func reportEscapesNamesAndLeavesOutDismissed() throws {
    let s = try Sandbox(); try s.write("Documents/<img src=x>.pdf"); try s.write("Pictures/me.jpg")
    let r = s.scan()
    #expect(!r.html().contains("<img") && r.html().contains("&lt;img"))
    #expect(!r.html(dismissed: Set(r.rows.map(\.id))).contains("me.jpg"))
  }

  @Test func totalsModeShowsNoNames() throws {
    let s = try Sandbox(); try s.write("private-name.pdf")
    #expect(!s.scan().text(showPaths: false).contains("private-name"))
  }

  @Test func scanChangesNothing() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", "new.txt")
    try s.write("repo/pushed.txt", "edited"); try s.write("repo/.env"); try s.write("docs/a.pdf")
    // Same content, new date: the case where a plain `git status` rewrites its index.
    try s.write("repo/new.txt")
    let before = try snapshot(s.home)
    _ = s.scan()
    #expect(try snapshot(s.home) == before)
    #expect(before.count > 20)
  }

  private func snapshot(_ root: String) throws -> [String: String] {
    var out: [String: String] = [:]
    for rel in try FileManager.default.subpathsOfDirectory(atPath: root) {
      var st = stat()
      #expect(lstat(root + "/" + rel, &st) == 0)
      let isFile = st.st_mode & S_IFMT == S_IFREG
      let body = isFile ? try Data(contentsOf: URL(fileURLWithPath: root + "/" + rel)).base64EncodedString() : ""
      out[rel] = "\(st.st_mode) \(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec) \(st.st_ctimespec.tv_sec).\(st.st_ctimespec.tv_nsec) \(body)"
    }
    return out
  }

  /// An empty folder has nothing to lose, whatever its name ends in. macOS makes some of these for itself.
  @Test func emptyPackagesArentListed() throws {
    let s = try Sandbox(), fm = FileManager.default
    func make(_ p: String) throws { try fm.createDirectory(atPath: s.home + "/" + p, withIntermediateDirectories: true) }
    try make("Empty.app/Data")
    try s.write("Full.app/Index.zip")
    try make("Zero.app")
    fm.createFile(atPath: s.home + "/Zero.app/a", contents: Data())
    try make("Link.app")
    try fm.createSymbolicLink(atPath: s.home + "/Link.app/a", withDestinationPath: "/nowhere")
    try make("Closed.app/Data")
    chmod(s.home + "/Closed.app/Data", 0)
    defer { chmod(s.home + "/Closed.app/Data", 0o755) }
    var o = ScanOptions(roots: [s.home], home: s.home)
    (o.cloudStatus, o.cloudRoots, o.backupTools) = (FakeCloud(), [], [])
    let listed = Scanner.scan(o).rows.map(\.path).joined(separator: "\n")
    #expect(!listed.contains("Empty.app"))
    for name in ["Full", "Zero", "Link", "Closed"] { #expect(listed.contains(name + ".app"), "\(name)") }
  }
}
