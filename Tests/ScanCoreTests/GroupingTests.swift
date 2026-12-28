import Foundation
import Testing
@testable import ScanCore

@Suite struct GroupingTests {
  func row(_ path: String, _ kind: Item.Kind = .file, project: String? = nil, detail: String = "") -> Row {
    Row(id: path + kind.rawValue + detail, kind: kind, path: path, verdict: .onlyHere, category: .other, isFolder: false, count: 1, size: 10,
      modified: nil, detail: detail, claims: [], impact: .high, why: "", project: project)
  }
  func shape(_ rows: [Row]) -> [String] {
    rows.groupedByFolder(home: "/h").map { switch $0 { case .row(let r): r.path; case .folder(let g): "\(g.path)\(g.isRepo ? " (repo)" : ""): \(g.rows.count)" } }
  }

  @Test func sameFolderAndSameRepo() {
    #expect(shape([row("/h/Documents/a.pdf"), row("/h/x.key"), row("/h/Documents/b.pdf")]) == ["/h/Documents: 2", "/h/x.key"])
    let r = "/h/Code/shop"
    #expect(shape([row(r, .unpushedCommits, project: r, detail: "a"), row(r, .unpushedCommits, project: r, detail: "b"), row(r + "/deep/in/.env", project: r)]) == ["/h/Code/shop (repo): 3"])
    // Scans saved before rows knew their repo.
    #expect(shape([row(r, .unpushedCommits, detail: "a"), row(r, .uncommitted)]) == ["/h/Code/shop (repo): 2"])
  }

  /// One lone row per folder shouldn't make a folder of one, and unrelated rows shouldn't be lumped under home.
  @Test func lonelyRowsJoinTheFolderAbove() {
    #expect(shape([row("/h/Work/a", .repoWithoutRemote), row("/h/Work/b", .repoWithoutRemote), row("/h/Music/one/song.wav")]) == ["/h/Work: 2", "/h/Music/one/song.wav"])
    #expect(shape([row("/h/D/1.pdf"), row("/h/D/2.pdf"), row("/h/D/tax/2024/x.pdf")]) == ["/h/D: 3"])
    #expect(shape([row("/h/a/x/1"), row("/h/b/y/2"), row("/opt/v/mysql", .database), row("/Users/Shared/z")]) == ["/h/a/x/1", "/h/b/y/2", "/opt/v/mysql", "/Users/Shared/z"])
    #expect(shape([row("/h/.zshrc"), row("/h/.vimrc")]) == ["/h: 2"])
  }

  /// Worst first has to survive grouping.
  @Test func keepsTheOrder() {
    let rows = [row("/h/k/top.p8"), row("/h/d/1"), row("/h/k/low"), row("/h/d/2"), row("/h/z.txt")]
    #expect(shape(rows) == ["/h/k: 2", "/h/d: 2", "/h/z.txt"])
    #expect(rows.groupedByFolder(home: "/h").flatMap(\.rows).count == rows.count)
    #expect(rows.groupedByFolder(home: "/h")[0].rows.map(\.path) == ["/h/k/top.p8", "/h/k/low"])
  }

  @Test func realScanKnowsProjects() throws {
    let s = try Sandbox(); try s.pushedRepo("Code/shop"); try s.commit("Code/shop", ".gitignore", ".env\n"); try s.write("Code/shop/api/.env"); try s.write("Code/shop/new.txt")
    let r = s.scan(); let g = r.rows.filter { $0.impact != .low }.groupedByFolder(home: r.home)
    #expect(g.count == 1 && g[0].rows.count == 3, "\(g.map(\.id))")
    guard case .folder(let shop) = g[0] else { Issue.record("not a folder"); return }
    #expect(shop.isRepo && shop.path.hasSuffix("/Code/shop"))
  }
}
