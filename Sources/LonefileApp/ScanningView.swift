import SwiftUI

struct ScanningView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    GeometryReader { space in
      VStack(spacing: 0) {
        Walk().frame(height: (space.size.height + space.safeAreaInsets.top) * (model.steps.drive == nil ? 0.5 : 0.4)).ignoresSafeArea()
        ScrollView {
          HStack(alignment: .top, spacing: 60) {
            headline.frame(maxWidth: .infinity, alignment: .leading)
            steps.frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxWidth: 1_060).padding(.horizontal, 60).padding(.vertical, 36).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
      }
      .ignoresSafeArea()
    }
    .background { Color.panel.ignoresSafeArea() }
  }

  private var headline: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Looking for files that exist only here").font(.title(35)).foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
      Text("Nothing is changed or uploaded. You can keep working, and the Dock icon will bounce when it's done.")
        .font(.system(size: 14)).lineSpacing(3).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
    }
  }

  private var steps: some View {
    let s = model.steps
    return VStack(alignment: .leading, spacing: 18) {
      step(0, "Finding files", s.files > 0 ? "\(s.files.formatted()) so far" : nil, s.expected.map { min(0.98, Double(s.files) / Double($0)) }, after: "\(s.files.formatted()) files")
      step(1, "Checking git repos", s.reposTotal > 0 ? "\(s.reposDone) of \(s.reposTotal)" : nil, s.reposTotal > 0 ? Double(s.reposDone) / Double(s.reposTotal) : nil, after: s.reposTotal > 0 ? "\(s.reposTotal) repos" : "None found")
      step(2, "Working out what matters", nil, nil, after: "")
      if let drive = s.drive {
        step(3, "Comparing with \(drive)", s.driveTotal > 0 ? "\(s.driveBytes.asSize) of \(s.driveTotal.asSize)" : "\(s.driveFiles.formatted()) files seen", s.driveTotal > 0 ? Double(s.driveBytes) / Double(s.driveTotal) : nil, after: "")
        Text("The first time takes longest. After that, only new and changed files are compared. If you cancel, it carries on from here next time.")
          .font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true).padding(.leading, 36)
      }
      HStack(spacing: 14) {
        Button("Cancel") { model.cancel() }.buttonStyle(.pill(big: true)).keyboardShortcut(.cancelAction)
        TimelineView(.periodic(from: .now, by: 1)) { t in
          let past = max(0, t.date.timeIntervalSince(model.scanStarted))
          Text(Duration.seconds(past), format: .time(pattern: .minuteSecond)).monospacedDigit().accessibilityLabel("Time so far")
        }
        if let last = s.seconds {
          Text("Last time took \(Duration.seconds(last.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))").fixedSize(horizontal: false, vertical: true)
        }
      }
      .foregroundStyle(Color.soft).padding(.top, 6)
    }
  }

  private func step(_ i: Int, _ title: String, _ note: String?, _ part: Double?, after: String) -> some View {
    let now = model.steps.current
    return HStack(alignment: .top, spacing: 12) {
      Group {
        if i < now { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.slate) }
        else if i == now { Image(systemName: "circle.inset.filled").foregroundStyle(Color.main) }
        else { Image(systemName: "circle").foregroundStyle(Color.soft) }
      }
      .font(.title3).frame(width: 24)
      VStack(alignment: .leading, spacing: 7) {
        HStack(alignment: .firstTextBaseline) {
          Text(title).fontWeight(i == now ? .bold : .regular).foregroundStyle(i > now ? Color.soft : .ink)
          Spacer()
          Text(i == now ? note ?? "" : i < now ? after : "").foregroundStyle(Color.soft).monospacedDigit()
        }
        .font(.system(size: 14))
        if i == now { ProgressView(value: part).progressViewStyle(.linear).tint(.main) }
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityValue(i < now ? "Finished" : i == now ? "In progress" : "Waiting")
  }
}
