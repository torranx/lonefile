import Foundation
import Testing
@testable import ScanCore

/// People send this to us, so no name may ever be in it.
@Suite struct TestSummaryTests {
  /// Every text that comes from the person's Mac has this in it.
  private let secret = "Sekrit"

  private func row(_ i: Int, _ verdict: Verdict, _ impact: Impact, _ claims: [Claim], count: Int = 1) -> Row {
    Row(
      id: "\(secret)\(i)", kind: .file, path: "/Users/\(secret)/\(i)", verdict: verdict, category: .documents, isFolder: false, count: count, size: 1_000, modified: nil, detail: secret,
      claims: claims, impact: impact, why: secret, others: [secret], command: secret, project: secret)
  }
  private func summary(_ r: ScanResult) -> String { TestSummary(app: "1.0 (1)", hasFullAccess: true, done: 2, copied: 3).text(r) }
  private func full(drive: CopyPlace? = nil, roots: [String]) -> ScanResult {
    var r = ScanResult(roots: roots, home: "/Users/\(secret)", started: Date(timeIntervalSince1970: 1_800_000_000), seconds: 61.6, downloadsBlocked: false, services: [], drive: drive)
    r.services = Source.allCases.flatMap { s in
      [true, false].map { on in
        var state = ServiceState(source: s, isOn: on, note: secret)
        (state.name, state.place, state.isStuck, state.isAway, state.isIgnored) = (secret, secret, on, on, !on)
        return state
      }
    }
    // The real reasons, with a name wherever one can be.
    let reasons = [secret, "Connect \(secret) to check it", "“\(secret)” on this Mac can't be opened, so a copy in there wouldn't be found", "\(secret) was disconnected during the scan"]
    r.rows = [row(1, .onlyHere, .high, []), row(2, .onlyHere, .medium, []), row(3, .onlyHere, .low, [], count: 4_000)]
      + reasons.enumerated().map { row(10 + $0.offset, .cantTell, .high, [Claim(.unknown, .drive, $0.element), Claim(.none, .git, secret)], count: 5) }
    r.skippedFolders = [.init(name: secret, files: 1, size: 1)]
    r.problem = secret
    return r
  }

  @Test func hasNoNames() {
    let stick = CopyPlace(name: secret, path: "/Volumes/\(secret)", volume: secret, mount: "/Volumes/\(secret)")
    for r in [full(roots: ["/Users/\(secret)"]), full(roots: ["/Users/\(secret)/Documents"]), full(drive: stick, roots: [stick.path]), full(drive: stick, roots: [stick.path + "/DCIM"])] {
      let text = summary(r)
      #expect(!text.localizedCaseInsensitiveContains(secret) && !text.contains("/"))
    }
  }

  @Test func saysWhatWeNeed() {
    let text = summary(full(roots: ["/Users/\(secret)"]))
    for line in [
      "Lonefile 1.0 (1), macOS ", "Scanned: This Mac, on 2027-01-15", "- Would hurt to lose: 1 item (1 file, 1 kB)", "- Probably fine to lose: 4,000 files, 1 kB", "- Couldn't be checked: 20 files",
      "- Documents: 1", "- Another drive, another reason: 5", "- Another drive, drive not connected: 5", "- Another drive, a folder on this Mac can't be opened: 5",
      "- Another drive, disconnected during the scan: 5", "- Marked as done: 2. Copied with Lonefile: 3", "- OneDrive: found, but can't be checked", "in 62 seconds",
    ] { #expect(text.contains(line), "\(line) isn't in:\n\(text)") }
  }

  /// A service that couldn't be read must not look as if it had been checked.
  @Test func doesNotSayCheckedWhenItWasNot() {
    var r = full(roots: ["/Users/\(secret)"])
    #expect(!summary(r).contains(": checked"))
    r.services = [ServiceState(source: .timeMachine, isOn: true, note: ""), ServiceState(source: .arq, isOn: true, note: "")]
    #expect(summary(r).contains("- Time Machine: checked") && summary(r).contains("- Arq: installed, but can't be checked"))
  }
}
