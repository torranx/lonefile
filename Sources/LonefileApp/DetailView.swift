import ScanCore
import SwiftUI

/// The right side of the window: a title, where it stands, what to do, and the same buttons at the bottom every time.
struct Pane<Status: View, Content: View, Bar: View>: View {
  let title: String
  @ViewBuilder let status: Status
  @ViewBuilder let content: Content
  @ViewBuilder let bar: Bar

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        VStack(alignment: .leading, spacing: 8) {
          Text(title).font(.title(27)).foregroundStyle(Color.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
          status.font(.system(size: 14, weight: .semibold))
        }
        content
      }
      .frame(maxWidth: 620, alignment: .leading).padding(.horizontal, 32).padding(.top, 8).padding(.bottom, 24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollBounceBehavior(.basedOnSize)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      HStack(spacing: 10) { bar }
        .buttonStyle(.pill).lineLimit(1).padding(.horizontal, 32).padding(.vertical, 13).frame(maxWidth: .infinity)
        .background(Color.panel).overlay(alignment: .top) { Color.edge.frame(height: 1) }
    }
  }
}

struct Facts<Content: View>: View {
  @ViewBuilder let content: Content
  var body: some View { Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 22, verticalSpacing: 9) { content }.font(.callout).padding(.horizontal, 22) }
}
func fact(_ a: String, _ b: String) -> some View {
  GridRow {
    Text(a).foregroundStyle(Color.soft)
    Text(b).foregroundStyle(Color.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
  }
}

/// Whether there's a copy, in a few words. "Can't tell" never looks like good news.
private struct Standing: View {
  @Environment(AppModel.self) private var model
  let rows: [Row]
  let isDone: Bool

  var body: some View {
    let isUnsure = rows[0].verdict == .cantTell, n = rows.count, here = model.result?.here ?? "this Mac"
    HStack(spacing: 9) {
      if isDone { Image(systemName: "checkmark.circle") } else { PageMark(kind: isUnsure ? .unsure : .only) }
      if isDone { Text(n > 1 ? "\(n) items marked as done" : "Marked as done") }
      else if isUnsure { Text(n > 1 ? "Can't tell if these \(n) items have a copy" : "Can't tell if there's a copy") }
      else { Text(n > 1 ? "\(n) items only on \(here)" : "Only on \(here)") }
    }
    .foregroundStyle(isDone ? Color.soft : isUnsure ? .slate : .onlyText)
  }
}

struct DetailView: View {
  @Environment(AppModel.self) private var model
  let row: Row
  let isDone: Bool

  var body: some View {
    Pane(title: row.heading) { Standing(rows: [row], isDone: isDone) } content: {
      if let story { Text(story).font(.system(size: 15)).lineSpacing(3).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true) }
      if LookInside.suits(row) { LookInside(row: row) }
      NextStep(rows: [row], isDone: isDone)
      Facts {
        GridRow {
          Text("Checked").foregroundStyle(Color.soft)
          VStack(alignment: .leading, spacing: 6) {
            if row.claims.isEmpty { Text("Not in a git repo or a cloud folder") }
            ForEach(Array(row.claims.enumerated()), id: \.offset) { _, c in
              Text([.system, .drive, .thisMac].contains(c.source) || c.reason.contains(c.source.rawValue) ? c.reason : "\(c.source.rawValue): \(c.reason)")
            }
          }
          .foregroundStyle(Color.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        fact("Where", row.folder(home: model.result?.home ?? ""))
        if row.count > 1, !row.isRepo { fact("Items", row.count.formatted()) }
        if row.size > 0 { fact("Size", row.size.asSize) }
        if let m = row.modified { fact("Changed", m.formatted(date: .long, time: .omitted)) }
      }
    } bar: {
      // For keys, "Mark as Done" is part of the advice.
      ActionBar(entry: .row(row), doneTitle: isDone ? "Put Back" : row.category == .keys ? nil : "Mark as Done", isDone: isDone) { model.showInFinder([row]) }
    }
  }

  /// What losing it would mean, unless that's only "there's no other copy", which is said above it.
  private var story: String? {
    var out = row.reasons.filter { !Row.isPlain($0) }
    if row.verdict == .cantTell, !isDone { out.append(row.count > 1 ? "These could be the only ones. Treat them that way until they're checked" : "This could be the only one. Treat it that way until it's checked") }
    if row.copies > 0 { out.append("The same file is also in \(row.copies) other place\(row.copies == 1 ? "" : "s") on \(model.result?.here ?? "this Mac")") }
    return out.isEmpty ? nil : out.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
  }
}

/// What a folder holds, so it can be dealt with in one go.
struct FolderDetail: View {
  @Environment(AppModel.self) private var model
  let group: RowGroup
  let home: String

  var body: some View {
    let isDone = model.bucket == .done, isCopied = model.bucket == .copied
    Pane(title: group.title(home: home)) {
      if isCopied { Text("\(group.rows.count) copies").foregroundStyle(Color.slate) } else { Standing(rows: group.rows, isDone: isDone) }
    } content: {
      if !isCopied { NextStep(rows: group.rows, isDone: isDone, repo: group.isRepo ? group.path : nil) }
      VStack(alignment: .leading, spacing: 0) {
        ForEach(group.rows.prefix(12)) { r in
          Button { withAnimation(.snappy(duration: 0.2)) { model.reveal(r.id) } } label: { item(r) }.buttonStyle(.plain)
          if r.id != group.rows.prefix(12).last?.id { Color.edge.frame(height: 1) }
        }
        if group.rows.count > 12 {
          Button("Show All \(group.rows.count) in the List") { withAnimation(.snappy(duration: 0.2)) { model.setOpen(group, true) } }.buttonStyle(.pill).padding(.top, 12)
        }
      }
      .padding(.horizontal, 22)
      Facts {
        fact("Where", shortPath(group.path, home: home))
        if group.size > 0 { fact("Size", group.size.asSize) }
      }
    } bar: {
      if isCopied { CopiedBar(copies: group.rows.compactMap(model.copy(for:))) } else {
        ActionBar(entry: .folder(group), canRecheck: model.canRecheck(group), doneTitle: isDone ? "Put All Back" : group.rows.allSatisfy { $0.category == .keys } ? nil : "Mark All as Done", isDone: isDone) { model.showInFinder(group) }
      }
    }
  }

  private func item(_ r: Row) -> some View {
    HStack(spacing: 12) {
      Image(systemName: r.symbol).foregroundStyle(Color.soft).frame(width: 20)
      Text(r.name(in: group)).font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 8)
      Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.soft)
    }
    .foregroundStyle(Color.ink).padding(.vertical, 10).contentShape(.rect)
  }
}

struct ActionBar: View {
  @Environment(AppModel.self) private var model
  let entry: ListEntry
  var canRecheck = true
  /// nil when the advice already has the button.
  let doneTitle: String?
  let isDone: Bool
  let showInFinder: () -> Void

  var body: some View {
    ViewThatFits(in: .horizontal) {
      row(isTight: false)
      row(isTight: true)
    }
  }

  private func row(isTight: Bool) -> some View {
    let isChecking = model.checking == entry.id
    return HStack(spacing: 10) {
      if canRecheck {
        Button { model.recheck(entry) } label: {
          ZStack {
            Text("Check Again").opacity(isChecking ? 0 : 1)
            if isChecking { ProgressView().controlSize(.small) }
          }
        }
        .disabled(model.checking != nil).help("Look at just this again (⌘K)")
      }
      Button(action: showInFinder) {
        if isTight { Image(systemName: "folder").accessibilityLabel("Show in Finder") } else { Text("Show in Finder") }
      }
      .help("Show in Finder (⇧⌘F)")
      Spacer(minLength: 0)
      if let doneTitle { Button(doneTitle) { model.setDone(entry.rows, !isDone) }.help(isDone ? "Move back to its group" : "You saved it yourself or don't need it (⌘⌫)") }
    }
  }
}

extension Row {
  var title: String { kind == .database ? detail : (path as NSString).lastPathComponent }
  /// Over the details. An unpushed branch is known by its own name.
  var heading: String { kind == .unpushedCommits ? finding.name : title }

  func shortPath(home: String) -> String { ScanCore.shortPath(path, home: home) }

  /// The folder it's in. A repo or database is its own place.
  func folder(home: String) -> String {
    var parent = self
    if kind != .database, !isRepo { parent.path = (path as NSString).deletingLastPathComponent }
    return parent.shortPath(home: home)
  }

  /// One repo can have several rows, so messages name the finding and not just the repo.
  var subject: String { isRepo ? detail : title }

  /// Git rows say what was found as well as why it matters. The rest say it once.
  var reasons: [String] { !isRepo ? [why] : kind == .uncommitted || detail == why ? [detail] : [detail, why] }


  /// True when it says no more than "there's no other copy".
  static func isPlain(_ why: String) -> Bool { why.hasSuffix("no other copy") && why.first?.isNumber != true }

  /// What was found in a repo, in two parts: "checkout-redesign" and "3 unpushed commits · 11 files".
  private var finding: (name: String, note: String) {
    switch kind {
    case .unpushedCommits:
      let parts = detail.components(separatedBy: " on "), files = why.components(separatedBy: " in it ")
      guard parts.count == 2 else { return (detail, "") }
      return (parts[1], parts[0] + (impact == .low ? " · looks merged" : files.count == 2 ? " · " + files[0] : ""))
    case .uncommitted: return ("Not committed", detail.replacing(", not committed", with: ""))
    case .stashes: return ("Set aside in git", detail)
    case .looseCommits: return ("On no branch", detail)
    case .repoWithoutRemote: return ("No remote", detail)
    default: return (detail, "")
    }
  }

  // Inside a folder, only what the folder doesn't already say.
  func name(in g: RowGroup) -> String { isRepo && path == g.path ? finding.name : title }

  /// The line under the name: why it matters, or how much it is when there's nothing more to say than "no other copy".
  func note(in g: RowGroup?, home: String) -> String {
    let items = count > 1 ? "\(count.formatted()) items" : ""
    var parts = isRepo ? [g?.path == path ? finding.note : detail] : Self.isPlain(why) ? [items, size > 0 ? size.asSize : ""] : [shortWhy, items]
    if let g {
      let parent = (path as NSString).deletingLastPathComponent
      if parent.hasPrefix(g.path + "/") { parts.append(String(parent.dropFirst(g.path.count + 1))) }
    }
    return parts.filter { !$0.isEmpty }.joined(separator: " · ")
  }
  /// The full sentence is in the details.
  private var shortWhy: String { why == "If this is an Apple key, it can only be downloaded once" ? "May only be downloadable once" : why }

  var symbol: String {
    switch kind {
    case .unpushedCommits, .looseCommits: return "arrow.triangle.branch"
    case .uncommitted: return "pencil.line"
    case .stashes: return "tray.full"
    case .repoWithoutRemote, .unreadableRepo: return "externaldrive.badge.xmark"
    case .blockedFolder: return "lock"
    case .database: return "cylinder.split.1x2"
    case .file, .package: break
    }
    switch category {
    case .keys: return "key"
    case .code: return "chevron.left.forwardslash.chevron.right"
    case .databases: return "cylinder.split.1x2"
    case .documents: return "doc.text"
    case .media: return "photo"
    case .appData: return "app.dashed"
    case .other: return isFolder ? "folder" : "doc"
    }
  }
}

extension RowGroup {
  /// The line under a folder's name.
  var note: String {
    let n = rows.reduce(0) { $0 + max(1, $1.count) }, isOnlyHere = rows.allSatisfy { $0.verdict == .onlyHere && $0.impact != .low && !$0.id.hasPrefix(CopyRecord.prefix) }
    if isOnlyHere, rows.allSatisfy(\.isRepo) {
      if isRepo { return "\(rows.count) items · \(rows.contains { $0.kind == .repoWithoutRemote } ? "no remote" : "work not on the remote")" }
      return "\(Set(rows.map(\.path)).count) repos with work that's only here"
    }
    if isOnlyHere, rows.allSatisfy({ $0.category == .documents }) { return "\(n.formatted()) documents · \(size.asSize)" }
    if isOnlyHere, rows.allSatisfy({ $0.category == .media }) { return "\(n.formatted()) items · \(size.asSize)" }
    return "\(rows[0].name(in: self)) and \(rows.count - 1) more"
  }
}
