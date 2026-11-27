import SwiftUI
import AppKit

/// The warm orange-tabby palette shared with the phone app (light + dark).
enum Theme {
    private static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { ap in
            ap.bestMatch(from: [.darkAqua, .vibrantDark, .aqua]) == .aqua ? NSColor(hex: light) : NSColor(hex: dark)
        })
    }
    static let bg = dyn(0xF7F1E8, 0x1B1612)
    static let card = dyn(0xFFFFFF, 0x26201B)
    static let ink = dyn(0x3B2A20, 0xF4EDE4)
    static let muted = dyn(0x7A6656, 0xB5A99C)
    static let line = dyn(0xF1EAE1, 0x3A312A)
    static let soft = dyn(0xFDF0E4, 0x3A2A1E)
    static let chip = dyn(0xEDE5DA, 0x3A312A)
    static let empty = dyn(0xF7F3EE, 0x221C17)
    static let emptyInk = dyn(0xA8988A, 0x7E7064)
    static let primary = Color(nsColor: NSColor(hex: 0xC8601F))
    static let ring = dyn(0xF8D9BF, 0x5A3A22)
    static let busy = dyn(0xB39A86, 0x7D6A5C)
    static let busyRing = dyn(0xE7DDD3, 0x4A4038)
    static let ok = Color(nsColor: NSColor(hex: 0x5E8C6A))
    static let okRing = dyn(0xDDEADF, 0x2F4535)
    static let okText = dyn(0x4F6E57, 0x8FBF9B)
    static let err = dyn(0xB3402F, 0xC2513F)
    static let errRing = dyn(0xF2D2CC, 0x5A2C25)
    static let off = dyn(0xD9CFC4, 0x4A4038)
    static let s1 = dyn(0xFBE7D5, 0x4A3020)
    static let s2 = dyn(0xF6C9A2, 0x7A4A26)
    static let s3 = dyn(0xEFA670, 0xB5652A)
    /// Chart marks: validated for lightness band and >= 3:1 contrast on both surfaces.
    static let mark = dyn(0xCF6A12, 0xD6761F)
    static let tagInk = dyn(0x8A4513, 0xF2B98A)

    static func num(_ size: CGFloat, _ weight: Font.Weight = .heavy) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    static let cat: NSImage = NSImage(data: Data(catSVG.utf8)) ?? NSImage()

    private static let catSVG = ##"""
    <svg xmlns="http://www.w3.org/2000/svg" width="104" height="96" viewBox="0 0 104 96">
    <ellipse cx="52" cy="90" rx="40" ry="5" fill="#F1E6D6" opacity=".7"/>
    <path d="M22 86 C18 60 28 44 52 44 C76 44 86 60 82 86 Z" fill="#E8833A"/>
    <path d="M40 86 C40 70 45 62 52 62 C59 62 64 70 64 86 Z" fill="#FBEBD9"/>
    <path d="M82 80 C96 78 98 64 90 58" fill="none" stroke="#E8833A" stroke-width="7" stroke-linecap="round"/>
    <path d="M24 30 L28 8 L42 22 Z" fill="#E8833A"/>
    <path d="M80 30 L76 8 L62 22 Z" fill="#E8833A"/>
    <path d="M29 26 L31 14 L38 21 Z" fill="#F6B28A"/>
    <path d="M75 26 L73 14 L66 21 Z" fill="#F6B28A"/>
    <ellipse cx="52" cy="36" rx="30" ry="25" fill="#E8833A"/>
    <path d="M46 13 L47 22 M52 12 L52 22 M58 13 L57 22" stroke="#C8601F" stroke-width="3" stroke-linecap="round"/>
    <path d="M23 34 L31 35 M24 41 L31 40 M81 34 L73 35 M80 41 L73 40" stroke="#C8601F" stroke-width="2.5" stroke-linecap="round"/>
    <ellipse cx="52" cy="47" rx="13" ry="9" fill="#FBEBD9"/>
    <path d="M40 35 Q43 31 46 35" fill="none" stroke="#3B2A20" stroke-width="2.6" stroke-linecap="round"/>
    <path d="M58 35 Q61 31 64 35" fill="none" stroke="#3B2A20" stroke-width="2.6" stroke-linecap="round"/>
    <path d="M49.5 43 L54.5 43 L52 46 Z" fill="#D46A6A"/>
    <path d="M52 46 Q49 50 46 48 M52 46 Q55 50 58 48" fill="none" stroke="#3B2A20" stroke-width="1.6" stroke-linecap="round"/>
    <path d="M86 88 L98 88 L95 80 L89 80 Z" fill="#C9B8A6"/>
    </svg>
    """##
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// White rounded card on the oat background.
struct CardBox: ViewModifier {
    var radius: CGFloat = 18
    var padding: CGFloat = 14
    func body(content: Content) -> some View {
        content.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.card))
    }
}

extension View {
    func card(radius: CGFloat = 18, padding: CGFloat = 14) -> some View {
        modifier(CardBox(radius: radius, padding: padding))
    }
}

/// Plain pill button: filled background, no system bezel.
struct Pill: ButtonStyle {
    var fill: Color
    var ink: Color
    var height: CGFloat = 30
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .frame(minHeight: height)
            .background(Capsule().fill(fill))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}
