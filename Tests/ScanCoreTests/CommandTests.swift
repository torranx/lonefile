import Foundation
import Testing
@testable import ScanCore

@Suite(.serialized) struct CommandTests {
  /// Apps opened from the Dock may have only 256 files open. Leftover pipes once used those up, and every later repo failed.
  @Test func leavesNoFilesOpen() {
    @Sendable func open() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }
    let before = open()
    nonisolated(unsafe) var most = 0
    let done = DispatchSemaphore(value: 0)
    let worker = Thread {
      for _ in 0..<60 { _ = run("/usr/bin/true", [], timeout: 10); _ = run("/no/such/program", [], timeout: 10) }
      most = open()
      done.signal()
    }
    worker.start()
    done.wait()
    #expect(most - before < 40, "\(most - before) files left open")
  }

  /// DEVELOPER_DIR, for one, makes Apple's git start a program of someone else's choice, with this app's access to files.
  @Test func programsGetNoneOfOurSettings() throws {
    setenv("LONEFILE_TEST_LEAK", "1", 1); defer { unsetenv("LONEFILE_TEST_LEAK") }
    let r = try #require(run("/usr/bin/env", [], timeout: 5))
    let names = String(decoding: r.output, as: UTF8.self).split(separator: "\n").compactMap { $0.split(separator: "=").first.map(String.init) }
    #expect(Set(names).subtracting(["__CF_USER_TEXT_ENCODING"]) == ["PATH", "HOME", "USER", "LOGNAME", "TMPDIR", "LC_ALL"])
  }

  @Test func saysWhyARepoCouldNotBeRead() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.write("repo/.git/config", "[broken")
    let row = try #require(s.scan().rows.first { $0.kind == .unreadableRepo })
    #expect(row.verdict == .cantTell && row.detail.contains("config"))
  }
}
