import Foundation

public enum Source: String, Codable, Sendable, CaseIterable {
  case git = "Git"
  case iCloud = "iCloud Drive"
  case dropbox = "Dropbox"
  case googleDrive = "Google Drive"
  case oneDrive = "OneDrive"
  case mega = "MEGA"
  case syncCom = "Sync.com"
  case nextcloud = "Nextcloud"
  case ownCloud = "ownCloud"
  case synologyDrive = "Synology Drive"
  case seafile = "Seafile"
  case syncthing = "Syncthing"
  case resilioSync = "Resilio Sync"
  case otherCloud = "Another cloud service"
  /// Has what's in a Photos library, and nothing else.
  case iCloudPhotos = "iCloud Photos"
  case timeMachine = "Time Machine"
  case backblaze = "Backblaze"
  case arq = "Arq"
  case iDrive = "IDrive"
  case carbonite = "Carbonite"
  case crashPlan = "CrashPlan"
  case acronis = "Acronis"
  case duplicati = "Duplicati"
  case duplicacy = "Duplicacy"
  case kopia = "Kopia"
  case vorta = "Vorta"
  case carbonCopyCloner = "Carbon Copy Cloner"
  case superDuper = "SuperDuper!"
  case chronoSync = "ChronoSync"
  case freeFileSync = "FreeFileSync"
  case getBackup = "Get Backup Pro"
  case drive = "Another drive"
  /// Where copies of files on a scanned drive are looked for first.
  case thisMac = "This Mac"
  case system = "macOS"

  /// Services that sync a folder of their own.
  public var isCloud: Bool {
    [.iCloud, .dropbox, .googleDrive, .oneDrive, .mega, .syncCom, .nextcloud, .ownCloud, .synologyDrive, .seafile, .syncthing, .resilioSync, .otherCloud].contains(self)
  }

  /// These put ordinary files on a drive, so adding the drive as a backup drive is enough to check them.
  public var copiesToDrives: Bool { [.carbonCopyCloner, .superDuper, .chronoSync, .freeFileSync, .getBackup].contains(self) }
}

/// What one service says about one item.
public struct Claim: Codable, Sendable, Equatable {
  public enum Kind: String, Codable, Sendable {
    case confirmed  // we saw the copy, or macOS says the upload finished
    case inferred  // the service's own rules say it should have a copy
    case none  // we checked and there is no copy
    case unknown  // we couldn't check
  }
  public var kind: Kind
  public var source: Source
  public var reason: String
  public var asOf: Date?

  public init(_ kind: Kind, _ source: Source, _ reason: String, asOf: Date? = nil) {
    self.kind = kind
    self.source = source
    self.reason = reason
    self.asOf = asOf
  }
}

public enum Verdict: String, Codable, Sendable {
  case safe, onlyHere, cantTell

  /// The order matters: a copy beats doubt, and doubt beats "only here".
  public static func resolve(_ claims: [Claim]) -> Verdict {
    if claims.contains(where: { $0.kind == .confirmed || $0.kind == .inferred }) { return .safe }
    if claims.contains(where: { $0.kind == .unknown }) { return .cantTell }
    return .onlyHere
  }
}

public enum Category: String, Codable, Sendable, CaseIterable {
  case keys = "Keys and credentials"
  case code = "Code"
  case databases = "Databases"
  case documents = "Documents"
  case media = "Photos and media"
  case appData = "App data"
  case other = "Other"

}

public struct Item: Codable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case file, package, database, uncommitted, unpushedCommits, stashes, looseCommits, repoWithoutRemote, unreadableRepo, blockedFolder
  }
  public var path: String
  public var kind: Kind
  public var category: Category
  public var size: Int64
  public var modified: Date?
  public var detail: String}
