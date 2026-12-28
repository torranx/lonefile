import AppKit
import ScanCore
import SwiftUI

struct CopyRequest: Identifiable {
  let id = UUID()
  var rows: [Row]
  var place: CopyPlace
  /// The drive the originals are on, when that isn't this Mac's. Another list can be showing by the time it's this one's turn.
  var drive: CopyPlace?
  /// Off until the person says yes. Drives always get everything.
  var includesKeys = false
  var keys: Int { rows.count { $0.category == .keys } }
}

struct CopyState: Equatable {
  var place: String
  var progress = CopyProgress()
  var isStopping = false
  /// nil until the size is known.
  var fraction: Double? {
    progress.totalBytes > 0 ? min(1, Double(progress.bytes) / Double(progress.totalBytes)) : progress.totalFiles > 0 ? Double(progress.files) / Double(progress.totalFiles) : nil
  }
}

extension CopyRecord {
  static let prefix = "copy|"
  /// The row that stands for this copy in the Copied group.
  var listed: Row {
    var r = row
    r.id = Self.prefix + id.uuidString
    r.modified = date
    return r
  }
  var folder: String? { place.current.map { $0 + "/" + top } }
  var status: String {
    if isWaiting { return "Uploading to \(place.name)" }
    if place.isCloud { return place.showsUploads ? "In \(place.name), uploaded" : "In the \(place.name) folder" }
    return "On \(place.name)"
  }
}

extension AppModel {
  // MARK: Places

  func findPlaces() {
    guard !isDemo else { return }
    Task { places = await Self.available() }
    Task { drives = await Self.connected() }
    findAway()
  }

  /// Keeps the menu right when a drive is plugged in or taken out.
  func watchDrives() {
    for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
      NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
        let path = (n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path ?? ""
        MainActor.assumeIsolated {
          // Checking Time Machine opens hidden volumes itself, which mustn't start another check.
          if path.hasPrefix("/Volumes/"), !path.hasPrefix("/Volumes/.") { self?.refreshServices() }
          self?.findPlaces()
          if name == NSWorkspace.didMountNotification { self?.checkReturned(); self?.checkOriginals() }
        }
      }
    }
  }

  @concurrent private static func available() async -> [CopyPlace] { CopyPlace.available(allowDiskImages: allowsDiskImages) }
  @concurrent private static func connected() async -> [CopyPlace] { CopyPlace.drives(allowDiskImages: allowsDiskImages) }
  @concurrent private static func check(_ path: String) async -> Result<CopyPlace, CopyProblem> {
    do { return .success(try CopyPlace.check(path, allowDiskImages: allowsDiskImages)) } catch { return .failure(error) }
  }
  /// Only while testing the app, where a disk image stands in for a drive.
  nonisolated static var allowsDiskImages: Bool { isTest("LONEFILE_SCAN") }

  /// What the menu offers: ready places, then the folder picked by hand. Not the drive that was scanned: a copy there would be lost with the original.
  var menuPlaces: [CopyPlace] {
    (places + [chosenPlace].compactMap { $0 }.filter { c in c.current.map { now in !places.contains { $0.id == c.id || $0.path == now } } ?? false })
      .filter { p in result?.drive.map { d in !(p.path + "/").hasPrefix(d.path + "/") } ?? true }
  }
  /// The last place, if it can be used right now.
  var readyPlace: CopyPlace? { lastPlace.flatMap { last in menuPlaces.first { $0.path == (isDemo ? last.path : last.current) } } }

  func choosePlace(for rows: [Row]) {
    let panel = NSOpenPanel()
    (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
    panel.prompt = "Copy Here"
    panel.message = "Choose a folder in a cloud service or on another drive."
    if let first = places.first(where: { !$0.isCloud }) ?? places.first { panel.directoryURL = URL(fileURLWithPath: first.path) }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task {
      switch await Self.check(url.path) {
      case .success(let p):
        chosenPlace = p
        if saves { Store.savePlace(p, "chosenPlace") }
        copy(rows, to: p)
      case .failure(let e): problem = e.text
      }
    }
  }

  // MARK: Copying

  func canCopy(_ rows: [Row]) -> Bool { phase == .results && (showsOverview || bucket != .copied) && rows.contains(where: \.canCopy) }

  /// Whatever isn't on its way yet can still be copied, and so can anything the service refuses.
  func notOnItsWay(_ rows: [Row]) -> [Row] { rows.filter { r in r.canCopy && waiting(for: r).map { troubles[$0.id] != nil } ?? true } }

  func copy(_ rows: [Row], to place: CopyPlace) {
    let request = CopyRequest(rows: rows.filter(\.canCopy), place: place, drive: result?.drive)
    guard !request.rows.isEmpty else { return }
    // A key in a cloud folder is readable by anyone who gets into that account, so that's the person's decision.
    if place.isCloud, request.keys > 0 { question = request } else { start(request) }
  }

  func start(_ request: CopyRequest) {
    question = nil
    queue.append(request)
    if copying == nil { copyNext() }
  }

  func stopCopying() {
    queue = []
    copying?.isStopping = true
    copyStop?.set()
  }

  private func copyNext() {
    guard !queue.isEmpty else { return }
    let request = queue.removeFirst(), flag = StopFlag()
    copyStop = flag
    copying = CopyState(place: request.place.name)
    var options = scanOptions()
    options.drive = request.drive
    var copier = Copier(to: request.place, includesKeys: request.includesKeys || !request.place.isCloud, options: options)
    copier.shouldStop = { flag.isSet }
    let throttle = Throttle()
    copier.progress = { [weak self] p in
      guard throttle.isTime(p.files == p.totalFiles) else { return }
      Task { @MainActor in if let self, self.copyStop === flag { self.copying?.progress = p } }
    }
    let ready = copier
    Task {
      let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying files")
      let report = isDemo ? await Demo.copy(request) : await Self.run(ready, request.rows)
      ProcessInfo.processInfo.endActivity(activity)
      // A newer copy of the same thing in the same place is the one that matters, unless the older one has files that this one doesn't.
      copies.removeAll { old in report.records.contains { $0.replaces(old) } }
      copies += report.records
      saveCopies()
      if !report.records.isEmpty {
        lastPlace = request.place
        if saves { Store.savePlace(request.place, "lastPlace") }
      }
      await refresh(request.rows)
      (copying, copyStop) = (nil, nil)
      tell(request, report)
      watchUploads()
      copyNext()
    }
  }

  @concurrent private static func run(_ c: Copier, _ rows: [Row]) async -> CopyReport { c.copy(rows) }
  @concurrent private static func recheck(_ rows: [Row], _ before: ScanResult, _ options: ScanOptions) async -> ScanResult {
    ScanCore.Scanner.recheck(rows, in: before, options: options)
  }

  /// Looks at the originals again, so every list shows only what still has no copy.
  func refresh(_ rows: [Row]) async {
    while checking != nil { try? await Task.sleep(for: .milliseconds(100)) }
    guard let before = result else { return }
    if phase == .scanning { late += rows; return }
    let seen = edition, after = isDemo ? Demo.refresh(before, copies) : await Self.recheck(rows, before, scanOptions())
    if phase == .scanning { late += rows; return }
    // Something else changed the list meanwhile, such as a new scan with the old list of copies.
    if seen != edition { return await refresh(rows) }
    let place = lines.firstIndex { selection.contains($0.id) }
    withAnimation(.snappy(duration: 0.25)) {
      result = after
      regroup()
      select(near: place)
    }
    save()
    await refreshOthers(rows)
  }

  /// A file can be in several lists, such as the one for this Mac and the one for a folder. When it lost its only copy, all of them have to say so.
  private func refreshOthers(_ rows: [Row]) async {
    guard !isDemo else { return }
    for id in others.map(\.listID) {
      while let before = others.first(where: { $0.listID == id }), rows.contains(where: { before.covers($0.path) }) {
        let seen = edition, after = await Self.recheck(rows, before, scanOptions())
        if phase == .scanning { late += rows; return }
        if seen != edition { continue }  // something else changed a list meanwhile
        if let i = others.firstIndex(where: { $0.listID == id }) { others[i] = after }
        save(after)
        break
      }
      if result?.listID == id { return await refresh(rows) }  // it's showing now
    }
  }

  /// A scan uses the copies as they were when it began.
  func finishLate() {
    let rows = late
    late = []
    if !rows.isEmpty { Task { await refresh(rows) } }
  }

  private func saveCopies() {
    guard saves else { return }
    do { try CopyLog.save(copies) } catch { problem = "The copy was made, but Lonefile couldn't note it down, so these items will be listed again. \(error.localizedDescription)" }
  }

  private func tell(_ q: CopyRequest, _ r: CopyReport) {
    let what = r.records.count == 1 ? "“\(r.records[0].row.title)”" : "\(r.records.count) items"
    var left = r.missed.map { "\($0.value.formatted()) not copied: \($0.key)" }.sorted()
    if r.keysLeftOut > 0 { left.append("\(r.keysLeftOut) key\(r.keysLeftOut == 1 ? "" : "s") left out") }
    let list = left.map { "\n" + $0 }.joined()
    if let p = r.problem {
      problem = p + (r.records.isEmpty ? " Nothing was copied, and your files weren't changed." : " \(what) had already been copied. The rest are still in the list.")
    } else if r.records.isEmpty {
      if r.wasStopped { say(Notice(text: "Copy cancelled", icon: "xmark.circle.fill")) }
      else if !r.missed.isEmpty { problem = "Nothing was copied.\n" + list }
      else { say(Notice(text: r.keysLeftOut > 0 ? "Nothing copied: \(left[0])" : "Nothing to copy. It has changed or already has a copy.", icon: "exclamationmark.circle.fill")) }
    } else {
      let done = q.place.showsUploads ? "\(what) copied. Uploading to \(q.place.name)…" : "\(what) copied to \(q.place.name)"
      let rest = (r.wasStopped ? "\nThe rest was cancelled" : "") + list
      say(Notice(text: done + rest, icon: rest.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill"))
    }
  }

  // MARK: Uploads

  /// The copy that covers this row and is still uploading. Not one from before its last change, or one that's gone.
  func waiting(for row: Row) -> CopyRecord? { copies.last { $0.isWaiting && (row.modified ?? .distantPast) <= $0.date && $0.row.path == row.path && $0.row.isRepo == row.isRepo && (missing[$0.id] ?? 0) == 0 } }

  /// Asks macOS until each copy has finished uploading. The cloud app does the uploading, so it continues when Lonefile is closed.
  func watchUploads() {
    guard !isWatchingUploads, !isDemo, copies.contains(where: \.isWaiting) else { return }
    isWatchingUploads = true
    Task {
      var tries = 0
      while true {
        let waiting = copies.filter(\.isWaiting)
        if waiting.isEmpty { break }
        let left = await Self.uploads(waiting, uploadsLeft)
        uploadsLeft.merge(left) { $1 }
        let finished = waiting.filter { left[$0.id]?.isEmpty == true }
        if !finished.isEmpty {
          for f in finished { if let i = copies.firstIndex(where: { $0.id == f.id }) { copies[i].uploaded = Date() } }
          saveCopies()
          await refresh(finished.map(\.row))
          for f in finished { troubles[f.id] = nil }
          say(Notice(text: finished.count == 1 ? "“\(finished[0].row.title)” is uploaded to \(finished[0].place.name)" : "\(finished.count) copies are uploaded", icon: "checkmark.icloud.fill"))
        }
        tries += 1
        if tries > 2 { await findTroubles(waiting.filter { left[$0.id]?.isEmpty == false }, left) }
        try? await Task.sleep(for: .seconds(tries < 60 ? 1 : 15))
      }
      isWatchingUploads = false
    }
  }

  private func findTroubles(_ waiting: [CopyRecord], _ left: [UUID: [String]]) async {
    // Someone may have deleted or moved the copy before it finished.
    for c in waiting { let n = await Self.missing(c, scanOptions()); if n != missing[c.id] { missing[c.id] = n } }
    let now = await Self.troubles(waiting, left)
    for c in waiting where troubles[c.id] != now[c.id] {
      let isNew = troubles[c.id] == nil
      troubles[c.id] = now[c.id]
      if isNew, let t = now[c.id] { say(Notice(text: "\(c.place.name) can't upload \(t.what) in “\(c.row.title)”", icon: "exclamationmark.icloud.fill")) }
    }
  }

  @concurrent private static func troubles(_ records: [CopyRecord], _ left: [UUID: [String]]) async -> [UUID: UploadTrouble] {
    Dictionary(uniqueKeysWithValues: records.compactMap { c in c.uploadTrouble(left[c.id] ?? []).map { (c.id, $0) } })
  }

  func status(_ c: CopyRecord) -> String {
    if let n = missing[c.id], n > 0 { return "\(n == 1 ? "1 file is" : "\(n.formatted()) files are") missing from the copy" }
    if c.isWaiting, let t = troubles[c.id] { return "\(c.place.name) can't upload \(t.what)" }
    return c.status
  }

  @concurrent private static func uploads(_ records: [CopyRecord], _ left: [UUID: [String]]) async -> [UUID: [String]] {
    Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.waitingToUpload(left[$0.id])) })
  }

  // MARK: The Copied group

  func copy(for row: Row) -> CopyRecord? { row.id.hasPrefix(CopyRecord.prefix) ? copies.first { CopyRecord.prefix + $0.id.uuidString == row.id } : nil }

  /// Compares the copy with what was written, and looks at the original again.
  func verify(_ c: CopyRecord) {
    guard checking == nil else { return }
    checking = c.listed.id
    let demo = isDemo
    Task {
      let missing = demo ? 0 : await Self.missing(c, scanOptions())
      checking = nil
      self.missing[c.id] = missing
      let n = c.files.count + (c.history == nil ? 0 : 1), all = n == 1 ? "The copy is" : "All \(n.formatted()) files are"
      switch missing {
      case nil: say(Notice(text: "\(c.place.name) isn't connected, so the copy can't be checked", icon: "exclamationmark.circle.fill"))
      case 0?: say(Notice(text: "\(all) still \(c.place.isCloud ? "in" : "on") \(c.place.name)"))
      case let m?: say(Notice(text: "\(m == 1 ? "1 file is" : "\(m.formatted()) files are") missing from the copy" + (result?.covers(c.row.path) == true ? ", so the original is listed again" : ""), icon: "exclamationmark.circle.fill"))
      }
      if !demo { await refresh([c.row]) }
    }
  }

  @concurrent private static func missing(_ c: CopyRecord, _ options: ScanOptions) async -> Int? { c.missing(options: options) }
  @concurrent private static func changed(_ list: [CopyRecord]) async -> [Row] { CopyRecord.changed(list) }

  /// A copy is out of date once its original changes, and that can happen while the app is closed.
  func checkOriginals() {
    guard !isDemo, !copies.isEmpty, result != nil else { return }
    Task {
      let rows = await Self.changed(copies)
      guard !rows.isEmpty, let before = result else { return }
      await refresh(rows)
      let known = Set(before.rows.map(\.id)), new = (result?.rows ?? []).filter { !known.contains($0.id) }
      let back = rows.filter { r in new.contains { $0.path == r.path || $0.path.hasPrefix(r.path + "/") } }
      guard result?.started == before.started, !back.isEmpty else { return }
      say(Notice(text: (back.count == 1 ? "“\(back[0].title)” changed after it was copied, so it's" : "\(back.count) items changed after they were copied, so they're") + " listed again", icon: "exclamationmark.circle.fill"))
    }
  }

  /// While a drive is away, its copies are taken on trust. When it's back, that has to be checked.
  func checkReturned() {
    guard !isDemo, copies.contains(where: { !$0.place.isCloud }) else { return }
    Task {
      var gone: [CopyRecord] = [], left: [CopyRecord] = []
      for c in copies where !c.place.isCloud {
        guard let n = await Self.missing(c, scanOptions()) else { continue }
        // If the original's own drive was away the last time, it isn't listed yet.
        if n == (missing[c.id] ?? 0) { if n > 0, isUnlisted(c) { left.append(c) }; continue }
        missing[c.id] = n
        if n > 0 { gone.append(c) }
      }
      if !(gone + left).isEmpty { await refresh((gone + left).map(\.row)) }
      guard !gone.isEmpty else { return }
      let isListed = gone.contains { result?.covers($0.row.path) == true }
      let what = gone.count == 1 ? "“\(gone[0].row.title)” is missing files on \(gone[0].place.name)" + (isListed ? ", so it’s listed again" : "") : "\(gone.count) copies are missing files on \(gone[0].place.name)" + (isListed ? ", so they’re listed again" : "")
      say(Notice(text: what, icon: "exclamationmark.circle.fill"))
    }
  }

  private func isUnlisted(_ c: CopyRecord) -> Bool {
    lists.contains { l in l.covers(c.row.path) && !l.rows.contains { $0.path == c.row.path || $0.path.hasPrefix(c.row.path + "/") } }
  }

  func showCopies(_ list: [CopyRecord]) {
    let there = list.compactMap(\.folder).filter { FileManager.default.fileExists(atPath: $0) }
    if there.isEmpty {
      let away = list.first { $0.place.current == nil }
      say(Notice(text: away.map { "\($0.place.name) isn't connected" } ?? "The copy isn't there any more", icon: "exclamationmark.circle.fill"))
    } else { NSWorkspace.shared.activateFileViewerSelecting(there.map { URL(fileURLWithPath: $0) }) }
  }

  /// Stops counting these as copies. The files stay where they are.
  func forget(_ list: [CopyRecord]) {
    // With the originals away they couldn't be listed again, and then nothing would say that they have no copy.
    if let l = lists.first(where: { l in l.drive?.isWhereItWas == false && list.contains { l.covers($0.row.path) } }) {
      return say(Notice(text: "Connect \(l.drive!.name) first, so that the originals can be listed again", icon: "exclamationmark.circle.fill"))
    }
    let ids = Set(list.map(\.id)), place = lines.firstIndex { selection.contains($0.id) }
    copies.removeAll { ids.contains($0.id) }
    saveCopies()
    regroup()
    select(near: place)  // The first line is often a whole folder, and a second click would take all of it off.
    Task {
      await refresh(list.map(\.row))
      let isThere = list.allSatisfy { (missing[$0.id] ?? 0) == 0 }
      say(Notice(text: "Taken off this list." + (isThere ? " The \(list.count == 1 ? "copy is" : "copies are") still there." : ""), icon: "minus.circle.fill"))
    }
  }
}

extension UploadTrouble {
  var what: String { total == 1 ? "it" : count == 1 ? "1 of \(total.formatted()) files" : "\(count.formatted()) of \(total.formatted()) files" }
}

/// Progress can arrive thousands of times a second. A few times is enough.
nonisolated final class Throttle: @unchecked Sendable {
  private let lock = NSLock()
  private var last = Date.distantPast
  func isTime(_ must: Bool) -> Bool {
    lock.withLock {
      guard must || Date().timeIntervalSince(last) > 0.08 else { return false }
      last = Date()
      return true
    }
  }
}

/// Keeps a copy from being cut off by quitting.
final class AppDelegate: NSObject, NSApplicationDelegate {
  weak var model: AppModel?

  func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
    guard let model, model.copying != nil else { return .terminateNow }
    let alert = NSAlert()
    alert.messageText = "A copy is still running"
    alert.informativeText = "If you quit now, the item being copied won't be saved. Finished copies are kept."
    alert.addButton(withTitle: "Keep Copying")
    alert.addButton(withTitle: "Quit Anyway")
    guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
    model.stopCopying()
    Task {
      while model.copying != nil { try? await Task.sleep(for: .milliseconds(50)) }
      app.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
}
