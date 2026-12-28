import ScanCore
import SwiftUI

struct StartView: View {
  @Environment(AppModel.self) private var model
  @State private var choosing = false
  @State private var showingAccess = false
  @State private var isTargeted = false

  var body: some View {
    GeometryReader { space in
      HStack(spacing: 0) {
        ScrollView {
          content
            .frame(maxWidth: 660, alignment: .leading)
            .padding(.leading, 60).padding(.trailing, 48).padding(.vertical, 28)
            .frame(maxWidth: .infinity, minHeight: space.size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
        Island().frame(width: min(400, space.size.width * 0.34)).ignoresSafeArea()
      }
    }
    .background { (isTargeted ? Color.picked : .panel).ignoresSafeArea() }
    .dropDestination(for: URL.self) { urls, _ in
      guard let u = urls.first(where: \.hasDirectoryPath) else { return false }
      model.choose(u)
      return true
    } isTargeted: { isTargeted = $0 }
    .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { if case .success(let url) = $0 { model.choose(url) } }
    .task {
      // Notices when Full Disk Access is turned on in System Settings.
      while !Task.isCancelled {
        model.checkAccess()
        try? await Task.sleep(for: .seconds(2))
      }
    }
    .onChange(of: model.hasFullAccess) { if model.hasFullAccess { showingAccess = false } }
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 26) {
      VStack(alignment: .leading, spacing: 12) {
        Text("If \(drive?.name ?? "this Mac") died right now, what would you lose?")
          .font(.title(43)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
        Text("Lonefile finds the files that exist nowhere else, worst losses first. It never changes or moves your files, and only copies them when you ask.")
          .font(.system(size: 16)).lineSpacing(3).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
      }

      VStack(alignment: .leading, spacing: 0) {
        line(model.target.icon, model.target?.name ?? "This Mac", placeNote) { choice }
        Divider().padding(.leading, 58)
        line("square.on.square", "Where it looks for copies", nil) { Button("Add Backup Drive…") { model.chooseBackup() } } more: {
          FlowLayout(spacing: 14) { ForEach(chips) { $0 } }.padding(.top, 5)
        }
        Divider().padding(.leading, 58)
        if model.hasFullAccess {
          line("lock.open", "Full Disk Access is on", "Protected folders can be checked too.") { EmptyView() }
        } else {
          line("lock", "Full Disk Access is off", "You can scan without it. macOS will ask about some folders, and protected ones will show as couldn't be checked.") {
            Button("Turn On…") { showingAccess = true }
              .popover(isPresented: $showingAccess, arrowEdge: .trailing) { AccessSteps() }
          }
        }
      }
      .buttonStyle(.pill).background(Color.hero, in: .rect(cornerRadius: 14))

      HStack(spacing: 14) {
        Button { model.scan() } label: {
          Text(model.target.map { $0.isWholeDrive ? "Scan This Drive" : "Scan This Folder" } ?? "Scan This Mac")
        }
        .buttonStyle(.pill(main: true, big: true)).keyboardShortcut(.defaultAction)
        // The last one of what's chosen here, or else the one that was showing.
        if let last = model.lastScan ?? model.result {
          Button("Show Last Scan") { model.show(last.listID) }.buttonStyle(.pill(big: true))
          Text("\(last.title), \(last.started.ago)").foregroundStyle(Color.soft).lineLimit(2).truncationMode(.middle)
        } else {
          Text("Usually takes a few minutes. You can keep working.").foregroundStyle(Color.soft)
        }
      }
    }
  }

  /// iCloud can be there more than once, for its own folder and for a synced Desktop.
  private var chips: [ServiceChip] {
    var seen: Set<String> = []
    return model.services.compactMap(ServiceChip.init).filter { seen.insert($0.id).inserted }
  }
  private var drive: CopyPlace? { model.target?.drive }
  private var placeNote: String {
    guard let t = model.target else { return "Your home folder, the shared folder and local databases. Not macOS, apps or external drives." }
    if t.isWholeDrive { return "Everything on this drive. Files that are also on this Mac count as copied." }
    return "Only this folder and what's inside it." + (t.drive == nil ? "" : " Files that are also on this Mac count as copied.")
  }

  /// This Mac, any drive that's connected, or a folder.
  private var choice: some View {
    Menu {
      Toggle("This Mac", systemImage: "laptopcomputer", isOn: .init(get: { model.target == nil }, set: { _ in model.choose(nil) }))
      ForEach(model.drives) { d in
        Toggle(d.name, systemImage: "externaldrive", isOn: .init(get: { drive?.id == d.id && model.target?.isWholeDrive == true }, set: { _ in model.choose(URL(fileURLWithPath: d.path)) }))
      }
      Divider()
      Button("Choose Folder…", systemImage: "folder") { choosing = true }
    } label: {
      HStack(spacing: 7) {
        Text("Change")
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).accessibilityHidden(true)
      }
    }
    .menuStyle(.button).menuIndicator(.hidden).fixedSize().help("Scan an external drive or just one folder instead")
  }

  private func line(
    _ icon: String, _ title: String, _ note: String?, @ViewBuilder button: () -> some View, @ViewBuilder more: () -> some View = { EmptyView() }
  ) -> some View {
    HStack(spacing: 14) {
      Image(systemName: icon).font(.title2).foregroundStyle(Color.slate).frame(width: 30).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).fontWeight(.semibold).foregroundStyle(Color.ink).lineLimit(1).truncationMode(.middle)
        if let note { Text(note).font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true) }
        more()
      }
      Spacer(minLength: 12)
      button()
    }
    .padding(14)
  }
}

/// One service and whether this scan can use it. Services that aren't installed are left out.
struct ServiceChip: View, Identifiable {
  @Environment(AppModel.self) private var model
  let id: String
  private let service: ServiceState
  private let text: String
  private let icon: String
  private let help: String

  init?(_ s: ServiceState) {
    (id, service) = (s.id, s)
    let name = s.title
    switch s.source {
    case .git, .iCloud, .dropbox, .googleDrive:
      (text, icon, help) = s.isOn ? (name, "checkmark.circle.fill", "Checked") : ("\(name) isn't installed", "minus.circle", s.note)
    case _ where s.source.isCloud:
      (text, icon, help) = (s.source == .oneDrive ? "\(name) (can't be checked)" : "\(name) (can't be checked yet)", "questionmark.circle", "\(s.source.whyUnchecked). Its files will show as couldn't be checked.")
    case .thisMac: (text, icon, help) = (name, "checkmark.circle.fill", s.note)
    case .timeMachine where !s.isOn:
      (text, icon, help) = ("Time Machine isn't set up", "minus.circle", "Turn it on in System Settings to keep a full backup.")
    case .timeMachine where s.asOf != nil:
      let days = s.daysBehind()
      (text, icon, help) = (days.map { "Time Machine (last backup \($0) days ago)" } ?? (s.isAway == true ? "Time Machine (drive not connected)" : name), days == nil ? "checkmark.circle.fill" : "clock.badge.exclamationmark", s.note)
    case .timeMachine:
      (text, icon, help) = ("Time Machine (can't be checked yet)", "questionmark.circle", s.note)
    case .drive where s.isStuck == true:
      (text, icon, help) = ("\(name) (couldn't be read)", "questionmark.circle", s.note)
    case .drive:
      (text, icon, help) = (s.isAway == true ? "\(name) (not connected)" : name, s.isAway == true ? "minus.circle" : "checkmark.circle.fill", s.note)
    case .iCloudPhotos where !s.isOn: (text, icon, help) = ("\(name) is off", "minus.circle", "It's off for the Photos library in your Pictures folder.")
    case .iCloudPhotos where s.isStuck != true && s.isIgnored != true: (text, icon, help) = (name, "checkmark.circle.fill", "For Photos libraries. Photos keeps a record of what it has uploaded.")
    case .backblaze where s.isStuck != true && s.isIgnored != true: (text, icon, help) = (name, "checkmark.circle.fill", "Backblaze keeps a record of what it has uploaded. Your files are compared with it.")
    default:
      guard s.isOn else { return nil }
      if s.isIgnored == true {
        (text, icon, help) = ("\(name) (not counted)", "minus.circle", "Files that only \(name) has will show as only on this Mac.")
      } else if s.source.copiesToDrives {
        (text, icon, help) = ("\(name) (add its drive)", "questionmark.circle", "Add the drive that \(name) copies to, and Lonefile will look there. Until then, files will show as couldn't be checked.")
      } else if s.source == .iCloudPhotos {
        (text, icon, help) = ("\(name) (can't be checked yet)", "questionmark.circle", "Lonefile needs Full Disk Access and macOS 27 to read what Photos has uploaded. Until then, a Photos library with no other copy will show as couldn't be checked. If you don't use iCloud Photos, click here and choose Don't Count.")
      } else if s.source == .backblaze {
        (text, icon, help) = ("\(name) (can't be checked now)", "questionmark.circle", "\(s.note). Until that changes, files with no other copy will show as couldn't be checked.")
      } else {
        (text, icon, help) = ("\(name) (can't be checked yet)", "questionmark.circle", "It may have copies this version can't see, so files will show as couldn't be checked.")
      }
    }
  }

  var body: some View {
    if let place = service.place {
      menu { Button("Remove \(service.title)") { model.removeBackup(place) } }
    } else if ![.timeMachine, .git, .thisMac].contains(service.source), !service.source.isCloud, !([.iCloudPhotos, .backblaze].contains(service.source) && icon.hasPrefix("check")), service.isOn {
      let isOut = service.isIgnored == true
      menu {
        if service.source.copiesToDrives, !isOut { Button("Add Its Drive…") { model.chooseBackup() } }
        Button(isOut ? "Count \(service.title) Again" : "Don't Count \(service.title)") { model.setIgnored(service.source, !isOut) }
      }
    } else { label }
  }

  private func menu(@ViewBuilder _ items: () -> some View) -> some View {
    Menu(content: items) { label }.menuStyle(.button).buttonStyle(.plain).fixedSize()
  }

  private var label: some View {
    Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(icon.hasPrefix("check") ? Color.slate : .soft) }
      .labelStyle(.titleAndIcon).font(.callout)
      .foregroundStyle(icon.hasPrefix("check") ? Color.ink : .soft).help(help)
  }
}

private struct AccessSteps: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Let Lonefile check protected folders").font(.headline)
      VStack(alignment: .leading, spacing: 8) {
        step(1, "Open System Settings with the button below.")
        step(2, "Turn on Lonefile in the list.")
        step(3, "If macOS asks, choose Quit & Reopen.")
      }
      Text("It reads names and dates. It only opens files to show you a preview of one you select, to copy them, or to compare one with what looks like a copy of it.").font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
      Button("Open System Settings") { model.openAccessSettings() }.buttonStyle(.pill(main: true)).keyboardShortcut(.defaultAction)
    }
    .padding(20).frame(width: 320, alignment: .leading)
  }

  private func step(_ n: Int, _ text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text("\(n)").font(.callout.weight(.semibold)).foregroundStyle(Color.slate).monospacedDigit()
      Text(text).fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// Puts items side by side and wraps to a new line when the row is full.
nonisolated struct FlowLayout: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    place(subviews, width: proposal.width ?? .infinity).size
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (v, p) in zip(subviews, place(subviews, width: bounds.width).points) {
      v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
    }
  }
  private func place(_ views: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
    var points: [CGPoint] = [], x = 0.0, y = 0.0, height = 0.0, widest = 0.0
    for v in views {
      let s = v.sizeThatFits(.unspecified)
      if x > 0, x + s.width > width { (x, y, height) = (0, y + height + 6, 0) }
      points.append(CGPoint(x: x, y: y))
      x += s.width + spacing
      height = max(height, s.height)
      widest = max(widest, x - spacing)
    }
    return (points, CGSize(width: widest, height: y + height))
  }
}
