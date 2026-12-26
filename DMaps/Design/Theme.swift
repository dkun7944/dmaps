import UIKit

/// DMaps's design system. Every color, type style, spacing value and radius in the app comes from here.
///
/// Principles:
/// - Calm: low-contrast surfaces, one accent color, no avatars or decorative chrome.
/// - Hierarchy through weight and tone, not size jumps: primary text is for what you act on,
///   secondary for context, tertiary for metadata.
/// - Unread is the only "loud" state, shown with weight + a small accent dot.
enum Theme {

    // MARK: Color

    enum Color {
        /// Page background.
        static let background = dynamic(light: 0xFFFFFF, dark: 0x17181B)
        /// Sidebar / recessed areas.
        static let sidebar = dynamic(light: 0xF4F4F6, dark: 0x111214)
        /// Cards and grouped rows that sit on `background`.
        static let surface = dynamic(light: 0xF6F6F8, dark: 0x1F2024)
        /// Popovers, sheets, controls on top of surfaces.
        static let elevated = dynamic(light: 0xFFFFFF, dark: 0x27282D)
        /// Very light lift behind unread rows: 5% white in dark mode (3% black in light, where white
        /// would be invisible).
        static let unreadFill = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.05) : UIColor(white: 0, alpha: 0.03) }
        /// Selected row fill.
        /// A faint wash over whatever is behind: the ground of the place page's buttons and tables.
        static let wash = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.07) : UIColor(white: 0, alpha: 0.045) }
        static let selection = dynamic(light: 0xE9EAEE, dark: 0x2B2C31)

        static let textPrimary = dynamic(light: 0x18191C, dark: 0xEDEDEF)
        static let textSecondary = dynamic(light: 0x5E6068, dark: 0xA2A3AA)
        static let textTertiary = dynamic(light: 0x9A9CA3, dark: 0x6B6C73)

        static let separator = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.07) : UIColor(white: 0, alpha: 0.07) }

        /// The single accent: actions, unread dot, selection tint.
        static let accent = dynamic(light: 0x2F6FEB, dark: 0x4C8DFF)
        static let accentSoft = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(hex: 0x4C8DFF, alpha: 0.16) : UIColor(hex: 0x2F6FEB, alpha: 0.10) }

        /// "Sending": a reply on its way, where "Draft" was.
        static let sending = dynamic(light: 0x4A9BF5, dark: 0x7EB4FF)
        static let destructive = dynamic(light: 0xD93A3A, dark: 0xF06464)
        static let success = dynamic(light: 0x23A15A, dark: 0x4CCB7F)

        /// Search highlight (Bear-style, but softer).
        static let highlight = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(hex: 0xF2C14E, alpha: 0.30) : UIColor(hex: 0xF2C14E, alpha: 0.45) }

        /// Muted palette used for user labels. Gmail colors are mapped onto the nearest of these
        /// so labels never shout.
        /// The fill of the boxes and round buttons on a page: the look of the bar's buttons (a shade
        /// off the sheet, inside a hairline), without a live blur behind every one of them.
        static let panel = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0, alpha: 0.14) : UIColor(white: 1, alpha: 0.55) }
        static let panelBorder = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : UIColor(white: 0, alpha: 0.08) }
        /// The one yellow for stars: ratings, a saved place, the saved-places button.
        static let star = UIColor.systemYellow
        static let labelPalette: [UIColor] = [
            dynamic(light: 0x3A7BD5, dark: 0x6FA3EE), // blue
            dynamic(light: 0x2E9C6A, dark: 0x5CC392), // green
            dynamic(light: 0xC0832B, dark: 0xE2AE5F), // amber
            dynamic(light: 0xC2534B, dark: 0xE7827B), // red
            dynamic(light: 0x8A5CC7, dark: 0xB291E6), // purple
            dynamic(light: 0x2B98A8, dark: 0x5CC2D0), // teal
            dynamic(light: 0xC1578E, dark: 0xE587B8), // pink
            dynamic(light: 0x737781, dark: 0x9C9FA8), // gray
        ]

        static func dynamic(light: UInt32, dark: UInt32) -> UIColor {
            UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) }
        }
    }

    // MARK: Type

    /// Four sizes, two weights. Regular for reading, semibold for emphasis (unread, headers, buttons).
    ///
    ///   title      22    semibold   thread subject, sign-in headline
    ///   body       16    regular    names, message text   · bodyStrong: unread names, nav titles, buttons
    ///   secondary  13    regular    subjects, previews, fields, dates, counts, addresses
    ///                               · secondaryStrong: unread subjects, section headers, badges
    ///   tag        11    semibold   label pills
    enum Font {
        static let title = scaled(.title2, size: 22, weight: .semibold)
        static let body = scaled(.body, size: 16, weight: .regular)
        static let bodyStrong = scaled(.body, size: 16, weight: .semibold)
        static let secondary = scaled(.subheadline, size: 13, weight: .regular)
        static let secondaryStrong = scaled(.subheadline, size: 13, weight: .semibold)
        static let tag = scaled(.caption2, size: 11, weight: .semibold)
        /// Secondary with tabular digits, so times and counts don't jiggle.
        static let secondaryDigits = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedDigitSystemFont(ofSize: 13, weight: .regular))
        /// Body with tabular digits (the hours' table).
        static let bodyDigits = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedDigitSystemFont(ofSize: 16, weight: .regular))
        static let bodyDigitsStrong = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedDigitSystemFont(ofSize: 16, weight: .semibold))
        static let secondaryDigitsStrong = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold))

        private static func scaled(_ style: UIFont.TextStyle, size: CGFloat, weight: UIFont.Weight) -> UIFont {
            UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight))
        }
    }

    // MARK: Layout

    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 28
        static let xxxl: CGFloat = 40
        /// Horizontal page margin.
        static let gutter: CGFloat = 20
    }

    enum Size {
        /// Height of every pill/capsule control: nav buttons, search fields, Reply, action capsules,
        /// the compose button and toasts. Matches the system nav-bar buttons so everything lines up.
        static let control: CGFloat = 44
        /// Contact circles, everywhere (lists, thread headers).
        static let avatar: CGFloat = 40
    }

    enum Radius {
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 18
        static let xl: CGFloat = 26
    }

    enum Motion {
        static let quick: TimeInterval = 0.18
        static let standard: TimeInterval = 0.32
        static let spring = UISpringTimingParameters(dampingRatio: 0.86, initialVelocity: .zero)
    }

    static func symbol(_ name: String, size: CGFloat = 17, weight: UIImage.SymbolWeight = .regular) -> UIImage? {
        // Stars are all the one drawn here (the map pins' star), not the system's.
        if name.hasPrefix("star") {
            let heavy = [.semibold, .bold, .heavy, .black].contains(weight)
            return star(size: size * 1.42, filled: name.hasSuffix(".fill"), slashed: name.contains(".slash"), line: size * (heavy ? 0.115 : 0.095))
        }
        return UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    /// The app's star, the shape on a saved place's pin: five points, the inner corners at 0.48 of
    /// the way out, every corner a little rounded. A template image `size` square.
    static func star(size: CGFloat, filled: Bool, slashed: Bool = false, line: CGFloat? = nil) -> UIImage {
        let w = line ?? size * 0.08
        // Filled: the shape plus a thin stroke of the same ink, which is what rounds its corners.
        let edge = filled ? size * 0.11 : w
        let radius = size / 2 - edge / 2 - 0.25
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { r in
            let ctx = r.cgContext
            // (A five-pointed star's box is taller above its middle than below: set down a little.)
            let mid = CGPoint(x: size / 2, y: size / 2 + radius * 0.05)
            let path = CGMutablePath()
            for i in 0..<10 {
                let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / 5, rr = i % 2 == 0 ? radius : radius * 0.48
                let p = CGPoint(x: mid.x + cos(a) * rr, y: mid.y + sin(a) * rr)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            path.closeSubpath()
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.setLineWidth(edge)
            UIColor.black.set()
            ctx.addPath(path)
            ctx.drawPath(using: filled ? .fillStroke : .stroke)
            if slashed {
                let a = CGPoint(x: size * 0.14, y: size * 0.14), b = CGPoint(x: size * 0.86, y: size * 0.86)
                ctx.setBlendMode(.clear)
                ctx.setLineWidth(w * 3)
                ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
                ctx.setBlendMode(.normal)
                ctx.setLineWidth(w)
                ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
            }
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    /// Stars set in a line of text (a rating): `filled` of them solid, then `empty` in outline.
    static func stars(_ filled: Int, empty: Int = 0, font: UIFont, color: UIColor) -> NSAttributedString {
        let side = (font.capHeight * 1.32).rounded()
        let out = NSMutableAttributedString()
        for i in 0..<(filled + empty) {
            let a = NSTextAttachment()
            a.image = star(size: side, filled: i < filled).withTintColor(color, renderingMode: .alwaysOriginal)
            a.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
            out.append(NSAttributedString(attachment: a))
            if i < filled + empty - 1 { out.append(NSAttributedString(string: "\u{200A}", attributes: [.font: font])) }
        }
        out.addAttribute(.font, value: font, range: NSRange(location: 0, length: out.length))
        return out
    }
}

extension UIColor {
    /// `self` (translucent) flattened onto `base`, resolved per light/dark — keeps rows opaque so the
    /// swipe-action and list animations don't show through.
    func composited(over base: UIColor) -> UIColor {
        UIColor { traits in
            let top = self.resolvedColor(with: traits), bottom = base.resolvedColor(with: traits)
            var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
            var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
            top.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
            bottom.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
            return UIColor(red: r1 * a1 + r2 * (1 - a1), green: g1 * a1 + g2 * (1 - a1), blue: b1 * a1 + b2 * (1 - a1), alpha: 1)
        }
    }

    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }

    convenience init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }

    var hsb: (h: CGFloat, s: CGFloat, b: CGFloat) {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (h, s, b)
    }
}

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func select() { UISelectionFeedbackGenerator().selectionChanged() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

/// A box in the page's panel style: the fill and a hairline border, which follows light and dark.
class PanelView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Theme.Color.panel
        layer.cornerRadius = Theme.Radius.m
        layer.cornerCurve = .continuous
        layer.borderWidth = 1 / UIScreen.main.scale
        border()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: PanelView, _) in self.border() }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func border() { layer.borderColor = Theme.Color.panelBorder.resolvedColor(with: traitCollection).cgColor }
}
