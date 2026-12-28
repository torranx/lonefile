import Foundation
import Testing
@testable import ScanCore

@Suite struct CloudDoubtTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private func doubt(changed: Double, touched: Double, isRunning: Bool = true) -> String? {
    let t = now.timeIntervalSince1970
    return SystemCloudStatus.appDoubt("Dropbox", modified: Int64((t - changed) * 1e9), touched: Int64((t - touched) * 1e9), now: now, isRunning: isRunning)
  }

  @Test func dropboxIsBelievedOnlyWhenItHadTimeToNotice() {
    #expect(doubt(changed: 3_600, touched: 3_580) == nil)
    #expect(doubt(changed: 20, touched: 5)?.contains("last minute") == true)
    #expect(doubt(changed: 86_400, touched: 10)?.contains("last minute") == true)  // replaced by a file with an old date
    // Edited while nothing was watching: the change is the last thing that happened to the file.
    #expect(doubt(changed: 86_400, touched: 86_400)?.contains("confirmed") == true)
    #expect(doubt(changed: 3_600, touched: 3_580, isRunning: false)?.contains("isn't running") == true)
  }

  @Test func doubtNeverCountsAsSafe() throws {
    struct Doubtful: CloudStatusReading { func read(_ path: String) -> CloudStatus { .doubtful("not sure") } }
    let s = try Sandbox()
    try s.write("Dropbox/a.pdf")
    var o = ScanOptions(roots: [s.home], home: s.home)
    (o.cloudStatus, o.cloudRoots, o.backupTools) = (Doubtful(), [CloudRoot(path: s.home + "/Dropbox", source: .dropbox, trusted: true)], [])
    let r = Scanner.scan(o)
    #expect(r.rows.map(\.verdict) == [.cantTell] && r.safe.count == 0)
  }

  @Test func aFileChangedInTheLastMinuteIsDoubted() {
    let now = Date(), second: Int64 = 1_000_000_000, t = Int64(now.timeIntervalSince1970) * second
    func doubt(_ modified: Int64, _ touched: Int64) -> Bool { SystemCloudStatus.recentDoubt("iCloud Drive", modified: t - modified * second, touched: t - touched * second, now: now) != nil }
    #expect(doubt(1, 1) && doubt(50, 50) && doubt(90_000, 1))  // the last one was given an old date
    #expect(!doubt(62, 62) && !doubt(90_000, 90_000))
  }

  /// A Desktop that iCloud syncs is still iCloud's, even when something on it changed a moment ago.
  @Test func aBusyDesktopIsStillICloud() throws {
    struct Busy: CloudStatusReading {
      func read(_ path: String) -> CloudStatus { .doubtful("changed just now") }
      func isICloud(_ path: String) -> Bool { true }
    }
    let s = try Sandbox()
    #expect(CloudRoot.find(home: s.home, status: Busy()).filter { $0.source == .iCloud && $0.trusted }.count == 2)
  }

  /// OneDrive and others can take over Desktop and Documents. Only iCloud's answers may be trusted there.
  @Test func aDesktopRunByAnotherServiceIsNotICloud() throws {
    struct Synced: CloudStatusReading {
      var isApple: Bool
      func read(_ path: String) -> CloudStatus { .item(uploaded: true) }
      func isICloud(_ path: String) -> Bool { isApple }
    }
    let s = try Sandbox()
    try s.write("Desktop/a.pdf", "a")
    for isApple in [true, false] {
      var o = ScanOptions(roots: [s.home], home: s.home)
      (o.cloudStatus, o.cloudRoots, o.backupTools) = (Synced(isApple: isApple), CloudRoot.find(home: s.home, status: Synced(isApple: isApple)), [])
      let r = Scanner.scan(o)
      #expect(r.rows.map(\.verdict) == (isApple ? [] : [.cantTell]))
    }
    #expect(!SystemCloudStatus().isICloud(s.home))
  }
}
