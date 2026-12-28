import ScanCore
import SwiftUI

/// "Copy to Dropbox" once there's a last place, with the others in the menu beside it. "Copy To…" before that.
struct CopyMenu: View {
  @Environment(AppModel.self) private var model
  let rows: [Row]
  var isPrimary = false
  /// Others here are already copied.
  var isRest = false
  var isBig = false
  /// Says how much it is before a place is chosen.
  var saysSize = false

  var body: some View {
    Group {
      if let last = model.readyPlace {
        HStack(spacing: isPrimary ? 1 : -1) {
          Button("Copy\(all) to \(last.name)") { model.copy(rows, to: last) }.buttonStyle(.pill(main: isPrimary, big: isBig, side: .left))
          Menu { items } label: { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).accessibilityLabel("Other places") }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill(main: isPrimary, big: isBig, side: .right))
        }
      } else {
        Menu { items } label: {
          HStack(spacing: 7) {
            Text("Copy\(all) To…")
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).accessibilityHidden(true)
          }
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill(main: isPrimary, big: isBig))
      }
    }
    .fixedSize().help((saysSize ? size + ". " : "") + "Saves a copy somewhere else. The original isn't changed. (⇧⌘C)")
  }

  @ViewBuilder private var items: some View { if saysSize { Section(size) { CopyItems { rows } } } else { CopyItems { rows } } }

  private var all: String { isRest ? " the Rest" : Set(rows.map(\.path)).count > 1 ? " All" : "" }

  /// A repo's history has no size until it's saved.
  private var size: String {
    let bytes = rows.reduce(0) { $0 + $1.size }, hasRepos = rows.contains(where: \.isRepo)
    return "\(rows.count) thing\(rows.count == 1 ? "" : "s")" + (bytes > 0 ? ", \(bytes.asSize)" : "") + (hasRepos ? bytes > 0 ? " plus git history" : ", git history" : "")
  }
}

/// The places to choose from. Shared by the button, the menu bar and the right-click menu.
struct CopyItems: View {
  @Environment(AppModel.self) private var environmentModel: AppModel?
  var model: AppModel?
  let rows: () -> [Row]

  var body: some View {
    if let m = model ?? environmentModel {
      ForEach(m.menuPlaces) { p in
        Button(p.name, systemImage: p.isCloud ? "cloud" : "externaldrive") { m.copy(rows(), to: p) }
      }
      if !m.menuPlaces.isEmpty { Divider() }
      Button("Choose Folder or Drive…") { m.choosePlace(for: rows()) }
    }
  }
}

/// What to do about an item or everything in a folder, with the buttons that do it.
struct NextStep: View {
  @Environment(AppModel.self) private var model
  let rows: [Row]
  let isDone: Bool
  /// Set for a folder that is a repo.
  var repo: String?

  var body: some View {
    let waiting = isDone ? [] : rows.compactMap { model.waiting(for: $0) }, rest = isDone ? [] : model.notOnItsWay(rows)
    if let c = waiting.first(where: { model.troubles[$0.id] != nil }), let t = model.troubles[c.id] {
      Card("\(c.place.name) can't upload \(t.what)", "macOS says: “\(t.reason)”.\(t.total > 1 ? " File: \(t.name)" : "") Rename it and copy again, or copy it somewhere else.") {
        FlowLayout(spacing: 10) {
          if !rest.isEmpty { CopyMenu(rows: rest, isPrimary: true, isRest: rest.count < rows.count) }
          Button("Show Copy") { model.showCopies([c]) }.buttonStyle(.pill)
        }
      }
    } else if let c = waiting.first {
      Card(rest.isEmpty ? "Uploading to \(c.place.name)" : "\(waiting.count) of \(rows.count) copied, uploading to \(c.place.name)", rest.isEmpty ? "This leaves the list when the upload finishes." : "Those leave the list when the upload finishes.", isBusy: true) {
        FlowLayout(spacing: 10) {
          if !rest.isEmpty { CopyMenu(rows: rest, isPrimary: true, isRest: true) }
          Button("Show Copy") { model.showCopies([c]) }.buttonStyle(.pill)
        }
      }
    } else { advice(rest) }
  }

  private func advice(_ able: [Row]) -> some View {
    let row = rows[0], isOne = rows.count == 1, (title, text) = heading
    let command = isOne ? row.command : nil, needsAccess = !model.hasFullAccess && rows.contains(where: \.isAboutAccess), areKeys = rows.allSatisfy { $0.category == .keys }
    return Card(title, text) {
      if let command {
        Text(command).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Color.box, in: .rect(cornerRadius: 10))
      }
      FlowLayout(spacing: 10) {
        if let command { Button("Copy Command") { model.copy(command, saying: "Command copied") }.buttonStyle(.pill(main: true)) }
        if needsAccess, !isDone { Button("Open Settings") { model.openAccessSettings() }.buttonStyle(.pill(main: true)).help("Turn on Full Disk Access, so protected folders and Time Machine can be checked") }
        if let path = repo ?? (isOne && row.isRepo ? row.path : nil) { Button("Open in Terminal") { model.openTerminal(path) }.buttonStyle(.pill).help("Opens Terminal in this folder. Runs nothing.") }
        if !able.isEmpty { CopyMenu(rows: able, isPrimary: command == nil && !needsAccess && able.contains { $0.impact != .low && !$0.isRepo && $0.category != .keys }) }
        // For keys this is the usual next step, so it sits with the advice.
        if areKeys, !isDone { Button(isOne ? "Mark as Done" : "Mark All as Done") { model.setDone(rows, true) }.buttonStyle(.pill).help("You saved it yourself or don't need it (⌘⌫)") }
      }
      if let note = note(able, command != nil) { Text(note).font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true) }
    }
  }

  private var heading: (String, String) {
    if rows.count == 1 { return rows[0].advicePair }
    let same = Set(rows.map(\.advice)).count == 1, canCopy = rows.contains(where: \.canCopy)
    if same, rows[0].advicePair.first != "Copy it somewhere else" { return ("What to do with each one", rows[0].advice) }
    if same { return ("Copy them somewhere else", rows[0].advicePair.rest) }
    return (!canCopy ? "Each one needs something else" : repo != nil ? "Copy the whole repo" : "Copy them somewhere else", canCopy ? "Or deal with each one below." : "Pick one below to see what to do.")
  }

  private func note(_ able: [Row], _ hasCommand: Bool) -> String? {
    var out: [String] = []
    let left = rows.count { !$0.canCopy }
    if hasCommand { out.append("Lonefile never runs commands for you.") }
    if !able.isEmpty {
      if left > 0 { out.append("\(left) of these can't be copied, such as databases.") }
      else if able.allSatisfy(\.isRepo) { out.append(Set(able.map(\.path)).count == 1 ? "Copying saves this repo's full history as one file, plus its uncommitted files." : "Copying saves each repo's full history as one file, plus its uncommitted files.") }
      else if able.allSatisfy({ $0.category == .keys }) { out.append("For keys, another drive is safer than a cloud folder.") }
    }
    return out.isEmpty ? nil : out.joined(separator: " ")
  }
}

/// A heading, a line of text, and what can be done.
struct Card<Content: View>: View {
  let title: String
  let text: String
  let isBusy: Bool
  let content: Content

  init(_ title: String, _ text: String, isBusy: Bool = false, @ViewBuilder _ content: () -> Content) { (self.title, self.text, self.isBusy, self.content) = (title, text, isBusy, content()) }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 9) {
          if isBusy { ProgressView().controlSize(.small) }
          Text(title).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
        }
        if !text.isEmpty { Text(text).lineSpacing(2).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
      }
      content
    }
    .padding(.horizontal, 22).padding(.vertical, 20).frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.card, in: .rect(cornerRadius: 14))
  }
}

/// Stays up while copying, so the rest of the app can be used meanwhile.
struct CopyBar: View {
  @Environment(AppModel.self) private var model
  let state: CopyState
  /// Nothing has been written for a while. The first time an app uses a drive or cloud folder, macOS holds it there until the person answers.
  @State private var isHeld = false

  var body: some View {
    let p = state.progress, isWaiting = p.bytes == 0 && p.totalBytes > 0
    HStack(spacing: 14) {
      VStack(alignment: .leading, spacing: 5) {
        Text(title(p)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
        if let f = state.fraction { ProgressView(value: f).tint(.main) } else { ProgressView().progressViewStyle(.linear).tint(.main) }
        Text(isHeld && isWaiting ? "Waiting for macOS. If it's asking about access, choose Allow." : detail(p)).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
      }
      Button("Cancel") { model.stopCopying() }.buttonStyle(.pill).disabled(state.isStopping)
    }
    .task(id: isWaiting) {
      isHeld = false
      if isWaiting, (try? await Task.sleep(for: .seconds(3))) != nil { isHeld = true }
    }
    .padding(.horizontal, 16).padding(.vertical, 11).frame(width: 440)
    .background { FloatingPanel() }
    .accessibilityElement(children: .contain)
  }

  private func title(_ p: CopyProgress) -> String {
    state.isStopping ? "Cancelling…" : p.name.isEmpty ? "Getting ready to copy to \(state.place)" : "Copying “\(p.name)” to \(state.place)"
  }
  private func detail(_ p: CopyProgress) -> String {
    var parts: [String] = []
    if p.totalFiles > 1 { parts.append("\(p.files.formatted()) of \(p.totalFiles.formatted()) files") }
    if p.totalBytes > 0 { parts.append("\(p.bytes.asSize) of \(p.totalBytes.asSize)") }
    if !model.queue.isEmpty { parts.append("\(model.queue.count) more waiting") }
    return parts.isEmpty ? "Looking at the files" : parts.joined(separator: "  ·  ")
  }
}

struct FloatingPanel: View {
  var body: some View {
    RoundedRectangle(cornerRadius: 14).fill(Color.panel).stroke(Color.edge, lineWidth: 1)
      .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
  }
}

/// One copy in the Copied group.
struct CopyDetail: View {
  @Environment(AppModel.self) private var model
  let copy: CopyRecord
  let home: String

  var body: some View {
    let isConnected = copy.place.current != nil
    Pane(title: copy.row.title) {
      HStack(spacing: 9) {
        if isWrong { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.only) } else if copy.isWaiting { ProgressView().controlSize(.small) } else { PageMark(kind: mark(isConnected)) }
        Text(model.status(copy))
      }
      .foregroundStyle(isWrong ? Color.onlyText : !copy.isWaiting && mark(isConnected) == .copied ? .copied : .slate)
    } content: {
      Text(note(isConnected)).font(.system(size: 15)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
      if LookInside.suits(copy.row) { LookInside(row: copy.row) }
      Facts {
        fact("Copied", copy.date.formatted(date: .long, time: .shortened))
        if let u = copy.uploaded { fact("Uploaded", u.formatted(date: .long, time: .shortened)) }
        fact("Folder", (copy.top as NSString).deletingLastPathComponent)
        fact("Original", copy.row.shortPath(home: home))
        if copy.row.isRepo { fact("Contains", copy.row.detail) } else if copy.files.count > 1 { fact("Files", copy.files.count.formatted()) }
        if copy.size > 0 { fact("Size", copy.size.asSize) }
      }
      if copy.row.isRepo { Text("“How to restore.txt” is in the same folder.").font(.callout).foregroundStyle(Color.soft) }
    } bar: { CopiedBar(copies: [copy]) }
  }

  private var isWrong: Bool { (model.missing[copy.id] ?? 0) > 0 || copy.isWaiting && model.troubles[copy.id] != nil }
  /// Green only when the copy can be seen now.
  private func mark(_ isConnected: Bool) -> PageMark.Kind { copy.place.isCloud && !copy.place.showsUploads ? .unsure : isConnected || model.isDemo ? .copied : .copiedAway }

  private func note(_ isConnected: Bool) -> String {
    if (model.missing[copy.id] ?? 0) > 0 { return "The original is listed again, so you can make a new copy." }
    if copy.isWaiting, let t = model.troubles[copy.id] { return "macOS says: “\(t.reason)”.\(t.total > 1 ? " File: \(t.name)" : "") This copy won't count until that's fixed." }
    if copy.isWaiting { return "This copy won't count until the upload finishes." }
    if copy.place.isCloud, !copy.place.showsUploads { return "This version can't see whether it uploaded. Check in \(copy.place.name), then mark the original as done." }
    if copy.place.isCloud { return "This service syncs, so deleting the copy on any device deletes it here too." }
    return isConnected || model.isDemo ? "It matched the original when it was made." : "It isn't connected now. The copy matched the original when it was made."
  }
}

struct CopiedBar: View {
  @Environment(AppModel.self) private var model
  let copies: [CopyRecord]

  var body: some View {
    if copies.count == 1 {
      Button { model.verify(copies[0]) } label: {
        ZStack {
          Text("Check Copy").opacity(model.checking == nil ? 1 : 0)
          if model.checking != nil { ProgressView().controlSize(.small) }
        }
      }
      .disabled(model.checking != nil).help("See if the copy is still there (⌘K)")
    }
    Button(copies.count == 1 ? "Show Copy" : "Show Copies") { model.showCopies(copies) }.help("Show in Finder (⇧⌘F)")
    Spacer(minLength: 0)
    Button("Take Off List") { model.forget(copies) }.help("Stops counting this as a copy. The files stay where they are.")
  }
}
