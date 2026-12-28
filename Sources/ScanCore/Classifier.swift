import Foundation

struct Classifier: Sendable {
  let homes: Homes

  init(_ homes: Homes) { self.homes = homes }
  init(home: String, drive: String? = nil) { self.init(Homes(home: home, drive: drive)) }

  func relativeToHome(_ path: String) -> String? { homes.relative(path) }

  // MARK: Replaceable folders

  private static let replaceableInHome: Set<String> = [
    ".Trash", ".cache", ".npm", ".pnpm-store", ".yarn/berry/cache", ".bun/install/cache", ".cargo/registry",
    ".cargo/git", ".rustup", ".gradle/caches", ".gradle/wrapper", ".m2/repository", ".nvm/versions", ".cocoapods/repos",
    ".pub-cache", ".gem/ruby", "go/pkg/mod", "Applications", "Library/Caches", "Library/Logs", "Library/pnpm",
    "Library/Developer/CoreSimulator", "Library/Developer/Xcode/DerivedData",
    "Library/Developer/Xcode/iOS DeviceSupport",
  ]
  /// Build folder name → a file that must sit beside it.
  private static let buildFolders: [String: [String]] = [
    "node_modules": ["package.json"], ".next": ["package.json"], ".turbo": ["package.json"], ".expo": ["package.json"],
    ".build": ["Package.swift"], "target": ["Cargo.toml", "pom.xml"], "Pods": ["Podfile"],
    ".dart_tool": ["pubspec.yaml"], ".gradle": ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"],
    "build": ["build.gradle", "build.gradle.kts", "pubspec.yaml", "Podfile"],
    // Swift packages downloaded by Xcode.
    "checkouts": ["workspace-state.json"], "repositories": ["workspace-state.json"], "artifacts": ["workspace-state.json"],
  ]
  /// The last one is OneDrive's own, at the top of its folder.
  private static let replaceableFiles: Set<String> = [".DS_Store", ".localized", "Icon\r", ".849C9593-D756-4E56-8D6E-42412F2A707B"]

  /// Where apps and other systems keep files that were deleted or replaced. They're cleared out later, so they aren't copies to count on.
  static let throwaway: Set<String> = [
    ".Trashes", ".Trash", ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100", ".TemporaryItems", "_CCC SafetyNet", "_Archived Items", "Backups.backupdb",
    "$RECYCLE.BIN", "System Volume Information", "#recycle", "#snapshot", "@Recycle", "@Recently-Snapshot", "@eaDir", "lost+found",
    ".bzvol",  // Backblaze's note on a drive that it backs up
  ]
  /// macOS's own, at the top of a clone.
  private static let systemFolders: Set<String> = [
    "System", "Library", "Applications", "private", "usr", "opt", "bin", "sbin", "cores", "dev", "etc", "tmp", "var", "home", "mnt", "sw", "pkg", "Network", "Volumes", "MobileSoftwareUpdate",
  ]
  /// Notes that macOS and Windows leave on drives.
  private static let driveNotes: Set<String> = [
    ".VolumeIcon.icns", ".apdisk", ".metadata_never_index", ".com.apple.timemachine.donotpresent", ".com.apple.timemachine.supported", "Thumbs.db", "ehthumbs.db", "desktop.ini",
  ]

  func isReplaceableFolder(_ path: String) -> Bool {
    if let drive = homes.drive, path.hasPrefix(drive + "/") {
      if Self.throwaway.contains((path as NSString).lastPathComponent) { return true }
      if homes.isClone, case let top = path.dropFirst(drive.count + 1), Self.systemFolders.contains(String(top)) { return true }
    }
    if let rel = relativeToHome(path) {
      if Self.replaceableInHome.contains(rel) { return true }
      if rel.hasPrefix("Library/Containers/"), rel.hasSuffix("/Data/Library/Caches") { return true }
    }
    let name = (path as NSString).lastPathComponent
    if name == "__pycache__" { return true }
    if name == ".venv" || name == "venv" { return exists(path + "/pyvenv.cfg") }
    // Xcode build output, whatever the folder is called. It can also be put inside the project, and then the project isn't replaceable.
    if exists(path + "/ModuleCache.noindex") || exists(path + "/Build/Intermediates.noindex") { return !holdsWork(path) }
    let parent = (path as NSString).deletingLastPathComponent
    if name.hasSuffix(".noindex") ? Self.buildOutput.contains(name) : name == "Products" && exists(parent + "/Intermediates.noindex") { return true }
    if name == "vendor" { return exists(parent + "/composer.json") && exists(path + "/composer/installed.json") }
    if name == "bundle", (parent as NSString).lastPathComponent == "vendor" {
      return exists((parent as NSString).deletingLastPathComponent + "/Gemfile")
    }
    guard let markers = Self.buildFolders[name] else { return false }
    return markers.contains { exists(parent + "/" + $0) }
  }

  /// Everything Xcode puts at the top of its build folder. Anything else there means that someone works in this folder.
  private static let buildOutput: Set<String> = [
    "Build", "Index", "Logs", "ModuleCache", "SourcePackages", "TextIndex", "info.plist", "Info.plist", "scm.plist", "SymbolCache", "TestResults", "modules.timestamp", "Previews", "ProfileData",
    "SwiftExplicitPrecompiledModules", "generated", "Index.noindex", "ModuleCache.noindex", "SDKStatCaches.noindex", "CompilationCache.noindex", "SymbolCache.noindex", "Intermediates.noindex",
  ]
  private func holdsWork(_ path: String) -> Bool {
    guard let all = try? FileManager.default.contentsOfDirectory(atPath: path) else { return true }
    return !all.allSatisfy { Self.buildOutput.contains($0) || Self.replaceableFiles.contains($0) }
  }

  func isReplaceableFile(_ path: String) -> Bool {
    let name = (path as NSString).lastPathComponent
    if Self.replaceableFiles.contains(name) { return true }
    guard homes.drive != nil else { return false }
    // Where a drive's format has no room for tags and the like, macOS puts them in a second file beside the first.
    if name.hasPrefix("._") { return exists((path as NSString).deletingLastPathComponent + "/" + name.dropFirst(2)) }
    return Self.driveNotes.contains(name)
  }

  private func exists(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0
  }

  // MARK: Databases

  /// A database server's data folder, recognised by the files the server always creates.
  func database(at path: String) -> Database? {
    if exists(path + "/PG_VERSION"), exists(path + "/base") {
      // Ids below 16384 belong to the databases PostgreSQL creates itself.
      return Database(engine: "PostgreSQL", own: folders(in: path + "/base").filter { (Int($0) ?? 0) >= 16_384 }.count)
    }
    if exists(path + "/ibdata1") {
      let builtIn: Set<String> = ["mysql", "sys", "performance_schema", "test"]
      let own = folders(in: path).filter { !builtIn.contains($0) && !$0.hasPrefix("#") && !$0.hasPrefix(".") }.count
      return Database(engine: exists(path + "/aria_log_control") ? "MariaDB" : "MySQL", own: own)
    }
    if exists(path + "/WiredTiger"), exists(path + "/WiredTiger.wt") { return Database(engine: "MongoDB", own: nil) }
    return nil
  }

  private func folders(in path: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter {
      var st = stat()
      return lstat(path + "/" + $0, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }
  }

  // MARK: Packages

  private static let packageExtensions: Set<String> = [
    "photoslibrary", "app", "xcarchive", "sparsebundle", "framework", "musiclibrary", "tvlibrary", "fcpbundle",
    "imovielibrary", "logicx", "band", "rtfd", "utm", "pvm", "vmwarevm",
  ]
  func isPackage(_ name: String) -> Bool { Self.packageExtensions.contains((name as NSString).pathExtension.lowercased()) }

  // MARK: Categories

  private static let keyExtensions: Set<String> = ["pem", "p12", "pfx", "p8", "mobileprovision", "keystore", "jks", "ppk"]
  private static let keyNames: Set<String> = [".netrc", ".pypirc", ".pgpass", "credentials.json", "service-account.json"]
  private static let keyPaths: Set<String> = [".aws/credentials", ".kube/config", ".docker/config.json"]
  private static let codeExtensions: Set<String> = [
    "swift", "js", "jsx", "ts", "tsx", "mjs", "cjs", "py", "rb", "go", "rs", "java", "kt", "c", "h", "m", "mm", "cpp",
    "cs", "php", "sh", "zsh", "lua", "luau", "vue", "svelte", "css", "scss", "html", "toml", "yaml", "yml", "ipynb",
  ]
  private static let databaseExtensions: Set<String> = ["sqlite", "sqlite3", "db", "sql", "dump", "realm", "mdb", "accdb", "rdb"]
  private static let documentExtensions: Set<String> = [
    "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "txt", "md", "rtf", "rtfd", "csv",
    "odt", "ods", "odp", "epub", "fig", "sketch", "psd", "ai", "indd", "afdesign", "afphoto", "xd",
  ]
  private static let mediaExtensions: Set<String> = [
    "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "raw", "dng", "cr2", "cr3", "nef", "arw", "webp", "mov",
    "mp4", "m4v", "avi", "mkv", "mp3", "m4a", "wav", "aif", "aiff", "flac", "photoslibrary", "fcpbundle",
    "imovielibrary", "logicx", "band", "musiclibrary", "tvlibrary",
  ]

  func category(path: String, size: Int64) -> Category {
    let name = (path as NSString).lastPathComponent
    let ext = (name as NSString).pathExtension.lowercased()
    let rel = relativeToHome(path)

    if let rel {
      if rel.hasPrefix(".ssh/") {
        return name.hasSuffix(".pub") || name.hasPrefix("known_hosts") || name == "config" ? .other : .keys
      }
      if rel.hasPrefix(".gnupg/private-keys") || Self.keyPaths.contains(rel) { return .keys }
    }
    if name == ".env" || name.hasPrefix(".env.") {
      let template = [".example", ".sample", ".template", ".dist"].contains { name.hasSuffix($0) }
      return template ? .code : .keys
    }
    if Self.keyExtensions.contains(ext) || Self.keyNames.contains(name) { return .keys }
    // ".key" is both a private key and a Keynote file. Private keys are tiny.
    if ext == "key", size <= 16_384 { return .keys }
    if let rel, rel.hasPrefix("Library/"), !rel.hasPrefix("Library/Mobile Documents/"), !rel.hasPrefix("Library/CloudStorage/") {
      return .appData
    }
    if Self.databaseExtensions.contains(ext) || name == "PG_VERSION" { return .databases }
    if Self.documentExtensions.contains(ext) { return .documents }
    if Self.mediaExtensions.contains(ext) { return .media }
    if Self.codeExtensions.contains(ext) { return .code }
    return .other
  }
}

struct Database: Sendable, Equatable {
  var engine: String
  /// Databases someone created, leaving out the server's own. nil when that can't be seen from outside.
  var own: Int?

  /// Saves everything to one file in the current folder.
  var dumpCommand: String? {
    switch engine {
    case "PostgreSQL": "pg_dumpall > postgres-backup.sql"
    case "MySQL", "MariaDB": "mysqldump -u root -p --all-databases > mysql-backup.sql"
    case "MongoDB": "mongodump --out mongodb-backup"
    default: nil
    }
  }
}
