import QuickLook
import ScanCore
import SwiftUI

struct ResultsView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.undoManager) private var undoManager
  @FocusState private var listFocused: Bool
  @FocusState private var sidebarFocused: Bool

  var body: some View {
    @Bindable var model = model
    NavigationSplitView {
      sidebar.navigationSplitViewColumnWidth(min: 230, ideal: 248, max: 320)
    } detail: {
      page
        .frame(maxWidth: .infinity, maxHeight: .infinity).background { Color.panel.ignoresSafeArea() }
        .toolbar {
          // Without the title, nothing else pushes these to the right.
          if #available(macOS 26, *) { ToolbarSpacer(.flexible) } else { ToolbarItem { Spacer() } }
          ToolbarItemGroup(placement: .primaryAction) {
            Button("Export Report", systemImage: "square.and.arrow.up") { model.exportReport() }.help("Save a checklist to work through")
            Button("Scan Again", systemImage: "arrow.clockwise") { model.scan() }.disabled(model.copying != nil).help(model.copying == nil ? "Scan \(model.target?.name ?? "this Mac") again" : "Wait for the copy to finish")
          }
        }
        .toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
    .navigationTitle(model.showsOverview ? "Overview" : model.bucket.title)
    .overlay(alignment: .bottom) {
      VStack(spacing: 10) {
        if let n = model.notice { NoticeView(notice: n).transition(.move(edge: .bottom).combined(with: .opacity)).id(n.id) }
        if let c = model.copying { CopyBar(state: c).transition(.move(edge: .bottom).combined(with: .opacity)) }
      }
      .padding(.bottom, 74).padding(.leading, 248)
    }
    .animation(.snappy(duration: 0.25), value: model.notice)
    .animation(.snappy(duration: 0.25), value: model.copying == nil)
    .quickLookPreview($model.preview, in: model.previews)
    .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
  }

  @ViewBuilder private var page: some View {
    if model.showsOverview, let r = model.result {
      OverviewView(result: r)
    } else if model.bucketRows.isEmpty {
      empty.frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      @Bindable var model = model
      HSplitView {
        // The list starts at its smallest, and can be dragged wider.
        list.frame(minWidth: 358, maxWidth: 600, maxHeight: .infinity)
        detail.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
      }
      .searchable(text: $model.search, placement: .toolbar, prompt: "Filter by name")
      .onAppear { listFocused = true }
    }
  }

  // MARK: Sidebar

  private enum Page: Hashable { case overview, group(Bucket) }

  private var sidebar: some View {
    List(selection: Binding<Page?>(get: { model.showsOverview ? .overview : .group(model.bucket) }, set: { if case .group(let b) = $0 { model.bucket = b } else if $0 == .overview { model.showsOverview = true } })) {
      Section { Label("Overview", systemImage: "house").labelStyle(SidebarLabel(color: .soft)).padding(.vertical, 2).listRowBackground(highlight(model.showsOverview)).tag(Page.overview) }
      Section { groups([.high, .unsure]) }
      Section { groups([.medium, .low]) }
      Section { groups([.copied, .done]) }
      if !model.others.isEmpty {
        Section { ForEach(model.lists, id: \.listID) { other($0) } } header: { Text("Your scans").font(.caption).foregroundStyle(Color.soft) }
      }
    }
    .focused($sidebarFocused)
    .scrollContentBackground(.hidden).background { QuietSelection() }.background { Color.card.ignoresSafeArea() }
    .safeAreaInset(edge: .bottom) { if let r = model.result { footer(r) } }
  }

  private func highlight(_ isOn: Bool) -> some View {
    RoundedRectangle(cornerRadius: 8).fill(isOn ? sidebarFocused ? Color.picked : .pickedAway : .clear).padding(.horizontal, 10)
  }

  private func groups(_ list: [Bucket]) -> some View {
    ForEach(list) { b in
      let n = model.count(b), isHot = b == .high && n > 0
      HStack {
        Label(b.title, systemImage: b.icon).labelStyle(SidebarLabel(color: isHot ? .only : .soft))
        Spacer(minLength: 4)
        Text(n.formatted()).font(.callout.weight(isHot ? .semibold : .regular)).monospacedDigit().foregroundStyle(isHot ? Color.ink : .soft)
          .accessibilityLabel("\(n.formatted()) item\(n == 1 ? "" : "s")")
      }
      .padding(.vertical, 2).accessibilityElement(children: .combine)
      .listRowBackground(highlight(!model.showsOverview && model.bucket == b))
      .tag(Page.group(b))
    }
  }

  /// "Documents" instead of its whole path, unless another list has that name too.
  private func shortName(_ r: ScanResult) -> String {
    func last(_ r: ScanResult) -> String { r.target.map { $0.isWholeDrive ? $0.name : $0.folder.lastPathComponent } ?? r.title }
    return model.lists.count { last($0) == last(r) } > 1 ? r.title : last(r)
  }

  /// Another list to switch to. A button, not a page: with the arrow keys, every list on the way would open.
  private func other(_ r: ScanResult) -> some View {
    let isShown = r.listID == model.result?.listID, isAway = model.away.contains(r.listID)
    return Button { model.show(r.listID) } label: {
      HStack {
        Label(shortName(r), systemImage: r.target.icon).labelStyle(SidebarLabel(color: .soft)).fontWeight(isShown ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 4)
        if isShown { Image(systemName: "checkmark").font(.callout.weight(.semibold)) } else { Text(r.started.ago).font(.caption).lineLimit(1).layoutPriority(1) }
      }
      .foregroundStyle(Color.soft).padding(.vertical, 2).contentShape(.rect)
    }
    .buttonStyle(.plain).listRowBackground(Color.clear)
    .accessibilityAddTraits(isShown ? .isSelected : [])
    .accessibilityLabel("\(r.title), scanned \(r.started.ago)\(isAway ? ", not connected" : "")")
    .help("\(r.target?.folder.path ?? "This Mac"), scanned \(r.started.formatted(date: .long, time: .shortened))\(isAway ? ". It isn't connected now." : "")")
    .contextMenu {
      Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.target?.folder ?? URL(fileURLWithPath: r.home)]) }.disabled(isAway)
      Button("Delete This List…") { model.deleting = r }
    }
  }

  /// What the list was compared with, so it's clear what it's based on.
  private func footer(_ r: ScanResult) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      if let t = r.services.first(where: { $0.source == .timeMachine }), t.isOn {
        let days = t.daysBehind(now: r.started)
        HStack(spacing: 5) {
          if days != nil || t.asOf == nil { Image(systemName: "exclamationmark.triangle").accessibilityLabel("Warning") }
          Text(t.asOf.map { "Time Machine: last backup \($0.ago)" } ?? "Time Machine couldn't be checked")
        }
        .help(t.note)
      }
      if let t = r.target, model.others.isEmpty { Text(t.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(t.folder.path) }
      ForEach(r.services.filter { [.drive, .thisMac].contains($0.source) }) { d in
        HStack(spacing: 5) {
          if d.isAway == true || d.isStuck == true { Image(systemName: "exclamationmark.triangle").accessibilityLabel("Warning") }
          Text(d.isAway == true ? "\(d.title) wasn't connected" : d.isStuck == true ? "\(d.title) couldn't be read in full" : "Compared with \(d.source == .thisMac ? "this Mac" : d.title)")
        }
        .help(d.note)
      }
      HStack(spacing: 5) {
        if model.isOld { Image(systemName: "clock.badge.exclamationmark").accessibilityLabel("Old scan") }
        Text("Scanned \(r.started.ago)")
      }
      .help(r.started.formatted(date: .long, time: .shortened))
      // Here it's in sight on every page. In the menu bar alone, nobody finds it.
      Button("New Scan…", systemImage: "plus") { model.goToStart() }.buttonStyle(.pill).padding(.top, 8).help("Scan this Mac, a drive or a folder (⌘N)")
    }
    .font(.caption).foregroundStyle(Color.soft)
    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
  }

  // MARK: List

  private var list: some View {
    @Bindable var model = model
    let rows = model.shown
    return VStack(spacing: 0) {
      header(rows)
      if rows.isEmpty {
        ContentUnavailableView {
          Label("No matches", systemImage: "magnifyingglass")
        } description: { Text("Nothing in this group matches.") } actions: {
          Button("Clear Filters") { model.search = ""; model.kind = nil }.buttonStyle(.pill)
        }
        .frame(maxHeight: .infinity)
      } else {
        List(model.lines, selection: $model.selection) { line in
          Group {
            switch line {
            case .folder(let g, let isOpen):
              FolderRow(group: g, home: home, isOpen: isOpen, isChecking: model.checking == g.id) {
                withAnimation(.snappy(duration: 0.2)) { model.setOpen(g, !isOpen) }
              }
            case .row(let r, let g):
              RowView(row: r, home: home, group: g, isChecking: model.checking == r.id)
            }
          }
          .listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 12))
          .listRowBackground(RoundedRectangle(cornerRadius: 10).fill(model.selection.contains(line.id) ? listFocused ? Color.picked : .pickedAway : .clear).padding(.horizontal, 10))
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background { QuietSelection() }
        .focused($listFocused)
        .contextMenu(forSelectionType: String.self) { menu($0) } primaryAction: { ids in
          if let g = folder(ids) { withAnimation(.snappy(duration: 0.2)) { model.setOpen(g, !model.isOpen(g)) } } else { show(model.rows(for: ids)) }
        }
        .onKeyPress(.space) { model.showPreview(); return .handled }
        .onKeyPress(.rightArrow) { move(open: true) }
        .onKeyPress(.leftArrow) { move(open: false) }
      }
    }
  }

  private var home: String { model.result?.home ?? "" }

  /// In the Copied group that's the copy, everywhere else the original.
  private func show(_ rows: [Row]) { if model.bucket == .copied { model.showCopies(rows.compactMap(model.copy(for:))) } else { model.showInFinder(rows) } }

  private func folder(_ ids: Set<String>) -> RowGroup? {
    guard ids.count == 1 else { return nil }
    for case .folder(let g) in model.entries where ids.contains(g.id) { return g }
    return nil
  }

  /// Right opens a folder. Left closes it, or goes from an item to its folder. The same as in Finder.
  private func move(open: Bool) -> KeyPress.Result {
    if let g = model.selectedFolder {
      withAnimation(.snappy(duration: 0.2)) { model.setOpen(g, open) }
      return .handled
    }
    guard !open, model.selection.count == 1 else { return .ignored }
    for case .row(let r, let g?) in model.lines where model.selection.contains(r.id) {
      model.selection = [g.id]
      return .handled
    }
    return .ignored
  }

  /// The same number as in the sidebar, big, with what it means beside it.
  private func header(_ rows: [Row]) -> some View {
    let n = model.count(model.bucket).formatted(), p = model.bucket == .high ? model.progress : (done: 0, total: 0)
    return VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .bottom, spacing: 13) {
        Text(n).font(.title(n.count < 3 ? 48 : n.count < 5 ? 38 : 28)).tracking(-1).fixedSize()
        VStack(alignment: .leading, spacing: 1) {
          Text(model.bucket.headline).font(.title(18)).lineLimit(1).minimumScaleFactor(0.8)
          Text(p.done > 0 ? "\(p.done) of \(p.total) dealt with" : model.bucket.note).font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, n.count < 3 ? 5 : 2).frame(maxWidth: .infinity, alignment: .leading)
        if model.bucketRows.count > 1 { options }
      }
      .foregroundStyle(Color.ink)
      if p.done > 0 { Meter(done: p.done, total: p.total) }
      if let kind = model.kind {
        Button { model.kind = nil } label: { Label("Only \(kind.rawValue)", systemImage: "xmark").labelStyle(.titleAndIcon) }.buttonStyle(.pill).help("Show all kinds")
      }
    }
    .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
  }

  /// What to show and in which order.
  private var options: some View {
    @Bindable var model = model
    let kinds = Dictionary(grouping: model.bucketRows, by: \.category).mapValues(\.count)
    return Menu {
      Picker("Show", selection: $model.kind) {
        Text("All Kinds").tag(ScanCore.Category?.none)
        ForEach(ScanCore.Category.allCases.filter { kinds[$0] != nil }, id: \.self) { k in Text("\(k.rawValue) (\(kinds[k] ?? 0))").tag(ScanCore.Category?.some(k)) }
      }
      .pickerStyle(.inline)
      Picker("Sort", selection: $model.order) { ForEach(RowOrder.allCases.filter { model.bucket != .copied || $0 != .newest }, id: \.self) { Text(orderName($0)).tag($0) } }
        .pickerStyle(.inline)
      Divider()
      Toggle("Group by Folder", isOn: $model.byFolder)
    } label: {
      Image(systemName: "line.3.horizontal.decrease").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.soft).frame(width: 26, height: 24).contentShape(.rect)
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .accessibilityLabel("Filter and sort").help("Filter, sort, or group by folder")
  }

  /// Copies are already safe, so they have no worst one. Newest comes first instead.
  private func orderName(_ o: RowOrder) -> String { model.bucket == .copied && o == .worst ? RowOrder.newest.rawValue : o.rawValue }

  // MARK: Nothing in this group

  @ViewBuilder private var empty: some View {
    let unsure = model.count(.unsure)
    switch model.bucket {
    case .high:
      HStack(spacing: 40) {
        VStack(alignment: .leading, spacing: 0) {
          Text("Nothing left here").font(.title(38)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
          Text(unsure > 0 ? "\(unsure.formatted()) item\(unsure == 1 ? "" : "s") couldn't be checked, so look at \(unsure == 1 ? "that" : "those") next." : "Nothing else this scan checked would hurt to lose. Later changes aren't included.")
            .font(.system(size: 16)).lineSpacing(3).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
          if unsure > 0 { Button("Show Them") { model.bucket = .unsure }.buttonStyle(.pill(main: true, big: true)).padding(.top, 22) }
        }
        .frame(width: 330, alignment: .leading)
        EmptyNest().frame(maxWidth: 390)
      }
      .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.hero, in: .rect(cornerRadius: 20)).padding(.horizontal, 32).padding(.bottom, 32)
    case .copied: ContentUnavailableView("Nothing copied yet", systemImage: Bucket.copied.icon, description: Text("Use Copy To… on any item to save it to a cloud folder or another drive."))
    case .done: ContentUnavailableView("Nothing marked as done", systemImage: Bucket.done.icon)
    default: ContentUnavailableView("Nothing here", systemImage: model.bucket.icon)
    }
  }

  @ViewBuilder private func menu(_ ids: Set<String>) -> some View {
    let rows = model.rows(for: ids), g = folder(ids)
    if model.bucket == .copied {
      let copies = rows.compactMap(model.copy(for:))
      if copies.count == 1 { Button("Check Copy") { model.verify(copies[0]) }.disabled(model.checking != nil) }
      Button(copies.count == 1 ? "Show Copy in Finder" : "Show Copies in Finder") { model.showCopies(copies) }
      Button("Show Original in Finder") { model.showInFinder(rows) }
      Divider()
      Button("Take Off List") { model.forget(copies) }
    } else if !rows.isEmpty {
      if model.canCopy(rows) {
        Menu("Copy To") { CopyItems(model: model) { rows } }
        Divider()
      }
      if let g { if model.canRecheck(g) { Button("Check Folder Again") { model.recheck(.folder(g)) }.disabled(model.checking != nil) } }
      else if rows.count == 1 { Button("Check Again") { model.recheck(.row(rows[0])) }.disabled(model.checking != nil) }
      Button(model.bucket == .done ? (rows.count == 1 ? "Put Back" : "Put \(rows.count) Back") : rows.count == 1 ? "Mark as Done" : "Mark \(rows.count) as Done") {
        model.setDone(rows, model.bucket != .done)
      }
      Divider()
      if g == nil, rows.count == 1 { Button("Quick Look") { model.selection = ids; model.showPreview() } }
      Button("Show in Finder") { if let g { model.showInFinder(g) } else { model.showInFinder(rows) } }
      if let repo = g.flatMap({ $0.isRepo ? $0.path : nil }) ?? (rows.count == 1 && rows[0].isRepo ? rows[0].path : nil) {
        Button("Open in Terminal") { model.openTerminal(repo) }
      }
      Button(rows.count == 1 ? "Copy Path" : "Copy Paths") { model.copyPaths(rows) }
    }
  }

  // MARK: Detail

  @ViewBuilder private var detail: some View {
    let rows = model.selectedRows
    if let g = model.selectedFolder {
      FolderDetail(group: g, home: home).id(g.id)
    } else if rows.count == 1, let c = model.copy(for: rows[0]) {
      CopyDetail(copy: c, home: home).id(c.id)
    } else if rows.count > 1, model.bucket == .copied {
      let copies = rows.compactMap(model.copy(for:))
      several("\(rows.count) copies selected", nil) {
        Button("Show Copies") { model.showCopies(copies) }
        Button("Take Off List") { model.forget(copies) }
      }
    } else if rows.count == 1 {
      DetailView(row: rows[0], isDone: model.isDone(rows[0])).id(rows[0].id)
    } else if rows.count > 1 {
      let isDone = model.bucket == .done
      several("\(rows.count) items selected", isDone ? "Put them back to see them in their groups again." : "Copy them somewhere safe, or mark them as done if you don't need them.") {
        if model.canCopy(rows), !isDone { CopyMenu(rows: rows.filter(\.canCopy), isPrimary: true) }
        Button(isDone ? "Put Back" : "Mark as Done") { model.setDone(rows, !isDone) }
        Button("Show in Finder") { model.showInFinder(rows) }
      }
    } else if model.shown.isEmpty {
      Color.clear
    } else {
      ContentUnavailableView("No item selected", systemImage: "sidebar.right", description: Text("Select an item to see why it matters and what to do."))
    }
  }

  private func several(_ title: String, _ text: String?, @ViewBuilder _ buttons: () -> some View) -> some View {
    VStack(spacing: 0) {
      Text(title).font(.title(24)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
      if let text { Text(text).foregroundStyle(Color.soft).multilineTextAlignment(.center).frame(maxWidth: 300).padding(.top, 8) }
      VStack(spacing: 10, content: buttons).buttonStyle(.pill).padding(.top, 20)
    }
    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// The icons stay quiet, except for the one that matters.
private struct SidebarLabel: LabelStyle {
  let color: Color

  func makeBody(configuration c: Configuration) -> some View {
    Label { c.title.foregroundStyle(Color.ink) } icon: { c.icon.foregroundStyle(color) }
  }
}

/// Turns off a list's own blue highlight, so the rows can draw a quieter one. The list still does everything else.
/// If macOS ever stops letting this work, the blue comes back and the rows can still be read.
private struct QuietSelection: NSViewRepresentable {
  func makeNSView(context: Context) -> Finder { Finder() }
  func updateNSView(_ v: Finder, context: Context) { v.apply() }

  final class Finder: NSView {
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
    override func layout() { super.layout(); apply() }

    func apply() {
      // The list is beside this view, a few levels up. Only the nearest one is touched.
      DispatchQueue.main.async { [weak self] in
        var up = self?.superview
        for _ in 0..<4 {
          if let t = Self.table(in: up) { t.selectionHighlightStyle = .none; return }
          up = up?.superview
        }
      }
    }
    private static func table(in v: NSView?) -> NSTableView? {
      guard let v else { return nil }
      if let t = v as? NSTableView { return t }
      for s in v.subviews { if let t = table(in: s) { return t } }
      return nil
    }
  }
}

struct FolderRow: View {
  let group: RowGroup
  let home: String
  let isOpen: Bool
  let isChecking: Bool
  let toggle: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Line(symbol: "folder.fill", name: group.title(home: home), note: group.note, isChecking: isChecking)
      Button(action: toggle) {
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.soft)
          .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 22, height: 30).contentShape(.rect)
      }
      .buttonStyle(.plain).accessibilityLabel(isOpen ? "Close folder" : "Open folder")
    }
    .help(group.path)
    .accessibilityElement(children: .combine).accessibilityValue(isOpen ? "Open" : "Closed")
  }
}

struct RowView: View {
  @Environment(AppModel.self) private var model
  let row: Row
  let home: String
  var group: RowGroup?
  let isChecking: Bool

  var body: some View {
    Line(symbol: row.symbol, name: group.map(row.name(in:)) ?? row.title, note: status ?? row.note(in: group, home: home), place: place, isChecking: isChecking, when: model.order == .newest ? row.modified : nil)
      .padding(.leading, group == nil ? 0 : 30).help(row.path)
      .accessibilityElement(children: .combine)
  }

  /// In a plain list nothing else says where an item is.
  private var place: String? { model.byFolder ? nil : row.folder(home: home) }

  private var status: String? {
    model.copy(for: row).map(model.status) ?? model.waiting(for: row).map { model.troubles[$0.id] == nil ? "Copied. Uploading to \($0.place.name)…" : model.status($0) }
  }
}

/// An icon, a name, and one or two short lines about it.
private struct Line: View {
  let symbol: String
  let name: String
  let note: String
  var place: String?
  let isChecking: Bool
  var when: Date?

  var body: some View {
    HStack(spacing: 12) {
      Group { if isChecking { ProgressView().controlSize(.small) } else { Image(systemName: symbol).font(.system(size: 16)) } }
        .foregroundStyle(Color.soft).frame(width: 22).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 1) {
        Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1).truncationMode(.middle)
        if !note.isEmpty { Text(note).font(.callout).foregroundStyle(Color.soft).lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true) }
        if let place { Text(place).font(.caption).foregroundStyle(Color.soft).lineLimit(1).truncationMode(.middle) }
      }
      Spacer(minLength: 0)
      if let when { Text(Date().timeIntervalSince(when) < 60 ? "just now" : when.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))).font(.caption).foregroundStyle(Color.soft).fixedSize() }
    }
    .padding(.vertical, 6)
  }
}

struct NoticeView: View {
  @Environment(AppModel.self) private var model
  let notice: Notice

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: notice.icon).foregroundStyle(notice.icon.hasPrefix("exclamation") ? Color.only : .slate).accessibilityHidden(true)
      Text(notice.text).foregroundStyle(Color.ink).lineLimit(5).fixedSize(horizontal: false, vertical: true)
      if notice.canUndo { Button("Undo") { model.undo() }.buttonStyle(.pill) }
    }
    .padding(.horizontal, 16).padding(.vertical, 10)
    .background { FloatingPanel() }
    .frame(maxWidth: 520)
    .task(id: notice.id) {
      try? await Task.sleep(for: .seconds(notice.canUndo || notice.text.count > 60 ? 8 : 5))
      if !Task.isCancelled, model.notice?.id == notice.id { model.notice = nil }
    }
  }
}
