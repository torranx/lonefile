import AppKit
import ScanCore

extension AppModel {
  /// The settings for every look at this Mac, so that a scan, a re-check and a copy all count the same things as copies.
  func scanOptions(_ roots: [String]? = nil) -> ScanOptions {
    var o = ScanOptions(roots: roots)
    // A test has to end the same way whatever backup programs are on this Mac.
    if Self.isTest("LONEFILE_SCAN") { o.backupTools = [] }
    (o.copies, o.backups, o.compared, o.ignored, o.allowsDiskImages) = (copies, backups, compared, ignored, Self.allowsDiskImages)
    o.drive = result?.drive
    return o
  }

  // MARK: Backup drives

  func chooseBackup() {
    let panel = NSOpenPanel()
    (panel.canChooseDirectories, panel.canChooseFiles) = (true, false)
    panel.prompt = "Add"
    panel.message = "Choose a drive or folder with copies of your files. Lonefile compares them and never changes anything on it."
    panel.directoryURL = URL(fileURLWithPath: "/Volumes")
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task { await addBackup(url.path) }
  }

  func addBackup(_ path: String) async {
    switch await Self.checkBackup(path) {
    case .success(let p):
      if !backups.contains(where: { $0.id == p.id }) { setBackups(backups + [p]) }
      if result != nil { say(Notice(text: "\(p.name) was added. Scan again to look for copies on it.", icon: "externaldrive.fill.badge.checkmark")) }
    case .failure(let e): problem = e.text
    }
  }

  func removeBackup(_ id: CopyPlace.ID) { setBackups(backups.filter { $0.id != id }) }

  private func setBackups(_ list: [CopyPlace]) {
    backups = list
    if saves { Store.saveBackups(list) }
    refreshServices()
  }

  @concurrent private static func checkBackup(_ path: String) async -> Result<CopyPlace, CopyProblem> {
    do { return .success(try CopyPlace.checkBackup(path, allowDiskImages: allowsDiskImages)) } catch { return .failure(error) }
  }

  // MARK: Backup tools that can't be checked

  /// Without this, one forgotten app would leave every file as "couldn't be checked".
  func setIgnored(_ source: Source, _ isIgnored: Bool) {
    if isIgnored { ignored.insert(source) } else { ignored.remove(source) }
    if saves { Store.saveIgnored(ignored) }
    refreshServices()
  }
}
