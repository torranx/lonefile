import SwiftUI

extension Path {
  /// Reads the path language of SVG, which the drawings were made in. Arcs aren't used, so they aren't read.
  nonisolated init(svg d: String) {
    self.init()
    let text = Array(d.utf8)
    var i = 0, at = CGPoint.zero, start = CGPoint.zero, command = UInt8(ascii: "M")
    func number() -> Double {
      while i < text.count, text[i] == 32 || text[i] == 44 { i += 1 }
      var sign = 1.0, value = 0.0, part = 0.0
      if i < text.count, text[i] == 45 { (sign, i) = (-1, i + 1) }
      while i < text.count, (48...57).contains(text[i]) || text[i] == 46 {
        if text[i] == 46 { part = 1 } else {
          value = value * 10 + Double(text[i] - 48)
          part *= 10
        }
        i += 1
      }
      return sign * (part > 1 ? value / part : value)
    }
    while i < text.count {
      if text[i] == 32 || text[i] == 44 { i += 1; continue }
      if text[i] >= 65 { (command, i) = (text[i], i + 1) }
      let isLower = command >= 97, from = isLower ? at : .zero
      func point() -> CGPoint { let x = number(); return CGPoint(x: from.x + x, y: from.y + number()) }
      switch command & 0xDF {
      case UInt8(ascii: "M"): at = point(); start = at; move(to: at); command = isLower ? UInt8(ascii: "l") : UInt8(ascii: "L")
      case UInt8(ascii: "L"): at = point(); addLine(to: at)
      case UInt8(ascii: "H"): at.x = from.x + number(); addLine(to: at)
      case UInt8(ascii: "V"): at.y = from.y + number(); addLine(to: at)
      case UInt8(ascii: "C"): let a = point(), b = point(); at = point(); addCurve(to: at, control1: a, control2: b)
      case UInt8(ascii: "Q"): let a = point(); at = point(); addQuadCurve(to: at, control: a)
      case UInt8(ascii: "Z"): closeSubpath(); at = start
      default: return
      }
    }
  }
}

/// The dodo, his files and his island. Drawn in code, so they're sharp at any size and can move.
/// macOS may draw on any thread, so nothing here is tied to the main one.
nonisolated struct Pen {
  var c: GraphicsContext

  static let blue = 0x6F8FA6, blueDark = 0x567489, blueLight = 0xA9C1D0, beak = 0xF4A93B, beakDark = 0xD98A22, tip = 0x3A2A33, skin = 0xF3DCC6, eye = 0x1B2133
  static let leaf = 0x17806D, ground = 0x0F5F51, fern = 0x1C8F7A, palm = 0x15745F, stem = 0x2FA38B

  static func color(_ hex: Int, _ opacity: Double = 1) -> Color { Color(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: opacity) }

  func fill(_ d: String, _ hex: Int, _ opacity: Double = 1) { c.fill(Path(svg: d), with: .color(Self.color(hex, opacity))) }
  func line(_ d: String, _ hex: Int, _ width: Double) { c.stroke(Path(svg: d), with: .color(Self.color(hex)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)) }
  func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ hex: Int, _ opacity: Double = 1) { c.fill(Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)), with: .color(Self.color(hex, opacity))) }
  func dot(_ x: Double, _ y: Double, _ r: Double, _ hex: Int) { oval(x, y, r, r, hex) }
  func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ hex: Int, _ opacity: Double = 1) { c.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r), with: .color(Self.color(hex, opacity))) }

  /// The same pen with its paper moved, stretched and turned.
  func at(_ x: Double, _ y: Double, _ sx: Double = 1, _ sy: Double? = nil, turn: Double = 0) -> Pen {
    var p = self
    p.c.translateBy(x: x, y: y)
    p.c.scaleBy(x: sx, y: sy ?? sx)
    p.c.rotate(by: .degrees(turn))
    return p
  }
  /// Turned around a point, like a leg around its hip.
  func turned(_ degrees: Double, around x: Double, _ y: Double) -> Pen { at(x, y, turn: degrees).at(-x, -y) }

  // MARK: The dodo. He faces right.

  enum Mood { case look, down, puzzled }

  func legs(back: Double = 0, front: Double = 0) {
    for (x, hex, angle) in [(-46.0, Self.beakDark, back), (34.0, Self.beak, front)] {
      turned(angle, around: x, 320).line("M\(x) 326V392M\(x - 12) 398H\(x + 38)", hex, 18)
    }
  }

  /// With `glance`, he looks through a magnifying glass. 0 is straight ahead and 1 is down at the page.
  func bird(_ mood: Mood, glance: Double? = nil) {
    for (x, y, r) in [(-214.0, 160.0, 34.0), (-232, 198, 30), (-188, 128, 28), (-190, 180, 44)] { dot(x, y, r, 0xFFFFFF) }
    fill("M-196 190C-176 130 -110 130 -84 90L70 80C120 130 150 190 128 262C108 326 50 350 -20 350C-120 350 -200 290 -196 190Z", Self.blue)
    head(mood)
    fill("M20 340C80 330 116 300 128 262C146 200 124 150 90 104C96 200 80 290 20 340Z", Self.blueLight)
    if let glance {
      lens(glance)
      fill("M-124 222C-104 262 -34 262 4 226C30 200 40 168 38 134C37 122 24 120 20 131C18 118 3 117 1 130C-2 119 -17 121 -17 134C-18 152 -36 168 -66 178C-96 188 -118 200 -124 222Z", Self.blueDark)
    } else {
      fill("M-130 206C-90 170 -20 176 14 214C0 262 -60 284 -112 262C-104 256 -98 250 -96 244C-112 246 -124 240 -132 230C-124 226 -120 220 -118 214C-122 212 -127 210 -130 206Z", Self.blueDark)
    }
  }

  private func head(_ mood: Mood) {
    line("M-24 -66C-34 -96 -60 -100 -70 -92M-10 -70C-8 -100 -26 -116 -40 -114", Self.blue, 13)
    fill("M-92 230C-104 130 -112 60 -92 6C-74 -48 -30 -74 18 -72C70 -70 104 -36 104 8C104 60 70 84 66 130C64 170 78 200 92 230Z", Self.blue)
    fill("M20 -58C66 -62 100 -34 104 8C104 40 84 60 56 60C16 60 -12 34 -12 0C-12 -30 0 -54 20 -58Z", Self.skin)
    fill("M84 -34C140 -52 206 -40 226 6C236 34 230 62 214 78C206 66 198 56 184 50C150 52 112 50 84 44C72 20 72 -12 84 -34Z", Self.beak)
    fill("M176 -36C206 -28 220 -12 226 6C236 34 230 62 214 78C206 66 198 56 184 50C196 24 192 -8 176 -36Z", Self.tip)
    fill("M82 40C112 48 150 50 180 48C172 70 140 78 110 72C94 68 86 56 82 40Z", Self.beakDark)
    at(126, -10, turn: -14).oval(0, 0, 9, 5, Self.tip, 0.7)
    let (x, y, brow) = switch mood {
    case .look: (47.0, -5.0, "M22 -36Q42 -48 62 -36")
    case .down: (49.0, 6.0, "M18 -30Q38 -42 63 -42")
    case .puzzled: (46.0, -13.0, "M20 -44Q42 -60 64 -44")
    }
    dot(42, -6, 20, 0xFFFFFF)
    dot(x, y, 11.5, Self.eye)
    dot(x + 4, y - 4, 3.8, 0xFFFFFF)
    line(brow, Self.blueDark, 7.5)
  }

  /// Held up to the eye, which looks bigger through it.
  private func lens(_ glance: Double) {
    line("M30 40L12 150", Self.tip, 18)
    dot(46, -8, 56, 0xE8F5F1)
    let eye = at(8 * glance, 7 * glance)
    eye.dot(50, -6, 29, Self.eye)
    eye.dot(61, -17, 9, 0xFFFFFF)
    c.stroke(Path(ellipseIn: CGRect(x: -10, y: -64, width: 112, height: 112)), with: .color(Self.color(Self.tip)), lineWidth: 15)
    line("M8 -20Q14 -42 34 -48", 0xFFFFFF, 7)
  }

  // MARK: Files

  func page(_ x: Double, _ y: Double, _ w: Double, _ h: Double, turn: Double, paper: Int = 0xFFFFFF, lines: Int = 0xC9D2E3, fold: Int = Pen.beak) {
    let f = w * 0.28, r = w * 0.08, p = at(x, y).turned(turn, around: w / 2, h / 2)
    p.fill("M\(r) 0H\(w - f)L\(w) \(f)V\(h - r)Q\(w) \(h) \(w - r) \(h)H\(r)Q0 \(h) 0 \(h - r)V\(r)Q0 0 \(r) 0Z", paper)
    p.fill("M\(w - f) 0V\(f - r)Q\(w - f) \(f) \(w - f + r) \(f)H\(w)Z", fold)
    for i in 0..<3 { p.box(w * 0.18, h * (0.44 + 0.16 * Double(i)), w * (i < 2 ? 0.64 : 0.4), h * 0.065, h * 0.033, lines) }
  }

  enum File { case doc, photo, sea, face, letter, bill, key, code, table }

  /// Lying on the ground. Each one looks different, so they never read as copies of one file.
  func flat(_ x: Double, _ y: Double, turn: Double, _ kind: File) {
    let grey = 0xC2CDD8, hasFold = [.doc, .key, .code].contains(kind)
    at(x, y + 5, 1, 0.5).at(0, 0, turn: turn).box(-44, -56, 88, 112, 6, 0, 0.1)
    let p = at(x, y, 1, 0.5).at(0, 0, turn: turn)
    let shape = hasFold ? Path(svg: "M-44 -50Q-44 -56 -38 -56H22L44 -34V50Q44 56 38 56H-38Q-44 56 -44 50Z") : Path(roundedRect: CGRect(x: -44, y: -56, width: 88, height: 112), cornerRadius: 6)
    p.c.fill(shape, with: .color(.white))
    p.c.stroke(shape, with: .color(Self.color(0xC9D5D2)), lineWidth: 2.5)
    switch kind {
    case .doc: p.line("M-28 -30H6M-28 -10H28M-28 10H28M-28 30H12", grey, 6)
    case .photo:
      p.box(-34, -46, 68, 92, 3, 0xCFDDE2)
      p.dot(14, -22, 9, 0xF3E3BE)
      p.fill("M-34 46V14L-12 -10L8 14L18 4L34 22V46Z", 0x9DB6BE)
    case .sea:
      p.box(-34, -46, 68, 92, 3, 0xE6DCC8)
      p.dot(-8, -16, 13, 0xF6ECD6)
      p.fill("M-34 6H34V46H-34Z", 0x8FA9B4)
      p.fill("M-6 24H22L16 34H0ZM8 20V-2L24 20Z", 0xFFFFFF)
    case .face:
      p.box(-34, -46, 68, 92, 3, 0xD5E0D6)
      p.dot(0, -10, 15, 0xC99F7C)
      p.fill("M-15 -12C-16 -32 16 -32 15 -12C8 -20 -8 -20 -15 -12Z", 0x5B4A42)
      p.fill("M-27 46C-27 16 27 16 27 46Z", 0x8AA79B)
    case .letter:
      p.line("M-28 -36H-4", 0x93A3B0, 8)
      p.line("M-28 -12H28M-28 6H28M-28 24H-2", grey, 6)
      p.line("M6 40Q14 28 20 40Q26 48 32 38", Self.blueDark, 4)
    case .bill:
      p.line("M-28 -36H-10", 0x93A3B0, 8)
      p.line("M-28 -12H6M20 -12H28M-28 6H2M20 6H28M-28 24H8M20 24H28", grey, 6)
    case .key:
      p.c.stroke(Path(ellipseIn: CGRect(x: -14, y: -34, width: 28, height: 28)), with: .color(Self.color(Self.blueDark)), lineWidth: 8)
      p.line("M0 -5V34M0 20H14M0 32H11", Self.blueDark, 8)
    case .code: p.line("M-14 -16L-28 0L-14 16M14 -16L28 0L14 16M5 -24L-5 24", Self.blueDark, 7)
    case .table: p.line("M-30 -34H30M-30 -12H30M-30 10H30M-30 32H30M-10 -34V32M12 -34V32", grey, 5)
    }
    if hasFold { p.fill("M22 -56V-34H44Z", Self.beak) }
  }

  /// The first ones stay longest as the list gets shorter. The last value says whether it lies in front of him.
  private static let spots: [(Double, Double, Double, File, Bool)] = [
    (-262, 408, -24, .photo, true), (-150, 446, 14, .doc, true), (172, 440, -16, .key, true), (-346, 456, 18, .code, true), (20, 456, -8, .sea, true),
    (282, 404, 22, .letter, true), (-186, 364, 34, .bill, false), (128, 372, -34, .code, false), (-296, 352, 8, .doc, false), (232, 354, 10, .face, false), (-388, 384, -30, .table, false),
  ]

  /// Watching over that many files, facing left. There's room for 11, and the number beside him says how many there really are.
  func watching(_ files: Int, shade: Double) {
    let lying = Self.spots.prefix(files).sorted { $0.1 < $1.1 }
    oval(-4, 403, 150, 15, 0, shade)
    for f in lying where !f.4 { flat(f.0, f.1, turn: f.2, f.3) }
    let left = at(0, 0, -1, 1)
    left.legs()
    left.bird(files > 0 ? .down : .puzzled)
    for f in lying where f.4 { flat(f.0, f.1, turn: f.2, f.3) }
  }

  /// Nothing left to watch over, so he has walked off.
  func emptyNest(steps: Int) {
    oval(0, 66, 232, 15, 0, 0.08)
    fill("M-226 -34C-180 -84 180 -84 226 -34C150 -4 -150 -4 -226 -34Z", 0xA87327)
    line("M-226 -34C-180 -84 180 -84 226 -34", 0xD9A653, 16)
    line("M-150 -40q50 14 104 6M-20 -44q60 14 120 2M60 -30q40 2 70 -10", 0x8E5F1E, 7)
    line("M-186 -58l-30 -20M-128 -70l-22 -26M-30 -74l34 -20M62 -72l-26 -20M138 -68l30 -22M184 -56l34 -12", 0xB9812F, 8)
    let f = at(-70, -26, 0.95, turn: -24)
    f.fill("M0 0C-26 -30 -24 -78 6 -112C32 -80 30 -30 0 0Z", Self.blueLight)
    f.line("M-1 22C0 -20 3 -60 6 -96", Self.blue, 6)
    f.line("M2 -28L18 -42M3 -52L19 -66M1 -38L-14 -50", Self.blue, 4)
    fill("M-226 -34C-150 -8 150 -8 226 -34C240 10 180 62 96 66H-96C-180 62 -240 10 -226 -34Z", 0xD9A653)
    for (x, y, w, h) in [(-196, -14, 70, 12), (-104, -8, 84, -8), (4, -10, 76, 10), (104, -14, 74, -10), (-176, 14, 78, 8), (-72, 16, 70, 12), (26, 14, 86, -8), (130, 10, 52, 8), (-138, 40, 74, 8), (-34, 42, 80, -6), (70, 40, 64, 8)] {
      line("M\(x) \(y)q\(w / 2) \(h) \(w) \(h / 3)", 0xB9812F, 7)
    }
    line("M-222 -30l-26 -16M220 -30l28 -14M-206 6l-28 4M208 8l26 6", 0xB9812F, 7)
    for (x, y, turn) in [(290.0, 60.0, 6.0), (352, 92, 2), (418, 62, 4), (480, 94, 2)] { at(x, y, turn: turn).at(0, 0, 1.5, 0.93).line("M-12 0H16M-6 0L12 -13M-6 0L12 13", steps, 7) }
  }

  // MARK: The island

  func fern(_ x: Double, _ y: Double, _ s: Double) { for a in stride(from: -50.0, through: 50, by: 25) { at(x, y, s, turn: a).fill("M0 0Q-15 -62 0 -118Q15 -62 0 0Z", Self.fern) } }
  func palm(_ x: Double, _ y: Double, _ s: Double, _ hex: Int) {
    let p = at(x, y, s)
    p.fill("M-12 0C-10 -90 -2 -170 10 -250H24C20 -170 14 -90 14 0Z", hex)
    for a in [-150.0, -112, -60, -24, 16] { p.at(16, -250, turn: a).fill("M0 0C30 -34 86 -34 118 16C84 -4 40 0 0 0Z", hex) }
  }
  /// A file growing on a stem. All drawn the same, because nothing is known about them until the scan ends.
  func plant(_ x: Double, _ top: Double, _ s: Double, turn: Double) {
    line("M\(x) 306Q\(x + (turn > 0 ? 8 : -8)) \((306 + top) / 2 + 30) \(x) \(top + 60)", Self.stem, 7)
    fill("M\(x) 286q-26 -4 -34 -26q26 0 34 26zM\(x) 270q24 -4 32 -24q-24 0 -32 24z", Self.stem)
    at(x, top, s).page(-34, -10, 68, 86, turn: turn, paper: 0xE4F3EE, lines: 0x9CC4B8, fold: 0xA9D3C7)
  }
}

// MARK: Pictures

/// The dodo with the files that are still only here lying around him.
struct Watching: View {
  @Environment(\.colorScheme) private var look
  let files: Int

  var body: some View {
    let files = files, shade = look == .dark ? 0.28 : 0.1
    Canvas { @Sendable c, space in Pen(c: c).at(space.width * 480 / 820, space.height * 140 / 630, space.width / 820).watching(files, shade: shade) }
      .aspectRatio(820 / 630, contentMode: .fit)
      .accessibilityElement().accessibilityLabel(files > 0 ? "A dodo watching over files on the ground" : "A puzzled dodo").accessibilityAddTraits(.isImage)
  }
}

struct EmptyNest: View {
  @Environment(\.colorScheme) private var look

  var body: some View {
    let steps = look == .dark ? 0x4F6462 : 0xA9BDB7
    Canvas { @Sendable c, space in Pen(c: c).at(space.width * 262 / 780, space.height * 160 / 280, space.width / 780).emptyNest(steps: steps) }
      .aspectRatio(780 / 280, contentMode: .fit)
      .accessibilityElement().accessibilityLabel("An empty nest, and footprints leading away").accessibilityAddTraits(.isImage)
  }
}

/// Beside the start screen: he's holding a file on his island.
struct Island: View {
  var body: some View {
    Canvas { @Sendable c, space in
      let k = space.width / 400, pen = Pen(c: c)
      c.fill(Path(CGRect(origin: .zero, size: space)), with: .color(Pen.color(Pen.leaf)))
      let p = pen.at(0, space.height - 740 * k, k)
      p.palm(330, 604, 1.5, Pen.fern)
      p.box(0, 596, 400, 144, 0, Pen.ground)
      p.fern(40, 600, 1)
      p.fern(352, 600, 1.25)
      let bird = p.at(209, 316, 0.72)
      bird.legs()
      bird.bird(.look)
      bird.page(112, 58, 84, 108, turn: 10)
    }
    .accessibilityElement().accessibilityLabel("A dodo holding one file").accessibilityAddTraits(.isImage)
  }
}

/// While scanning: he walks past files and looks at each one through his glass.
struct Walk: View {
  @Environment(\.accessibilityReduceMotion) private var isStill
  @State private var began = Date()

  var body: some View {
    GeometryReader { g in
      let k = g.size.height / 372, wide = g.size.width, isStill = isStill
      TimelineView(.animation(minimumInterval: 1 / 30, paused: isStill)) { t in
        let s = isStill ? 0 : t.date.timeIntervalSince(began)
        // The strips are wider than the window, so they hang over the edge and don't stretch anything.
        Pen.color(Pen.leaf)
          .overlay(alignment: .topLeading) { Strip(scale: k, isNear: false).frame(width: wide + 1_180 * k).offset(x: -moved(s, 40) * 1_180 * k) }
          .overlay(alignment: .bottom) { Pen.color(Pen.ground).frame(height: 72 * k) }
          .overlay(alignment: .topLeading) { Strip(scale: k, isNear: true).frame(width: wide + 1_180 * k).offset(x: -moved(s, 15) * 1_180 * k) }
          .overlay { Canvas { @Sendable c, space in
            let p = Pen(c: c).at(space.width / 2 - 30 * k, 106 * k, 0.62 * k), step = isStill ? 0.7 : cos(s * 2 * .pi / 1.1), bob = (1 - cos(s * 2 * .pi / 0.55)) / 2
            p.legs(back: 17 * step, front: -17 * step)
            p.at(0, -9 * bob).turned(-1.2 * bob, around: 0, 340).bird(.look, glance: s.truncatingRemainder(dividingBy: 3.2) > 2 ? 1 : 0)
          } }
      }
    }
    .clipped()
    .accessibilityElement().accessibilityLabel("A dodo walking past files, looking at each one through a magnifying glass").accessibilityAddTraits(.isImage)
  }

  /// How far through one round, from 0 to 1.
  private func moved(_ s: Double, _ round: Double) -> Double { s.truncatingRemainder(dividingBy: round) / round }

  /// One row of scenery, repeated until it fills the width. It's drawn once and then only moved.
  private struct Strip: View {
    let scale: Double
    let isNear: Bool

    var body: some View {
      let scale = scale, isNear = isNear
      Canvas { @Sendable c, space in
        for i in 0...Int(space.width / (1_180 * scale)) {
          let p = Pen(c: c).at(Double(i) * 1_180 * scale, 0, scale)
          if isNear {
            for (x, s) in [(60.0, 0.8), (400, 1), (640, 0.7), (980, 0.9)] { p.fern(x, 306, s) }
            for (x, y, s, a) in [(180.0, 84.0, 1.0, -5.0), (292, 128, 0.92, 6), (520, 96, 0.96, 5), (748, 76, 1.04, -4), (858, 134, 0.9, -6), (1_088, 98, 1, 4)] { p.plant(x, y, s, turn: a) }
          } else {
            for (x, s) in [(150.0, 0.9), (620, 1.06), (1_010, 0.82)] { p.palm(x, 300, s, Pen.palm) }
          }
        }
      }
    }
  }
}
