import Darwin
import Foundation
import Synchronization

/// What shows that a file is still the one that was compared.
struct Fingerprint: Codable, Sendable, Equatable {
  var length: Int64
  var stamp: Int64  // when the contents were last changed, in nanoseconds
  var changed: Int64  // when anything about it was last changed, which can't be set by hand

  init(_ st: stat) {
    (length, stamp) = (st.st_size, nanoseconds(st))
    changed = Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec)
  }

  /// Whether the file could have changed after this moment and still look the same. Older Mac drives (HFS+) keep dates in whole seconds.
  func canHideAnEdit(after day: Date) -> Bool { changed % 1_000_000_000 == 0 && day.timeIntervalSince1970 - Double(changed / 1_000_000_000) < 2 }
}

/// One version of a file whose contents were the same as those of its copy on a backup drive.
struct Compared: Codable, Sendable, Equatable {
  var file: Fingerprint
  var number: UInt64
  /// How often the contents had changed, where macOS keeps count. 0 if it doesn't.
  var edits: UInt32
  /// Where the copy is, inside the chosen folder.
  var to: String
  var copy: Fingerprint
  var date: Date

  init(file: Fingerprint, number: UInt64, edits: UInt32, to: String, copy: Fingerprint, date: Date) {
    (self.file, self.number, self.edits, self.to, self.copy, self.date) = (file, number, edits, to, copy, date)
  }

  // As a list and not by name, because there can be hundreds of thousands.
  init(from decoder: any Decoder) throws {
    var c = try decoder.unkeyedContainer()
    func print() throws -> Fingerprint {
      var f = Fingerprint(stat())
      (f.length, f.stamp, f.changed) = (try c.decode(Int64.self), try c.decode(Int64.self), try c.decode(Int64.self))
      return f
    }
    file = try print()
    (number, edits, to) = (try c.decode(UInt64.self), try c.decode(UInt32.self), try c.decode(String.self))
    copy = try print()
    date = Date(timeIntervalSince1970: Double(try c.decode(Int64.self)))
  }

  func encode(to encoder: any Encoder) throws {
    var c = encoder.unkeyedContainer()
    for n in [file.length, file.stamp, file.changed] { try c.encode(n) }
    try c.encode(number); try c.encode(edits); try c.encode(to)
    for n in [copy.length, copy.stamp, copy.changed, Int64(date.timeIntervalSince1970)] { try c.encode(n) }
  }

  /// Whether the file still has the contents it had then.
  func isStill(_ path: String, _ now: stat) -> Bool {
    let f = Fingerprint(now)
    guard f.length == file.length, f.stamp == file.stamp else { return false }
    // Tagging or renaming also moves the last date. The count shows whether that's all it was.
    return f.changed == file.changed && !file.canHideAnEdit(after: date) || now.st_ino == number && edits != 0 && TimeMachine.edits(path) == edits
  }
}

/// Remembers which files were compared with a backup drive, so each version is read only once, and so a file still counts while
/// the drive is away. It holds file names, so it stays on this Mac, readable only by this user.
public final class Comparisons: Sendable {
  private struct Saved: Codable {
    var files: [String: [String: Compared]] = [:]  // drive → path → what was compared
    var commits: [String: [String: Date]] = [:]  // drive → commit → when it was seen there
  }
  private struct State {
    var saved: Saved?
    var used: Set<String> = []
    var isChanged = false
    var lastSave = Date()
    /// Set once the list was deleted. A check that's still running then can't write it again.
    var isOver = false
  }
  private let url: URL?
  private let isReadOnly: Bool
  private let state = Mutex(State())

  /// With no file, it's only remembered until the app quits.
  public init(_ url: URL? = nil, readOnly: Bool = false) { (self.url, isReadOnly) = (url, readOnly) }

  public static func file(home: String = NSHomeDirectory()) -> URL { URL(fileURLWithPath: home + "/Library/Application Support/Lonefile/compared.json") }

  /// An unreadable list only means that files are compared again.
  private func with<T>(_ work: (inout Saved, inout State) -> T) -> T {
    state.withLock { s in
      var saved = s.saved ?? url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
      s.saved = nil  // so that it's changed in place and not copied
      defer { s.saved = saved }
      return work(&saved, &s)
    }
  }

  func find(_ path: String, on place: String) -> Compared? {
    with { saved, s in
      let c = saved.files[place]?[path]
      if c != nil { s.used.insert(place + "\0" + path) }
      return c
    }
  }

  func add(_ c: Compared, _ path: String, on place: String) {
    with { saved, s in
      saved.files[place, default: [:]][path] = c
      s.used.insert(place + "\0" + path)
      s.isChanged = true
    }
  }

  /// For a copy that turned out to be gone or different.
  func forget(_ path: String, on place: String) {
    with { saved, s in if saved.files[place]?.removeValue(forKey: path) != nil { s.isChanged = true } }
  }
  func forget(commits: [String], on place: String) {
    with { saved, s in for c in commits where saved.commits[place]?.removeValue(forKey: c) != nil { s.isChanged = true } }
  }

  /// When all of these were on the drive. A commit's name stands for its contents, so it can't have changed since.
  func seen(_ commits: [String], on place: String) -> Date? {
    with { saved, _ in
      let days = commits.compactMap { saved.commits[place]?[$0] }
      return days.count == commits.count ? days.min() : nil
    }
  }
  func add(commits: [String], on place: String) {
    with { saved, s in
      for c in commits { saved.commits[place, default: [:]][c] = Date() }
      s.isChanged = true
    }
  }

  /// Files that are gone or have changed don't need to be remembered. Call after a full look at these folders.
  func forgetUnused(on place: String, under roots: [String]) {
    with { saved, s in
      let before = saved.files[place]?.count ?? 0
      saved.files[place] = saved.files[place]?.filter { path, _ in s.used.contains(place + "\0" + path) || !roots.contains { path.hasPrefix($0 + "/") } }
      if saved.files[place]?.count ?? 0 != before { s.isChanged = true }
    }
  }

  /// Comparing can take hours the first time, so it's also saved along the way.
  func save(ifOlderThan seconds: Double = 0) {
    guard let url, !isReadOnly else { return }
    let now = state.withLock { s -> Saved? in
      guard s.isChanged, !s.isOver, Date().timeIntervalSince(s.lastSave) >= seconds else { return nil }
      (s.isChanged, s.lastSave) = (false, Date())
      return s.saved
    }
    guard let now, let data = try? JSONEncoder().encode(now) else { return }
    state.withLock { s in
      if s.isOver { return }
      let fm = FileManager.default
      try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try? data.write(to: url, options: .atomic)
      try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
  }

  /// Deletes the list. Nothing is written after that, not even by a check that's still running. Start a new one with the same file.
  public func delete() {
    state.withLock { s in
      s = State(saved: Saved(), isOver: true)
      if let url, !isReadOnly { try? FileManager.default.removeItem(at: url) }
    }
  }
}
