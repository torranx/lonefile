import QuickLookThumbnailing
import ScanCore
import SwiftUI
import UniformTypeIdentifiers

/// A small picture of the item itself, so people can tell what it is. Never shown for keys.
struct LookInside: View {
  @Environment(AppModel.self) private var model
  let row: Row
  /// nil while looking.
  @State private var pictures: [CGImage]?

  private var isFolder: Bool { row.isFolder && row.category == .media }

  /// Only things that are nice to look at, and that a person made.
  static func suits(_ r: Row) -> Bool {
    [.file, .package].contains(r.kind) && r.impact != .low && (r.category == .media || r.category == .documents && !r.isFolder)
  }

  var body: some View {
    // An empty stack still takes up a gap, so leave altogether when there's nothing to show.
    if pictures?.isEmpty != true {
      VStack(alignment: .leading, spacing: 8) {
        Button { model.showPreview() } label: { if isFolder { photos } else { firstPage } }
          .buttonStyle(.plain).accessibilityLabel(isFolder ? "The first photos in this folder" : "A preview of this file").help("Quick Look (Space)")
        Text("Press Space for a closer look").font(.caption).foregroundStyle(Color.soft)
      }
      .task {
        let found = model.isDemo ? Demo.pictures(row) : model.awayNotice != nil ? [] : await Pictures.load(row.path, isFolder: isFolder)
        withAnimation(.easeOut(duration: 0.2)) { pictures = found }
      }
    }
  }

  private var photos: some View {
    HStack(spacing: 8) {
      ForEach(0..<max(1, min(3, pictures?.count ?? 3)), id: \.self) { i in
        Color.box.frame(height: 104)
          .overlay { if let p = pictures?[i] { Image(decorative: p, scale: 1).resizable().scaledToFill() } }
          .overlay {
            if i == 2, row.count > 3 {
              Color.black.opacity(0.55)
              Text("+\((row.count - 3).formatted())").font(.title3.bold()).foregroundStyle(.white)
            }
          }
          .clipShape(.rect(cornerRadius: 10))
      }
    }
  }

  private var firstPage: some View {
    Color.box.frame(height: 168)
      .overlay(alignment: .top) {
        if let p = pictures?.first {
          let isTall = p.height > p.width
          Image(decorative: p, scale: 1).resizable().aspectRatio(contentMode: .fit)
            .frame(maxWidth: 250, maxHeight: isTall ? nil : 132)
            .shadow(color: .black.opacity(0.18), radius: 5, y: 2).padding(.top, 18).fixedSize(horizontal: false, vertical: isTall)
        }
      }
      .clipShape(.rect(cornerRadius: 12))
  }
}

/// Asks Quick Look for the pictures. Nothing here ever makes a cloud file download.
nonisolated enum Pictures {
  @concurrent static func load(_ path: String, isFolder: Bool) async -> [CGImage] {
    let files = isFolder ? await find(in: path, limit: 3) : isHere(path) ? [URL(fileURLWithPath: path)] : []
    var out: [CGImage] = []
    for f in files {
      let r = QLThumbnailGenerator.Request(fileAt: f, size: CGSize(width: 340, height: 340), scale: 2, representationTypes: .thumbnail)
      if let t = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { out.append(t.cgImage) }
    }
    return out
  }

  /// The first photos and videos in a folder. Stops early, because a folder can hold a hundred thousand files.
  @concurrent static func find(in folder: String, limit: Int) async -> [URL] {
    guard let all = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
    var out: [URL] = [], seen = 0
    while out.count < limit, seen < 3_000, let u = all.nextObject() as? URL {
      seen += 1
      guard let t = UTType(filenameExtension: u.pathExtension), t.conforms(to: .image) || t.conforms(to: .movie), isHere(u.path) else { continue }
      out.append(u)
    }
    return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
  }

  /// False for files that are only in the cloud. Opening one would download it.
  private static func isHere(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0 && st.st_flags & 0x4000_0000 == 0  // SF_DATALESS
  }
}
