// Draws Resources/AppIcon.icns. Run: xcrun swift scripts/make-icon.swift [picture.png]
// The dodo with a single page in his beak. At small sizes only his head, so it stays readable.
import AppKit

let head = """
<path d="M-24 -66C-34 -96 -60 -100 -70 -92M-10 -70C-8 -100 -26 -116 -40 -114" stroke="#6F8FA6" stroke-width="13" stroke-linecap="round" fill="none"/><path d="M-92 230C-104 130 -112 60 -92 6C-74 -48 -30 -74 18 -72C70 -70 104 -36 104 8C104 60 70 84 66 130C64 170 78 200 92 230Z" fill="#6F8FA6"/><path d="M-91 224H91V240H-91Z" fill="#6F8FA6"/><path d="M20 -58C66 -62 100 -34 104 8C104 40 84 60 56 60C16 60 -12 34 -12 0C-12 -30 0 -54 20 -58Z" fill="#F3DCC6"/><path d="M84 -34C140 -52 206 -40 226 6C236 34 230 62 214 78C206 66 198 56 184 50C150 52 112 50 84 44C72 20 72 -12 84 -34Z" fill="#F4A93B"/><path d="M176 -36C206 -28 220 -12 226 6C236 34 230 62 214 78C206 66 198 56 184 50C196 24 192 -8 176 -36Z" fill="#3A2A33"/><path d="M82 40C112 48 150 50 180 48C172 70 140 78 110 72C94 68 86 56 82 40Z" fill="#D98A22"/><ellipse cx="126" cy="-10" rx="9" ry="5" fill="#3A2A33" opacity=".7" transform="rotate(-14 126 -10)"/><circle cx="42" cy="-6" r="20" fill="#fff"/><circle cx="47" cy="-5" r="11.5" fill="#1B2133"/><circle cx="51" cy="-9" r="3.8" fill="#fff"/><path d="M22 -36Q42 -48 62 -36" stroke="#567489" stroke-width="7" stroke-linecap="round" fill="none"/>
"""
let page = """
<g transform="translate(476 470) rotate(9 135 170)"><path d="M21.6 0H194.4L270 75.6V318.4Q270 340 248.4 340H21.6Q0 340 0 318.4V21.6Q0 0 21.6 0Z" fill="#fff"/><path d="M194.4 0V54Q194.4 75.6 216 75.6H270Z" fill="#F4A93B"/><rect x="48.6" y="149.6" width="172.8" height="22.1" rx="11.22" fill="#C9D2E3"/><rect x="48.6" y="204" width="172.8" height="22.1" rx="11.22" fill="#C9D2E3"/><rect x="48.6" y="258.4" width="108" height="22.1" rx="11.22" fill="#C9D2E3"/></g>
"""

func svg(_ isSmall: Bool) -> String {
  """
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 824 824" width="824" height="824"><rect width="824" height="824" fill="#17806D"/>\(isSmall ? "" : page)
  <g transform="translate(\(isSmall ? "250 400" : "280 336")) scale(\(isSmall ? 2.4 : 2.1))">\(head)</g></svg>
  """
}

func draw(_ pixels: Int) -> Data {
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let k = CGFloat(pixels) / 1024
  NSGraphicsContext.current!.cgContext.scaleBy(x: k, y: k)
  let place = CGRect(x: 100, y: 100, width: 824, height: 824), tile = NSBezierPath(roundedRect: place, xRadius: 186, yRadius: 186)
  NSGraphicsContext.saveGraphicsState()
  let s = NSShadow()
  (s.shadowBlurRadius, s.shadowOffset, s.shadowColor) = (24 * k, .init(width: 0, height: -12 * k), NSColor(white: 0, alpha: 0.3))
  s.set()
  NSColor(srgbRed: 0.09, green: 0.5, blue: 0.43, alpha: 1).setFill()
  tile.fill()
  NSGraphicsContext.restoreGraphicsState()
  tile.addClip()
  NSImage(data: Data(svg(pixels <= 32).utf8))!.draw(in: place)
  NSGraphicsContext.current!.flushGraphics()
  return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lonefile-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
  try draw(s).write(to: set.appendingPathComponent("icon_\(s)x\(s).png"))
  try draw(s * 2).write(to: set.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
if CommandLine.arguments.count > 1 { try draw(512).write(to: URL(fileURLWithPath: CommandLine.arguments[1])) }
let tool = Process(); tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); tool.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try tool.run(); tool.waitUntilExit(); try FileManager.default.removeItem(at: set); exit(tool.terminationStatus)
