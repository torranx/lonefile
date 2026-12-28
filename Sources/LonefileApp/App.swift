import ScanCore
import SwiftUI

@main
struct LonefileApp: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate
  @State private var model = AppModel()

  var body: some Scene {
    Window("Lonefile", id: "main") {
      RootView()
        .environment(model)
        .frame(minWidth: 1000, minHeight: 580)
        .onAppear { delegate.model = model }
        .background(FitsScreen())
        #if DEBUG
          .task { await Snapshots.takeIfAsked(model) }
        #endif
    }
    .defaultSize(width: 1180, height: 740)
    .commands { AppCommands(model: model) }
  }
}

/// After the app was stopped in the background, macOS opens the window at the size it once asked for, not the one that fitted.
/// On a small screen it then hangs off both sides. Only looks once, when the window opens, so it never undoes what the person does.
private struct FitsScreen: NSViewRepresentable {
  final class Finder: NSView {
    override func viewDidMoveToWindow() {
      // macOS puts the old size back right after this.
      DispatchQueue.main.async { [weak self] in self?.fit() }
    }

    private func fit() {
      let screens = NSScreen.screens.map(\.visibleFrame)
      guard let window, !window.styleMask.contains(.fullScreen), let room = (window.screen ?? .main)?.visibleFrame,
        let left = screens.map(\.minX).min(), let right = screens.map(\.maxX).max(),
        window.frame.width > room.width, window.frame.minX < left || window.frame.maxX > right
      else { return }
      window.setFrame(NSRect(x: room.minX, y: window.frame.minY, width: room.width, height: window.frame.height), display: true)
    }
  }

  func makeNSView(context: Context) -> Finder { Finder() }
  func updateNSView(_ view: Finder, context: Context) {}
}

struct RootView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var model = model
    Group {
      switch model.phase {
      case .start: StartView().toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
      case .scanning: ScanningView().toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
      case .results: ResultsView()
      }
    }
    .tint(.slate)
    .confirmationDialog("Delete all scan data?", isPresented: $model.confirmingDelete) {
      Button("Delete Scan Data", role: .destructive) { model.deleteScanData() }
    } message: {
      Text("This deletes every list, what you marked as done, and the record of copies you made. Your files and copies aren't touched.")
    }
    .confirmationDialog("Delete the list for \(model.deleting?.title ?? "")?", isPresented: .init(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } }), presenting: model.deleting) { r in
      Button("Delete List", role: .destructive) { model.delete(r) }
    } message: { _ in
      Text("Your files and copies aren't touched, and what you marked as done is remembered for the next scan.")
    }
    .confirmationDialog(
      "Copy \(model.question?.keys == 1 ? "a key" : "\(model.question?.keys ?? 0) keys") to \(model.question?.place.name ?? "")?",
      isPresented: .init(get: { model.question != nil }, set: { if !$0 { model.question = nil } }), presenting: model.question
    ) { q in
      if q.keys < q.rows.count { Button("Copy Everything Else") { model.start(q) } }
      Button(q.keys == q.rows.count ? "Copy Anyway" : q.keys == 1 ? "Copy the Key Too" : "Copy Keys Too") { var q = q; q.includesKeys = true; model.start(q) }
      // Return shouldn't be what sends a key to the cloud.
      Button("Cancel", role: .cancel) {}.keyboardShortcut(q.keys == q.rows.count ? .defaultAction : .cancelAction)
    } message: { q in
      Text("Anyone who gets into your \(q.place.name) could use \(q.keys == 1 ? "it" : "them"). A password manager or another drive is safer.")
    }
    .onChange(of: model.problem != nil) { if model.problem != nil { model.preview = nil } }  // Quick Look would cover the message.
    .alert("That didn't work", isPresented: .init(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
    } message: { Text(model.problem ?? "") }
  }
}

struct AppCommands: Commands {
  let model: AppModel

  var body: some Commands {
    @Bindable var model = model
    // Only for what's enabled. A menu can be a moment behind the list, so each command looks up the selection when it's chosen.
    let rows = model.selectedRows
    CommandGroup(replacing: .newItem) {
      Button("New Scan…") { model.goToStart() }.keyboardShortcut("n").disabled(model.phase != .results)
      Button("Scan Again") { model.scan() }.keyboardShortcut("r").disabled(model.phase == .scanning || model.copying != nil)
      Divider()
      Button("Export Report…") { model.exportReport() }.keyboardShortcut("e").disabled(model.phase != .results)
      Button("Copy Test Summary") { model.copyTestSummary() }.disabled(model.phase != .results)
      Button("Delete This List…") { model.deleting = model.result }.disabled(model.phase != .results || model.copying != nil)
      Button("Delete All Scan Data…") { model.confirmingDelete = true }.disabled(model.result == nil || model.phase == .scanning || model.copying != nil)
    }
    CommandGroup(before: .sidebar) {
      Button("Overview") { model.showsOverview = true }.keyboardShortcut("0").disabled(model.phase != .results)
      ForEach(Bucket.allCases) { b in
        Button(b.title) { model.bucket = b }
          .keyboardShortcut(KeyEquivalent(Character("\(b.rawValue + 1)"))).disabled(model.phase != .results)
      }
      Divider()
      Toggle("Group by Folder", isOn: $model.byFolder).keyboardShortcut("g", modifiers: [.command, .control])
      Button("Open All Folders") { model.setAllOpen(true) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(!model.byFolder || model.phase != .results)
      Button("Close All Folders") { model.setAllOpen(false) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(!model.byFolder || model.phase != .results)
      Picker("Sort By", selection: $model.order) { ForEach(RowOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
      Divider()
    }
    CommandMenu("Item") {
      Button("Check Again") { if let e = model.selectedEntry { model.recheck(e) } }
        .keyboardShortcut("k").disabled(model.selectedEntry == nil || model.checking != nil)
      Menu("Copy To") { CopyItems(model: model) { model.selectedRows } }.disabled(!model.canCopy(rows))
      Button(model.readyPlace.map { "Copy to \($0.name)" } ?? "Copy to Last Place") { if let p = model.readyPlace { model.copy(model.selectedRows, to: p) } }
        .keyboardShortcut("c", modifiers: [.command, .shift]).disabled(model.readyPlace == nil || !model.canCopy(rows))
      Button(model.bucket == .done ? "Put Back" : "Mark as Done") {
        // While typing in the filter, ⌘⌫ deletes the text, as in any other app.
        if let e = NSApp.currentEvent, e.type == .keyDown, let text = (e.window ?? NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible))?.firstResponder as? NSTextView {
          return text.deleteToBeginningOfLine(nil)
        }
        model.setDone(model.selectedRows, model.bucket != .done)
      }
        .keyboardShortcut(.delete).disabled(rows.isEmpty || model.bucket == .copied)
      Divider()
      Button("Quick Look") { model.showPreview() }.keyboardShortcut("y").disabled(rows.count != 1)
      Button("Show in Finder") { model.showSelection() }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(rows.isEmpty)
      Button("Copy Path") { model.copyPaths(model.selectedRows) }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(rows.isEmpty)
    }
    CommandGroup(replacing: .help) {}
  }
}

extension Date {
  /// "just now", "5 minutes ago", "yesterday"
  var ago: String { Date().timeIntervalSince(self) < 60 ? "just now" : formatted(.relative(presentation: .named)) }
}

extension Int64 {
  /// Written the way Finder writes sizes.
  var asSize: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
