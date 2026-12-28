import SwiftUI

// What each colour means:
// Orange is the main button, and things that are only on this Mac. Slate is "can't tell". Green is only for a copy that was seen.
nonisolated extension Color {
  static let ink = Color(light: 0x16282B, dark: 0xEEF4F2)
  static let soft = Color(light: 0x55666A, dark: 0xA3B4B3)
  static let edge = Color(light: 0xDCE4E2, dark: 0x2E3D3D)
  static let panel = Color(light: 0xFFFFFF, dark: 0x152021)
  static let card = Color(light: 0xF3F6F5, dark: 0x1B2526)
  static let hero = Color(light: 0xE9EFED, dark: 0x1E2B2C)
  static let box = Color(light: 0xE9EFED, dark: 0x243434)
  /// The selected row, where the keyboard is and where it isn't.
  static let picked = Color(light: 0xDCE6E3, dark: 0x2C3C3C)
  static let pickedAway = Color(light: 0xE8EDEC, dark: 0x263233)
  static let button = Color(light: 0xFFFFFF, dark: 0x2B3C3C)
  static let buttonEdge = Color(light: 0xCBD6D3, dark: 0x3E5150)

  static let main = Color(light: 0xF4A93B, dark: 0xF4A93B)
  /// Text on the main button.
  static let onMain = Color(light: 0x16282B, dark: 0x16282B)
  /// Only on this Mac. The first is for symbols, the second is dark enough for text.
  static let only = Color(light: 0xC46C0A, dark: 0xF4A93B)
  static let onlyText = Color(light: 0x9A5200, dark: 0xFFC46B)
  static let slate = Color(light: 0x4F6B80, dark: 0x9DB8CB)
  static let copied = Color(light: 0x147060, dark: 0x5CC5AE)

  private init(light: Int, dark: Int) {
    // macOS 15 asks for the colour on any thread, so this can't be tied to the main one.
    self.init(nsColor: NSColor(name: nil) { @Sendable in
      let c = $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(srgbRed: Double(c >> 16 & 255) / 255, green: Double(c >> 8 & 255) / 255, blue: Double(c & 255) / 255, alpha: 1)
    })
  }
}

extension Font {
  static func title(_ size: CGFloat) -> Font { .system(size: size, weight: .black, design: .rounded) }
}

/// Every button on the app's own screens. Only one on a screen is the main one.
struct Pill: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.colorSchemeContrast) private var contrast
  /// For a button and a menu that touch.
  enum Side { case both, left, right }
  var isMain = false
  var isBig = false
  var side = Side.both

  func makeBody(configuration c: Configuration) -> some View {
    let l = side == .right ? 0.0 : 9, r = side == .left ? 0.0 : 9
    let shape = UnevenRoundedRectangle(topLeadingRadius: l, bottomLeadingRadius: l, bottomTrailingRadius: r, topTrailingRadius: r)
    c.label
      .font(.system(size: isBig ? 14 : 13, weight: isMain ? .bold : .medium)).lineLimit(1)
      .foregroundStyle(isMain ? Color.onMain : .ink)
      .padding(.leading, side == .right ? 9 : isBig ? 18 : 13).padding(.trailing, side == .both ? (isBig ? 18 : 13) : 10).frame(height: isBig ? 36 : 30)
      .background(isMain ? Color.main : .button, in: shape)
      .overlay { if !isMain { shape.strokeBorder(contrast == .increased ? Color.soft : .buttonEdge) } }
      .overlay { if c.isPressed { shape.fill(.black.opacity(0.12)) } }
      .opacity(isEnabled ? 1 : 0.45).contentShape(shape)
  }
}

extension ButtonStyle where Self == Pill {
  static var pill: Pill { Pill() }
  static func pill(main: Bool = false, big: Bool = false, side: Pill.Side = .both) -> Pill { Pill(isMain: main, isBig: big, side: side) }
}

/// One page is only here, a page with a question mark couldn't be checked, and two pages have a copy.
struct PageMark: View {
  enum Kind { case only, unsure, copied, copiedAway }
  let kind: Kind
  var size: CGFloat = 22

  private var color: Color {
    switch kind { case .only: .only; case .unsure, .copiedAway: .slate; case .copied: .copied }
  }

  var body: some View {
    let isPair = kind == .copied || kind == .copiedAway, wide = isPair ? 21.0 : 16, color = color, kind = kind
    Canvas { @Sendable c, space in
      c.scaleBy(x: space.height / 23, y: space.height / 23)
      func page(_ x: Double, _ y: Double, _ fill: Color) {
        let p = Path(svg: "M\(x + 2.5) \(y + 1)H\(x + 10)L\(x + 15) \(y + 6)V\(y + 17.5)Q\(x + 15) \(y + 19) \(x + 13.5) \(y + 19)H\(x + 2.5)Q\(x + 1) \(y + 19) \(x + 1) \(y + 17.5)V\(y + 2.5)Q\(x + 1) \(y + 1) \(x + 2.5) \(y + 1)Z")
        c.fill(p, with: .color(fill))
        c.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
      }
      func mark(_ d: String, _ ink: Color) { c.stroke(Path(svg: d), with: .color(ink), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)) }
      switch kind {
      case .only: page(0, 1, color); mark("M4.4 11H11.6M4.4 14.8H9", .panel)
      case .unsure: page(0, 1, .panel); mark("M5.9 9.6C5.9 6.8 10.1 6.8 10.1 9.6C10.1 11 8 11.3 8 13.1M8 16V16.05", color)
      case .copied, .copiedAway: page(0, 0, .panel); page(5, 3, color); mark("M9.6 14.4L12 16.7L16 11.8", .panel)
      }
    }
    .frame(width: size * wide / 23, height: size).accessibilityHidden(true)
  }
}

/// How much is dealt with. Grey, because it includes what the person marked as done, so it mustn't look like proof.
struct Meter: View {
  let done: Int
  let total: Int

  var body: some View {
    Capsule().fill(Color.edge).frame(height: 5)
      .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(Color.soft).frame(width: g.size.width * Double(done) / Double(max(1, total))) } }
      .accessibilityHidden(true)  // The number beside it says the same.
  }
}
