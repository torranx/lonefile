import AppKit
import ScanCore
import SwiftUI
import Synchronization

struct Notice: Identifiable, Equatable {
  let id = UUID()
  var text: String
  var icon = "checkmark.circle.fill"
  var canUndo = false
}

@Observable
final class AppModel {
  enum Phase { case start, scanning, results }

  private(set) var phase = Phase.start
  /// The list that's showing.
  var result: ScanResult? { didSet { edition += 1 } }
  /// The other lists: the latest one for each drive or folder that was scanned.
  var others: [ScanResult] = [] { didSet { edition += 1 } }
  /// Lists of drives that aren't connected now.
  var away: Set<String> = []
  /// Goes up whenever the list changes, so that a check that took a while notices when its answer is out of date.
  @ObservationIgnored private(set) var edition = 0
  var services: [ServiceState] = []
  var checking: Row.ID?
  var hasFullAccess = false
  /// What to scan: a folder, or a whole drive. nil means this Mac: home, plus the places outside it where people's files live.
  struct Target: Equatable {
    var folder: URL
    /// The drive it's on, when that isn't this Mac's own.
    var drive: CopyPlace?
    var isWholeDrive: Bool { drive?.path == folder.path }
    /// "LaCie", "LaCie/Photos" or "~/Documents".
    var name: String { isWholeDrive ? drive!.name : shortPath(folder.path, home: NSHomeDirectory()) }
    /// The same thing where it is now, because a drive can come back in another place. nil when its drive isn't connected.
    var current: Target? {
      guard let drive else { return self }
      guard let now = drive.current.map(realPath) else { return nil }
      var moved = drive
      (moved.path, moved.mount) = (now, now)
      return Target(folder: URL(fileURLWithPath: now + folder.path.dropFirst(drive.path.count)), drive: moved)
    }
  }
  var target: Target?
  /// Connected drives that can be scanned.
  var drives: [CopyPlace] = []

  // Scanning
  private(set) var steps = ScanSteps()
  private(set) var scanStarted = Date()

  // Where else to look. The work is in Backups.swift.
  var backups: [CopyPlace] = []
  var ignored: Set<Source> = []
  private(set) var compared = Comparisons()

  // Results
  /// The first page. Nothing counts as selected there, so a menu command can't act on a list that isn't showing.
  var showsOverview = true
  var bucket = Bucket.high {
    didSet {
      showsOverview = false
      if bucket != oldValue { search = ""; kind = nil; selectFirst() }
    }
  }
  var selection: Set<Row.ID> = []
  var search = "" { didSet { if search != oldValue { keepPlace() } } }
  var kind: ScanCore.Category? { didSet { if kind != oldValue { keepPlace() } } }
  var order = RowOrder.worst
  /// Gather rows from the same folder or repo.
  var byFolder = UserDefaults.standard.object(forKey: "byFolder") as? Bool ?? true {
    didSet {
      guard byFolder != oldValue else { return }
      let kept = selectedRows.first?.id
      if saves { UserDefaults.standard.set(byFolder, forKey: "byFolder") }
      if let kept { reveal(kept) } else { selectFirst() }
    }
  }
  private var openFolders: Set<String> = []
  var preview: URL?
  /// Everything the arrow keys can go through in Quick Look.
  private(set) var previews: [URL] = []
  /// Each list as it was when its scan ended.
  private var starts: [String: ScanStart] = [:]
  private(set) var buckets: [Bucket: [Row]] = [:]
  private(set) var done: [Row.ID: DoneMark] = [:]
  private var listed: Set<Row.ID> = []

  // Copying. The work is in Copying.swift.
  var copies: [CopyRecord] = []
  var places: [CopyPlace] = []
  /// Where the last copy went, so the next one takes one click.
  var lastPlace: CopyPlace?
  /// A folder the person picked, kept in the menu.
  var chosenPlace: CopyPlace?
  var copying: CopyState?
  var queue: [CopyRequest] = []
  var question: CopyRequest?
  @ObservationIgnored var copyStop: StopFlag?
  @ObservationIgnored var uploadsLeft: [UUID: [String]] = [:]
  @ObservationIgnored var isWatchingUploads = false
  /// Copies the service says it can't upload.
  var troubles: [UUID: UploadTrouble] = [:]
  /// Copies with missing files, as of the last Check Copy.
  var missing: [UUID: Int] = [:]
  /// Rows whose upload finished during a scan, to look at when it ends.
  @ObservationIgnored var late: [Row] = []

  var notice: Notice?
  var problem: String?
  var confirmingDelete = false
  /// The list to delete, once the person says yes.
  var deleting: ScanResult?
  @ObservationIgnored weak var undoManager: UndoManager?

  private var stopFlag: StopFlag?
  @ObservationIgnored private var serviceCheck: Task<Void, Never>?
  let isDemo = ProcessInfo.processInfo.environment["LONEFILE_DEMO"] != nil
  /// Off while taking pictures, so a test never touches the real last scan.
  let saves = !isTest("LONEFILE_SNAPSHOTS") && ProcessInfo.processInfo.environment["LONEFILE_DEMO"] == nil

  /// Settings for tests do nothing in the app that people get.
  nonisolated static func isTest(_ name: String) -> Bool {
    #if DEBUG
      ProcessInfo.processInfo.environment[name] != nil
    #else
      false
    #endif
  }

  init() {
    if isDemo {
      result = Demo.result
      services = Demo.services
      (places, drives) = (Demo.places, Demo.drives)
    } else {
      if saves {
        others = Store.lists.load()
        starts = Store.loadStarts(for: others)
        let shown = Store.loadShown()
        if let i = others.firstIndex(where: { $0.listID == shown }) ?? others.indices.first { result = others.remove(at: i) }
        done = Store.loadDone()
        copies = CopyLog.load()
        lastPlace = Store.loadPlace("lastPlace")
        chosenPlace = Store.loadPlace("chosenPlace")
        (backups, ignored, compared) = (Store.loadBackups(), Store.loadIgnored(), Comparisons(Comparisons.file()))
      }
      checkAccess()
      refreshServices()
      findPlaces()
      watchDrives()
      watchUploads()
    }
    if result != nil { showLastResults() }
    regroup()
    // Scans from before this was kept count from now.
    if let r = result, starts[r.listID]?.isAbout(r) != true { noteStart() }
    selectFirst()
    checkReturned()
    checkOriginals()
    #if DEBUG
      if ProcessInfo.processInfo.environment["LONEFILE_DEMO"] == "scanning" { showScanning() }
    #endif
  }

  // MARK: Scanning

  func scan() {
    guard phase != .scanning, copying == nil else { return }
    if isDemo { phase = .results; return }
    if let t = target {
      guard let now = t.current else { problem = "\(t.drive!.name) isn't connected. Connect it, then scan again."; return }
      guard FileManager.default.fileExists(atPath: now.folder.path) else { problem = "That folder isn't there any more. Choose another one."; return }
      target = now
    }
    var options = scanOptions(target.map { [$0.folder.path] })
    options.drive = nil  // found again, because another drive can be there now
    let last = lastScan
    steps = ScanSteps(expected: last.flatMap { $0.filesSeen > 0 ? $0.filesSeen : nil }, seconds: last?.seconds)
    scanStarted = Date()
    notice = nil
    phase = .scanning
    let flag = StopFlag()
    stopFlag = flag
    options.shouldStop = { flag.isSet }
    options.progress = { [weak self] p in
      Task { @MainActor in if let self, self.stopFlag === flag { self.steps.update(p) } }
    }
    let ready = options
    Task {
      let r = await Self.run(ready)
      guard stopFlag === flag else { return }
      stopFlag = nil
      if r.wasStopped { (phase, problem) = (.start, r.problem ?? problem); return finishLate() }
      open(r)
      noteStart()
      phase = .results
      save()
      finishLate()
      if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }
  }

  @concurrent private static func run(_ options: ScanOptions) async -> ScanResult { ScanCore.Scanner.scan(options) }
  func refreshServices() {
    if isDemo { return }
    serviceCheck?.cancel()
    serviceCheck = Task {
      let found = await Self.findServices(backups, ignored, target?.drive)
      // An older check can finish last.
      if !Task.isCancelled { services = found }
    }
  }
  @concurrent private static func findServices(_ backups: [CopyPlace], _ ignored: Set<Source>, _ drive: CopyPlace?) async -> [ServiceState] {
    ScanCore.Scanner.services(backups: backups, ignored: ignored, drive: drive)
  }

  /// Sets what to scan next. nil means this Mac.
  func choose(_ url: URL?) {
    guard let url else {
      target = nil
      return refreshServices()
    }
    Task {
      switch await Self.findDrive(url.path) {
      case .success(let drive):
        // A folder in Finder can be a link to one somewhere else.
        target = Target(folder: URL(fileURLWithPath: realPath(url.path)), drive: drive)
        refreshServices()
      case .failure(let e): problem = e.text
      }
    }
  }
  @concurrent private static func findDrive(_ path: String) async -> Result<CopyPlace?, CopyProblem> {
    do { return .success(try CopyPlace.drive(of: path, allowDiskImages: allowsDiskImages)) } catch { return .failure(error) }
  }

  func cancel() {
    stopFlag?.set()
    stopFlag = nil
    if result == nil { phase = .start } else { showLastResults() }
    finishLate()
  }

  #if DEBUG
    /// For a picture of the screen.
    func showScanning() {
      steps = ScanSteps(current: 1, files: 957_437, reposDone: 18, reposTotal: 31)
      (scanStarted, phase) = (Date().addingTimeInterval(-41), .scanning)
    }
  #endif

  /// Scan Again repeats the scan that's shown, whatever was chosen on the start screen since.
  func showLastResults() {
    guard let r = result else { return }
    target = r.target
    phase = .results
  }

  // MARK: Several lists

  /// Every list, always in the same order: this Mac first, then the rest by name.
  var lists: [ScanResult] {
    ([result].compactMap { $0 } + others).sorted { a, b in
      a.listID.isEmpty || !b.listID.isEmpty && a.title.localizedStandardCompare(b.title) == .orderedAscending
    }
  }
  /// The last scan of what's chosen on the start screen.
  var lastScan: ScanResult? {
    let id = ScanResult.listID(folder: target?.folder.path, drive: target?.drive)
    return result?.listID == id ? result : others.first { $0.listID == id }
  }

  /// Shows another list. Nothing is scanned.
  func show(_ id: String) {
    guard phase != .scanning else { return }
    if let r = others.first(where: { $0.listID == id }) {
      open(r)
      if starts[id]?.isAbout(r) != true { noteStart() }
    }
    showLastResults()
    showsOverview = true
  }

  /// Puts a list on screen, in place of the last one about the same thing. The one that was showing is kept.
  private func open(_ r: ScanResult) {
    let id = r.listID, old = result
    others.removeAll { $0.listID == id }
    if let old, old.listID != id {
      others.append(old)
      undoManager?.removeAllActions()
      notice = nil
    }
    result = r
    bucket = .high
    (search, kind) = ("", nil)
    openFolders = []
    regroup()
    selectFirst()
    showsOverview = true
    if saves { Store.saveShown(id) }
    findAway()
  }

  /// Deletes one list. What was marked as done and the copies stay, for the next scan of the same thing.
  func delete(_ r: ScanResult) {
    guard phase != .scanning else { return }
    let id = r.listID
    do { if saves { try Store.lists.delete(id) } } catch { problem = "The list couldn't be deleted. \(error.localizedDescription)"; return }
    starts[id] = nil
    if saves { Store.saveStarts(starts) }
    guard result?.listID == id else { return others.removeAll { $0.listID == id } }
    undoManager?.removeAllActions()
    (result, notice) = (nil, nil)
    if let next = lists.first { return show(next.listID) }
    regroup()
    (target, showsOverview, phase) = (nil, true, .start)
  }

  /// Notices which drives with a list aren't connected.
  func findAway() {
    guard !isDemo else { return }
    let all = lists.filter { $0.drive != nil }
    guard !all.isEmpty else { away = []; return }
    Task { away = await Self.away(all) }
  }
  @concurrent private static func away(_ lists: [ScanResult]) async -> Set<String> { Set(lists.filter { $0.drive?.isWhereItWas == false }.map(\.listID)) }

  func goToStart() {
    checkAccess()
    refreshServices()
    phase = .start
  }

  func deleteScanData() {
    do { if saves { try Store.delete() } } catch { problem = "The scan couldn't be deleted. \(error.localizedDescription)"; return }
    (result, others, starts, showsOverview) = (nil, [], [:], true)
    done = [:]
    // One that's still checking something can't write the list again.
    if saves { compared.delete(); compared = Comparisons(Comparisons.file()) }
    copies = []
    regroup()
    undoManager?.removeAllActions(withTarget: self)
    phase = .start
  }

  func save() {
    if let result { save(result) }
  }
  func save(_ r: ScanResult) {
    guard saves else { return }
    do { try Store.lists.save(r) } catch { problem = "This scan couldn't be saved, so it will be gone when you quit. \(error.localizedDescription)" }
  }

  // MARK: The list

  var bucketRows: [Row] { buckets[bucket] ?? [] }

  var shown: [Row] {
    var rows = bucketRows
    if let kind { rows = rows.filter { $0.category == kind } }
    if !search.isEmpty {
      rows = rows.filter { $0.path.localizedCaseInsensitiveContains(search) || $0.detail.localizedCaseInsensitiveContains(search) || $0.title.localizedCaseInsensitiveContains(search) }
    }
    switch order {
    case .worst: return rows
    case .newest: return rows.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    case .largest: return rows.sorted { $0.size > $1.size }
    case .name: return rows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
  }

  var entries: [ListEntry] {
    guard byFolder, let result else { return shown.map(ListEntry.row) }
    let home = result.home, e = shown.groupedByFolder(home: result.drive?.path ?? home)
    switch order {
    case .worst, .newest: return e  // a folder sits where its first item was
    case .largest: return e.sorted { $0.rows.reduce(0) { $0 + $1.size } > $1.rows.reduce(0) { $0 + $1.size } }
    case .name: return e.sorted { $0.title(home: home).localizedStandardCompare($1.title(home: home)) == .orderedAscending }
    }
  }

  /// What the list shows from top to bottom, with the contents of open folders.
  var lines: [ListLine] {
    entries.flatMap { e -> [ListLine] in
      switch e {
      case .row(let r): return [.row(r, inside: nil)]
      case .folder(let g): return [.folder(g, isOpen: isOpen(g))] + (isOpen(g) ? g.rows.map { .row($0, inside: g) } : [])
      }
    }
  }

  /// While filtering by name every folder is open, or the matches would be hidden.
  func isOpen(_ g: RowGroup) -> Bool { !search.isEmpty || openFolders.contains(g.id) }

  func setOpen(_ g: RowGroup, _ open: Bool) {
    guard search.isEmpty else { return }
    if open { openFolders.insert(g.id) } else {
      openFolders.remove(g.id)
      // Closing a folder with the selection inside it selects the folder.
      if g.rows.contains(where: { selection.contains($0.id) }) { selection = [g.id] }
    }
  }

  func setAllOpen(_ open: Bool) {
    for case .folder(let g) in entries { setOpen(g, open) }
  }

  /// Selects a row, opening its folder if it's in one.
  func reveal(_ id: Row.ID) {
    for case .folder(let g) in entries where g.rows.contains(where: { $0.id == id }) { openFolders.insert(g.id) }
    selection = [id]
  }

  /// After filtering: stay on the same item if it's still listed, or go to the first match.
  private func keepPlace() {
    if !selection.isDisjoint(with: lines.map(\.id)) { return }
    if let r = shown.first(where: { selection.contains($0.id) }) { reveal(r.id) } else { selectFirst() }
  }

  var selectedFolder: RowGroup? {
    guard phase == .results, !showsOverview, selection.count == 1 else { return nil }
    for case .folder(let g) in entries where selection.contains(g.id) { return g }
    return nil
  }

  /// The selected rows, including everything in selected folders.
  var selectedRows: [Row] { phase == .results && !showsOverview ? rows(for: selection) : [] }

  func rows(for ids: Set<String>) -> [Row] {
    entries.flatMap { e in ids.contains(e.id) ? e.rows : e.rows.filter { ids.contains($0.id) } }
  }

  /// The one thing Check Again would look at.
  var selectedEntry: ListEntry? {
    if let g = selectedFolder { return canRecheck(g) ? .folder(g) : nil }
    return selectedRows.count == 1 ? .row(selectedRows[0]) : nil
  }

  /// Checking the home folder again is what Scan Again is for.
  func canRecheck(_ g: RowGroup) -> Bool { bucket != .copied && g.path != "/" && g.path != (result?.drive?.path ?? result?.home) }

  func count(_ b: Bucket) -> Int {
    let rows = buckets[b] ?? []
    return b.countsFiles ? rows.reduce(0) { $0 + $1.count } : rows.count
  }

  // MARK: The overview

  private func noteStart() {
    guard let result else { return }
    starts[result.listID] = ScanStart(scan: result.started, high: Dictionary((buckets[.high] ?? []).map { ($0.id, $0.path) }) { a, _ in a }, unsure: count(.unsure))
    if saves { Store.saveStarts(starts) }
  }

  /// How many of the things that would hurt to lose have left the list since the scan: copied, fixed, or marked as done.
  /// Whatever turned into "couldn't be checked" isn't dealt with. When in doubt this counts too few.
  var progress: (done: Int, total: Int) {
    let left = buckets[.high] ?? []
    guard let result, let atStart = starts[result.listID] else { return (0, left.count) }
    // A row's ID has its verdict in it, so one that turned into "couldn't be checked" is found by its path, or by there being more files like that.
    let listed = Set(left.map(\.id)), unsure = Set((buckets[.unsure] ?? []).map(\.path))
    let gone = atStart.high.count { !listed.contains($0.key) && !unsure.contains($0.value) }
    let fewer = atStart.high.count - left.count - max(0, count(.unsure) - atStart.unsure)
    let n = max(0, min(gone, fewer))
    return (n, n + left.count)
  }

  /// After a week the list may well be wrong.
  var isOld: Bool { result.map { Date().timeIntervalSince($0.started) > 7 * 86_400 } ?? false }

  /// True when turning on Full Disk Access could settle some of what couldn't be checked.
  var accessWouldHelp: Bool { !hasFullAccess && (buckets[.unsure] ?? []).contains(where: \.isAboutAccess) }

  /// Connecting a backup drive can turn "couldn't be checked" into "only here", and the same item is still done then.
  func isDone(_ r: Row) -> Bool { r.isStillDone(done[mark(r.id)] ?? r.otherIDs.lazy.filter { !self.listed.contains($0) }.compactMap { self.done[self.mark($0)] }.first) }
  /// Two sticks can have the same name, and so the same paths. What's done on one isn't on the other.
  private func mark(_ id: Row.ID) -> String { result?.drive.map { $0.id + "|" + id } ?? id }

  func setDone(_ rows: [Row], _ on: Bool) {
    guard !rows.isEmpty else { return }
    let place = lines.firstIndex { selection.contains($0.id) }
    let rows = rows.filter { copy(for: $0) == nil }
    for r in rows {
      for id in r.otherIDs where !listed.contains(id) { done[mark(id)] = nil }
      done[mark(r.id)] = on ? DoneMark(date: max(Date(), r.modified ?? .distantPast), count: r.count, size: r.size) : nil
    }
    if saves { Store.saveDone(done) }
    withAnimation(.snappy(duration: 0.25)) {
      regroup()
      select(near: place)
    }
    let id = result?.listID
    // Another list can be showing by then, and its rows would be marked instead.
    undoManager?.registerUndo(withTarget: self) { m in MainActor.assumeIsolated { if m.result?.listID == id { m.setDone(rows, !on) } } }
    undoManager?.setActionName(on ? "Mark as Done" : "Put Back")
    let what = rows.count == 1 ? "“\(rows[0].subject)”" : "\(rows.count) items"
    say(Notice(text: on ? "\(what) marked as done" : "\(what) put back", canUndo: undoManager != nil))
  }

  func undo() {
    undoManager?.undo()
    notice = nil
  }

  func regroup() {
    listed = Set((result?.rows ?? []).map(\.id))
    buckets = Dictionary(grouping: result?.rows ?? []) { Bucket($0, isDone: isDone($0)) }
    if let result { buckets[.copied] = copies.reversed().filter { result.covers($0.row.path) }.map(\.listed) }
  }
  func selectFirst() { selection = Set(lines.prefix(1).map(\.id)) }

  /// Keeps the person's place in the list after something leaves it.
  func select(near place: Int?) {
    let left = lines.map(\.id), kept = selection.intersection(left)
    if !kept.isEmpty { selection = kept } else if let place, !left.isEmpty { selection = [left[min(place, left.count - 1)]] } else { selection = Set(left.prefix(1)) }
  }

  func say(_ n: Notice) {
    notice = n
    AccessibilityNotification.Announcement(n.text).post()
  }

  // MARK: Checking one item again

  func recheck(_ entry: ListEntry) {
    if case .row(let r) = entry, let c = copy(for: r) { return verify(c) }
    guard checking == nil, let first = result else { return }
    checking = entry.id
    let demo = isDemo
    Task {
      var before = first, after = first, seen: Int
      repeat {
        seen = edition
        after = demo ? await Demo.recheck(entry, in: before) : await Self.recheck(entry, before, scanOptions())
        // A new scan may have finished meanwhile, or the list may have been deleted.
        guard let now = result, now.started == first.started else { checking = nil; return }
        before = now
      } while seen != edition  // a copy or an upload changed the list meanwhile
      checking = nil
      let place = lines.firstIndex { selection.contains($0.id) }
      var notice: Notice, show: Row.ID?
      switch entry {
      case _ where after.isAway: notice = Self.isAway(before)
      case .folder(let g): notice = Self.notice(for: g, before: before, after: after, home: before.home)
      case .row(let row):
        let outcome: RecheckOutcome = demo ? (after.rows.count < before.rows.count ? .hasCopy : .same) : ScanCore.Scanner.outcome(of: row, before: before, after: after)
        notice = Self.notice(for: row, outcome, before)
        if case .changed(let id) = outcome { show = id }
      }
      withAnimation(.snappy(duration: 0.25)) {
        result = after
        regroup()
        if let show, shown.contains(where: { $0.id == show }) { reveal(show) } else { select(near: place) }
      }
      save()
      say(notice)
    }
  }

  /// Set when the drive that the list is about isn't connected. Its paths may lead to another drive's files then.
  var awayNotice: Notice? { isDemo ? nil : result.flatMap { r in r.drive.flatMap { $0.isWhereItWas ? nil : Self.isAway(r) } } }
  static func isAway(_ r: ScanResult) -> Notice { Notice(text: "\(r.drive?.name ?? "The drive") isn't connected, so nothing on it can be checked now", icon: "exclamationmark.circle.fill") }

  private static func notice(for row: Row, _ outcome: RecheckOutcome, _ r: ScanResult) -> Notice {
    switch outcome {
    case .away: isAway(r)
    case .same: Notice(text: row.verdict == .cantTell ? "Still couldn't be checked" : "Still only on \(r.here)", icon: "exclamationmark.circle.fill")
    case .changed: Notice(text: "“\(row.subject)” changed. The list shows what's left.", icon: "arrow.triangle.2.circlepath.circle.fill")
    case .hasCopy: Notice(text: row.isRepo ? "Fixed in “\(row.title)”: \(row.detail)" : "“\(row.title)” now has a copy elsewhere")
    case .gone: Notice(text: "“\(row.title)” is no longer here, so it left the list", icon: "minus.circle.fill")
    }
  }

  private static func notice(for g: RowGroup, before: ScanResult, after: ScanResult, home: String) -> Notice {
    let name = "“\(g.title(home: home))”"
    let old = Set(before.rows.map(\.id)), now = Set(after.rows.map(\.id))
    let left = g.rows.count { now.contains($0.id) }, gone = g.rows.count - left
    let new = after.rows.count { !old.contains($0.id) }
    if gone == 0, new == 0 { return Notice(text: "Nothing changed in \(name)", icon: "exclamationmark.circle.fill") }
    if left == 0, new == 0 { return Notice(text: "Nothing in \(name) needs you any more") }
    let parts = [gone > 0 ? "\(gone) left the list" : nil, new > 0 ? "\(new) new" : nil, left > 0 ? "\(left) unchanged" : nil].compactMap { $0 }
    return Notice(text: "\(name): \(parts.joined(separator: ", "))", icon: "arrow.triangle.2.circlepath.circle.fill")
  }

  @concurrent private static func recheck(_ entry: ListEntry, _ before: ScanResult, _ options: ScanOptions) async -> ScanResult {
    switch entry {
    case .row(let r): ScanCore.Scanner.recheck(r, in: before, options: options)
    case .folder(let g): ScanCore.Scanner.recheck(path: g.path, in: before, options: options)
    }
  }

  // MARK: Actions

  func showInFinder(_ rows: [Row]) {
    if let n = awayNotice { return say(n) }
    let there = rows.filter { FileManager.default.fileExists(atPath: $0.path) }
    if there.isEmpty {
      say(Notice(text: "It's no longer there. Check it again to update the list.", icon: "exclamationmark.circle.fill"))
    } else {
      NSWorkspace.shared.activateFileViewerSelecting(there.map { URL(fileURLWithPath: $0.path) })
    }
  }

  /// Opens Quick Look. For a folder of photos it shows the photos, because a folder itself has nothing to see.
  func showPreview() {
    guard selectedFolder == nil, let r = selectedRows.first, awayNotice == nil, FileManager.default.fileExists(atPath: r.path) else { return }
    let itself = URL(fileURLWithPath: r.path), id = r.id
    guard r.isFolder, r.category == .media else { return (previews, preview) = ([itself], itself) }
    Task {
      let found = await Pictures.find(in: r.path, limit: 200)
      guard selectedRows.first?.id == id else { return }
      (previews, preview) = (found.isEmpty ? [itself] : found, found.first ?? itself)
    }
  }

  func showSelection() {
    let rows = selectedRows
    if bucket == .copied { showCopies(rows.compactMap(copy(for:))) } else if let g = selectedFolder { showInFinder(g) } else { showInFinder(rows) }
  }

  func showInFinder(_ g: RowGroup) {
    if let n = awayNotice { return say(n) }
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: g.path)])
  }

  func copyPaths(_ rows: [Row]) { copy(rows.map(\.path).joined(separator: "\n"), saying: rows.count == 1 ? "Path copied" : "\(rows.count) paths copied") }

  func copy(_ text: String, saying message: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    say(Notice(text: message, icon: "doc.on.doc.fill"))
  }

  /// Opens a Terminal window in the folder. Runs nothing.
  func openTerminal(_ path: String) {
    if let n = awayNotice { return say(n) }
    guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
    NSWorkspace.shared.open([URL(fileURLWithPath: path, isDirectory: true)], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
  }

  func exportReport() {
    guard let result else { return }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Lonefile report.html"
    panel.allowedContentTypes = [.html]
    panel.message = "A checklist of everything \(result.isPart ? "in the scanned folder " : "")that exists only on \(result.drive?.name ?? "this Mac"). It contains file names."
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try Data(result.html(dismissed: Set((buckets[.done] ?? []).map(\.id))).utf8).write(to: url, options: .atomic)
      say(Notice(text: "Report saved"))
    } catch { problem = "The report couldn't be saved. \(error.localizedDescription)" }
  }

  /// Numbers for whoever is testing the app to send back. nil without a list.
  var testSummary: String? {
    let info = Bundle.main.infoDictionary, version = info?["CFBundleShortVersionString"] as? String ?? "?", build = info?["CFBundleVersion"] as? String ?? "?"
    return result.map { TestSummary(app: "\(version) (\(build))", hasFullAccess: hasFullAccess, done: (buckets[.done] ?? []).count, copied: (buckets[.copied] ?? []).count).text($0) }
  }
  func copyTestSummary() {
    checkAccess()
    if let testSummary { copy(testSummary, saying: "Test summary copied. It has counts, but no names of files or drives.") }
  }

  // MARK: Access

  func checkAccess() {
    if isDemo { return }
    let open = hasFullDiskAccess()
    if open != hasFullAccess {
      hasFullAccess = open
      refreshServices()
    }
  }

  func openAccessSettings() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
  }
}

extension ScanResult {
  /// What was scanned. nil for this Mac.
  var target: AppModel.Target? { roots.count == 1 && roots[0] != home ? .init(folder: URL(fileURLWithPath: roots[0]), drive: drive) : nil }
  var title: String { target?.name ?? "This Mac" }
}

extension AppModel.Target? {
  var icon: String {
    guard let self else { return "laptopcomputer" }
    return self.isWholeDrive ? "externaldrive" : "folder"
  }
}

/// What a scan found, kept so the app can say how much of it has been dealt with since.
struct ScanStart: Codable {
  var scan: Date
  /// What would hurt to lose, and where it is.
  var high: [Row.ID: String]
  /// Files that couldn't be checked.
  var unsure: Int
  func isAbout(_ r: ScanResult) -> Bool { abs(scan.timeIntervalSince(r.started)) < 2 }
}

/// What the scanning screen shows. Updates can arrive out of order, so numbers only go up.
struct ScanSteps: Equatable {
  /// Files seen last time, for a progress bar.
  var expected: Int?
  /// How long it took last time.
  var seconds: Double?
  var current = 0
  var files = 0
  var reposDone = 0
  var reposTotal = 0
  /// The backup drive that's being looked through.
  var drive: String?
  var driveFiles = 0
  var driveBytes: Int64 = 0
  var driveTotal: Int64 = 0

  mutating func update(_ p: ScanProgress) {
    switch p {
    case .finding(let n): files = max(files, n)
    case .repos(let done, let total): (current, reposDone, reposTotal) = (max(current, 1), max(reposDone, done), total)
    case .checking: current = max(current, 2)
    case .looking(let n, let place):
      if drive != place { (drive, driveFiles, driveBytes, driveTotal) = (place, 0, 0, 0) }
      (current, driveFiles) = (3, max(driveFiles, n))
    case .comparing(let done, let total, let place):
      if drive != place { (drive, driveFiles, driveBytes, driveTotal) = (place, 0, 0, 0) }
      (current, driveBytes, driveTotal) = (3, max(driveBytes, done), total)
    }
  }
}

nonisolated final class StopFlag: Sendable {
  private let value = Atomic<Bool>(false)
  var isSet: Bool { value.load(ordering: .relaxed) }
  func set() { value.store(true, ordering: .relaxed) }
}
