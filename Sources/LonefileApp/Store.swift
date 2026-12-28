import Foundation
import ScanCore

/// What was marked as done, and the settings. The lists themselves are in `ScanLists`.
enum Store {
  static let lists = ScanLists()
  private static let doneKey = "done", sizesKey = "doneSizes", oldDoneKey = "dismissed", startsKey = "scanStarts", oldStartKey = "scanStart", shownKey = "shownList"

  /// The list that was showing last. Empty for this Mac.
  static func loadShown() -> String { UserDefaults.standard.string(forKey: shownKey) ?? "" }
  static func saveShown(_ id: String) { UserDefaults.standard.set(id, forKey: shownKey) }

  static func loadDone() -> [Row.ID: DoneMark] {
    let d = UserDefaults.standard, sizes = d.dictionary(forKey: sizesKey) as? [Row.ID: [Int64]] ?? [:]
    var done: [Row.ID: DoneMark] = [:]
    for (id, date) in d.dictionary(forKey: doneKey) as? [Row.ID: Date] ?? [:] {
      let s = sizes[id].flatMap { $0.count == 2 ? $0 : nil }
      done[id] = DoneMark(date: date, count: s.map { Int($0[0]) }, size: s?[1])
    }
    // The first version kept no dates.
    for id in d.stringArray(forKey: oldDoneKey) ?? [] where done[id] == nil { done[id] = DoneMark(date: Date()) }
    return done
  }

  /// The sizes have their own list, so an earlier version can still read the dates.
  static func saveDone(_ done: [Row.ID: DoneMark]) {
    let d = UserDefaults.standard
    d.set(done.mapValues(\.date), forKey: doneKey)
    d.set(done.compactMapValues { m in m.count.flatMap { n in m.size.map { [Int64(n), $0] } } }, forKey: sizesKey)
    d.removeObject(forKey: oldDoneKey)
  }

  private static func read<T: Decodable>(_ key: String) -> T? { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
  /// Each list's start. Until 0.9 there was only one, and which list it's about shows from its date.
  static func loadStarts(for lists: [ScanResult]) -> [String: ScanStart] {
    var all: [String: ScanStart] = read(startsKey) ?? [:]
    if let old: ScanStart = read(oldStartKey), let r = lists.first(where: { old.isAbout($0) }), all[r.listID] == nil { all[r.listID] = old }
    return all
  }
  static func saveStarts(_ all: [String: ScanStart]) {
    UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: startsKey)
    UserDefaults.standard.removeObject(forKey: oldStartKey)
  }

  static func loadPlace(_ key: String) -> CopyPlace? { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(CopyPlace.self, from: $0) } }
  static func savePlace(_ p: CopyPlace?, _ key: String) { UserDefaults.standard.set(p.flatMap { try? JSONEncoder().encode($0) }, forKey: key) }

  static func loadBackups() -> [CopyPlace] { UserDefaults.standard.data(forKey: "backups").flatMap { try? JSONDecoder().decode([CopyPlace].self, from: $0) } ?? [] }
  static func saveBackups(_ list: [CopyPlace]) { UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: "backups") }
  static func loadIgnored() -> Set<Source> { Set((UserDefaults.standard.stringArray(forKey: "ignoredTools") ?? []).compactMap(Source.init)) }
  static func saveIgnored(_ list: Set<Source>) { UserDefaults.standard.set(list.map(\.rawValue).sorted(), forKey: "ignoredTools") }

  static func delete() throws {
    for key in [doneKey, sizesKey, oldDoneKey, startsKey, oldStartKey, shownKey] { UserDefaults.standard.removeObject(forKey: key) }
    try lists.deleteAll()
    if FileManager.default.fileExists(atPath: CopyLog.file().path) { try FileManager.default.removeItem(at: CopyLog.file()) }
  }
}
