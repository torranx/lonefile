import ScanCore
import SwiftUI

/// The first page of the results: one number, one main button, then the rest.
struct OverviewView: View {
  @Environment(AppModel.self) private var model
  @State private var showingSkipped = false
  let result: ScanResult

  var body: some View {
    GeometryReader { space in
      let isShort = space.size.height < 640 || model.isOld
      ScrollView {
        VStack(alignment: .leading, spacing: isShort ? 20 : 34) {
          VStack(alignment: .leading, spacing: 14) {
            scanned
            if model.isOld { oldScan }
            headline(isShort)
          }
          groups
          Spacer(minLength: 0)
          footer
        }
        .padding(.horizontal, 32).padding(.bottom, 20).padding(.top, 4)
        .frame(minHeight: space.size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
  }

  /// What this is about, and the way to something else.
  private var scanned: some View {
    HStack(spacing: 9) {
      Image(systemName: result.target.icon).font(.title3).foregroundStyle(Color.slate).accessibilityHidden(true)
      Text(result.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1).truncationMode(.middle)
      Text(scannedNote).font(.system(size: 14)).foregroundStyle(Color.soft).lineLimit(1).layoutPriority(1)
      Spacer(minLength: 12)
      Button("Change…") { model.goToStart() }.buttonStyle(.pill).help("Scan another drive or folder. This list is kept (⌘N)")
    }
    .padding(.leading, 8)
  }

  /// An old scan has its own warning with the date.
  private var scannedNote: String {
    [model.isOld ? nil : "scanned \(result.started.ago)", model.away.contains(result.listID) ? "not connected now" : nil].compactMap { $0 }.joined(separator: ", ")
  }

  // MARK: The big number

  private var left: [Row] { model.buckets[.high] ?? [] }
  private var unsure: Int { model.count(.unsure) }

  private func headline(_ isShort: Bool) -> some View {
    let isClear = left.isEmpty && unsure == 0
    return HStack(alignment: isClear ? .center : .bottom, spacing: 8) {
      VStack(alignment: .leading, spacing: 0) {
        if left.isEmpty { if unsure > 0 { unsureText(isShort) } else { clearText } } else { leftText(isShort) }
      }
      .padding(.vertical, isShort ? 26 : 40).padding(.leading, 40).fixedSize(horizontal: true, vertical: false).layoutPriority(1)
      Spacer(minLength: 0)
      if isClear {
        EmptyNest().frame(maxWidth: 390).padding(.trailing, 40)
      } else {
        Watching(files: left.count).frame(maxWidth: isShort ? 390 : 456, alignment: .trailing).padding(.trailing, 22).padding(.bottom, isShort ? 10 : 16)
      }
    }
    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.hero, in: .rect(cornerRadius: 20))
  }

  @ViewBuilder private func number(_ n: Int, _ what: String, _ isShort: Bool) -> some View {
    VStack(alignment: .leading, spacing: isShort ? 4 : 10) {
      Text(n.formatted()).font(.title(isShort ? 96 : 120)).tracking(-4).lineLimit(1).frame(height: isShort ? 82 : 100)
      Text("thing\(n == 1 ? "" : "s") \(what)").font(.title(31)).lineSpacing(-2)
    }
    .foregroundStyle(Color.ink).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
  }

  @ViewBuilder private func leftText(_ isShort: Bool) -> some View {
    let p = model.progress, rest = model.notOnItsWay(left), waiting = left.count { model.waiting(for: $0) != nil }
    number(left.count, "would\nhurt to lose", isShort)
    Group {
      if p.done > 0 {
        HStack(spacing: 12) {
          Meter(done: p.done, total: p.total).frame(width: 150)
          Text("\(p.done) of \(p.total) dealt with" + (waiting > 0 ? ", \(waiting) uploading" : ""))
        }
      } else {
        Text(waiting > 0 ? "\(waiting) of them \(waiting == 1 ? "is" : "are") still uploading." : "No other copy was found.")
      }
    }
    .foregroundStyle(Color.soft).font(.system(size: 14)).padding(.top, 9).padding(.bottom, isShort ? 16 : 22)
    HStack(spacing: 10) {
      // With an old scan, scanning again is the main thing to do.
      Button(p.done > 0 ? "Keep Going" : "Go Through Them") { model.bucket = .high }.buttonStyle(.pill(main: !model.isOld, big: true))
      if !rest.isEmpty { CopyMenu(rows: rest, isRest: p.done > 0 || rest.count < left.count, isBig: true, saysSize: true).disabled(model.copying != nil) }
    }
  }

  /// The end of the list isn't the end while some things couldn't be checked. This must never look like all is safe.
  @ViewBuilder private func unsureText(_ isShort: Bool) -> some View {
    number(unsure, "couldn't\nbe checked", isShort)
    Text(model.accessWouldHelp ? "There may be no copy of these. Turning on\nFull Disk Access lets protected folders be checked." : "There may be no copy of these, so treat them\nas the only ones until they're checked.")
      .foregroundStyle(Color.soft).font(.system(size: 14)).lineSpacing(3).padding(.top, 9).padding(.bottom, isShort ? 16 : 22)
    HStack(spacing: 10) {
      if model.accessWouldHelp { Button("Open Settings") { model.openAccessSettings() }.buttonStyle(.pill(main: !model.isOld, big: true)) }
      Button("Show Them") { model.bucket = .unsure }.buttonStyle(.pill(main: !model.isOld && !model.accessWouldHelp, big: true))
    }
  }

  @ViewBuilder private var clearText: some View {
    let medium = model.count(.medium)
    Text("Nothing left here").font(.title(38)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
    Text("Nothing else this scan checked would hurt\nto lose. Later changes aren't included.").font(.system(size: 16)).lineSpacing(3).foregroundStyle(Color.soft).padding(.top, 10).padding(.bottom, 22)
    if medium > 0 { Button("Show What's Annoying to Replace") { model.bucket = .medium }.buttonStyle(.pill(main: !model.isOld, big: true)) }
  }

  private var oldScan: some View {
    HStack(spacing: 13) {
      Image(systemName: "clock.badge.exclamationmark").font(.title2).foregroundStyle(Color.only).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 1) {
        Text("Scanned \(result.started.ago)").font(.system(size: 14, weight: .semibold))
        Text("Files may have changed since then, so this list could be wrong.").foregroundStyle(Color.soft)
      }
      .accessibilityElement(children: .combine)
      Spacer(minLength: 12)
      Button("Scan Again") { model.scan() }.buttonStyle(.pill(main: true, big: true)).disabled(model.copying != nil)
    }
    .padding(.leading, 20).padding(.trailing, 13).padding(.vertical, 12)
    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.edge) }
  }

  // MARK: The rest

  private var groups: some View {
    HStack(alignment: .top, spacing: 24) {
      if left.isEmpty {
        group(.high, model.progress.done > 0 ? "All \(model.progress.done) from this scan \(model.progress.done == 1 ? "is" : "are") dealt with." : "Nothing else was found.")
      } else {
        group(.unsure, unsure == 0 ? "No files were left unchecked." : model.accessWouldHelp ? "There may be no copy.\nFull Disk Access is off." : "There may be no copy.") {
          if unsure > 0, model.accessWouldHelp { Button("Open Settings") { model.openAccessSettings() }.buttonStyle(.pill).padding(.top, 6) }
        }
      }
      Divider()
      group(.medium, "No copy, but you could redo them.")
      Divider()
      group(.low, "App data, downloads and the like.")
    }
    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
  }

  private func group(_ b: Bucket, _ note: String, @ViewBuilder button: () -> some View = { EmptyView() }) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Button { model.bucket = b } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text(model.count(b).formatted()).font(.title(27)).foregroundStyle(Color.ink)
          Label { Text(b.title).fontWeight(.semibold) } icon: { Image(systemName: b.icon).foregroundStyle(Color.soft) }
            .font(.system(size: 14)).foregroundStyle(Color.ink)
          Text(note).font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
      }
      .buttonStyle(.plain).help("Show these")
      button()
    }
  }

  private var footer: some View {
    HStack(spacing: 22) {
      Text("\(result.safe.count.formatted()) file\(result.safe.count == 1 ? "" : "s") \(model.isOld ? "had" : result.safe.count == 1 ? "has" : "have") a copy elsewhere")
      Button("\(result.skipped.count.formatted()) replaceable file\(result.skipped.count == 1 ? "" : "s") skipped") { showingSkipped = true }
        .buttonStyle(.plain).underline(pattern: .dot)
        .popover(isPresented: $showingSkipped, arrowEdge: .top) { SkippedView(result: result) }
      Spacer(minLength: 0)
      Button("Copy Test Summary") { model.copyTestSummary() }.buttonStyle(.pill).help("Copies counts for you to send to us, without the names of files or drives. Nothing is sent by itself.")
    }
    .font(.callout).foregroundStyle(Color.soft).padding(.horizontal, 8)
  }
}

struct SkippedView: View {
  let result: ScanResult

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Skipped as replaceable").font(.headline)
      Text("Caches, build output and installed packages. You can get these back by reinstalling or rebuilding.")
        .font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
      Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
        ForEach(result.skippedFolders.prefix(10), id: \.name) { s in
          GridRow {
            Text(s.name).lineLimit(1).truncationMode(.middle)
            Text("\(s.files.formatted()) files").foregroundStyle(Color.soft).gridColumnAlignment(.trailing)
            Text(s.size.asSize).gridColumnAlignment(.trailing)
          }
        }
      }
      .font(.callout).monospacedDigit()
      Divider()
      Text("In total: \(result.skipped.size.asSize)").font(.callout.weight(.medium))
    }
    .padding(18).frame(width: 360, alignment: .leading)
  }
}
