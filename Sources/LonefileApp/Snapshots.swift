#if DEBUG
  import AppKit
  import ScanCore
  import SwiftUI

  /// With LONEFILE_DEMO=1 and LONEFILE_SNAPSHOTS=<folder>, saves pictures of each screen, then quits.
  /// Not launch arguments: macOS treats those as documents to open, and the first window never appears.
  enum Snapshots {
    static func takeIfAsked(_ m: AppModel) async {
      let env = ProcessInfo.processInfo.environment
      guard let path = env["LONEFILE_SNAPSHOTS"] else { return }
      let folder = URL(fileURLWithPath: path)
      lookActive()
      if let drive = env["LONEFILE_SCAN_DRIVE"] { await testDriveScan(m, drive, folder) } else if let root = env["LONEFILE_SCAN"] { await testRealScan(m, root, folder) } else { await pictures(m, folder, env["LONEFILE_LOOK"] ?? "light") }
      NSApp.terminate(nil)
    }

    private static func pictures(_ m: AppModel, _ folder: URL, _ look: String) async {
      NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
      func save(_ name: String) async { await Snapshots.save(folder, name + "-" + look) }
      func pick(_ text: String) { if let r = m.shown.first(where: { $0.title.contains(text) || $0.detail.contains(text) }) { m.reveal(r.id) } }
      func named(_ name: String) -> RowGroup? { for case .folder(let g) in m.entries where g.path.hasSuffix(name) { return g }; return nil }
      NSApp.windows.first(where: \.isVisible)?.setContentSize(NSSize(width: 1180, height: 740))
      await save("0-overview")
      m.bucket = .high; await save("1-folders")
      if let g = named("shop-app") { m.setOpen(g, true); m.selection = [g.id] }
      await save("2-repo-open")
      pick("checkout-redesign"); await save("3-command")
      m.recheck(m.selectedEntry!); try? await Task.sleep(for: .seconds(1)); await save("4-fixed")
      if let g = named("Documents") { m.selection = [g.id] }; await save("5-folder")
      m.setDone(m.selectedRows, true); await save("6-folder-done")
      m.undo(); m.byFolder = false; m.selectFirst(); await save("7-plain-list")
      m.byFolder = true; m.search = "tax"; await save("8-filtered"); m.search = ""
      m.bucket = .medium; await save("9-medium")
      m.bucket = .unsure; await save("9b-unsure")
      m.goToStart(); await save("10-start"); m.hasFullAccess = true
      var unwanted = ServiceState(source: .crashPlan, isOn: true, note: "")
      unwanted.isIgnored = true
      var stuck = ServiceState(source: .backblaze, isOn: true, note: "Your Backblaze licence has ended, so what it still has isn't known")
      stuck.isStuck = true
      m.services += [Demo.drive("LaCie", isAway: true), .init(source: .iDrive, isOn: true, note: ""), .init(source: .superDuper, isOn: true, note: ""), .init(source: .mega, isOn: false, note: ""), unwanted, stuck]
      await save("10b-start-other-tools"); m.services = Demo.services
      m.target = .init(folder: URL(fileURLWithPath: Demo.drives[0].path), drive: Demo.drives[0]); m.services[4] = .init(source: .thisMac, isOn: true, note: "")
      m.services.append(.init(source: .backblaze, isOn: true, note: "Checked"))
      await save("10c-start-drive"); m.services = Demo.services; m.showLastResults()
      m.bucket = .high; if let g = named("shop-app") { m.setOpen(g, true); m.selection = [g.id] }
      NSApp.windows.first(where: \.isVisible)?.setContentSize(NSSize(width: 1000, height: 580)); await save("11-smallest")
      m.showsOverview = true; await save("11b-smallest-overview"); m.goToStart(); await save("11c-smallest-start"); m.showLastResults(); m.bucket = .high
      NSApp.windows.first(where: \.isVisible)?.setContentSize(NSSize(width: 1180, height: 740))

      pick("Lisbon"); await save("12-copy-first-time"); pick("Lease"); await save("12b-document"); pick("Lisbon")
      m.copying = CopyState(place: "Samsung T7", progress: CopyProgress(name: "Lisbon 2019", files: 214, totalFiles: 412, bytes: 1_800_000_000, totalBytes: 3_400_000_000))
      await save("13-copying")
      m.copying?.progress = CopyProgress(name: "Lisbon 2019", totalFiles: 412, totalBytes: 3_400_000_000)
      try? await Task.sleep(for: .seconds(3.3)); await save("13b-waiting-for-macos"); m.copying = nil
      m.copy(m.selectedRows, to: Demo.places[2]); try? await Task.sleep(for: .seconds(0.6)); await save("14-copied")
      pick("Lease"); m.copy(m.selectedRows, to: Demo.places[1]); try? await Task.sleep(for: .seconds(0.6)); pick("Lease"); await save("15-uploading")
      if let g = named("shop-app") { m.copy(g.rows, to: Demo.places[2]) }; try? await Task.sleep(for: .seconds(0.6))
      if let i = m.copies.firstIndex(where: \.isWaiting) { m.copies[i].uploaded = Date() }; m.regroup()
      m.bucket = .copied; m.notice = nil; await save("16-copied-group")
      if let r = m.shown.last { m.selection = [r.id] }; await save("17-copy-on-drive")
      m.bucket = .high; pick("AuthKey"); m.copy(m.selectedRows, to: Demo.places[1]); await save("18-key-question")
      m.question = nil; try? await Task.sleep(for: .seconds(0.4))
      m.showsOverview = true; m.hasFullAccess = false; await save("19-overview-part")
      let now = m.result!.started
      m.result!.started = now.addingTimeInterval(-21 * 86_400); await save("20-overview-old"); m.result!.started = now
      m.setDone(m.buckets[.high]!, true); m.notice = nil; await save("21-overview-unsure")
      m.bucket = .high; await save("22-nothing-left"); m.setDone(m.buckets[.unsure]!, true); m.notice = nil
      m.showsOverview = true; await save("23-overview-clear")
      if let drive = Demo.driveResult {
        m.others = [drive]; m.away = [drive.listID]; m.bucket = .unsure; await save("25-two-lists")
        m.show(drive.listID); await save("25b-the-drives-list")
        NSApp.windows.first(where: \.isVisible)?.setContentSize(NSSize(width: 1000, height: 580)); m.bucket = .high; await save("25c-smallest-lists"); m.show("")
        NSApp.windows.first(where: \.isVisible)?.setContentSize(NSSize(width: 1180, height: 740))
      }
      if m.isDemo { try? m.result!.html().write(to: folder.appending(path: "report.html"), atomically: true, encoding: .utf8); m.showScanning() }; await save("24-scanning")
    }

    private static let started = Date()
    /// The seconds show which step got slower. check-app.sh leaves them out when it compares.
    private static func log(_ s: String) { FileHandle.standardError.write(Data("TEST \(String(format: "%5.1f", Date().timeIntervalSince(started))) \(s)\n".utf8)) }
    private static func wait(_ busy: @MainActor () -> Bool) async { for _ in 0..<4_000 where busy() { try? await Task.sleep(for: .milliseconds(5)) } }

    /// Runs the real thing on a throwaway folder: cancel, scan, mark as done, undo, fix something, check again.
    private static func testRealScan(_ m: AppModel, _ root: String, _ folder: URL) async {
      // macOS 15 works out colours and layouts on other threads too, and the app crashed there while its own colours insisted on the main one.
      let colours = [Color.only, .ink, .slate, .panel], fine = await Task.detached { colours.allSatisfy { NSColor($0).usingColorSpace(.sRGB) != nil } }.value
      log("colours off the main thread: \(fine)")
      m.target = .init(folder: URL(fileURLWithPath: root))
      m.scan()
      try? await Task.sleep(for: .milliseconds(60))
      m.cancel()
      try? await Task.sleep(for: .seconds(1.2))
      log("after cancel: \(m.phase), result \(m.result == nil ? "none" : "kept")")
      m.scan()
      await save(folder, "real-scanning", after: 0.1)
      await wait { m.phase == .scanning }
      log("after scan: \(m.phase), files \(m.result?.onlyHere.count ?? -1), seen \(m.result?.filesSeen ?? -1), high \(m.count(.high)), medium \(m.count(.medium))")
      log("opens on the overview: \(m.showsOverview), nothing selected there: \(m.selectedRows.isEmpty && m.selectedEntry == nil && !m.canCopy(m.selectedRows)), dealt with \(m.progress)")
      await save(folder, "real-overview")
      let summary = m.testSummary ?? "", secrets = ["only.p8", "a.p8", "Pictures", "lonely", "shop", "OCDRIVE", (root as NSString).lastPathComponent, NSUserName()]
      log("test summary: \(summary.split(separator: "\n").first { $0.hasPrefix("- Would hurt") } ?? "missing"), names in it: \(secrets.filter { summary.contains($0) })")
      m.bucket = .high
      try? await Task.sleep(for: .seconds(0.5))
      guard let key = m.shown.first(where: { $0.title == "only.p8" }) else { return log("key not found") }
      m.reveal(key.id)
      let high = m.count(.high)
      m.setDone([key], true)
      let marked = m.count(.high), next = m.selection.count
      log("dealt with one: \(m.progress)")
      m.undo()
      log("done: \(high) -> \(marked), next selected \(next), after undo \(m.count(.high)), undo available \(m.undoManager != nil)")
      m.recheck(.row(key))
      await wait { m.checking != nil }
      log("nothing fixed: \(m.notice?.text ?? "no notice")")
      try? FileManager.default.removeItem(atPath: key.path)
      m.recheck(.row(key))
      await wait { m.checking != nil }
      log("after removing it: \(m.notice?.text ?? "no notice"), high \(m.count(.high)), dealt with \(m.progress)")

      // Through the real list, the way a person would: select a line, then use the keyboard.
      m.setAllOpen(false)
      try? await Task.sleep(for: .seconds(0.4))
      func names() -> String { m.lines.map { if case .folder(let g, let o) = $0 { "[\(g.title(home: "")) \(g.rows.count)\(o ? " open" : "")]" } else if case .row(let r, let g) = $0 { g == nil ? r.title : "- " + r.name(in: g!) } else { "" } }.joined(separator: ", ") }
      log("list: \(names())")
      if let w = NSApp.windows.first(where: \.isVisible), let table = tables(in: w.contentView).first(where: { $0.numberOfRows == m.lines.count }) {
        func press(_ code: UInt16, _ text: String) async {
          w.makeFirstResponder(table)
          for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) { w.sendEvent(e) }
          }
          try? await Task.sleep(for: .seconds(0.4))
        }
        let at = m.lines.firstIndex { if case .folder = $0 { true } else { false } } ?? 0
        table.selectRowIndexes(IndexSet(integer: at), byExtendingSelection: false)
        try? await Task.sleep(for: .seconds(0.4))
        log("clicked line \(at): folder selected \(m.selectedFolder != nil), items it covers \(m.selectedRows.count)")
        await press(124, "\u{F703}")
        log("right arrow: \(names())")
        await press(125, "\u{F701}")
        log("down arrow: item selected \(m.selectedFolder == nil && m.selectedRows.count == 1)")
        await save(folder, "real-results")
        await press(123, "\u{F702}")
        log("left arrow: back on folder \(m.selectedFolder != nil)")
        await press(123, "\u{F702}")
        log("left arrow: \(names())")
      } else { log("no list found") }
      if case .folder(let g)? = m.entries.first(where: { if case .folder(let g) = $0 { g.isRepo } else { false } }) {
        m.selection = [g.id]
        m.recheck(.folder(g)); await wait { m.checking != nil }
        log("repo folder, nothing fixed: \(m.notice?.text ?? "none")")
        for f in (try? FileManager.default.contentsOfDirectory(atPath: g.path)) ?? [] where f.hasPrefix("new") { try? FileManager.default.removeItem(atPath: g.path + "/" + f) }
        m.recheck(.folder(g)); await wait { m.checking != nil }
        log("repo folder, one fixed: \(m.notice?.text ?? "none")")
        m.setDone(m.selectedRows, true)
        log("whole folder done: \(m.count(.done)) done, high \(m.count(.high))")
        m.undo()
        log("undone: \(m.count(.done)) done, high \(m.count(.high))")
      } else { log("no repo folder") }
      if let path = ProcessInfo.processInfo.environment["LONEFILE_DRIVE"] { await testCopying(m, root, path, folder) }
      m.search = "b.p8"
      log("filter: \(names()), selected \(m.selectedRows.map(\.title))")
      if let w = NSApp.windows.first(where: \.isVisible), let field = (w.toolbar?.items ?? []).compactMap({ ($0 as? NSSearchToolbarItem)?.searchField }).first {
        w.makeFirstResponder(field)
        try? await Task.sleep(for: .seconds(0.4))
        let marked = m.count(.done)
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51) { NSApp.postEvent(e, atStart: false) }
        try? await Task.sleep(for: .seconds(0.6))
        log("command-delete while typing in the filter: text \"\(m.search)\", marked as done \(m.count(.done) - marked)")
      } else { log("no filter field found") }
      m.search = ""
      log("filter cleared, still on \(m.selectedRows.map(\.title)): \(names())")
      m.scan()
      await save(folder, "real-second-scan", after: 0.12)
      await wait { m.phase == .scanning }
      m.bucket = .high
      log("second scan: \(m.phase), high \(m.count(.high)), dealt with \(m.progress), \(m.shown.map(\.title).sorted())")
      if let path = ProcessInfo.processInfo.environment["LONEFILE_DRIVE"] { await testBackup(m, root, path, folder) }
    }

    /// With LONEFILE_SCAN_DRIVE as well, scans a drive. This Mac's home is a throwaway one, with a copy of one of the files.
    private static func testDriveScan(_ m: AppModel, _ drive: String, _ folder: URL) async {
      let fm = FileManager.default, mine = NSHomeDirectory() + "/Documents", photo = Data(repeating: 7, count: 300_000)
      func put(_ path: String, _ data: Data) {
        try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: path, contents: data)
      }
      func choose(_ path: String) async { (m.problem, m.target) = (nil, nil); m.choose(URL(fileURLWithPath: path)); await wait { m.target == nil && m.problem == nil } }
      put(drive + "/Tax/2024.pdf", Data("2024".utf8)); put(mine + "/Tax/2024.pdf", Data("2024".utf8)); put(drive + "/Tax/2025.pdf", Data("2025".utf8))
      put(drive + "/DCIM/IMG_1.jpg", photo); put(mine + "/renamed.jpg", photo); put(drive + "/DCIM/IMG_2.jpg", photo + photo)
      m.goToStart()
      put(drive + "/backup_manifest.plist", Data()); await choose(drive)
      log("DRIVE Time Machine refused: \(m.target == nil), says: \(m.problem ?? "nothing")")
      try? fm.removeItem(atPath: drive + "/backup_manifest.plist"); await choose(drive)
      try? await Task.sleep(for: .seconds(1))
      log("DRIVE chosen: \(m.target?.name ?? "none"), whole drive \(m.target?.isWholeDrive == true), looks on this Mac \(m.services.contains { $0.source == .thisMac })")
      await save(folder, "real-drive-start")
      m.scan(); await wait { m.phase == .scanning }
      await save(folder, "real-drive-overview")
      m.bucket = .high
      log("DRIVE scanned: \(m.result?.title ?? "none"), only on \(m.result?.here ?? "?"), \(m.shown.map(\.title).sorted()), safe \(m.result?.safe.count ?? -1)")
      log("DRIVE offered as a place for its own files: \(m.menuPlaces.contains { $0.path == drive })")
      await save(folder, "real-drive-results")
      guard let r = m.shown.first(where: { $0.title == "2025.pdf" }) else { return log("DRIVE file not found") }
      m.recheck(.row(r)); await wait { m.checking != nil }
      log("DRIVE nothing fixed: \(m.notice?.text ?? "no notice")")
      put(mine + "/2025.pdf", Data("2025".utf8))
      m.recheck(.row(r)); await wait { m.checking != nil }
      log("DRIVE copied to this Mac: \(m.notice?.text ?? "no notice"), \(m.shown.map(\.title))")
      await testLists(m, drive, mine, folder, put, choose)
    }

    /// Several lists side by side: the drive's, one for a folder, and one for a folder inside that.
    private static func testLists(_ m: AppModel, _ drive: String, _ mine: String, _ folder: URL, _ put: (String, Data) -> Void, _ choose: (String) async -> Void) async {
      func all() -> String { m.lists.map { l in "\((l.title as NSString).lastPathComponent)\(l.listID == m.result?.listID ? " (shown)" : "") \(l.rows.map(\.title).sorted())" }.joined(separator: ", ") }
      func show(_ name: String) { if let l = m.lists.first(where: { ($0.title as NSString).lastPathComponent == name }) { m.show(l.listID) } }
      func settle() async { await wait { m.copying != nil }; try? await Task.sleep(for: .seconds(1.5)) }
      put(mine + "/Work/plan.txt", Data("plan".utf8)); put(mine + "/list.txt", Data("list".utf8))
      if let r = m.shown.first { m.setDone([r], true) }
      let driveScan = m.result?.started
      for f in [mine, mine + "/Work"] { m.goToStart(); await choose(f); m.scan(); await wait { m.phase == .scanning } }
      log("LISTS after three scans: \(all())")
      await save(folder, "real-lists")
      show("OCSTICK")
      log("LISTS back to the drive: not scanned again \(m.result?.started == driveScan), still done \(m.count(.done)), scans next \(m.target?.name ?? "none"), undo offered \(m.undoManager?.canUndo == true)")
      // With the mouse, in the sidebar's last rows. Switching in code said nothing about whether a click arrives.
      if let w = NSApp.windows.first(where: \.isVisible), let list = tables(in: w.contentView).first, let i = m.lists.firstIndex(where: { $0.title.hasSuffix("Work") }) {
        let r = list.rect(ofRow: list.numberOfRows - m.lists.count + i), p = list.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
        }
        try? await Task.sleep(for: .seconds(0.6))
      }
      log("LISTS after a click on Work: \((m.result?.title as NSString?)?.lastPathComponent ?? "none")")
      show("Work"); m.bucket = .high
      if let p = m.places.first(where: { $0.path == drive }) ?? (try? CopyPlace.check(drive, allowDiskImages: true)) { m.copy(m.shown, to: p) }
      show("OCSTICK")
      await settle()
      log("LISTS copied from Work, with the drive's list showing: \(all())")
      show("Work"); m.bucket = .copied
      log("LISTS copied group: \(m.shown.map(\.title)), on the drive's list \({ show("OCSTICK"); return m.count(.copied) }())")
      show("Work"); m.bucket = .copied; m.forget(m.selectedRows.compactMap(m.copy(for:)))
      await settle()
      log("LISTS taken off: \(all())")
      if let l = m.result { m.delete(l) }
      log("LISTS deleted the one showing: \(all())")
      m.goToStart(); await choose(drive)
      log("LISTS last scan of the drive offered: \(m.lastScan?.started == driveScan)")
      if let l = m.lists.first(where: { $0.drive == nil }) { m.delete(l) }
      if let l = m.lists.first { m.delete(l) }
      log("LISTS all deleted: \(m.lists.count), phase \(m.phase), what was done is remembered \(!m.done.isEmpty)")
    }

    /// Adds a drive that already has some of the files, put there by something else.
    private static func testBackup(_ m: AppModel, _ root: String, _ drive: String, _ folder: URL) async {
      func scan() async { m.scan(); await wait { m.phase == .scanning } }
      func said() -> String { (m.result?.services ?? []).filter { $0.source == .drive }.map { "\($0.title), away \($0.isAway == true), stuck \($0.isStuck == true)" }.joined(separator: "; ") }
      m.copies = []
      await scan()
      m.bucket = .high
      let high = m.count(.high), safe = m.result?.safe.count ?? -1
      await m.addBackup(root)
      log("BACKUP own disk refused: \(m.backups.isEmpty), says: \(m.problem ?? "nothing")")
      m.problem = nil
      try? FileManager.default.createDirectory(atPath: drive + "/My old backup", withIntermediateDirectories: true)
      try? FileManager.default.copyItem(atPath: root + "/Pictures", toPath: drive + "/My old backup/Pictures")
      try? FileManager.default.copyItem(atPath: root + "/Code/shop", toPath: drive + "/My old backup/shop")
      await m.addBackup(drive)
      await m.addBackup(drive)
      log("BACKUP added once: \(m.backups.count == 1), says: \(m.notice?.text ?? "nothing")")
      m.scan()
      await wait { m.phase == .scanning && m.steps.drive == nil }
      await save(folder, "real-comparing", after: 0)
      await wait { m.phase == .scanning }
      log("BACKUP scanned: high \(high) -> \(m.count(.high)), safe \(safe) -> \(m.result?.safe.count ?? -1), \(said())")
      await save(folder, "real-backup-overview"); m.bucket = .high; await save(folder, "real-backup-results")
      m.goToStart(); await save(folder, "real-backup-start")
      m.target = nil; m.showLastResults()
      log("BACKUP scan again is for the folder that's shown: \(m.target?.folder.path == m.result?.roots.first)")
      chmod(drive + "/My old backup", 0)
      await scan()
      log("BACKUP closed folder: \(said()), high \(m.count(.high))")
      m.bucket = .high; await save(folder, "real-backup-stuck")
      chmod(drive + "/My old backup", 0o755)
      if let b = m.backups.first { m.removeBackup(b.id) }
      await scan()
      log("BACKUP removed: high \(m.count(.high)), safe \(m.result?.safe.count ?? -1), backups \(m.backups.count)")
    }

    /// Copies to a disk image that stands in for a drive.
    private static func testCopying(_ m: AppModel, _ root: String, _ drive: String, _ folder: URL) async {
      let fm = FileManager.default
      func all() -> [String] { (fm.enumerator(atPath: drive)?.allObjects as? [String] ?? []).filter { !$0.hasPrefix(".") || $0.contains("partial") } }
      func finish() async { await wait { m.copying != nil } }
      do { _ = try CopyPlace.check(root); log("COPY own drive accepted, WRONG") } catch { log("COPY own drive refused: \(error.text)") }
      guard let place = (try? CopyPlace.check(drive, allowDiskImages: true)) else { return log("COPY no drive") }

      guard case .folder(let keys)? = m.entries.first(where: { if case .folder(let g) = $0 { g.path.hasSuffix("/Keys") } else { false } }) else { return log("COPY no keys folder") }
      m.selection = [keys.id]
      let high = m.count(.high)
      m.copy(m.selectedRows, to: place); await finish()
      log("COPY folder of keys: high \(high) -> \(m.count(.high)), copied \(m.count(.copied)), says: \(m.notice?.text ?? "none"), files \(all().filter { $0.hasSuffix(".p8") }.count)")
      m.copy(m.shown.filter { $0.path.hasSuffix("/shop") }, to: place); await finish()
      log("COPY repo: high \(m.count(.high)), says: \(m.notice?.text ?? "none"), saved: \(m.copies.last?.row.detail ?? "nothing")")

      try? Data("changed!".utf8).write(to: URL(fileURLWithPath: keys.path + "/a.p8"))
      if let c = m.copies.first(where: { $0.row.title == "a.p8" }) { m.verify(c); await wait { m.checking != nil }; try? await Task.sleep(for: .seconds(0.5)) }
      log("COPY original changed: dealt with \(m.progress), high \(m.count(.high)), listed again: \(m.shown.map(\.title).contains("a.p8"))")
      if let r = m.shown.first(where: { $0.title == "a.p8" }) { m.copy([r], to: place); await finish() }
      log("COPY again: high \(m.count(.high)), both versions kept: \(all().filter { $0.contains("Keys/a") }.count == 2)")

      let photos = (m.result?.rows ?? []).filter { $0.path.contains("/Pictures") }
      m.copy(photos, to: place)
      for _ in 0..<400 where (m.copying?.progress.files ?? 0) < 500 { try? await Task.sleep(for: .milliseconds(10)) }
      let at = m.copying?.progress.files ?? 0
      await save(folder, "real-copying", after: 0)
      m.stopCopying(); await finish()
      log("COPY cancelled at \(at) of 60,000: leftovers \(all().filter { $0.contains("Pictures") || $0.contains("partial") }.count), says: \(m.notice?.text ?? "none")")

      try? Data("changed while closed".utf8).write(to: URL(fileURLWithPath: keys.path + "/c.p8"))
      let was = m.count(.high)
      m.notice = nil; m.checkReturned(); m.checkOriginals(); for _ in 0..<100 where m.notice == nil { try? await Task.sleep(for: .milliseconds(50)) }
      log("COPY original changed while the app was closed: high \(was) -> \(m.count(.high)), listed again: \(m.shown.map(\.title).contains("c.p8")), says: \(m.notice?.text ?? "none")")
      if let r = m.shown.first(where: { $0.title == "c.p8" }) { m.copy([r], to: place); await finish() }
      m.notice = nil; m.checkOriginals(); try? await Task.sleep(for: .seconds(0.7))
      log("COPY copied again, then opened again: high \(m.count(.high)), says: \(m.notice?.text ?? "none")")

      let cloud = CopyPlace(name: "Dropbox", path: drive, cloud: .dropbox, showsUploads: true)
      if let c = m.copies.first(where: { $0.row.title == "b.p8" }) {
        m.bucket = .copied; m.selection = [c.listed.id]; m.forget([c]); try? await Task.sleep(for: .seconds(0.6)); m.bucket = .high
        log("COPY taken off list: listed again \(m.shown.map(\.title).contains("b.p8")), copy still there \(all().contains { $0.hasSuffix("b.p8") })")
      }
      m.copy(m.shown.filter { $0.title == "b.p8" }, to: cloud)
      log("COPY key to cloud asks first: \(m.question != nil && m.copying == nil)")
      m.question = nil
      await save(folder, "real-after-copying")
    }

    private static func tables(in v: NSView?) -> [NSTableView] {
      guard let v else { return [] }
      return ((v as? NSTableView).map { [$0] } ?? []) + v.subviews.flatMap { tables(in: $0) }
    }

    /// Draws the window as if it were in front, without taking the keyboard away from whoever is using the Mac.
    private static func lookActive() {
      guard let w = NSApp.windows.first(where: \.isVisible) else { return }
      let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
      for name in ["isKeyWindow", "isMainWindow", "_hasActiveAppearance", "hasKeyAppearance", "hasMainAppearance"] {
        let s = NSSelectorFromString(name)
        if let m = class_getInstanceMethod(type(of: w), s) { class_replaceMethod(type(of: w), s, imp_implementationWithBlock(yes), method_getTypeEncoding(m)) }
      }
      for n in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] { NotificationCenter.default.post(name: n, object: w) }
    }

    private static func save(_ folder: URL, _ name: String, after seconds: Double = 0.7) async {
      // LONEFILE_ONLY="0- 11b" takes only the pictures whose names start like that.
      if let only = ProcessInfo.processInfo.environment["LONEFILE_ONLY"], !only.split(separator: " ").contains(where: { name.hasPrefix($0) }) { return }
      try? await Task.sleep(for: .seconds(seconds))
      let window = NSApp.windows.first(where: \.isVisible)
      guard let view = (window?.attachedSheet ?? window)?.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
      view.cacheDisplay(in: view.bounds, to: rep)
      try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    }
  }
#endif
