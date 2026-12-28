import Foundation

public struct ServiceState: Codable, Sendable, Identifiable {
  public var source: Source
  public var isOn: Bool
  public var note: String
  /// For Time Machine: the date of the backup that files are compared with. nil when it couldn't be used.
  public var asOf: Date?

  /// The backup drive isn't connected, so only some files can be checked.
  public var isAway: Bool?
  /// It's there, but it couldn't be read, so what it has isn't known.
  public var isStuck: Bool?

  /// For a backup drive the person added: what it's called.
  public var name: String?
  public var place: CopyPlace.ID?

  /// For a backup tool that can't be checked: the person said not to count on it.
  public var isIgnored: Bool?

  public init(source: Source, isOn: Bool, note: String, asOf: Date? = nil) {
    self.source = source
    self.isOn = isOn
    self.note = note
    self.asOf = asOf
  }

  public var id: String { place ?? source.rawValue }
  public var title: String { name ?? source.rawValue }
}

extension ServiceState {
  /// For Time Machine: days since the last backup, once that's long enough to matter.
  public func daysBehind(now: Date = Date()) -> Int? {
    guard let asOf, case let days = Int(now.timeIntervalSince(asOf) / 86_400), days >= 14 else { return nil }
    return days
  }
}

/// Apps in the usual places, by name. Some installers put theirs in a folder of its own.
func installedApps(in places: [String] = ["/Applications", NSHomeDirectory() + "/Applications"]) -> Set<String> {
  func list(_ folder: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] }
  var out: Set<String> = []
  for place in places {
    for name in list(place) where !name.hasPrefix(".") { out.formUnion(name.hasSuffix(".app") ? [name] : list(place + "/" + name).filter { $0.hasSuffix(".app") }) }
  }
  return out
}

/// Other backup tools that could hold a copy of anything on the Mac. This version can detect them but not read them,
/// so when one is on, nothing can be called "only here" without checking it. Lists only those that are installed.
///
/// App names are from Homebrew's list (2026-12-23), except Carbonite's and the older names of CrashPlan and Acronis.
func detectBackupTools(apps: Set<String> = installedApps()) -> [ServiceState] {
  let names: [(Source, [String])] = [
    (.arq, ["Arq.app"]), (.iDrive, ["IDrive.app"]), (.carbonite, ["Carbonite.app"]), (.crashPlan, ["CrashPlan.app", "Code42.app"]),
    (.acronis, ["Acronis True Image.app", "Acronis Cyber Protect Home Office.app"]), (.duplicati, ["Duplicati.app"]),
    (.duplicacy, ["Duplicacy Web Edition.app"]), (.kopia, ["KopiaUI.app"]), (.vorta, ["Vorta.app"]),
    (.carbonCopyCloner, ["Carbon Copy Cloner.app"]), (.superDuper, ["SuperDuper!.app"]), (.chronoSync, ["ChronoSync.app", "ChronoSync Express.app"]),
    (.freeFileSync, ["FreeFileSync.app"]), (.getBackup, ["Get Backup Pro.app", "Get Backup Pro 3.app"]),
  ]
  let found = names.filter { !apps.isDisjoint(with: $0.1) }.map(\.0)
  return found.map { .init(source: $0, isOn: true, note: $0.copiesToDrives ? "Installed. Add its drive as a backup drive to check it" : "Installed, but this version can't check it yet") }
}
