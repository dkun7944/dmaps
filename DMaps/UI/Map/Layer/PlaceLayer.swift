import MapKit
import MetalKit
import UIKit

/// Draws every place on the map, ours and Apple's, in one Metal view laid over MKMapView (whose own
/// places are switched off). Each frame it projects the places to the screen, then lays them out in
/// priority order so nothing overlaps: a place that would cover one already placed is hidden, and a
/// name tries the right, the left, then below its place before it's dropped. Places fade in and out
/// as they're placed or hidden, and the selected one grows into a balloon.
///
/// The map can't rotate or tilt (see MapViewController), so projection is a straight scale of the
/// map's visible rectangle.
@MainActor
final class PlaceLayer: MTKView, MTKViewDelegate {
    enum Mark: Equatable {
        case ours(Place)
        case apple(ApplePOI)
    }

    struct Item {
        let key: String
        let mark: Mark
        let coordinate: CLLocationCoordinate2D
        let priority: Int
        let name: String
        /// No longer on the map (data changed): drawn only to fade out where it was.
        var leaving = false
    }
    /// Hysteresis between frames, so adjacent zoom levels don't flip places in and out: what showed last
    /// frame keeps a little slack to stay; something new needs clear room to appear. Names keep their side.
    private var shownIcons: Set<String> = []
    private var shownLabels: [String: NSTextAlignment] = [:]
    private static let stay: CGFloat = 3     // shown: may overlap neighbours by this much before it gives way
    private static let enter: CGFloat = 3    // new: needs this much clear space beyond the usual
    /// Where each place's name last sat, relative to its point, so a leaving place's name fades in place.
    private var lastLabel: [String: (offset: CGPoint, align: NSTextAlignment, color: UIColor, colorKey: String)] = [:]

    weak var map: MKMapView?
    /// Tells when the map draws a frame and which camera that frame shows (see MapFrameSync).
    let frameSync: MapFrameSync
    /// Called when a place is tapped (nil: empty map).
    var onTap: ((Mark?) -> Void)?

    /// Our places (search results or saved).
    private var ours: [Place] = []
    private var oursAreResults = false
    private var apple: [ApplePOI] = []
    /// A selected place that isn't among `ours` (opened from Apple's places or a list row).
    private var extra: Place?
    private(set) var selectedKey: String?
    private var items: [Item] = []
    private var itemsDirty = true

    // Per-frame state
    private var alphas: [String: Float] = [:]          // fading, for marks and ("L" + key) names
    private var selectStart: CFTimeInterval = 0
    private var lastFrame: CFTimeInterval = 0
    private var placed: [(key: String, mark: Mark, hit: CGRect)] = []

    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var atlas: SpriteAtlas?

    init(map: MKMapView) {
        self.map = map
        frameSync = MapFrameSync(map: map)
        let device = MTLCreateSystemDefaultDevice()
        super.init(frame: .zero, device: device)
        isOpaque = false
        layer.isOpaque = false
        backgroundColor = .clear
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        isUserInteractionEnabled = false
        // Glued to the map, frame for frame (see MapFrameSync for the two facts this rests on).
        // The view never draws on a clock of its own. It is only ever marked as needing display: Core
        // Animation then calls `draw` once, while committing the main thread's transaction, which is
        // after the map has drawn its frame in the same pass; and the frame is presented with that
        // transaction, like the map's. So the two reach the screen together. Each frame is drawn with
        // the camera the map's frame shows, which on a device is not the one MKMapView reports.
        // (Drawing straight from MapKit's region callback or from a display link put a second frame
        // into some transactions, and Core Animation then dropped frames.)
        enableSetNeedsDisplay = true
        isPaused = true
        (layer as? CAMetalLayer)?.presentsWithTransaction = true
        delegate = self
        frameSync.onFrame = { [weak self] in self?.mapDrewFrame() }
        guard let device else { return }
        queue = device.makeCommandQueue()
        atlas = SpriteAtlas(device: device, scale: UIScreen.main.scale)
        if let lib = device.makeDefaultLibrary() {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "placeLayerVertex")
            d.fragmentFunction = lib.makeFunction(name: "placeLayerFragment")
            let c = d.colorAttachments[0]!
            c.pixelFormat = colorPixelFormat
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try? device.makeRenderPipelineState(descriptor: d)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: PlaceLayer, _) in self.atlas?.reset(); self.redraw() }
    }

    required init(coder: NSCoder) { fatalError() }

    /// A name reduced for matching: lowercase letters and digits only, without a leading "the".
    static func nameKey(_ name: String) -> String {
        var n = name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        if n.hasPrefix("the ") { n.removeFirst(4) }
        let k = String(n.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
        return k.isEmpty ? name : k
    }

    /// Size of a crowded-out pin of ours, relative to the full pin.
    static let miniScale: CGFloat = 0.5
    /// Clear space every name keeps around it (half that above and below), so names don't pack tight.
    static let labelGap: CGFloat = 5

    /// See-through in probe runs (DMAPS_PROBE=1), so MapKit's reference dots show under our pins.
    private static let probeAlpha: Float = ProcessInfo.processInfo.environment["DMAPS_PROBE"] == "1" ? 0.35 : 1

    // MARK: Data

    func setOurs(_ places: [Place], results: Bool) {
        ours = places
        oursAreResults = results
        itemsDirty = true
        redraw()
    }

    func setApple(_ pois: [ApplePOI]) {
        apple = pois
        itemsDirty = true
        redraw()
    }

    /// Selects one of our places (or `nil` for none). A place not on the map yet is added for as long
    /// as it's selected.
    func select(_ place: Place?) {
        let key = place.map { "g:" + $0.id }
        guard key != selectedKey else { return }
        selectedKey = key
        extra = place.flatMap { p in ours.contains { $0.id == p.id } ? nil : p }
        selectStart = CACurrentMediaTime()
        itemsDirty = true
        redraw()
    }

    var shownPlaces: [Place] { ours }

    /// Emoji a place was already shown with as one of Apple's places, by Google place id: opening it
    /// (found again on Google) keeps the same emoji instead of switching to Google's category.
    private var emojiOverride: [String: String] = [:]
    func keepEmoji(_ emoji: String, for placeID: String) {
        emojiOverride[placeID] = emoji
        itemsDirty = true
        redraw()
    }
    private func emoji(for p: Place) -> String { emojiOverride[p.id] ?? p.emoji }

    /// Asks for a new frame. It's drawn once, at the end of this pass of the run loop (see `init`).
    func redraw() { setNeedsDisplay() }

    /// The camera of the last frame drawn, and until when to draw a frame with every frame of the map's
    /// even if nothing changed.
    private var drawnCamera: MapFrameSync.Camera?
    private var inStepUntil: CFTimeInterval = 0
    private var fingersDown = false

    /// The map started a frame: ours goes with it if the picture changes. While the map is being
    /// touched or moved, ours goes with every one of the map's frames, changed or not: after a pause
    /// the system takes a few frames to start showing a layer's new frames, and this spends them on the
    /// touch landing instead of on the first frames of the movement.
    private func mapDrewFrame() {
        let moved = frameSync.reported != drawnCamera
        if moved { inStepUntil = CACurrentMediaTime() + 0.5 }
        if moved || fingersDown || CACurrentMediaTime() < inStepUntil { setNeedsDisplay() }
    }

    /// Fingers went down on the map, or the last one lifted.
    func touching(_ down: Bool) {
        fingersDown = down
        frameSync.fingersDown = down
        inStepUntil = CACurrentMediaTime() + 0.5
    }

    /// MapKit says the region changed. The map's own frames drive drawing; this only matters if they
    /// can't be seen.
    func regionChanged() {
        if !frameSync.isLive { setNeedsDisplay() }
    }

    /// While something fades or grows, this asks for a frame on every display tick. It never draws.
    private lazy var animationLink: CADisplayLink = {
        let l = CADisplayLink(target: WeakTarget(self), selector: #selector(WeakTarget.tick))
        l.isPaused = true
        l.add(to: .main, forMode: .common)
        return l
    }()

    private final class WeakTarget: NSObject {
        weak var layer: PlaceLayer?
        init(_ layer: PlaceLayer) { self.layer = layer }
        @objc func tick() { MainActor.assumeIsolated { layer?.setNeedsDisplay() } }
    }

    private func rebuildItems() {
        var list: [Item] = []
        let base = oursAreResults ? 5000 : 4000
        for p in ours + (extra.map { [$0] } ?? []) {
            let key = "g:" + p.id
            let rating = Int((p.rating ?? 3.5) * 100)
            list.append(Item(key: key, mark: .ours(p), coordinate: p.coordinate,
                             priority: key == selectedKey ? 100_000 : base + rating, name: p.name))
        }
        // Apple's places, minus any that are already ours: the same name, within ~60m. (Distance alone
        // dropped nearly all of Apple's places wherever ours are dense.)
        let ourSpots = list.map { (point: MKMapPoint($0.coordinate), name: Self.nameKey($0.name)) }
        let near = 60 * MKMapPointsPerMeterAtLatitude(map?.region.center.latitude ?? 40.7)
        for a in apple {
            let p = MKMapPoint(a.coordinate), n = Self.nameKey(a.name)
            let dup = ourSpots.contains { o in
                abs(o.point.x - p.x) < near && abs(o.point.y - p.y) < near
                    && (o.name == n || o.name.hasPrefix(n) || n.hasPrefix(o.name))
            }
            if dup { continue }
            list.append(Item(key: a.key, mark: .apple(a), coordinate: a.coordinate, priority: 2000 + a.style.rank * 300 + Int(a.prominence * 400), name: a.name))
        }
        // Highest first; ties in a fixed order so nothing flickers between frames.
        var next = list.sorted { $0.priority != $1.priority ? $0.priority > $1.priority : $0.key < $1.key }
        // Places dropped from the data (Saved toggled, search cleared…) fade out rather than vanish.
        let keep = Set(next.map(\.key))
        for var old in items where !keep.contains(old.key) && (alphas[old.key] ?? 0) > 0.01 {
            old.leaving = true
            next.append(old)
        }
        items = next
        itemsDirty = false
    }

    // MARK: Taps

    /// The place under a point in this view, front-most first.
    func mark(at point: CGPoint) -> Mark? {
        placed.first { $0.hit.contains(point) }?.mark
    }

    // MARK: Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { redraw() }

    func draw(in view: MTKView) {
        // The camera the map's frame on screen shows (not always the one MKMapView reports).
        guard let map, let atlas, let pipeline, let queue, let camera = frameSync.frameCamera(),
              let drawable = currentDrawable, let pass = currentRenderPassDescriptor else { return }
        drawnCamera = camera
        if itemsDirty { rebuildItems() }
        let now = CACurrentMediaTime()
        let dt = Float(min(max(now - lastFrame, 1.0 / 120), 0.05))
        lastFrame = now
        let dark = traitCollection.userInterfaceStyle == .dark
        let bounds = self.bounds
        // Points to drawable pixels, from the drawable itself (MTKView's own scale factor can disagree).
        let scale = Float(drawableSize.width / max(bounds.width, 1))
        // Fully faded leaving places are dropped on the next rebuild.
        if items.contains(where: { $0.leaving && (alphas[$0.key] ?? 0) <= 0.01 }) { itemsDirty = true }

        // Projection from MapKit itself: where it puts two far-apart screen points on the map gives the
        // exact scale and offset (the map is flat and north-up, so that's linear; visibleMapRect alone
        // can be slightly off from what's drawn).
        let origin = convert(CGPoint.zero, to: map)
        let sx = CGFloat(camera.sx), sy = CGFloat(camera.sy)
        let a = MKMapPoint(x: camera.x + Double(origin.x) / camera.sx, y: camera.y + Double(origin.y) / camera.sy)
        func project(_ c: CLLocationCoordinate2D) -> CGPoint {
            let p = MKMapPoint(c)
            return CGPoint(x: (p.x - a.x) * sx, y: (p.y - a.y) * sy)
        }
        #if DEBUG
        SyncProbe.shared.ourFrame(drawable, x: a.x, y: a.y, scale: Double(sx), depth: frameSync.depth)
        #endif

        atlas.beginFrame()
        var grid = CollisionGrid(cell: 48)
        var sprites: [SpriteInstance] = []
        var newPlaced: [(key: String, mark: Mark, hit: CGRect)] = []
        var animating = false
        let selectT = Float(min(1, (now - selectStart) / 0.28))
        if selectT < 1 { animating = true }
        let pop = 1 - pow(1 - selectT, 3)   // ease out

        func fade(_ key: String, to target: Float) -> Float {
            var a = alphas[key] ?? 0
            a += (target - a) * min(1, dt * 14)
            if abs(target - a) < 0.02 { a = target } else { animating = true }
            alphas[key] = a
            return a
        }
        func emit(_ e: SpriteAtlas.Entry, at origin: CGPoint, scale s: CGFloat = 1, alpha: Float) {
            guard alpha > 0.01 else { return }
            let w = e.size.width * s, h = e.size.height * s
            let x = origin.x - e.anchor.x * s, y = origin.y - e.anchor.y * s
            // Snapped to whole pixels at rest, so text and edges stay sharp (not while growing).
            let px = s == 1 ? (Float(x) * scale).rounded() : Float(x) * scale
            let py = s == 1 ? (Float(y) * scale).rounded() : Float(y) * scale
            sprites.append(SpriteInstance(rect: SIMD4(px, py, Float(w) * scale, Float(h) * scale),
                                          uv: e.uv, alpha: alpha * Self.probeAlpha))
        }

        let margin: CGFloat = 80
        let visible = bounds.insetBy(dx: -margin, dy: -margin)

        // Every place of ours shows at least as a mini dot, so reserve those spots up front: no name,
        // and none of Apple's places, may land on one, even one whose pin is laid out later.
        var dots = CollisionGrid(cell: 48)
        for item in items where item.key != selectedKey {
            guard case .ours = item.mark else { continue }
            let pt = project(item.coordinate)
            guard visible.contains(pt) else { continue }
            dots.insert(dotBox(pt))
        }
        func dotBox(_ pt: CGPoint) -> CGRect {
            let m = Sprites.chipSize * Self.miniScale + 2
            return CGRect(x: pt.x - m / 2, y: pt.y - m / 2, width: m, height: m)
        }

        var nextIcons: Set<String> = [], nextLabels: [String: NSTextAlignment] = [:]
        defer { shownIcons = nextIcons; shownLabels = nextLabels }
        // Places already on screen claim their room first (in their usual order), then newcomers fill
        // what's left: something coming into view while panning can never push out one already shown.
        // Zooming out still thins them, since shown places still give way to each other.
        let ordered = items.filter { $0.key == selectedKey || shownIcons.contains($0.key) }
            + items.filter { $0.key != selectedKey && !shownIcons.contains($0.key) }
        for item in ordered {
            let pt = project(item.coordinate)
            guard visible.contains(pt) else { alphas[item.key] = nil; alphas["L" + item.key] = nil; continue }
            let selected = item.key == selectedKey

            // The mark itself, and the box it claims.
            let iconBox: CGRect
            let sprite: SpriteAtlas.Entry?
            // One subtle stock color for every name: muted light gray on the dark map, muted dark gray on the light one.
            var labelColor = dark ? UIColor(red: 0.80, green: 0.82, blue: 0.86, alpha: 1) : UIColor(red: 0.29, green: 0.30, blue: 0.33, alpha: 1)
            var labelKey = "stock"
            switch item.mark {
            case .ours(let p):
                if selected {
                    sprite = Sprites.balloon(atlas, emoji: emoji(for: p), dark: dark)
                    let h = Sprites.balloonHead
                    iconBox = CGRect(x: pt.x - h / 2, y: pt.y - h - Sprites.balloonTip, width: h, height: h + Sprites.balloonTip)
                } else {
                    sprite = Sprites.chip(atlas, emoji: emoji(for: p), dark: dark, closed: p.closedForGood == true)
                    let d = Sprites.chipSize
                    iconBox = CGRect(x: pt.x - d / 2, y: pt.y - d / 2, width: d, height: d)
                }
                if p.closedForGood == true { labelColor = Theme.Color.textTertiary.resolvedColor(with: traitCollection); labelKey = "tertiary" }
            case .apple(let a):
                // Same emoji pin as ours.
                sprite = Sprites.chip(atlas, emoji: a.emoji, dark: dark, closed: false)
                let d = Sprites.chipSize
                iconBox = CGRect(x: pt.x - d / 2, y: pt.y - d / 2, width: d, height: d)
            }
            guard let sprite else { continue }

            if item.leaving {
                let a = fade(item.key, to: 0)
                let mini = alphas["M" + item.key] ?? 0
                emit(sprite, at: pt, scale: 1 - (1 - Self.miniScale) * CGFloat(mini), alpha: a)
                if let l = lastLabel[item.key], (alphas["L" + item.key] ?? 0) > 0.01,
                   let label = Sprites.label(atlas, text: item.name, color: l.color, colorKey: l.colorKey, dark: dark, align: l.align) {
                    let la = fade("L" + item.key, to: 0)
                    emit(label, at: CGPoint(x: pt.x + l.offset.x, y: pt.y + l.offset.y), alpha: min(la, a))
                }
                continue
            }

            // Hidden if it would cover something already placed (the selected one always shows).
            let ours: Bool = { if case .ours = item.mark { return true } else { return false } }()
            let slack = shownIcons.contains(item.key) ? Self.stay : -Self.enter
            let fits = selected || (grid.isFree(iconBox.insetBy(dx: slack, dy: slack))
                                    && dots.isFree(iconBox.insetBy(dx: max(slack, 0), dy: max(slack, 0)), except: ours ? dotBox(pt) : nil))
            if fits && !selected { nextIcons.insert(item.key) }
            // Our places never disappear: one with no room shrinks to a mini dot (as Apple Maps does)
            // and only its name gives way. Apple's places without room fade out.
            let a = fade(item.key, to: fits || ours ? 1 : 0)
            let mini = ours && !selected ? fade("M" + item.key, to: fits ? 0 : 1) : 0
            if selected {
                emit(sprite, at: pt, scale: CGFloat(0.6 + 0.4 * pop), alpha: max(a, 0.3 + 0.7 * pop))
            } else {
                emit(sprite, at: pt, scale: 1 - (1 - Self.miniScale) * CGFloat(mini), alpha: a)
            }
            guard fits else {
                _ = fade("L" + item.key, to: 0)
                if ours {
                    let m = iconBox.width * Self.miniScale
                    let box = CGRect(x: pt.x - m / 2, y: pt.y - m / 2, width: m, height: m)
                    grid.insert(box)
                    newPlaced.append((item.key, item.mark, box.insetBy(dx: -6, dy: -6)))
                }
                continue
            }
            grid.insert(iconBox)

            // The name: right of the mark, else left, else below (selected: always below).
            // Text reads toward its place: left-aligned on the right, right-aligned on the left, centered below.
            var labelBox: CGRect?
            let t = Sprites.labelLayout(item.name), h = Sprites.halo
            let size = CGSize(width: t.width + h * 2 + 1, height: t.height + h * 2)
            var candidates: [(CGPoint, NSTextAlignment)] = selected
                ? [(CGPoint(x: pt.x - size.width / 2, y: pt.y + 2), .center)]
                : [(CGPoint(x: iconBox.maxX + 1, y: pt.y - size.height / 2), .left),
                   (CGPoint(x: iconBox.minX - 1 - size.width, y: pt.y - size.height / 2), .right),
                   (CGPoint(x: pt.x - size.width / 2, y: iconBox.maxY), .center)]
            // The side it was on last frame goes first, with slack; other sides need the full gap and more.
            let wasOn = shownLabels[item.key]
            if let w = wasOn, let i = candidates.firstIndex(where: { $0.1 == w }) { candidates.insert(candidates.remove(at: i), at: 0) }
            var align = NSTextAlignment.left
            for (origin, al) in candidates {
                let box = CGRect(origin: origin, size: size)
                let gap = al == wasOn ? max(1, Self.labelGap - Self.stay) : Self.labelGap + Self.enter
                if selected || (grid.isFree(box.insetBy(dx: -gap, dy: -gap / 2), except: iconBox) && dots.isFree(box)) { labelBox = box; align = al; break }
            }
            if labelBox != nil, !selected { nextLabels[item.key] = align }
            let la = fade("L" + item.key, to: labelBox == nil ? 0 : 1)
            if let box = labelBox,
               let label = Sprites.label(atlas, text: item.name, color: labelColor, colorKey: labelKey, dark: dark, align: align) {
                grid.insert(box.insetBy(dx: -Self.labelGap, dy: -Self.labelGap / 2))
                emit(label, at: box.origin, alpha: min(la, a))
                lastLabel[item.key] = (CGPoint(x: box.minX - pt.x, y: box.minY - pt.y), align, labelColor, labelKey)
            }
            newPlaced.append((item.key, item.mark, iconBox.insetBy(dx: -8, dy: -8).union(labelBox ?? iconBox)))
        }
        placed = newPlaced

        // Front-most last: the list is highest priority first, so draw it reversed.
        sprites.reverse()
        guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        if !sprites.isEmpty {
            enc.setRenderPipelineState(pipeline)
            let buf = device!.makeBuffer(bytes: sprites, length: MemoryLayout<SpriteInstance>.stride * sprites.count)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            var vp = SIMD2(Float(drawableSize.width), Float(drawableSize.height))
            enc.setVertexBytes(&vp, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
            enc.setFragmentTexture(atlas.texture, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: sprites.count)
        }
        enc.endEncoding()
        // Presenting with the transaction: commit, wait until it's scheduled, then present.
        cmd.commit()
        cmd.waitUntilScheduled()
        drawable.present()

        // Keep asking for frames while anything fades or grows, and until the map's picture has caught
        // up with its camera; otherwise wait to be asked.
        if camera != frameSync.reported { animating = true }
        if animationLink.isPaused == animating { animationLink.isPaused = !animating }
    }
}

/// Must match `Sprite` in PlaceLayer.metal.
private struct SpriteInstance {
    var rect: SIMD4<Float>
    var uv: SIMD4<Float>
    var alpha: Float
}

/// Boxes already placed this frame, bucketed by screen area so each check only looks nearby.
private struct CollisionGrid {
    let cell: CGFloat
    private var buckets: [Int: [CGRect]] = [:]

    init(cell: CGFloat) { self.cell = cell }

    private func cells(_ r: CGRect) -> [Int] {
        let x0 = Int(floor(r.minX / cell)), x1 = Int(floor(r.maxX / cell))
        let y0 = Int(floor(r.minY / cell)), y1 = Int(floor(r.maxY / cell))
        var out: [Int] = []
        for x in x0...x1 { for y in y0...y1 { out.append(x &* 73_856_093 ^ y &* 19_349_663) } }
        return out
    }

    func isFree(_ r: CGRect, except own: CGRect? = nil) -> Bool {
        for c in cells(r) {
            if buckets[c]?.contains(where: { $0 != own && $0.intersects(r) }) == true { return false }
        }
        return true
    }

    mutating func insert(_ r: CGRect) {
        for c in cells(r) { buckets[c, default: []].append(r) }
    }
}
