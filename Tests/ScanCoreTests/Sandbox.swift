import Foundation
import Testing
@testable import ScanCore

struct FakeCloud: CloudStatusReading {
  var answers: [String: CloudStatus] = [:]  // by file name
  func read(_ path: String) -> CloudStatus { answers[(path as NSString).lastPathComponent] ?? .empty }
}

/// A throwaway home folder, deleted when the test ends.
final class Sandbox {
  let home: String
  init() throws {
    let base = NSTemporaryDirectory() + "lonefile-tests-" + UUID().uuidString
    try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    let real = realpath(base, nil)!
    home = String(cString: real)
    free(real)
  }
  deinit {
    _ = run("/bin/chmod", ["-R", "u+rwx", home], timeout: 10)
    try? FileManager.default.removeItem(atPath: home)
  }

  @discardableResult func write(_ rel: String, _ text: String = "x") throws -> String {
    let path = home + "/" + rel
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    return path
  }

  @discardableResult func git(_ repo: String, _ args: String...) throws -> String {
    var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    let id = ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"]
    let r = try #require(run("/usr/bin/git", ["-C", home + "/" + repo] + id + args, environment: env, timeout: 30))
    try #require(r.status == 0, "git \(args): \(String(decoding: r.errors, as: UTF8.self))")
    return String(decoding: r.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// A repo with one commit that is on a (pretend) remote.
  func pushedRepo(_ name: String = "repo") throws {
    try write(name + "/pushed.txt")
    try git(name, "init", "-q", "-b", "main")
    try git(name, "add", ".")
    try git(name, "commit", "-qm", "first")
    try git(name, "remote", "add", "origin", "https://example.invalid/x.git")
    try markPushed(name)
  }
  func markPushed(_ name: String) throws { try git(name, "update-ref", "refs/remotes/origin/main", "HEAD") }
  func commit(_ repo: String, _ file: String, _ text: String = "x") throws {
    try write(repo + "/" + file, text)
    try git(repo, "add", file)
    try git(repo, "commit", "-qm", file)
  }

  func scan(_ rel: String = "", cloud: FakeCloud = FakeCloud(), roots: [CloudRoot] = [], tools: [ServiceState] = []) -> ScanResult {
    var o = ScanOptions(roots: [rel.isEmpty ? home : home + "/" + rel], home: home)
    o.cloudStatus = cloud
    o.cloudRoots = roots
    o.backupTools = tools
    return Scanner.scan(o)
  }
}

extension ScanResult {
  /// The row for a path, or the folder row that covers it. nil means it wasn't reported, so it's Safe or skipped.
  func row(_ rel: String) -> Row? {
    let path = home + "/" + rel
    return rows.first { $0.path == path } ?? rows.first { $0.isFolder && path.hasPrefix($0.path + "/") }
  }
  func finding(_ text: String) -> Row? { rows.first { $0.detail.contains(text) } }
}
