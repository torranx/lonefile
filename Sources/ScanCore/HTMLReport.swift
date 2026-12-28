import Foundation

extension ScanResult {
  /// Set when only a chosen folder was scanned, which says nothing about the rest of the Mac or the drive.
  public var isPart: Bool { !roots.contains(drive?.path ?? home) }
  /// For "only on …".
  public var here: String { drive == nil ? "this Mac" : "this drive" }
  /// Whether something is in what was scanned, or has a scanned folder in it.
  public func covers(_ path: String) -> Bool { roots.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") } }

  /// A checklist to work through before wiping a Mac. Leaves out anything in `dismissed`.
  public func html(dismissed: Set<String> = []) -> String {
    func esc(_ s: String) -> String {
      s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    func short(_ p: String) -> String { p == home ? "~" : p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p }
    let kept = rows.filter { !dismissed.contains($0.id) }
    let folders = isPart ? esc(roots.map(short).joined(separator: ", ")) : "", place = esc(drive?.name ?? "this Mac")
    func section(_ title: String, _ list: [Row], _ mark: String) -> String {
      if list.isEmpty { return "" }
      let items = list.map { r in
        let git = r.kind == .file || r.kind == .package || r.kind == .blockedFolder ? "" : esc(r.detail) + ". "
        return "<li><label><input type=\"checkbox\"> <span class=\"item\"><b>\(esc(short(r.path)))</b><br><span>\(git)\(esc(r.why))\(r.why.hasSuffix(".") ? "" : ".") <i>\(esc(r.advice))</i></span></span></label></li>"
      }
      return "<h2>\(mark)\(title) (\(list.count.formatted()))</h2><ul>\(items.joined())</ul>"
    }
    let fine = kept.filter { $0.verdict == .onlyHere && $0.impact == .low }.reduce(0) { $0 + $1.count }
    let checked = services.map { "<li>\(esc($0.title)): \(esc($0.note))</li>" }.joined()
    return """
      <!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Lonefile report</title>
      <meta name="viewport" content="width=device-width,initial-scale=1"><style>
      body{font:15px/1.5 -apple-system,sans-serif;max-width:760px;margin:44px auto;padding:0 20px;color:#16282b;background:#fff}
      h1,h2{font-family:ui-rounded,-apple-system,sans-serif;font-weight:900;line-height:1.2}h1{font-size:31px;margin:0}
      h2{font-size:21px;margin:34px 0 10px;display:flex;align-items:center;gap:11px}ul{list-style:none;padding:0;margin:0}
      header{display:flex;align-items:center;gap:20px}header p{margin:6px 0 0}svg{flex:none}
      label{display:flex;gap:12px}input{flex:none;width:16px;height:16px;margin:4px 0 0}
      li{padding:10px 0;border-top:1px solid #dce4e2;overflow-wrap:anywhere;break-inside:avoid}span,p{color:#55666a}.item{color:inherit}</style></head><body>
      <header>\(Self.dodo)<div><h1>What exists only on \(place)\(isPart ? ", in \(folders)" : "")</h1>
      <p>\(isPart ? "Only \(folders) was scanned, not the whole \(drive == nil ? "Mac" : "drive"). " : "")Scanned \(esc(started.formatted(date: .long, time: .shortened))). This list was right at that moment. Scan again before you erase anything.</p></div></header>
      \(section("Would hurt to lose", kept.filter { $0.verdict == .onlyHere && $0.impact == .high }, Self.onlyHere))
      \(section("Annoying to replace", kept.filter { $0.verdict == .onlyHere && $0.impact == .medium }, Self.onlyHere))
      \(section("Couldn't be checked", kept.filter { $0.verdict == .cantTell }, Self.cantTell))
      <h2>Also found</h2><p>\(fine.formatted()) items that are probably fine to lose, and \(skipped.count.formatted()) replaceable files such as caches and build output.\(dismissed.isEmpty ? "" : " Items you marked as done are left out.")</p>
      <h2>Services checked</h2><ul>\(checked)</ul></body></html>
      """
  }

  // Drawn into the page, so it stays one file.
  /// One page: only here.
  private static let onlyHere = """
    <svg aria-hidden="true" viewBox="0 0 16 23" width="18.1" height="26"><path d="M2.5 2H10L15 7V18.5Q15 20 13.5 20H2.5Q1 20 1 18.5V3.5Q1 2 2.5 2Z" fill="#C46C0A" stroke="#C46C0A" stroke-width="1.8" stroke-linejoin="round"/><path d="M4.4 11H11.6M4.4 14.8H9" fill="none" stroke="#fff" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/></svg>
    """
  /// A page with a question mark: couldn't be checked.
  private static let cantTell = """
    <svg aria-hidden="true" viewBox="0 0 16 23" width="18.1" height="26"><path d="M2.5 2H10L15 7V18.5Q15 20 13.5 20H2.5Q1 20 1 18.5V3.5Q1 2 2.5 2Z" fill="#fff" stroke="#4F6B80" stroke-width="1.8" stroke-linejoin="round"/><path d="M6 9.6A2.1 2.1 0 1 1 8.9 11.6Q8 12 8 13.1M8 16V16.05" fill="none" stroke="#4F6B80" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/></svg>
    """
  private static let dodo = """
    <svg aria-hidden="true" width="76" height="76" viewBox="0 0 824 824"><clipPath id="tile"><rect width="824" height="824" rx="186"/></clipPath><g clip-path="url(#tile)"><rect width="824" height="824" fill="#17806D"/><g transform="translate(476 470) rotate(9 135 170)"><path d="M21.6 0H194.4L270 75.6V318.4Q270 340 248.4 340H21.6Q0 340 0 318.4V21.6Q0 0 21.6 0Z" fill="#fff"/><path d="M194.4 0V54Q194.4 75.6 216 75.6H270Z" fill="#F4A93B"/><rect x="48.6" y="149.6" width="172.8" height="22.1" rx="11.22" fill="#C9D2E3"/><rect x="48.6" y="204" width="172.8" height="22.1" rx="11.22" fill="#C9D2E3"/><rect x="48.6" y="258.4" width="108" height="22.1" rx="11.22" fill="#C9D2E3"/></g><g transform="translate(280 336) scale(2.1)"><path d="M-24 -66C-34 -96 -60 -100 -70 -92M-10 -70C-8 -100 -26 -116 -40 -114" stroke="#6F8FA6" stroke-width="13" stroke-linecap="round" fill="none"/><path d="M-92 230C-104 130 -112 60 -92 6C-74 -48 -30 -74 18 -72C70 -70 104 -36 104 8C104 60 70 84 66 130C64 170 78 200 92 230Z" fill="#6F8FA6"/><path d="M-91 224H91V240H-91Z" fill="#6F8FA6"/><path d="M20 -58C66 -62 100 -34 104 8C104 40 84 60 56 60C16 60 -12 34 -12 0C-12 -30 0 -54 20 -58Z" fill="#F3DCC6"/><path d="M84 -34C140 -52 206 -40 226 6C236 34 230 62 214 78C206 66 198 56 184 50C150 52 112 50 84 44C72 20 72 -12 84 -34Z" fill="#F4A93B"/><path d="M176 -36C206 -28 220 -12 226 6C236 34 230 62 214 78C206 66 198 56 184 50C196 24 192 -8 176 -36Z" fill="#3A2A33"/><path d="M82 40C112 48 150 50 180 48C172 70 140 78 110 72C94 68 86 56 82 40Z" fill="#D98A22"/><ellipse cx="126" cy="-10" rx="9" ry="5" fill="#3A2A33" opacity=".7" transform="rotate(-14 126 -10)"/><circle cx="42" cy="-6" r="20" fill="#fff"/><circle cx="47" cy="-5" r="11.5" fill="#1B2133"/><circle cx="51" cy="-9" r="3.8" fill="#fff"/><path d="M22 -36Q42 -48 62 -36" stroke="#567489" stroke-width="7" stroke-linecap="round" fill="none"/></g></g></svg>
    """
}
