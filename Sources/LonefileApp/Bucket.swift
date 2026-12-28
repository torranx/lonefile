import Foundation
import ScanCore

/// The groups in the sidebar.
enum Bucket: Int, CaseIterable, Identifiable {
  case high, medium, low, unsure, copied, done

  var id: Int { rawValue }

  init(_ r: Row, isDone: Bool) {
    if isDone { self = .done } else if r.verdict == .cantTell { self = .unsure } else {
      self = switch r.impact { case .high: .high; case .medium: .medium; case .low: .low }
    }
  }

  var title: String {
    switch self {
    case .high: "Would hurt to lose"
    case .medium: "Annoying to replace"
    case .low: "Probably fine to lose"
    case .unsure: "Couldn't be checked"
    case .copied: "Copied"
    case .done: "Done"
    }
  }
  var icon: String {
    switch self {
    case .high: "exclamationmark.triangle.fill"
    case .medium: "arrow.counterclockwise"
    case .low: "leaf"
    case .unsure: "questionmark.circle"
    case .copied: "square.on.square"
    case .done: "checkmark.circle"
    }
  }
  /// After the number.
  var headline: String { title.lowercased() }
  var note: String {
    switch self {
    case .high: "No copy found. Can't be recreated."
    case .medium: "You could redo these, but it would take time."
    case .low: "Made by apps, downloaded, or ignored by git."
    case .unsure: "Lonefile can't tell if these have a copy."
    case .copied: "If an original changes, it goes back to its group."
    case .done: "They come back if their files change."
    }
  }
  /// These rows stand for many files each, so the sidebar counts the files.
  var countsFiles: Bool { self == .low || self == .unsure }
}

enum RowOrder: String, CaseIterable {
  case worst = "Worst First"
  case newest = "Newest First"
  case largest = "Largest First"
  case name = "By Name"
}

enum ListLine: Identifiable {
  case folder(RowGroup, isOpen: Bool)
  case row(Row, inside: RowGroup?)

  var id: String {
    switch self { case .folder(let g, _): g.id; case .row(let r, _): r.id }
  }
}

extension RowGroup {
  func title(home: String) -> String { path == home ? "Home folder" : path == "/" ? "Outside your home folder" : (path as NSString).lastPathComponent }
}

extension ListEntry {
  func title(home: String) -> String {
    switch self { case .row(let r): r.title; case .folder(let g): g.title(home: home) }
  }
}
