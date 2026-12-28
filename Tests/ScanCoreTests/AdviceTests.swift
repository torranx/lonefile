import Foundation
import Testing
@testable import ScanCore

@Suite struct AdviceTests {
  func options(_ s: Sandbox) -> ScanOptions {
    var o = ScanOptions(roots: [s.home], home: s.home); o.cloudRoots = []; o.backupTools = []; return o
  }
  func age(_ path: String, days: Double) throws {
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: path)
  }

  /// Hiding today's work in a repo must not hide next week's.
  @Test func doneComesBackWhenFilesChange() throws {
    let s = try Sandbox(); try s.pushedRepo(); let a = try s.write("repo/a.txt"); try age(a, days: 5)
    let marked = Date().addingTimeInterval(-86_400)
    let first = try #require(s.scan().rows.first { $0.kind == .uncommitted })
    #expect(first.isStillDone(.init(date: marked)) && !first.isStillDone(nil))
    try s.write("repo/b.txt")
    let later = try #require(s.scan().rows.first { $0.kind == .uncommitted })
    #expect(later.id == first.id && !later.isStillDone(.init(date: marked)))
  }

  /// A file moved into a folder keeps its old date.
  @Test func doneComesBackWhenThereIsMore() throws {
    let s = try Sandbox(); for n in ["a", "b", "c"] { try age(try s.write("Trip/\(n).jpg"), days: 50) }
    let row = try #require(s.scan().rows.first), mark = DoneMark(date: Date().addingTimeInterval(-86_400), count: row.count, size: row.size)
    #expect(row.isStillDone(mark))
    try age(try s.write("Trip/d.jpg"), days: 40)
    #expect(try !#require(s.scan().rows.first).isStillDone(mark))
  }

  /// Marked while it couldn't be checked, and known to be only here since the drive was connected.
  @Test func doneSurvivesAnotherAnswer() throws {
    let s = try Sandbox(); try s.write("Trip/a.jpg")
    let tool = ServiceState(source: .carbonite, isOn: true, note: "")
    let unsure = try #require(s.scan(tools: [tool]).rows.first), known = try #require(s.scan().rows.first)
    #expect(unsure.verdict == .cantTell && known.verdict == .onlyHere && unsure.id != known.id)
    #expect(unsure.otherIDs == [known.id] && known.otherIDs == [unsure.id])
  }

  @Test func outcomes() throws {
    let s = try Sandbox(); try s.pushedRepo(); try s.write("repo/a.txt"); try s.write("repo/b.txt"); let key = try s.write("k/a.p8"); try s.write("z/keep.pdf")
    let r = s.scan(); let work = try #require(r.rows.first { $0.kind == .uncommitted })
    func again(_ row: Row, _ r: ScanResult) -> (ScanResult, RecheckOutcome) {
      let after = Scanner.recheck(row, in: r, options: options(s)); return (after, Scanner.outcome(of: row, before: r, after: after))
    }
    #expect(again(work, r).1 == .same)
    try s.git("repo", "add", "a.txt"); try s.git("repo", "commit", "-qm", "a")
    let (half, left) = again(work, r)  // one file still uncommitted, and the commit isn't pushed
    guard case .changed = left else { Issue.record("expected changed, got \(left)"); return }
    #expect(half.rows.contains { $0.kind == .unpushedCommits } && half.rows.contains { $0.kind == .uncommitted })
    try s.git("repo", "add", "."); try s.git("repo", "commit", "-qm", "b"); try s.markPushed("repo")
    #expect(again(work, r).1 == .hasCopy)
    let row = try #require(r.rows.first { $0.path == key })
    try FileManager.default.removeItem(atPath: key)
    #expect(again(row, r).1 == .gone)
  }

  @Test func everyRowSaysWhatToDo() throws {
    let s = try Sandbox(); try s.write("k/a.p8"); try s.write("d/lease.pdf"); try s.write("local/x"); try s.git("local", "init", "-q", "-b", "main")
    let r = s.scan()
    #expect(!r.rows.isEmpty && r.rows.allSatisfy { !$0.advice.isEmpty })
    #expect(r.rows.first { $0.path.hasSuffix("a.p8") }?.advice.contains("password manager") == true)
    #expect(r.html().contains("password manager"))
  }

  @Test(arguments: [
    ("Push the branch, then check again. If you don't need the work, mark it as done.", "Push the branch", "Then check again. If you don't need the work, mark it as done."),
    ("You can probably leave this. If something in it matters, copy it.", "You can probably leave this", "If something in it matters, copy it."),
    ("Copy it to iCloud Drive, Dropbox, Google Drive or another drive.", "Copy it somewhere else", "iCloud Drive, Dropbox, Google Drive or another drive."),
    ("Leave it.", "Leave it", ""),
  ]) func adviceIsAHeadingAndTheRest(_ advice: String, _ first: String, _ rest: String) { #expect(Row.pair(advice) == (first, rest)) }

  @Test func readsScansSavedByTheFirstVersion() throws {
    let s = try Sandbox(); try s.write("d/lease.pdf"); let r = s.scan()
    var old = try #require(try JSONSerialization.jsonObject(with: Data(try r.json().utf8)) as? [String: Any])
    #expect(try ScanResult.load(Data(try r.json().utf8)).rows.map(\.id) == r.rows.map(\.id))
    old["roots"] = nil; old["filesSeen"] = nil; old["root"] = s.home
    let back = try ScanResult.load(JSONSerialization.data(withJSONObject: old))
    #expect(back.roots == [s.home] && back.rows.map(\.id) == r.rows.map(\.id))
  }
}
