import Foundation
import Testing
@testable import ScanCore

@Suite struct PlacesTests {
  func scan(_ s: Sandbox, _ roots: [String], home: String) -> ScanResult {
    var o = ScanOptions(roots: roots, home: home); o.cloudRoots = []; o.backupTools = []; o.cloudStatus = FakeCloud()
    return Scanner.scan(o)
  }

  @Test func severalPlacesInOneScan() throws {
    let s = try Sandbox(); try s.write("home/a.pdf"); try s.write("shared/b.pdf"); try s.write("home/x/c.pdf")
    let r = scan(s, [s.home + "/home", s.home + "/shared"], home: s.home + "/home")
    #expect(r.onlyHere.count == 3 && r.filesSeen == 3 && r.roots.count == 2)
    #expect(r.rows.contains { $0.path.hasSuffix("/shared/b.pdf") })
  }

  /// Homebrew's folder is a git repo that ignores var, which must not make a database look unimportant.
  @Test func databaseInsideAnIgnoringRepo() throws {
    let s = try Sandbox(); try s.write("brew/.gitignore", "var/\n"); try s.git("brew", "init", "-q", "-b", "main")
    for f in ["ibdata1", "mysql/db.ibd", "sys/x.ibd", "performance_schema/y", "#innodb_temp/t", "shop/orders.ibd", "blog/posts.ibd"] { try s.write("brew/var/mysql/" + f) }
    try s.write("brew/var/log/mysql.log")
    let r = scan(s, [s.home + "/brew/var"], home: s.home + "/home")
    let db = try #require(r.rows.first { $0.kind == .database })
    #expect(db.detail == "MySQL databases" && db.why.hasPrefix("2 databases you created") && db.impact == .medium && db.verdict == .onlyHere)
    #expect(db.command?.hasPrefix("mysqldump") == true)
    #expect(r.onlyHere.count == 2)  // the database is one item, the log another
  }

  @Test func databaseEngines() throws {
    let s = try Sandbox(); let c = Classifier(home: s.home)
    try s.write("pg/PG_VERSION"); try s.write("pg/base/1/a"); try s.write("pg/base/5/a"); try s.write("pg/base/16384/a")
    try s.write("maria/ibdata1"); try s.write("maria/aria_log_control"); try s.write("maria/mysql/a")
    try s.write("mongo/WiredTiger"); try s.write("mongo/WiredTiger.wt"); try s.write("plain/base/16384/a")
    #expect(c.database(at: s.home + "/pg") == Database(engine: "PostgreSQL", own: 1))
    #expect(c.database(at: s.home + "/maria") == Database(engine: "MariaDB", own: 0))
    #expect(c.database(at: s.home + "/mongo") == Database(engine: "MongoDB", own: nil))
    #expect(c.database(at: s.home + "/plain") == nil)
    let rules = ImpactRules(home: s.home)
    #expect(rules.assess(database: .init(engine: "MySQL", own: 0)).impact == .low)
    #expect(rules.assess(database: .init(engine: "PostgreSQL", own: 0)).impact == .medium)
  }

  @Test func placesOutsideHome() {
    #expect(ImpactTests.outside("/opt/homebrew/var/log/x.log") == .low)
    #expect(ImpactTests.outside("/opt/homebrew/var/db/redis/dump.rdb") == .medium)
    #expect(ImpactTests.outside("/Users/Shared/App/state.bin") == .low)
    #expect(ImpactTests.outside("/Users/Shared/Wedding.mov") == .high)
    #expect(Scanner.defaultPlaces(home: "/h").first == "/h")
  }

  func options(_ s: Sandbox) -> ScanOptions {
    var o = ScanOptions(roots: [s.home], home: s.home); o.cloudRoots = []; o.backupTools = []; return o
  }

  @Test func recheckAfterPushing() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", "n.txt", "unique"); try s.write("other/a.pdf")
    let r = s.scan(); let row = try #require(r.finding("unpushed"))
    #expect(Scanner.recheck(row, in: r, options: options(s)).rows.map(\.id) == r.rows.map(\.id))  // nothing fixed yet
    try s.markPushed("repo")
    let after = Scanner.recheck(row, in: r, options: options(s))
    #expect(after.finding("unpushed") == nil && after.rows.count == r.rows.count - 1)
    #expect(after.rows.contains { $0.path.contains("/other") })
  }

  @Test func recheckOneFile() throws {
    let s = try Sandbox(); let key = try s.write("keys/a.p8"); try s.write("keys/b.p8")
    let r = s.scan(); let row = try #require(r.rows.first { $0.path == key })
    #expect(Scanner.recheck(row, in: r, options: options(s)).rows.map(\.id) == r.rows.map(\.id))
    try FileManager.default.removeItem(atPath: key)
    let after = Scanner.recheck(row, in: r, options: options(s))
    #expect(after.rows.count == 1 && after.onlyHere.count == 1)
  }

  @Test func recheckingAFolderRowKeepsItOneRow() throws {
    let s = try Sandbox(); for i in 0..<5 { try s.write("Pictures/trip/\(i).jpg") }; try s.write("Pictures/other.pdf")
    let r = s.scan(); let row = try #require(r.rows.first { $0.isFolder })
    #expect(row.count > 1)
    let after = Scanner.recheck(row, in: r, options: options(s))
    #expect(after.rows.map(\.id) == r.rows.map(\.id))
    #expect(Scanner.outcome(of: row, before: r, after: after) == .same)
  }

  @Test func recheckingAPackageOrAWholeFolder() throws {
    let s = try Sandbox(); for f in ["a", "b", "c"] { try s.write("Lib/Old.photoslibrary/\(f)") }; try s.write("Lib/k.p8"); try s.write("Lib/j.p8")
    let r = s.scan(); let package = try #require(r.rows.first { $0.kind == .package })
    #expect(Scanner.recheck(package, in: r, options: options(s)).rows.map(\.id) == r.rows.map(\.id))
    #expect(Scanner.recheck(path: s.home + "/Lib", in: r, options: options(s)).rows.map(\.id) == r.rows.map(\.id))
  }

  @Test func recheckKeepsOtherRowsInTheSameRepo() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", "n.txt", "unique"); try s.commit("repo", ".gitignore", ".env\n"); let env = try s.write("repo/.env")
    let r = s.scan(); let row = try #require(r.rows.first { $0.path == env })
    let after = Scanner.recheck(row, in: r, options: options(s))
    #expect(after.rows.map(\.id) == r.rows.map(\.id))
  }
}
