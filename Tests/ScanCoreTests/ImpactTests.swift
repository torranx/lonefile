import Foundation
import Testing
@testable import ScanCore

@Suite struct ImpactTests {
  static let home = "/h"
  static func assess(_ rel: String, size: Int64 = 1_000, repo: RepoContext = .outside) -> Assessment {
    let path = home + "/" + rel
    return ImpactRules(home: home).assess(
      path: path, category: Classifier(home: home).category(path: path, size: size), size: size, repo: repo)
  }

  static func outside(_ path: String) -> Impact {
    ImpactRules(home: home).assess(
      path: path, category: Classifier(home: home).category(path: path, size: 1_000), size: 1_000, repo: .outside).impact
  }

  /// A tool made these, or they can be had again, so none of them belong at the top.
  @Test(arguments: [
    ".android/debug.keystore", ".claude/daemon/control.key", ".claude/sessions/12345.0123456789abcdef.key",
    ".claude/jobs/01234567/tmp/venv/lib/python3.9/site-packages/pip/_vendor/certifi/cacert.pem",
    ".claude/jobs/89abcdef/tmp/src/app/.env.local", ".claude/shell-snapshots/a.sh",
    ".claude/plugins/marketplaces/claude-plugins-official/a.ts", ".codex/plugins/a.js", ".local/share/x/versions/1/cli.js",
    "Library/Application Support/X/data.sqlite", "Library/Developer/Xcode/UserData/a.mobileprovision",
    "Downloads/invoice.pdf", "code/lib/tests/fixtures/server.pem",
  ])
  func throwaways(rel: String) { #expect(Self.assess(rel).impact == .low, "\(rel)") }

  @Test(arguments: [
    ".aws/credentials", ".ssh/id_ed25519", ".zshrc", ".codex/config.toml", ".claude/skills/mine/SKILL.md",
    ".claude/workflows/mine.js", ".claude/mine.sh", ".config/terminal/config", "app/.env", "server/tls.key",
    "scripts/fix.py", "Work/scene.blend", "stuff/ideas.md",
  ])
  func annoying(rel: String) { #expect(Self.assess(rel).impact == .medium, "\(rel)") }

  @Test(arguments: [
    "app/release.keystore", "keys/AuthKey_ABC.p8", "certs/dist.p12", "app/.env.production", ".gnupg/private-keys-v1.d/A.key",
    "Documents/lease.pdf", "Documents/journal.md", "Pictures/2019/a.heic", "Library/Messages/chat.db", "Library/Application Support/MobileSync/Backup/x/Manifest.db",
    "Library/Developer/Xcode/Archives/2026/App.xcarchive",
  ])
  func irreplaceable(rel: String) { #expect(Self.assess(rel).impact == .high, "\(rel)") }

  @Test func ignoredKeysStillCount() {
    #expect(Self.assess("app/release.keystore", repo: .ignored).impact == .high)
    #expect(Self.assess("app/dist/bundle.js", repo: .ignored).impact == .low)
  }

  @Test func downloadedFilesRankLower() throws {
    let s = try Sandbox(); let a = try s.write("Papers/mine.pdf"); let b = try s.write("Papers/web.pdf")
    #expect(setxattr(b, "com.apple.metadata:kMDItemWhereFroms", "x", 1, 0, 0) == 0)
    let rules = ImpactRules(home: s.home)
    #expect(rules.assess(path: a, category: .documents, size: 1, repo: .outside).impact == .high)
    #expect(rules.assess(path: b, category: .documents, size: 1, repo: .outside).impact == .low)
  }

  @Test func alphabetDoesNotDecideTheTop() throws {
    let s = try Sandbox()
    try s.write(".aaa/sessions/x.key"); try s.write(".android/debug.keystore"); try s.write("aaa/.env"); try s.write("zzz/release.keystore")
    let r = s.scan()
    #expect(r.rows.first?.path == s.home + "/zzz/release.keystore")
    #expect(r.rows.filter { $0.impact == .low }.reduce(0) { $0 + $1.count } == 2)
  }

  @Test func everyItemIsAccountedFor() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.commit("repo", "new.txt"); try s.write("repo/wip.txt"); try s.write("repo/.env")
    for i in 0..<5 { try s.write("Pictures/\(i).jpg"); try s.write(".tool/cache/\(i)") }
    let r = s.scan()
    let listed = r.rows.filter { $0.verdict == .onlyHere }.reduce(0) { $0 + $1.count + $1.copies }
    #expect(listed + 1 == r.onlyHere.count)  // new.txt is spoken for by its commit's row
  }
}
