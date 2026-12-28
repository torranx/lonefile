import Darwin
import DiskArbitration
import dnssd
import Foundation
import SystemConfiguration

/// Somewhere copies can go: a cloud folder, another drive or a network drive.
public struct CopyPlace: Codable, Sendable, Hashable, Identifiable {
  public var name: String
  /// The folder, as it was when it was chosen. Drives can move, so use `current`.
  public var path: String
  public var cloud: Source?
  /// True when macOS can say whether files here have uploaded.
  public var showsUploads = false
  public var volume: String?
  public var mount: String?

  /// The same for a drive that comes back under another name.
  public var id: String { volume.map { $0 + path.dropFirst(mount?.count ?? 0) } ?? path }
  public var isCloud: Bool { cloud != nil }

  public init(name: String, path: String, cloud: Source? = nil, showsUploads: Bool = false, volume: String? = nil, mount: String? = nil) {
    (self.name, self.path, self.cloud, self.showsUploads, self.volume, self.mount) = (name, path, cloud, showsUploads, volume, mount)
  }

  /// Where the folder is now. nil when its drive isn't connected, which says nothing about whether the copies still exist.
  public var current: String? {
    if isCloud { return path }
    guard let mount else { return nil }
    if let volume {
      // Drives can share an ID, so the one where it was last wins. With several others, there's no telling which.
      let all = mounts(volume), found = all.contains(mount) ? mount : all.count == 1 ? all[0] : nil
      return found.map { $0 + path.dropFirst(mount.count) }
    }
    return volumeInfo(mount)?.mount == mount ? path : nil
  }
}

extension CopyPlace {
  /// False when the drive is away, came back under another name, or another drive with its name is there now. Paths on it mean nothing then.
  public var isWhereItWas: Bool { current.map(realPath) == path }
}

/// Where drives with this ID are mounted. Usually one, but cloned sticks share an ID, and so do ExFAT drives formatted in the same second.
private func mounts(_ volume: String) -> [String] {
  let session = DASessionCreate(nil)
  return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []).filter { volumeID($0, session) == volume }.map(\.path)
}

/// The ID a drive keeps when it's connected again. On macOS 15, URL's own volume ID is a new one each time for FAT sticks, so that's only the second choice.
func volumeID(_ mount: URL, _ session: DASession?) -> String? {
  if let session, let disk = DADiskCreateFromVolumePath(nil, session, mount as CFURL), let about = DADiskCopyDescription(disk) as? [CFString: Any],
    let id = about[kDADiskDescriptionVolumeUUIDKey], CFGetTypeID(id as CFTypeRef) == CFUUIDGetTypeID() {
    return CFUUIDCreateString(nil, (id as! CFUUID)) as String
  }
  return (try? mount.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
}

public struct CopyProblem: Error, Equatable, Sendable {
  public var text: String
  /// The drive stopped answering, which can mean it was pulled out.
  var isDriveError = false
  init(_ text: String, isDriveError: Bool = false) { (self.text, self.isDriveError) = (text, isDriveError) }
}

extension CopyPlace {
  /// Decides whether a copy in this folder would survive losing this Mac. When that's unclear, the answer is no.
  public static func check(_ folder: String, home: String = NSHomeDirectory(), allowDiskImages: Bool = false) throws(CopyProblem) -> CopyPlace {
    let clouds = CloudRoot.find(home: realPath(home), status: SystemCloudStatus())
    return try check(folder, home: home, clouds: clouds, allowDiskImages: allowDiskImages)
  }

  /// Decides whether files found in this folder count as a second copy. It's only read, so it doesn't matter if it can't be written to.
  public static func checkBackup(_ folder: String, home: String = NSHomeDirectory(), allowDiskImages: Bool = false) throws(CopyProblem) -> CopyPlace {
    let clouds = CloudRoot.find(home: realPath(home), status: SystemCloudStatus())
    return try checkBackup(folder, home: home, clouds: clouds, allowDiskImages: allowDiskImages)
  }

  static func checkBackup(_ folder: String, home: String, clouds: [CloudRoot], allowDiskImages: Bool) throws(CopyProblem) -> CopyPlace {
    let p = try check(folder, home: home, clouds: clouds, allowDiskImages: allowDiskImages, toRead: true)
    if p.isCloud { throw CopyProblem("That's a cloud folder. Choose a folder on another drive.") }
    if FileManager.default.fileExists(atPath: (p.mount ?? p.path) + "/backup_manifest.plist") {
      throw CopyProblem("That's a Time Machine drive. Lonefile checks Time Machine already.")
    }
    return p
  }

  static func check(_ folder: String, home: String, clouds: [CloudRoot], allowDiskImages: Bool = false, toRead: Bool = false) throws(CopyProblem) -> CopyPlace {
    let path = realPath(folder)
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { throw CopyProblem("That folder isn't there any more.") }
    let last = (path as NSString).lastPathComponent
    if let c = clouds.first(where: { path == $0.path || path.hasPrefix($0.path + "/") }) {
      let isTop = path == c.path || last == "com~apple~CloudDocs" || path == c.path + "/My Drive"
      return CopyPlace(name: isTop ? c.source.rawValue : "\(last) in \(c.source.rawValue)", path: path, cloud: c.source, showsUploads: c.trusted)
    }
    let unsure = "Lonefile couldn't tell which drive that folder is on, so it can't promise \(toRead ? "a" : "the") copy would be safe there."
    let instead = toRead ? "Choose a folder on another drive." : "Choose a cloud folder or another drive."
    guard let v = volumeInfo(path) else { throw CopyProblem(unsure) }
    if v.isReadOnly, !toRead { throw CopyProblem("That drive is read-only, so nothing can be copied to it.") }
    if v.isLocal {
      guard let there = disks(v.mount), let here = volumeInfo(realPath(home)).flatMap({ disks($0.mount) }) else {
        throw CopyProblem(unsure)
      }
      if there.isImage, !allowDiskImages {
        throw CopyProblem("That's a disk image: a file that may be on this Mac's own drive. \(toRead ? "Choose a folder on a real drive." : "Choose a cloud folder or a real drive.")")
      }
      if !there.names.isDisjoint(with: here.names) {
        throw CopyProblem("That folder is on this Mac's own drive, so \(toRead ? "a" : "the") copy would be lost along with the Mac. \(instead)")
      }
    } else if !allowDiskImages {
      switch NetworkDrive.server(from: v.from, type: v.type) {
      case .another: break
      case .thisMac: throw CopyProblem("That drive may keep its files on this Mac, as encrypted vaults often do. \(toRead ? instead : "Choose a cloud folder, another drive, or a network drive on another computer.")")
      case .unknown: throw CopyProblem("Lonefile couldn't find out which computer that network drive is on. Connect to it by its address instead, such as smb://192.168.1.20, and try again.")
      }
    }
    let values = try? URL(fileURLWithPath: v.mount).resourceValues(forKeys: [.volumeNameKey])
    let drive = values?.volumeName ?? (v.mount as NSString).lastPathComponent
    // An ID that another connected drive has too says nothing, so go by where it's mounted.
    let id = volumeID(URL(fileURLWithPath: v.mount), DASessionCreate(nil)).flatMap { mounts($0).count > 1 ? nil : $0 }
    return CopyPlace(name: path == v.mount ? drive : "\(last) on \(drive)", path: path, volume: id, mount: v.mount)
  }

  /// The drive a folder is on, when that isn't this Mac's own. nil when it is, and also when there's no telling. Then nothing on this Mac
  /// counts as a copy of what's in the folder.
  public static func drive(of folder: String, home: String = NSHomeDirectory(), allowDiskImages: Bool = false) throws(CopyProblem) -> CopyPlace? {
    let path = realPath(folder), home = realPath(home)
    var there = stat(), here = stat()
    guard lstat(path, &there) == 0, lstat(home, &here) == 0, there.st_dev != here.st_dev, let v = volumeInfo(path) else { return nil }
    if FileManager.default.fileExists(atPath: v.mount + "/backup_manifest.plist") {
      throw CopyProblem("That's a Time Machine drive. Lonefile looks at its backups when you scan this Mac, so there's nothing else on it to check.")
    }
    return try? check(v.mount, home: home, clouds: [], allowDiskImages: allowDiskImages, toRead: true)
  }

  /// Connected drives that can be scanned.
  public static func drives(home: String = NSHomeDirectory(), allowDiskImages: Bool = false) -> [CopyPlace] {
    (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []).map(\.path)
      .filter { $0.hasPrefix("/Volumes/") }.sorted().compactMap { try? drive(of: $0, home: home, allowDiskImages: allowDiskImages) }
  }

  /// Places that are ready to use now: cloud folders first, then connected drives.
  public static func available(home: String = NSHomeDirectory(), allowDiskImages: Bool = false) -> [CopyPlace] {
    let clouds = CloudRoot.find(home: realPath(home), status: SystemCloudStatus())
    var folders = clouds.filter(\.trusted).compactMap { c -> String? in
      if c.path.hasSuffix("/Library/Mobile Documents") { return c.path + "/com~apple~CloudDocs" }
      guard c.source == .googleDrive else { return c.path }
      // Google Drive's top folder only holds other folders. In other languages this one has another name, and can be picked by hand.
      return FileManager.default.fileExists(atPath: c.path + "/My Drive") ? c.path + "/My Drive" : nil
    }
    folders.removeAll { ["Desktop", "Documents"].contains(($0 as NSString).lastPathComponent) }  // already inside iCloud Drive
    let drives = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []).map(\.path)
    return (folders + drives.filter { $0.hasPrefix("/Volumes/") }.sorted()).compactMap { try? check($0, home: home, clouds: clouds, allowDiskImages: allowDiskImages) }
  }
}

public func realPath(_ path: String) -> String {
  guard let real = realpath((path as NSString).expandingTildeInPath, nil) else { return path }
  defer { free(real) }
  return String(cString: real)
}

private func volumeInfo(_ path: String) -> (mount: String, from: String, type: String, isLocal: Bool, isReadOnly: Bool)? {
  var s = statfs()
  guard statfs(path, &s) == 0 else { return nil }
  func text<T>(_ field: inout T) -> String { withUnsafeBytes(of: &field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
  return (text(&s.f_mntonname), text(&s.f_mntfromname), text(&s.f_fstypename), s.f_flags & UInt32(MNT_LOCAL) != 0, s.f_flags & UInt32(MNT_RDONLY) != 0)
}

/// Every Mac with Xcode has this one open in ~/Library/Developer/CoreDevice.
func isXcodeDevices(_ path: String) -> Bool { volumeInfo(path)?.type == "devicefs" }

/// Whether a volume is a network drive, and which computer serves it.
func network(_ path: String) -> (isNetwork: Bool, host: String?, mayBeThisMac: Bool)? {
  guard let v = volumeInfo(path) else { return nil }
  return v.isLocal ? (false, nil, false) : (true, NetworkDrive.host(v.from, v.type), NetworkDrive.mayBeThisMac(from: v.from, type: v.type))
}

/// Apps such as vault and cloud mounters show a folder as a network drive that this Mac serves to itself. Its files may be on this Mac's own drive.
enum NetworkDrive {
  enum Server { case thisMac, another, unknown }

  static func mayBeThisMac(from: String, type: String) -> Bool { server(from: from, type: type) != .another }

  static func server(from: String, type: String) -> Server {
    guard ["smbfs", "afpfs", "nfs", "webdav", "cifs"].contains(type), let host = host(from, type) else { return .thisMac }
    if isThisMac(host) { return .thisMac }
    // Finder connects by the name a computer announces, "My NAS._smb._tcp.local". That isn't an address, but macOS can look one up.
    var name = host
    if let a = announced(from) {
      guard let found = Bonjour.host(of: a.name, type: a.type, domain: a.domain) else { return .unknown }
      name = found
    }
    if isThisMac(name) { return .thisMac }
    var found = addresses(name)
    if found.isEmpty, !name.contains("."), !name.contains(":") { found = addresses(name + ".local") }
    if found.isEmpty { return .unknown }
    return found.contains(where: isLoopback) || !found.isDisjoint(with: ownAddresses()) ? .thisMac : .another
  }

  /// A name or address as written. Nothing is looked up.
  static func isThisMac(_ host: String) -> Bool {
    let host = host.hasSuffix(".") ? String(host.dropLast()) : host
    return isLoopback(host) || host.hasSuffix(".localhost") || ownNames().contains(host) || ownAddresses().contains(host) || namesForThisMac().contains(host)
  }

  private static func isLoopback(_ address: String) -> Bool { address.hasPrefix("127.") || ["::1", "0.0.0.0", "::"].contains(address) || address.hasPrefix("::ffff:127.") }

  /// Names that someone pointed at this Mac by hand, as developers do for servers they run here.
  private static func namesForThisMac() -> Set<String> {
    var out: Set<String> = []
    for line in ((try? String(contentsOfFile: "/etc/hosts", encoding: .utf8)) ?? "").split(separator: "\n") {
      let parts = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
      if let first = parts.first, isLoopback(String(first)) { out.formUnion(parts.dropFirst().map { $0.lowercased() }) }
    }
    return out
  }

  /// The parts of "//me@My%20NAS._smb._tcp.local/share".
  static func announced(_ from: String) -> (name: String, type: String, domain: String)? {
    guard let r = from.range(of: "//") else { return nil }
    var s = from[r.upperBound...].prefix { $0 != "/" }
    if let at = s.lastIndex(of: "@") { s = s[s.index(after: at)...] }
    let full = s.removingPercentEncoding ?? String(s)
    guard let start = full.range(of: "._", options: .caseInsensitive), let end = full.range(of: "._tcp", options: .caseInsensitive) else { return nil }
    let domain = full[end.upperBound...].drop { $0 == "." }.prefix { $0 != ":" }
    return (String(full[..<start.lowerBound]), String(full[full.index(after: start.lowerBound)..<end.upperBound]), domain.isEmpty ? "local" : String(domain))
  }

  /// "//me@nas.local/share", "https://nas.local:5006/share" or "nas.local:/share".
  static func host(_ from: String, _ type: String) -> String? {
    var s = Substring(from)
    if let r = s.range(of: "//") { s = s[r.upperBound...] } else if type != "nfs" { return nil }
    s = s.prefix { $0 != "/" }
    if let at = s.lastIndex(of: "@") { s = s[s.index(after: at)...] }
    if s.hasPrefix("[") { s = s.dropFirst().prefix { $0 != "]" } } else { s = s.prefix { $0 != ":" } }
    var name = (s.removingPercentEncoding ?? String(s)).lowercased()
    if let r = name.range(of: "._") { name = String(name[..<r.lowerBound]) }  // Bonjour: "My NAS._smb._tcp.local"
    while name.hasSuffix(".") { name.removeLast() }
    return name.isEmpty ? nil : name
  }

  private static func ownNames() -> Set<String> {
    var names: Set<String> = ["localhost"]
    var buffer = [CChar](repeating: 0, count: 256)
    if gethostname(&buffer, 255) == 0 { names.insert(String(cString: buffer).lowercased()) }
    if let n = SCDynamicStoreCopyComputerName(nil, nil) as String? { names.insert(n.lowercased()) }
    if let n = SCDynamicStoreCopyLocalHostName(nil) as String? { names.formUnion([n.lowercased(), n.lowercased() + ".local"]) }
    return names
  }

  private static func addresses(_ host: String) -> Set<String> {
    var list: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, nil, &list) == 0 else { return [] }
    defer { freeaddrinfo(list) }
    return Set(sequence(first: list, next: { $0?.pointee.ai_next }).compactMap { $0.flatMap { text($0.pointee.ai_addr) } })
  }

  private static func ownAddresses() -> Set<String> {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return [] }
    defer { freeifaddrs(list) }
    return Set(sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap { $0.flatMap { text($0.pointee.ifa_addr) } })
  }

  private static func text(_ address: UnsafeMutablePointer<sockaddr>?) -> String? {
    guard let address, [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)) else { return nil }
    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
    return String(String(cString: buffer).prefix { $0 != "%" })
  }
}

/// Looks up what computer is behind a name on the local network.
private enum Bonjour {
  private final class Answer { var host: String? }

  static func host(of name: String, type: String, domain: String, timeout: Double = 3) -> String? {
    var service: DNSServiceRef?
    let answer = Answer()
    let reply: DNSServiceResolveReply = { _, _, _, error, _, target, _, _, _, context in
      guard error == kDNSServiceErr_NoError, let target, let context else { return }
      Unmanaged<Answer>.fromOpaque(context).takeUnretainedValue().host = String(cString: target).lowercased()
    }
    guard DNSServiceResolve(&service, 0, 0, name, type, domain, reply, Unmanaged.passUnretained(answer).toOpaque()) == kDNSServiceErr_NoError, let service else { return nil }
    defer { DNSServiceRefDeallocate(service) }
    var wait = pollfd(fd: DNSServiceRefSockFD(service), events: Int16(POLLIN), revents: 0)
    if poll(&wait, 1, Int32(timeout * 1000)) > 0 { DNSServiceProcessResult(service) }
    return withExtendedLifetime(answer) { answer.host.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 } }
  }
}

/// The physical disks behind a volume. Two volumes on one disk are lost together.
func disks(_ mount: String) -> (names: Set<String>, isImage: Bool)? {
  guard let r = run("/usr/sbin/diskutil", ["info", "-plist", mount], timeout: 20), r.status == 0,
    let d = try? PropertyListSerialization.propertyList(from: r.output, format: nil) as? [String: Any]
  else { return nil }
  let stores = (d["APFSPhysicalStores"] as? [[String: Any]])?.compactMap { $0["APFSPhysicalStore"] as? String } ?? []
  let names = Set((stores.isEmpty ? [d["ParentWholeDisk"] as? String].compactMap { $0 } : stores).compactMap(wholeDisk))
  return names.isEmpty ? nil : (names, d["BusProtocol"] as? String == "Disk Image")
}

/// "disk4s1" is on "disk4".
func wholeDisk(_ name: String) -> String? {
  guard name.hasPrefix("disk") else { return nil }
  let digits = name.dropFirst(4).prefix { $0.isNumber }
  return digits.isEmpty ? nil : "disk" + digits
}
