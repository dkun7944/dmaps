import Metal
import UIKit

/// The texture holding every pin and name the map layer draws. Each sprite is drawn once with Core
/// Graphics (so text, emoji and SF Symbols render exactly as in UIKit), packed in rows, and then
/// reused every frame.
///
/// It has a few pages, filled one after the other. When the last one is full, the oldest is cleared
/// and filled again. Nothing on screen is lost to that: while a page is the next to go, every sprite
/// in it that gets used is drawn again into the page being filled (until that's done it's still
/// drawn from where it is), so by the time the old page is cleared, only sprites nobody has asked
/// for in a while are in it. (With one page that started over when full, everything on screen
/// blinked each time: zoomed out, about once a second.)
final class SpriteAtlas {
    struct Entry {
        var uv: SIMD4<Float>   // x, y, w, h in 0…1
        var size: CGSize       // points
        var anchor: CGPoint    // points from the sprite's top-left to the spot that sits on the map
        var page = 0
    }

    let texture: MTLTexture
    let scale: CGFloat
    private let side = 2048
    private static let pages = 4
    private var entries: [String: Entry] = [:]
    /// The page being filled, and how many have been used so far (all of them, after the first round).
    private var page = 0, used = 1
    private var x = 0, y = 0, rowHeight = 0
    /// Drawing a new sprite takes a fraction of a millisecond to a few, on the main thread, inside a
    /// frame. So each frame may spend only so long on new ones; the rest are refused (`starved` says
    /// so) and drawn in the frames that follow, where they fade in anyway.
    private var spent: CFTimeInterval = 0
    private(set) var starved = false
    #if DEBUG
    private var dropped: Set<String> = [], missed = 0
    #endif
    private static let perFrame: CFTimeInterval = 0.004

    init?(device: MTLDevice, scale: CGFloat) {
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = .bgra8Unorm
        d.width = 2048; d.height = 2048
        d.arrayLength = Self.pages
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        texture = t
        self.scale = scale
    }

    /// The page that is cleared next, once every page has been used.
    private var oldest: Int? { used == Self.pages ? (page + 1) % Self.pages : nil }

    /// The page being filled is nearly full: on to the next, before this frame's sprites are looked
    /// up (never in the middle of a frame, whose sprites would be drawn over).
    func beginFrame() {
        if y + rowHeight > side * 9 / 10 {
            page = (page + 1) % Self.pages
            used = min(Self.pages, used + 1)
            #if DEBUG
            // For the hitch log: how many sprites went, and how many of those dropped last time were
            // wanted again before this (each of those blinked).
            let before = entries.count, again = missed
            dropped = Set(entries.filter { $0.value.page == page }.keys)
            missed = 0
            MainActor.assumeIsolated { debugMark("ATLAS page \(page): dropped \(dropped.count) of \(before) sprites; \(again) of the last lot were wanted again") }
            #endif
            entries = entries.filter { $0.value.page != page }
            x = 0; y = 0; rowHeight = 0
        }
        spent = 0
        starved = false
    }

    func reset() {
        entries.removeAll()
        page = 0; used = 1
        x = 0; y = 0; rowHeight = 0
    }

    func has(_ key: String) -> Bool { entries[key] != nil }

    /// The sprite for `key`, drawing it first if it isn't in the atlas yet.
    func sprite(_ key: String, size: CGSize, anchor: CGPoint, draw: (CGContext) -> Void) -> Entry? {
        let had = entries[key]
        #if DEBUG
        if had == nil, dropped.remove(key) != nil { missed += 1 }
        #endif
        // In use, and in the page that goes next: moved to the page being filled, when there's time.
        if let had, had.page != oldest { return had }
        guard spent < Self.perFrame else {
            if had == nil { starved = true }
            return had
        }
        let began = CACurrentMediaTime()
        defer { spent += CACurrentMediaTime() - began }
        let w = Int((size.width * scale).rounded(.up)) + 2, h = Int((size.height * scale).rounded(.up)) + 2
        guard w <= side, h <= side else { return had }
        if x + w > side { x = 0; y += rowHeight; rowHeight = 0 }
        // No room left in this page: the next frame starts a new one.
        guard y + h <= side else {
            if had == nil { starved = true }
            return had
        }

        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * h)
        pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return }
            // UIKit coordinates in points, with a 1px gutter so neighbors never bleed in.
            ctx.translateBy(x: 1, y: CGFloat(h) - 1)
            ctx.scaleBy(x: scale, y: -scale)
            UIGraphicsPushContext(ctx)
            draw(ctx)
            UIGraphicsPopContext()
            texture.replace(region: MTLRegionMake2D(x, y, w, h), mipmapLevel: 0, slice: page, withBytes: buf.baseAddress!,
                            bytesPerRow: bytesPerRow, bytesPerImage: bytesPerRow * h)
        }

        let f = Float(side)
        let e = Entry(uv: SIMD4(Float(x + 1) / f, Float(y + 1) / f, Float(w - 2) / f, Float(h - 2) / f), size: size, anchor: anchor, page: page)
        entries[key] = e
        x += w
        rowHeight = max(rowHeight, h)
        return e
    }
}

// MARK: - The sprites

/// How each kind of mark is drawn. Sizes are in points.
enum Sprites {
    static let chipSize: CGFloat = 24        // our resting pins
    static let balloonHead: CGFloat = 40     // selected
    static let balloonTip: CGFloat = 12
    static let labelFont = UIFont.systemFont(ofSize: 11, weight: .semibold)
    static let labelWidth: CGFloat = 110
    private static let shadowPad: CGFloat = 4

    /// Our pin: top-lit neutral gradient, 2pt ring (white on the light map, deep navy on the dark one).
    /// `closed`: solid still, but in colors most of the way to the map's own, with the emoji faint: it
    /// reads as faded without the map showing through it.
    static func chip(_ atlas: SpriteAtlas, emoji: String, dark: Bool, closed: Bool, warm: Bool = false, star: Bool = false) -> SpriteAtlas.Entry? {
        let warm = warm && closed
        let d = chipSize, pad = shadowPad, side = d + pad * 2
        return atlas.sprite("chip|\(emoji)|\(dark)|\(closed)|\(warm)|\(star)7", size: CGSize(width: side, height: side),
                            anchor: CGPoint(x: side / 2, y: side / 2)) { ctx in
            let outer = CGRect(x: pad, y: pad, width: d, height: d)
            ctx.setShadow(offset: CGSize(width: 0, height: 0.5), blur: 3, color: UIColor(white: 0, alpha: (dark ? 0.45 : 0.3) * (closed ? 0.4 : 1)).cgColor)
            ctx.setFillColor(ring(dark, closed, warm).cgColor)
            if star {
                // A saved place: a star where the circle would be, with the same ring and fill.
                let path = starPath(center: CGPoint(x: side / 2, y: side / 2), radius: 14)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                ctx.saveGState()
                ctx.addPath(path)
                ctx.clip()
                gradient(in: CGRect(x: 0, y: 0, width: side, height: side), colors: neutral(dark, closed, warm), ctx: ctx, circle: false)
                // Half of this line is outside the clip: 2pt of ring is left inside the edge.
                ctx.addPath(path)
                ctx.setStrokeColor(ring(dark, closed, warm).cgColor)
                ctx.setLineWidth(4)
                ctx.strokePath()
                ctx.restoreGState()
            } else {
                ctx.fillEllipse(in: outer)
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                gradient(in: outer.insetBy(dx: 2, dy: 2), colors: neutral(dark, closed, warm), ctx: ctx)
            }
            ctx.setAlpha(closed ? fadedEmoji : 1)
            drawEmoji(emoji, size: star ? 9.5 : 10.5, center: CGPoint(x: side / 2, y: side / 2))
        }
    }

    static func hasBalloon(_ atlas: SpriteAtlas, emoji: String, dark: Bool, closed: Bool, warm: Bool, star: Bool = false) -> Bool { atlas.has("balloon|\(emoji)|\(dark)|\(closed)|\(warm && closed)|\(star)7") }

    /// Selected: Apple's balloon shape in the same neutral gradient and ring, tip on the place.
    static func balloon(_ atlas: SpriteAtlas, emoji: String, dark: Bool, closed: Bool, warm: Bool, star: Bool = false) -> SpriteAtlas.Entry? {
        let warm = warm && closed
        let h = balloonHead, tip = balloonTip, pad: CGFloat = 6
        let size = CGSize(width: h + pad * 2, height: h + tip + pad * 2)
        return atlas.sprite("balloon|\(emoji)|\(dark)|\(closed)|\(warm)|\(star)7", size: size, anchor: CGPoint(x: size.width / 2, y: pad + h + tip)) { ctx in
            ctx.translateBy(x: pad, y: pad)
            let path = balloonPath(head: h, tip: tip)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: UIColor(white: 0, alpha: closed ? 0.15 : 0.35).cgColor)
            ctx.addPath(path)
            ctx.setFillColor(ring(dark, closed, warm).cgColor)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            gradient(in: CGRect(x: 0, y: 0, width: h, height: h + tip), colors: neutral(dark, closed, warm), ctx: ctx, circle: false)
            ctx.restoreGState()
            ctx.addPath(path)
            ctx.setStrokeColor(ring(dark, closed, warm).cgColor)
            ctx.setLineWidth(2)
            ctx.strokePath()
            ctx.setAlpha(closed ? fadedEmoji : 1)
            drawEmoji(emoji, size: 18, center: CGPoint(x: h / 2, y: h / 2))
            ctx.setAlpha(1)
            if star { drawStar(ctx, corner: CGPoint(x: h / 2, y: h / 2), of: h / 2, radius: 5.2, dark: dark, closed: closed, warm: warm) }
        }
    }

    // MARK: Where the user is

    static let meDot: CGFloat = 22
    static let meReach: CGFloat = 60
    static let meHalo: CGFloat = 120
    private static let meBlue = UIColor(red: 0.04, green: 0.52, blue: 1, alpha: 1)

    /// Apple's: a blue dot in a white ring.
    static func me(_ atlas: SpriteAtlas) -> SpriteAtlas.Entry? {
        let d = meDot, pad: CGFloat = 5, side = d + pad * 2
        return atlas.sprite("me", size: CGSize(width: side, height: side), anchor: CGPoint(x: side / 2, y: side / 2)) { ctx in
            let outer = CGRect(x: pad, y: pad, width: d, height: d)
            ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 4, color: UIColor(white: 0, alpha: 0.35).cgColor)
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: outer)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setFillColor(meBlue.cgColor)
            ctx.fillEllipse(in: outer.insetBy(dx: 3.5, dy: 3.5))
        }
    }

    /// The way the phone points: a beam of light from the dot, drawn pointing up and 30° to each
    /// side, fading out with distance. The layer turns it, and widens it when the compass is unsure.
    static func meBeam(_ atlas: SpriteAtlas) -> SpriteAtlas.Entry? {
        let r = meReach, half = r * sin(.pi / 6) + 1
        return atlas.sprite("me-beam", size: CGSize(width: half * 2, height: r), anchor: CGPoint(x: half, y: r)) { ctx in
            let apex = CGPoint(x: half, y: r)
            ctx.move(to: apex)
            ctx.addArc(center: apex, radius: r, startAngle: -.pi / 2 - .pi / 6, endAngle: -.pi / 2 + .pi / 6, clockwise: false)
            ctx.closePath()
            ctx.clip()
            let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                               colors: [meBlue.withAlphaComponent(0.85).cgColor, meBlue.withAlphaComponent(0.4).cgColor, meBlue.withAlphaComponent(0).cgColor] as CFArray,
                               locations: [0, 0.45, 1])!
            ctx.drawRadialGradient(g, startCenter: apex, startRadius: meDot / 2 - 2, endCenter: apex, endRadius: r, options: [.drawsBeforeStartLocation])
        }
    }

    /// How sure the position is: a faint blue disc, which the layer sizes to the uncertainty.
    static func meHalo(_ atlas: SpriteAtlas) -> SpriteAtlas.Entry? {
        let d = meHalo
        return atlas.sprite("me-halo", size: CGSize(width: d, height: d), anchor: CGPoint(x: d / 2, y: d / 2)) { ctx in
            let box = CGRect(x: 0.5, y: 0.5, width: d - 1, height: d - 1)
            ctx.setFillColor(meBlue.withAlphaComponent(0.13).cgColor)
            ctx.fillEllipse(in: box)
            ctx.setStrokeColor(meBlue.withAlphaComponent(0.3).cgColor)
            ctx.setLineWidth(0.5)
            ctx.strokeEllipse(in: box)
        }
    }

    /// Where a name's lines break: one line if it's short, otherwise the narrowest width that still fits
    /// in two lines (so the two come out about even, as Apple's do), and three only if two can't hold
    /// it. Never cut short with "…".
    static func labelLayout(_ text: String) -> CGSize {
        if let s = layouts[text] { return s }
        let attrs: [NSAttributedString.Key: Any] = [.font: labelFont]
        func measure(_ w: CGFloat) -> CGSize {
            let r = (text as NSString).boundingRect(with: CGSize(width: w, height: 200), options: [.usesLineFragmentOrigin],
                                                    attributes: attrs, context: nil)
            return CGSize(width: ceil(r.width), height: ceil(r.height))
        }
        let line = labelFont.lineHeight
        let single = measure(1000)
        var result = single
        if single.width > oneLineMax {
            func lines(_ s: CGSize) -> Int { Int((s.height / line).rounded()) }
            // Never narrower than the longest word: that would break the word itself across lines.
            let word = text.split(separator: " ").map { ceil((String($0) as NSString).size(withAttributes: attrs).width) }.max() ?? 0
            for maxLines in [2, 3] {
                var lo = max(single.width / CGFloat(maxLines), min(word, maxWidth) - 1), hi = maxWidth
                guard lines(measure(hi)) <= maxLines else { continue }
                while hi - lo > 2 {
                    let mid = (lo + hi) / 2
                    if lines(measure(mid)) <= maxLines { hi = mid } else { lo = mid }
                }
                result = measure(hi)
                break
            }
            if result == single { result = measure(maxWidth) }   // very long: wrap at the widest
        }
        layouts[text] = result
        return result
    }
    nonisolated(unsafe) private static var layouts: [String: CGSize] = [:]
    private static let oneLineMax: CGFloat = 96
    private static let maxWidth: CGFloat = 150
    static let halo: CGFloat = 1.5

    /// The map's own ground color, which Apple uses for the halo behind its labels.
    static func haloColor(_ dark: Bool) -> UIColor {
        dark ? UIColor(red: 0.12, green: 0.15, blue: 0.22, alpha: 1) : UIColor(red: 0.95, green: 0.94, blue: 0.91, alpha: 1)
    }

    /// A map label: semibold 11pt, wrapped as above, with a halo in the map's ground color.
    static func label(_ atlas: SpriteAtlas, text: String, color: UIColor, colorKey: String, dark: Bool,
                      align: NSTextAlignment) -> SpriteAtlas.Entry? {
        let text_ = labelLayout(text)
        let halo = Self.halo
        let size = CGSize(width: text_.width + halo * 2 + 1, height: text_.height + halo * 2)
        return atlas.sprite("label|\(text)|\(colorKey)|\(dark)|\(align.rawValue)", size: size, anchor: .zero) { _ in
            let para = NSMutableParagraphStyle()
            para.alignment = align
            para.lineBreakMode = .byWordWrapping
            let box = CGRect(x: halo, y: halo, width: text_.width + 1, height: text_.height + 1)
            var attrs: [NSAttributedString.Key: Any] = [.font: labelFont, .paragraphStyle: para, .foregroundColor: haloColor(dark)]
            // A soft halo: the text stamped around a small circle in the map's color, then the text.
            for i in 0..<12 {
                let a = CGFloat(i) / 12 * .pi * 2
                (text as NSString).draw(with: box.offsetBy(dx: cos(a) * halo, dy: sin(a) * halo),
                                        options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
            }
            attrs[.foregroundColor] = color
            (text as NSString).draw(with: box, options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
        }
    }

    // MARK: Pieces

    /// How far a closed place's colors go toward the map's, and how faint its emoji is.
    private static let faded: CGFloat = 0.55
    private static let fadedEmoji: CGFloat = 0.45

    /// The map's ground as it looks on screen, measured: the blue-gray of the plain map, or the
    /// olive of the Saved one (`warm`).
    private static func ground(_ dark: Bool, _ warm: Bool) -> UIColor {
        guard dark else { return haloColor(false) }
        return warm ? UIColor(red: 0.20, green: 0.23, blue: 0.20, alpha: 1) : UIColor(red: 0.17, green: 0.21, blue: 0.30, alpha: 1)
    }

    private static func toMap(_ c: UIColor, _ dark: Bool, _ warm: Bool) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        var mr: CGFloat = 0, mg: CGFloat = 0, mb: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        ground(dark, warm).getRed(&mr, green: &mg, blue: &mb, alpha: &a)
        return UIColor(red: r + (mr - r) * faded, green: g + (mg - g) * faded, blue: b + (mb - b) * faded, alpha: 1)
    }

    private static func ring(_ dark: Bool, _ closed: Bool = false, _ warm: Bool = false) -> UIColor {
        let c = dark ? UIColor(red: 0.075, green: 0.10, blue: 0.175, alpha: 1) : .white
        return closed ? toMap(c, dark, warm) : c
    }

    private static func neutral(_ dark: Bool, _ closed: Bool = false, _ warm: Bool = false) -> [UIColor] {
        let c = dark ? [UIColor(red: 0.235, green: 0.275, blue: 0.37, alpha: 1), UIColor(red: 0.095, green: 0.115, blue: 0.175, alpha: 1)]
                     : [.white, UIColor(red: 0.90, green: 0.90, blue: 0.92, alpha: 1)]
        return closed ? c.map { toMap($0, dark, warm) } : c
    }

    /// A top-to-bottom gradient, clipped to a circle unless the caller has already clipped.
    private static func gradient(in r: CGRect, colors: [UIColor], ctx: CGContext, circle: Bool = true) {
        ctx.saveGState()
        if circle { ctx.addEllipse(in: r); ctx.clip() }
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(\.cgColor) as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
        ctx.restoreGState()
    }

    /// Draws the emoji with its visible pixels centered on `center` (see EmojiFont.inkOffset).
    /// A plump seven-pointed star, point up, corners rounded: room for an emoji in the middle.
    private static func starPath(center c: CGPoint, radius: CGFloat, points n: Int = 7) -> CGPath {
        let pts: [CGPoint] = (0..<n * 2).map { i in
            let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / CGFloat(n), r = i % 2 == 0 ? radius : radius * 0.74
            return CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
        }
        let p = CGMutablePath()
        let mid = { (a: CGPoint, b: CGPoint) in CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        p.move(to: mid(pts[n * 2 - 1], pts[0]))
        for i in 0..<n * 2 {
            p.addArc(tangent1End: pts[i], tangent2End: mid(pts[i], pts[(i + 1) % (n * 2)]), radius: i % 2 == 0 ? 1.8 : 1.2)
        }
        p.closeSubpath()
        return p
    }

    /// A saved place's mark: a small star on the pin's top right edge, in the pin's own colors:
    /// its fill, and a border of its ring (2pt).
    private static func drawStar(_ ctx: CGContext, corner c: CGPoint, of r: CGFloat, radius: CGFloat, dark: Bool, closed: Bool, warm: Bool) {
        let at = CGPoint(x: c.x + r * 0.707, y: c.y - r * 0.707)
        let path = CGMutablePath()
        for i in 0..<10 {
            let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / 5, rr = i % 2 == 0 ? radius : radius * 0.48
            let p = CGPoint(x: at.x + cos(a) * rr, y: at.y + sin(a) * rr)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.setStrokeColor(ring(dark, closed, warm).cgColor)
        ctx.setLineWidth(4 + 1.2)   // 2pt of border beyond the star's own rounded edge
        ctx.strokePath()
        // Filled like the pin itself (its upper, lighter end: the star sits up there).
        let fill = neutral(dark, closed, warm)[0].cgColor
        ctx.addPath(path)
        ctx.setFillColor(fill)
        ctx.fillPath()
        // Corners a little rounded.
        ctx.addPath(path)
        ctx.setStrokeColor(fill)
        ctx.setLineWidth(1.2)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawEmoji(_ emoji: String, size: CGFloat, center: CGPoint) {
        let s = NSAttributedString(string: emoji, attributes: [.font: EmojiFont.of(size: size)])
        let b = s.size()
        let o = EmojiFont.inkOffset(emoji, size: size)
        s.draw(at: CGPoint(x: center.x - b.width / 2 - o.x, y: center.y - b.height / 2 - o.y))
    }

    private static func balloonPath(head h: CGFloat, tip: CGFloat) -> CGPath {
        let r = h / 2
        let p = CGMutablePath()
        let spread: CGFloat = .pi / 4.2
        p.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .pi / 2 + spread, endAngle: .pi / 2 - spread, clockwise: false)
        p.addQuadCurve(to: CGPoint(x: r, y: h + tip), control: CGPoint(x: r + 3, y: h + tip * 0.45))
        p.addQuadCurve(to: CGPoint(x: r - r * sin(spread), y: r + r * cos(spread)), control: CGPoint(x: r - 3, y: h + tip * 0.45))
        p.closeSubpath()
        return p
    }
}

extension UIColor {
    func shaded(_ brightness: CGFloat, saturation sat: CGFloat = 1) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        return UIColor(hue: h, saturation: min(1, s * sat), brightness: min(1, v * brightness), alpha: a)
    }
}

