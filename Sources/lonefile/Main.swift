import ArgumentParser
import Foundation
import ScanCore
import Synchronization

@main
struct Lonefile: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "lonefile",
    abstract: "Lists what exists only on this Mac, or only on a drive. It only reads: nothing is copied, changed or uploaded.")

  @Argument(help: "Folder or drive to scan. For a drive, files that are also on this Mac count as copied. Defaults to your home folder, shared folder and Homebrew's data.", completion: .directory)
  var folder: String?

  @Option(help: "A backup drive or folder to look for copies in. Files found there are compared with yours. Can be given more than once.", completion: .directory)
  var backup: [String] = []

  @Flag(help: "Show every row instead of the first 20 in each group.")
  var all = false

  @Flag(help: "Show counts only, without file names.")
  var totals = false

  @Flag(help: "Print JSON, including every file name.")
  var json = false

  func validate() throws {
    if json && totals { throw ValidationError("Use --json or --totals, not both") }
    var isFolder: ObjCBool = false
    guard let folder else { return }
    let path = (folder as NSString).expandingTildeInPath
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
      throw ValidationError("\(folder) isn't a folder")
    }
    do { _ = try CopyPlace.drive(of: path) } catch { throw ValidationError(error.text) }
  }

  func run() throws {
    var options = ScanOptions(roots: folder.map { [$0] })
    options.copies = CopyLog.load()
    // What the app has compared already is used, but only the app adds to it.
    options.compared = Comparisons(Comparisons.file(), readOnly: true)
    options.backups = try backup.map { path in
      do { return try CopyPlace.checkBackup((path as NSString).expandingTildeInPath) } catch let e as CopyProblem { throw ValidationError("\(path): \(e.text)") }
    }
    let line = ProgressLine()
    options.progress = { line.show($0) }
    let result = Scanner.scan(options)
    line.clear()
    print(json ? try result.json() : result.text(limit: all ? nil : 20, showPaths: !totals))
  }
}

/// One line that updates in place. Goes to stderr, and only in a terminal, so piped output stays clean.
private final class ProgressLine: Sendable {
  private let isTerminal = isatty(STDERR_FILENO) == 1
  private let last = Mutex<Date>(.distantPast)

  func show(_ p: ScanProgress) {
    guard isTerminal else { return }
    let text: String
    var mustShow = false
    switch p {
    case .finding(let n):
      text = n == 0 ? "Looking for files. A full home folder can take a minute or two…" : "Looking for files: \(n.formatted()) so far"
      mustShow = n == 0
    case .repos(let done, let total): text = "Checking git repos: \(done) of \(total)"
    case .checking(let n):
      text = "Checking \(n.formatted()) files"
      mustShow = true
    case .looking(let n, let place): text = "Looking through \(place): \(n.formatted()) files"
    case .comparing(let done, let total, let place): text = "Comparing with \(place): \(done.formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file)))"
    }
    last.withLock { t in
      guard mustShow || Date().timeIntervalSince(t) > 0.15 else { return }
      // Keep the opening message up long enough to read.
      t = p == .finding(files: 0) ? Date().addingTimeInterval(1.5) : Date()
      fputs("\r\u{1B}[K" + text, stderr)
    }
  }

  func clear() { if isTerminal { fputs("\r\u{1B}[K", stderr) } }
}
