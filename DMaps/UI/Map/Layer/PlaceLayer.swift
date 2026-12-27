import MapKit
import MetalKit
import UIKit

/// Draws every place on the map, ours and Apple's, in one Metal view laid over MKMapView (whose own
/// places are switched off). Each frame it projects the places to the screen, then lays them out in
/// priority order so nothing overlaps: a place that would cover one already placed is hidden, and a
/// name tries the right, the left, then below its place before it's dropped. Everything that changes
/// is animated: places fade in and out, a name that changes sides fades across, and the selected
/// place springs up into a balloon and back.
///
/// The map can turn but not tilt (see MapViewController), so projection is a scale and a turn of
/// the map's plane (MapFrameSync.Camera). Pins and names stay upright. Where the user is, and
/// which way the phone points, is drawn here too, and everything else keeps off it.
@MainActor
final class PlaceLayer: MTKView, MTKViewDelegate {
    enum Mark: Equatable {
        case ours(Place)
        case apple(ApplePOI)

        var key: String {
            switch self {
            case .ours(let p): return "g:" + p.id
            case .apple(let a): return a.key
            }
        }
        var name: String {
            switch self {
            case .ours(let p): return p.name
            case .apple(let a): return a.name
            }
        }
        var coordinate: CLLocationCoordinate2D {
            switch self {
            case .ours(let p): return p.coordinate
            case .apple(let a): return a.coordinate
            }
        }
    }

    /// One place to draw, with everything that takes working out done once, not every frame.
    private struct Item {
        let key: String
        let mark: Mark
        let point: MKMapPoint
        let priority: Int
        let name: String
        let emoji: String
        let ours: Bool
        let closed: Bool
        /// One of the saved places: it wears a small star.
        var starred = false
        let labelSize: CGSize
        /// No longer on the map (data changed): drawn only to fade out where it was.
        var leaving = false
        /// A subway station (which, in `Subway.stops`): a dot in its line's color, not a round pin.
        var station: Int? = nil
    }

    /// How one place looks right now, between what it was and what it's becoming.
    private final class Look {
        var alpha: Float = 0            // the pin
        var mini: Float = 0             // 0 full size … 1 shrunk to a dot (ours, crowded out)
        var pop: Float = 0              // 0 resting pin … 1 balloon; springs, so it can pass 1
        var popSpeed: Float = 0
        var shown = false               // had room as a full pin last frame
        var name: Float = 0             // the name, where it sits now
        var side: NSTextAlignment?      // which side of the pin that is (nil: no name)
        var named = false               // the name had its spot last frame (not: fading out there)
        var offset = CGPoint.zero       // from the place's point to the name's top-left corner
        var color = UIColor.white
        var colorKey = "stock"
        /// The name fading out where it sat before it changed sides.
        var old: (offset: CGPoint, side: NSTextAlignment, color: UIColor, colorKey: String, alpha: Float)?
        #if DEBUG
        var wanted = false, wantedSince: CFTimeInterval = 0, everWanted = false
        var full = false, fullSince: CFTimeInterval = 0
        #endif
    }

    #if DEBUG
    /// Counts of what reads as flicker, for the hitch log (DMAPS_HUD=1; DMAPS_SCREEN=busy is the run
    /// to compare): a name that showed for under half a second, one that came back within half a
    /// second of going, one that changed sides, and a pin that went between full size and a dot and
    /// back within half a second.
    private var flicker = (brief: 0, back: 0, sides: 0, pins: 0, said: 0, at: 0.0)
    private func noteName(_ look: Look, wanted: Bool, now: CFTimeInterval) {
        guard wanted != look.wanted else { return }
        if look.everWanted, now - look.wantedSince < 0.5 { if wanted { flicker.back += 1 } else { flicker.brief += 1 } }
        look.wanted = wanted; look.wantedSince = now; look.everWanted = true
    }
    private func notePin(_ look: Look, full: Bool, now: CFTimeInterval) {
        guard full != look.full else { return }
        if look.fullSince > 0, now - look.fullSince < 0.5 { flicker.pins += 1 }
        look.full = full; look.fullSince = now
    }
    #endif

    /// Hysteresis between frames, so adjacent zoom levels don't flip places in and out: what showed last
    /// frame keeps a little slack to stay; something new needs clear room to appear. Names keep their side.
    private static let stay: CGFloat = 3     // shown: may overlap neighbours by this much before it gives way
    private static let enter: CGFloat = 3    // new: needs this much clear space beyond the usual

    weak var map: MKMapView?
    /// Tells when the map draws a frame and which camera that frame shows (see MapFrameSync).
    let frameSync: MapFrameSync
    /// Buttons and other things floating over the map (in this view's coordinates): names keep clear.
    var obstacles: [CGRect] = [] { didSet { if obstacles != oldValue { redraw() } } }

    /// Our places (search results or saved).
    private var ours: [Place] = []
    private var oursAreResults = false
    private var apple: [ApplePOI] = []
    private var appleClosed: Set<String> = []
    private var appleEmoji: [String: String] = [:]
    private var selected: Mark?
    var selectedKey: String? { selected?.key }
    /// The map is in its Saved colors: closed places fade toward those.
    var warm = false { didSet { if warm != oldValue { redraw() } } }
    /// The subway's stations and train bullets, drawn under the pins.
    var subway = false { didSet { if subway != oldValue { itemsDirty = true; redraw() } } }
    /// How far in each set of train bullets has faded (by where it is: see `Subway.spots`).
    private var bulletLooks: [Int: Float] = [:]
    private var stationItems: [Item] = []
    private var items: [Item] = []
    private var itemsDirty = true

    // Where the user is. The dot glides to each new fix and the beam turns to each new heading.
    private var me: (point: MKMapPoint, accuracy: Double)?
    private var meShown: MKMapPoint?
    private var meOnScreen = false
    /// Degrees clockwise from north, and how far off that may be (nil: no compass).
    private var heading: (degrees: Double, accuracy: Double)?
    private var beam: (angle: Double, alpha: Float, width: Float) = (0, 0, 1)
    private var haloRadius: CGFloat = 0
    /// The turn of the map in the last frame drawn: a different one now means it's being turned.
    private var lastNorth = 0.0
    /// What was at the middle of the screen in the last frame drawn, and when the map last moved
    /// fast (see `rushed` in `draw`).
    private var lastMiddle: MKMapPoint?
    private var lastRush: (zoom: CFTimeInterval, any: CFTimeInterval) = (0, 0)
    private var lastMoved: CFTimeInterval = 0
    #if DEBUG
    private static let namesMode = ProcessInfo.processInfo.environment["DMAPS_NAMES"] ?? ""
    #endif
    /// The scale (screen points per map point) the last frame was drawn at: a different one now means zooming.
    private var lastScale = 0.0
    private var looks: [String: Look] = [:]

    // Per-frame state
    private var lastFrame: CFTimeInterval = 0
    private var wasAnimating = false
    /// As of the last frame drawn: a pin is growing, shrinking or fading by an amount that can be
    /// seen, or the map is moving under them. (`wasAnimating` is true for longer: through the end of
    /// a spring, which runs on well after the eye has lost it, and for work done between movements.)
    private(set) var isMoving = false
    private var placed: [(key: String, mark: Mark, hit: CGRect)] = []

    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var linePipeline: MTLRenderPipelineState?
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
        // Glued to the map, frame for frame (see MapFrameSync for the facts this rests on).
        // The view never draws on a clock of its own. It is only ever marked as needing display: Core
        // Animation then calls `draw` once, while committing the main thread's transaction, which is
        // after the map has drawn its frame in the same pass; and the frame is presented with that
        // transaction, like the map's. So the two reach the screen together. Each frame is drawn with
        // the camera the map's frame shows, which is not always the one MKMapView reports.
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
            // The subway's lines: the same blending, their own shaders.
            d.vertexFunction = lib.makeFunction(name: "subwayLineVertex")
            d.fragmentFunction = lib.makeFunction(name: "subwayLineFragment")
            linePipeline = try? device.makeRenderPipelineState(descriptor: d)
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

    /// `closed`: the keys of those known to be closed right now, which are drawn fainter.
    /// `emoji`: a more telling emoji than its own, for those that have one (see HoursStore).
    func setApple(_ pois: [ApplePOI], closed: Set<String> = [], emoji: [String: String] = [:], starred: Set<String> = []) {
        // The same places as before (a pan that brought nothing new): nothing to redo.
        guard closed != appleClosed || emoji != appleEmoji || starred != appleStarred || pois.count != apple.count
                || !zip(pois, apple).allSatisfy({ $0.key == $1.key && $0.prominence == $1.prominence && $0.coordinate.latitude == $1.coordinate.latitude && $0.coordinate.longitude == $1.coordinate.longitude }) else { return }
        apple = pois
        appleClosed = closed
        appleEmoji = emoji
        appleStarred = starred
        itemsDirty = true
        redraw()
    }

    /// Selects a place, ours or Apple's (or `nil` for none): it springs up into a balloon. A place not
    /// on the map is added for as long as it's selected.
    func select(_ mark: Mark?) {
        guard mark?.key != selected?.key else { return }
        selected = mark
        itemsDirty = true
        redraw()
    }

    var shownPlaces: [Place] { ours }

    /// The user's position (nil: not known), and how many meters off it may be.
    func setMe(_ c: CLLocationCoordinate2D?, accuracy: Double = 0) {
        me = c.map { (MKMapPoint($0), max(0, accuracy)) }
        if me == nil { meShown = nil }
        redraw()
    }

    /// Which way the phone points (nil: not known). Only drawn if the dot is in view.
    func setHeading(_ degrees: Double?, accuracy: Double = 0) {
        heading = degrees.map { ($0, accuracy) }
        if meOnScreen { redraw() }
    }

    /// Emoji a place was already shown with as one of Apple's places, by Google place id: shown later
    /// as one of ours, it keeps the same emoji instead of switching to Google's category.
    private var emojiOverride: [String: String] = [:]
    func keepEmoji(_ emoji: String, for placeID: String) {
        guard emojiOverride[placeID] != emoji else { return }
        emojiOverride[placeID] = emoji
        itemsDirty = true
        redraw()
    }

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

    private var appleStarred: Set<String> = []
    /// A place was saved or taken off: the stars are worked out again.
    func favoritesChanged() { itemsDirty = true; redraw() }

    private func rebuildItems() {
        var list: [Item] = []
        let saved = Set(Favorites.shared.places.map(\.id))
        let base = oursAreResults ? 5000 : 4000
        // (A saved place outranks everything of Apple's: it always gets its spot on the map.)
        let chosen = selected?.key
        func add(_ p: Place) {
            let key = "g:" + p.id
            let rating = Int((p.rating ?? 3.5) * 100)
            list.append(Item(key: key, mark: .ours(p), point: MKMapPoint(p.coordinate), priority: key == chosen ? 100_000 : (saved.contains(p.id) && !oursAreResults ? 20_000 : base) + rating,
                             name: p.name, emoji: emojiOverride[p.id] ?? emojis.of(p), ours: true, closed: p.closedForGood == true || p.status?.open == false,
                             starred: saved.contains(p.id), labelSize: Sprites.labelLayout(p.name)))
        }
        // While one of Apple's places is open and is also a saved place (it was just starred), the
        // saved pin for it waits: the open pin is the place.
        var open: (point: MKMapPoint, name: String)?
        if case .apple(let a)? = selected { open = (a.mapPoint, a.name) }
        let reach = 80 * MKMapPointsPerMeterAtLatitude(map?.region.center.latitude ?? 40.7)
        for p in ours {
            if let open, saved.contains(p.id) {
                let at = MKMapPoint(p.coordinate)
                if abs(at.x - open.point.x) < reach, abs(at.y - open.point.y) < reach, NameMatch.score(open.name, p.name) >= NameMatch.enough { continue }
            }
            add(p)
        }
        if case .ours(let p)? = selected, !ours.contains(where: { $0.id == p.id }) { add(p) }
        // Apple's places, minus any that are already ours: the same name, within ~60m. (Distance alone
        // dropped nearly all of Apple's places wherever ours are dense.)
        let ourSpots = list.map { (point: $0.point, name: names.of($0.name)) }
        let near = 60 * MKMapPointsPerMeterAtLatitude(map?.region.center.latitude ?? 40.7)
        var appleList = apple
        if case .apple(let a)? = selected, !apple.contains(where: { $0.key == a.key }), !(subway && a.key.hasPrefix(Subway.stationKey)) { appleList.append(a) }
        let stationRoom = 150 * MKMapPointsPerMeterAtLatitude(40.7)
        for a in appleList {
            let picked = a.key == chosen
            // Apple's own pin for a subway station, when the station is on the map already.
            if subway, !picked, a.category == .publicTransport, !a.key.hasPrefix(Subway.stationKey),
               Subway.stops.contains(where: { abs($0.at.x - a.mapPoint.x) < stationRoom && abs($0.at.y - a.mapPoint.y) < stationRoom }) { continue }
            if !picked, !ourSpots.isEmpty {
                let p = a.mapPoint, n = names.of(a.name)
                let dup = ourSpots.contains { o in
                    abs(o.point.x - p.x) < near && abs(o.point.y - p.y) < near
                        && (o.name == n || o.name.hasPrefix(n) || n.hasPrefix(o.name))
                }
                if dup { continue }
            }
            list.append(Item(key: a.key, mark: .apple(a), point: a.mapPoint, priority: picked ? 100_000 : 2000 + a.rank * 300 + Int(a.prominence * 400),
                             name: a.name, emoji: appleEmoji[a.key] ?? a.emoji, ours: false, closed: appleClosed.contains(a.key), starred: appleStarred.contains(a.key), labelSize: Sprites.labelLayout(a.name)))
        }
        if subway {
            // (Made once: measuring five hundred names each time Apple's places changed was most of a frame.)
            if stationItems.isEmpty {
                stationItems = zip(Subway.stops, Subway.places).enumerated().map { n, s in
                    Item(key: s.1.key, mark: .apple(s.1), point: s.0.at, priority: 4300, name: s.1.name, emoji: s.1.emoji, ours: false,
                         closed: false, labelSize: Sprites.labelLayout(s.1.name), station: n)
                }
            }
            if let chosen, chosen.hasPrefix(Subway.stationKey), let i = stationItems.firstIndex(where: { $0.key == chosen }) {
                var all = stationItems
                let s = all[i]
                all[i] = Item(key: s.key, mark: s.mark, point: s.point, priority: 100_000, name: s.name, emoji: s.emoji, ours: false,
                              closed: false, labelSize: s.labelSize, station: s.station)
                list += all
            } else {
                list += stationItems
            }
        }
        // Highest first; ties in a fixed order so nothing flickers between frames.
        var next = list.sorted { $0.priority != $1.priority ? $0.priority > $1.priority : $0.key < $1.key }
        // Places dropped from the data (Saved toggled, search cleared…) fade out rather than vanish.
        let keep = Set(next.map(\.key))
        for var old in items where !keep.contains(old.key) {
            guard let look = looks[old.key], look.alpha > 0.01 else { looks[old.key] = nil; continue }
            old.leaving = true
            next.append(old)
        }
        items = next
        itemsDirty = false
    }

    /// Emoji and matching names take string work, and the same places come round on every rebuild.
    private var emojis = Memo<String, Place> { $0.id } make: { $0.emoji }
    private var names = Memo<String, String> { $0 } make: { PlaceLayer.nameKey($0) }

    private struct Memo<Key: Hashable, Input> {
        private var known: [Key: String] = [:]
        private let key: (Input) -> Key
        private let make: (Input) -> String
        init(_ key: @escaping (Input) -> Key, make: @escaping (Input) -> String) { self.key = key; self.make = make }
        mutating func of(_ input: Input) -> String {
            let k = key(input)
            if let v = known[k] { return v }
            if known.count > 4000 { known.removeAll() }
            let v = make(input)
            known[k] = v
            return v
        }
    }

    // MARK: Taps

    /// The place under a point in this view, front-most first.
    func mark(at point: CGPoint) -> Mark? {
        placed.first { $0.hit.contains(point) }?.mark
    }

    // MARK: Accessibility

    /// Every place drawn is a button for VoiceOver (and for UI tests): activating one taps the map there.
    override var isAccessibilityElement: Bool { get { false } set {} }
    override var accessibilityElements: [Any]? {
        get {
            // The same objects for as long as nothing moved: whoever asked holds on to them.
            var h = Hasher()
            for p in placed { h.combine(p.key); h.combine(Int(p.hit.minX)); h.combine(Int(p.hit.minY)); h.combine(Int(p.hit.width)) }
            h.combine(selectedKey)
            let now = h.finalize()
            if now != axFor {
                axFor = now
                axElements = placed.map { p in
                    let e = UIAccessibilityElement(accessibilityContainer: self)
                    e.accessibilityLabel = p.mark.name
                    e.accessibilityIdentifier = "pin"
                    e.accessibilityTraits = p.key == selectedKey ? [.button, .selected] : .button
                    e.accessibilityFrameInContainerSpace = p.hit
                    return e
                }
            }
            return axElements
        }
        set {}
    }
    private var axElements: [UIAccessibilityElement] = []
    private var axFor = 0

    // MARK: Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { redraw() }

    func draw(in view: MTKView) {
        // The camera the map's frame on screen shows (not always the one MKMapView reports).
        guard let map, let atlas, let pipeline, let queue, let camera = frameSync.frameCamera(),
              let drawable = currentDrawable, let pass = currentRenderPassDescriptor else { return }
        let cameraMoved = camera != drawnCamera
        drawnCamera = camera
        if itemsDirty { rebuildItems() }
        let now = CACurrentMediaTime()
        if cameraMoved { lastMoved = now }
        // Time since the last frame, for fades and springs. The first frame after a rest counts as one
        // tick (the rest isn't animation time), and a stall is capped so nothing jumps.
        let dt = wasAnimating ? Float(min(max(now - lastFrame, 1.0 / 120), 0.05)) : 1.0 / 60
        let sinceLast = now - lastFrame
        lastFrame = now
        let dark = traitCollection.userInterfaceStyle == .dark
        let bounds = self.bounds
        // Points to drawable pixels, from the drawable itself (MTKView's own scale factor can disagree).
        let scale = Float(drawableSize.width / max(bounds.width, 1))

        // The map is flat, so the camera is a scale, a turn and an offset.
        let origin = convert(CGPoint.zero, to: map)
        let view = origin == .zero ? camera : camera.moved(by: CGPoint(x: -origin.x, y: -origin.y))
        let sx = CGFloat(view.scale)
        let (ox, oy, ma, mb, mc, md) = (view.x, view.y, view.a, view.b, view.c, view.d)
        func project(_ p: MKMapPoint) -> CGPoint {
            let dx = p.x - ox, dy = p.y - oy
            return CGPoint(x: ma * dx + mb * dy, y: mc * dx + md * dy)
        }
        #if DEBUG
        SyncProbe.shared.ourFrame(drawable, x: view.x, y: view.y, scale: Double(sx), depth: frameSync.depth)
        #endif

        atlas.beginFrame()
        var sprites: [SpriteInstance] = []
        var newPlaced: [(key: String, mark: Mark, hit: CGRect)] = []
        var animating = false
        var moving = false      // by an amount that can be seen (see `isMoving`)

        /// Moves a value toward its target, quickly at first; true while it's still moving.
        func ease(_ value: inout Float, to target: Float, rate: Float = 8) {
            guard value != target else { return }
            value += (target - value) * min(1, dt * rate)
            if abs(target - value) < 0.02 { value = target } else { animating = true }
            if abs(target - value) > 0.1 { moving = true }
        }
        /// A place's pin at rest: the round pin with its emoji, or a subway station's dot.
        func pinSprite(_ item: Item) -> SpriteAtlas.Entry? {
            if let n = item.station { return Subway.dot(atlas, key: Subway.stops[n].key, color: Subway.stops[n].color) }
            return Sprites.chip(atlas, emoji: item.emoji, dark: dark, closed: item.closed, warm: warm, star: item.starred)
        }
        func emit(_ e: SpriteAtlas.Entry, at origin: CGPoint, scale s: CGFloat = 1, alpha: Float) {
            guard alpha > 0.01 else { return }
            let w = e.size.width * s, h = e.size.height * s
            let x = origin.x - e.anchor.x * s, y = origin.y - e.anchor.y * s
            // Snapped to whole pixels at rest, so text and edges stay sharp (not while growing).
            let px = s == 1 ? (Float(x) * scale).rounded() : Float(x) * scale
            let py = s == 1 ? (Float(y) * scale).rounded() : Float(y) * scale
            sprites.append(SpriteInstance(rect: SIMD4(px, py, Float(w) * scale, Float(h) * scale),
                                          uv: e.uv, spin: SIMD4(1, 0, 0, 0), alpha: alpha * Self.probeAlpha, page: Float(e.page)))
        }
        /// A sprite sized freely and turned about its anchor (`turn`: radians clockwise), for the user's mark.
        func instance(_ e: SpriteAtlas.Entry, at pt: CGPoint, sx: CGFloat = 1, sy: CGFloat = 1, turn: Double = 0, alpha: Float) -> SpriteInstance {
            let x = pt.x - e.anchor.x * sx, y = pt.y - e.anchor.y * sy
            return SpriteInstance(rect: SIMD4(Float(x) * scale, Float(y) * scale, Float(e.size.width * sx) * scale, Float(e.size.height * sy) * scale),
                                  uv: e.uv, spin: SIMD4(Float(cos(turn)), Float(sin(turn)), Float(pt.x) * scale, Float(pt.y) * scale), alpha: alpha, page: Float(e.page))
        }
        // A pin anywhere between resting (pop 0: the round pin, on the place) and selected (pop 1: the
        // balloon, its tip on the place). One shape all the way: the round pin lifts off the place
        // onto the balloon's head, which uncovers the tail under it, and then fades into the head it
        // is sitting on. (Each used to fade where it rests, the pin on the place and the balloon
        // above it, which showed the emoji twice for a few frames, longest on the way back down.)
        func emitPin(chip c: SpriteAtlas.Entry, balloon b: SpriteAtlas.Entry?, at pt: CGPoint, pop: Float, mini: Float, alpha: Float) {
            let rest = 1 - (1 - Self.miniScale) * CGFloat(mini)
            guard let b else { emit(c, at: pt, scale: rest, alpha: alpha); return }
            func smooth(_ from: CGFloat, _ to: CGFloat, _ x: CGFloat) -> CGFloat {
                let t = max(0, min(1, (x - from) / (to - from)))
                return t * t * (3 - 2 * t)
            }
            let p = CGFloat(max(0, min(1, pop)))
            let s = 1 - 0.55 * CGFloat(1 - pop)         // the balloon grows about its tip (and past 1 on the bounce)
            // The pin first, which puts it on top (the list is drawn back to front).
            if p < 0.55 {
                let onHead = smooth(0, 0.3, p)          // 0 on the place … 1 on the balloon's head, and its size
                let headUp = (Sprites.balloonHead / 2 + Sprites.balloonTip) * s
                let headScale = s * Sprites.balloonHead / Sprites.chipSize
                emit(c, at: CGPoint(x: pt.x, y: pt.y - headUp * onHead), scale: rest + (headScale - rest) * onHead,
                     alpha: alpha * Float(1 - smooth(0.3, 0.55, p)))
            }
            // The balloon not before the pin is nearly on its head: lower down, the head would show over the pin's top.
            if p > 0.12 { emit(b, at: pt, scale: s, alpha: alpha * Float(smooth(0.12, 0.3, p)) ) }
        }
        /// A name's sprite, drawn at an offset from its place.
        func name(_ item: Item, side: NSTextAlignment, color: UIColor, colorKey: String) -> SpriteAtlas.Entry? {
            Sprites.label(atlas, text: item.name, color: color, colorKey: colorKey, dark: dark, align: side)
        }

        // Names flash when one takes a spot that it loses again a moment later. Moving across the map
        // or zooming in can't do that: places keep their distance or move apart, so a name that fits
        // now still fits a moment on, and names come up as soon as there's room, however fast the map
        // goes. Zooming out and turning bring places together by the frame. So while the map does
        // either quickly, and for a moment after, nothing new takes room: no name comes up or changes
        // sides, and no dot grows back into a pin. What's showing holds on for as long as it fits.
        //
        // The other way a name loses its spot is a place arriving under it (Apple's places load as
        // the map moves). While the map moves fast, in any way, such a place waits (`rushed`).
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        if sinceLast < 0.1, lastScale > 0 {
            let per = 1 / max(sinceLast, 1.0 / 240)
            let zoomRate = log(Double(sx) / lastScale) * per                        // e-folds a second; out is negative
            var turn = abs(view.north - lastNorth); if turn > .pi { turn = 2 * .pi - turn }
            let slid = lastMiddle.map { let p = project($0); return Double(hypot(p.x - middle.x, p.y - middle.y)) } ?? 0
            if zoomRate < -0.45 || turn * per > 0.6 { lastRush.zoom = now }
            if abs(zoomRate) > 0.45 || turn * per > 0.6 || slid * per > 650 { lastRush.any = now }
        }
        lastMiddle = view.mapPoint(at: middle)
        var rushed = now - lastRush.any < 0.3, crowding = now - lastRush.zoom < 0.12
        #if DEBUG
        // DMAPS_NAMES, to compare: "old" (names whenever there's room, except in a fast zoom out),
        // "wait" (none while the map moves fast in any way).
        if Self.namesMode == "old" { rushed = false; crowding = Double(sx) < lastScale * 0.992 }
        if Self.namesMode == "wait" { crowding = rushed }
        #endif
        // The map has come to rest. Until then a name that's showing may pass under the buttons, as
        // the map itself does (dropped there, it flashed: out at the button, back in past it). Once
        // the map rests, one that has stopped under a button finds another spot.
        let still = now - lastMoved > 0.25
        if rushed || crowding || (!still && now - lastMoved < 0.4) { animating = true }
        let margin: CGFloat = 80
        let visible = bounds.insetBy(dx: -margin, dy: -margin)
        let chosen = selected?.key
        let chip = Sprites.chipSize
        func dotBox(_ pt: CGPoint) -> CGRect {
            let m = chip * Self.miniScale + 2
            return CGRect(x: pt.x - m / 2, y: pt.y - m / 2, width: m, height: m)
        }

        // Every place shows at least as a mini dot, so reserve those spots up front: no name,
        // and no other pin, may land on one, even one whose pin is laid out later. (Not for
        // places on their way out: their spots are free.)
        var dots = CollisionGrid(cell: 48)
        var points: [CGPoint] = []
        points.reserveCapacity(items.count)
        var leavingDone = false
        // While the map rushes, a place that isn't showing yet waits if its spot is under a name
        // that is: it would push the name out, in the middle of the movement.
        var shownNames = CollisionGrid(cell: 48)
        if rushed {
            for item in items where !item.leaving {
                guard let l = looks[item.key], l.named else { continue }
                let pt = project(item.point)
                shownNames.insert(CGRect(x: pt.x + l.offset.x, y: pt.y + l.offset.y, width: item.labelSize.width + Sprites.halo * 2 + 1, height: item.labelSize.height + Sprites.halo * 2))
            }
        }
        var waiting: Set<Int> = []
        // A saved place always gets its full pin: a lesser place whose dot would sit under one isn't
        // drawn while it would. (Otherwise, where Apple's places are dense, a saved place is hemmed in
        // by their dots and never shows as more than a dot itself.) The list is highest first, so
        // the saved places' spots are all known before the first lesser place is come to.
        var savedSpots = CollisionGrid(cell: 48)
        var buried: Set<Int> = []
        for (i, item) in items.enumerated() {
            let pt = project(item.point)
            points.append(pt)
            guard !item.leaving, item.key != chosen, visible.contains(pt) else { continue }
            if item.ours, item.starred, item.priority >= 20_000 {
                savedSpots.insert(CGRect(x: pt.x - chip / 2, y: pt.y - chip / 2, width: chip, height: chip))
            } else if item.station == nil, !savedSpots.isFree(dotBox(pt)) {
                buried.insert(i)
                continue
            }
            if rushed, looks[item.key] == nil, !shownNames.isFree(dotBox(pt)) { waiting.insert(i); continue }
            dots.insert(dotBox(pt))
        }

        // Where the user is. The dot takes its spot before anything else: names keep off it, a pin
        // that would touch it is a mini dot, and a mini dot that would still touch it isn't drawn.
        var under: [SpriteInstance] = [], over: [SpriteInstance] = []

        var transit: [SpriteInstance] = []
        // The subway's lines, laid out afresh each frame in screen pixels: always sharp, one width
        // on screen at every zoom, and in step with the map. Each run is a strip of two vertices a
        // point, a pixel wider than the line each side for the smoothed edge; where lines share a
        // street each sits its own width to one side.
        var track: [LineVertex] = []
        if subway {
            let w = Subway.width(at: Double(sx)), half = Float(w / 2) * scale, out = Float(w / 2 + 1)
            let step = w + 1        // side by side, a point of the map between them
            let corners = [CGPoint.zero, CGPoint(x: bounds.width, y: 0), CGPoint(x: 0, y: bounds.height), CGPoint(x: bounds.width, y: bounds.height)].map(view.mapPoint(at:))
            let xs = corners.map(\.x), ys = corners.map(\.y), margin = 8 / Double(sx)
            let seen = MKMapRect(x: xs.min()! - margin, y: ys.min()! - margin, width: xs.max()! - xs.min()! + 2 * margin, height: ys.max()! - ys.min()! + 2 * margin)
            var pts: [SIMD2<Float>] = []
            for run in Subway.runs where run.box.intersects(seen) || run.box.width == 0 || run.box.height == 0 {
                let n = run.points.count
                guard n > 1 else { continue }
                pts.removeAll(keepingCapacity: true)
                for p in run.points {
                    let dx = p.x - ox, dy = p.y - oy
                    pts.append(SIMD2(Float(ma * dx + mb * dy), Float(mc * dx + md * dy)))
                }
                func across(_ i: Int) -> (normal: SIMD2<Float>, miter: Float) {
                    let a = pts[max(i - 1, 0)], b = pts[i], c = pts[min(i + 1, n - 1)]
                    var d0 = b - a, d1 = c - b
                    let l0 = (d0 * d0).sum().squareRoot(), l1 = (d1 * d1).sum().squareRoot()
                    // (Unit directions in and out; at an end, or a doubled point, the one there is for both.)
                    if l0 >= 1e-6 { d0 /= l0 }
                    if l1 >= 1e-6 { d1 /= l1 }
                    if l0 < 1e-6 { d0 = d1 }
                    if l1 < 1e-6 { d1 = d0 }
                    var t = d0 + d1
                    let lt = (t * t).sum().squareRoot()
                    t = lt < 1e-6 ? d0 : t / lt
                    // Wider at a bend, so the line keeps its width through it (within reason, at a sharp one).
                    let cosHalf = max(0.5, ((1 + (d0 * d1).sum()) / 2).squareRoot())
                    return (SIMD2(t.y, -t.x), 1 / cosHalf)
                }
                if let offsets = run.offsets {
                    let moved = (0..<n).map { i -> SIMD2<Float> in offsets[i] == 0 ? pts[i] : pts[i] + across(i).normal * Float(offsets[i] * Double(step)) }
                    pts = moved
                }
                let first = track.count
                for i in 0..<n {
                    let (normal, miter) = across(i)
                    let reach = normal * (out * miter)
                    track.append(LineVertex(position: (pts[i] + reach) * scale, across: out * scale, half: half, color: run.rgba))
                    track.append(LineVertex(position: (pts[i] - reach) * scale, across: -out * scale, half: half, color: run.rgba))
                }
                // One strip for all of it: runs are joined by triangles with no area.
                if first > 0 {
                    track.insert(track[first], at: first)
                    track.insert(track[first - 1], at: first)
                }
            }
        }
        let stationFade = subway ? Subway.fade(Double(sx), to: Subway.dotsAt) : 0
        var meBox: CGRect?, meCore: CGRect?
        meOnScreen = false
        if let me {
            var at = meShown ?? me.point
            let off = hypot(me.point.x - at.x, me.point.y - at.y) * Double(sx)      // screen points to go
            if off > 0.3, off < 400 {
                let k = Double(min(1, dt * 7))
                at = MKMapPoint(x: at.x + (me.point.x - at.x) * k, y: at.y + (me.point.y - at.y) * k)
                animating = true
            } else {
                at = me.point
            }
            meShown = at
            let pt = project(at)
            // How sure the fix is, once that's wider than the dot.
            let sure = CGFloat(me.accuracy * MKMapPointsPerMeterAtLatitude(at.coordinate.latitude)) * sx
            let wantHalo = sure > Sprites.meDot ? min(sure, 2000) : 0
            if abs(wantHalo - haloRadius) > 0.5 { haloRadius += (wantHalo - haloRadius) * CGFloat(min(1, dt * 7)); animating = true } else { haloRadius = wantHalo }
            if bounds.insetBy(dx: -max(Sprites.meReach, haloRadius), dy: -max(Sprites.meReach, haloRadius)).contains(pt) {
                meOnScreen = true
                let r = Sprites.meDot / 2
                meCore = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                meBox = meCore!.insetBy(dx: -4, dy: -4)
                dots.insert(meBox!)
                if haloRadius > 1, let h = Sprites.meHalo(atlas) {
                    let s = haloRadius * 2 / Sprites.meHalo
                    under.append(instance(h, at: pt, sx: s, sy: s, alpha: 1))
                }
                // The beam: turns the short way round to each new heading, and is wider the less sure it is.
                var wantAlpha: Float = 0
                if let heading {
                    wantAlpha = 1
                    let want = view.north + heading.degrees * .pi / 180
                    var d = (want - beam.angle).truncatingRemainder(dividingBy: 2 * .pi)
                    if d > .pi { d -= 2 * .pi } else if d < -.pi { d += 2 * .pi }
                    if beam.alpha < 0.02 || abs(d) < 0.004 { beam.angle = want } else { beam.angle += d * Double(min(1, dt * 12)); animating = true }
                    let halfAngle = max(22, min(60, heading.accuracy)) * .pi / 180
                    let wantWidth = Float(tan(halfAngle) / tan(.pi / 6))
                    if abs(wantWidth - beam.width) > 0.01, beam.alpha > 0.02 { beam.width += (wantWidth - beam.width) * min(1, dt * 6); animating = true } else { beam.width = wantWidth }
                }
                if abs(wantAlpha - beam.alpha) > 0.02 { beam.alpha += (wantAlpha - beam.alpha) * min(1, dt * 8); animating = true } else { beam.alpha = wantAlpha }
                if beam.alpha > 0.01, let b = Sprites.meBeam(atlas) {
                    under.append(instance(b, at: pt, sx: CGFloat(beam.width), turn: beam.angle, alpha: beam.alpha))
                }
                if let d = Sprites.me(atlas) { over.append(instance(d, at: pt, alpha: 1)) }
            }
        }

        // Places already on screen come first (in their usual order), then newcomers: something coming
        // into view while panning can never push out one already shown.
        var order: [Int] = []
        order.reserveCapacity(items.count)
        var late: [Int] = []
        for (i, item) in items.enumerated() {
            guard visible.contains(points[i]) || item.key == chosen else {
                looks[item.key] = nil   // off screen: it fades in afresh when it comes back
                continue
            }
            // Stations come in once the map is close enough to tell them apart.
            if item.station != nil, item.key != chosen, stationFade <= 0.01 { looks[item.key] = nil; continue }
            if waiting.contains(i) { continue }
            if buried.contains(i) { looks[item.key] = nil; continue }
            if item.key == chosen || looks[item.key]?.shown == true { order.append(i) } else { late.append(i) }
        }
        let staying = order.count
        order += late

        // What each place draws with, and the room it would take. If one of its sprites can't be made
        // yet this frame (see SpriteAtlas), the place waits a frame: it takes no room, and nothing
        // about it moves on meanwhile.
        struct Plan {
            var look: Look?
            var chip: SpriteAtlas.Entry?
            var balloon: SpriteAtlas.Entry?
            var iconBox = CGRect.zero
            var nameSize = CGSize.zero
            var fits = false
            var name: (box: CGRect, side: NSTextAlignment)?
        }
        var plans = [Plan](repeating: Plan(), count: items.count)
        // (The room a small dot takes, as for any place: a name beside it then starts clear of it.)
        let stationBox = Sprites.chipSize * Self.miniScale + 2
        let head = Sprites.balloonHead, tip = Sprites.balloonTip, halo = Sprites.halo
        var onScreen: [(emoji: String, closed: Bool, star: Bool)] = []   // the look of every pin in view
        for i in order {
            let item = items[i], pt = points[i]
            let look: Look
            if let l = looks[item.key] { look = l } else { look = Look(); looks[item.key] = look }
            plans[i].look = look
            if item.leaving { continue }
            let picked = item.key == chosen
            guard let chipSprite = pinSprite(item) else { continue }
            let balloon = picked || look.pop > 0.001 ? Sprites.balloon(atlas, emoji: item.emoji, dark: dark, closed: item.closed, warm: warm, star: item.starred) : nil
            if picked, balloon == nil { continue }
            plans[i].chip = chipSprite
            plans[i].balloon = balloon
            if bounds.contains(pt), !onScreen.contains(where: { $0.emoji == item.emoji && $0.closed == item.closed && $0.star == item.starred }) { onScreen.append((item.emoji, item.closed, item.starred)) }
            // The box it claims: the balloon when selected, the round pin otherwise.
            plans[i].iconBox = picked ? CGRect(x: pt.x - head / 2, y: pt.y - head - tip, width: head, height: head + tip)
                                      : item.station != nil ? CGRect(x: pt.x - stationBox / 2, y: pt.y - stationBox / 2, width: stationBox, height: stationBox)
                                      : CGRect(x: pt.x - chip / 2, y: pt.y - chip / 2, width: chip, height: chip)
            plans[i].nameSize = CGSize(width: item.labelSize.width + halo * 2 + 1, height: item.labelSize.height + halo * 2)
        }

        // Room is handed out in turns, so that moving the map never takes away a pin, or a name, that
        // has its place:
        //   1. pins already showing, highest first, each with its name where the name already is;
        //   2. those of their names that need a new spot;
        //   3. pins coming in, and their names, wherever nothing is.
        // While the map isn't zooming, places keep their distance from each other, so the only thing
        // that can newly land on a showing pin is a name (one sliding in from the screen's edge, or
        // changing sides): then the name is what gives way. Zooming out brings places together, and
        // there the lesser pin goes, as it always has.
        // Turning the map does the same as zooming: pins stay upright, so their boxes swing into each other.
        let zooming = abs(Double(sx) / max(lastScale, 1e-12) - 1) > 0.002 || abs(view.north - lastNorth) > 0.002
        // A quick zoom out (a two-finger tap, the map fitting a search) is over in a few frames, and
        // crowds everything together on the way: a name that isn't showing yet waits for it to end,
        // rather than coming up half way through and giving way again as it finishes.
        var pins = CollisionGrid(cell: 48), names = CollisionGrid(cell: 48), held = CollisionGrid(cell: 48)
        if let meBox { pins.insert(meBox) }
        let blocked = meBox.map { obstacles + [$0] } ?? obstacles
        if !zooming {
            for i in order[..<staying] where plans[i].chip != nil && items[i].key != chosen { held.insert(plans[i].iconBox) }
        }
        func placePin(_ i: Int, new: Bool) -> Bool {
            let box = plans[i].iconBox
            // A station's dot is always there (it's small, and on its line): only its name looks for room.
            if items[i].station != nil { pins.insert(box); return true }
            // Showing: may overlap its neighbours a little before it gives way. New: needs clear space.
            let slack = new ? -Self.enter : Self.stay
            let room = box.insetBy(dx: slack, dy: slack)
            guard pins.isFree(room), !(new || zooming) || names.isFree(room),
                  dots.isFree(box.insetBy(dx: max(slack, 0), dy: max(slack, 0)), except: dotBox(points[i])) else {
                // Places never disappear: with no room it's a mini dot, and that much room it does take.
                let m = chip * Self.miniScale
                pins.insert(CGRect(x: points[i].x - m / 2, y: points[i].y - m / 2, width: m, height: m))
                return false
            }
            pins.insert(box)
            return true
        }
        /// Finds room for a place's name: right of the pin, else left, else below. `staying`: only
        /// where it is now, which it may hold a little closer to its neighbours than a name arriving.
        /// Text reads toward its place: left-aligned on the right, right-aligned on the left, centered below.
        func placeName(_ i: Int, staying: Bool) {
            if !staying, crowding { return }
            if items[i].station != nil, Double(sx) < Subway.namesAt { return }
            let pt = points[i], iconBox = plans[i].iconBox, size = plans[i].nameSize
            var wasOn = plans[i].look?.named == true ? plans[i].look?.side : nil
            #if DEBUG
            if Self.namesMode == "old" { wasOn = plans[i].look?.side }
            #endif
            let spots: [(CGPoint, NSTextAlignment)] = [
                (CGPoint(x: iconBox.maxX + 1, y: pt.y - size.height / 2), .left),
                (CGPoint(x: iconBox.minX - 1 - size.width, y: pt.y - size.height / 2), .right),
                (CGPoint(x: pt.x - size.width / 2, y: iconBox.maxY), .center)]
            for (corner, side) in spots where (side == wasOn) == staying {
                let box = CGRect(origin: corner, size: size)
                // A name starts out wholly on screen (one already showing may slide off the edge with
                // its place), and none sits under the buttons.
                if !staying, box.minX < 2 || box.maxX > bounds.width - 2 { continue }
                if !staying || still, obstacles.contains(where: { $0.insetBy(dx: -4, dy: -4).intersects(box) }) { continue }
                let gap = staying ? max(1, Self.labelGap - Self.stay) : Self.labelGap + Self.enter
                let room = box.insetBy(dx: -gap, dy: -gap / 2)
                guard pins.isFree(room, except: iconBox), held.isFree(room, except: iconBox), names.isFree(room), dots.isFree(box) else { continue }
                plans[i].name = (box, side)
                names.insert(box.insetBy(dx: -Self.labelGap, dy: -Self.labelGap / 2))
                return
            }
        }
        /// The selected place always has its name: under the balloon's tip, nudged sideways to stay on
        /// screen, or beside the tip if a button is in the way there. Everything else goes around it.
        func placePickedName(_ i: Int) {
            let pt = points[i], size = plans[i].nameSize
            var below = CGPoint(x: pt.x - size.width / 2, y: pt.y + Sprites.balloonDot / 2 + 1)   // clear of the dot on the place
            if pt.x > 0, pt.x < bounds.width, size.width < bounds.width - 8 {
                below.x = max(4, min(bounds.width - 4 - size.width, below.x))
            }
            var choice = (box: CGRect(origin: below, size: size), side: NSTextAlignment.center)
            for (corner, side) in [(below, NSTextAlignment.center),
                                   (CGPoint(x: pt.x - 10 - size.width, y: pt.y - size.height / 2 - 4), .right),
                                   (CGPoint(x: pt.x + 10, y: pt.y - size.height / 2 - 4), .left)] {
                let box = CGRect(origin: corner, size: size)
                if blocked.contains(where: { $0.insetBy(dx: -4, dy: -4).intersects(box) }) { continue }
                if side == .center || (box.minX >= 2 && box.maxX <= bounds.width - 2) { choice = (box, side); break }
            }
            plans[i].name = choice
            pins.insert(choice.box.insetBy(dx: -Self.labelGap, dy: -Self.labelGap / 2))
        }
        for i in order[..<staying] where plans[i].chip != nil {
            if items[i].key == chosen {
                plans[i].fits = true
                pins.insert(plans[i].iconBox)
                placePickedName(i)
            } else {
                plans[i].fits = placePin(i, new: false)
                if plans[i].fits { placeName(i, staying: true) }
            }
        }
        for i in order[..<staying] where plans[i].fits && plans[i].name == nil { placeName(i, staying: false) }
        for i in order[staying...] where plans[i].chip != nil {
            // A dot stays a dot through a quick zoom out or turn (it would be a pin for a moment, and a dot again).
            if crowding, let l = plans[i].look, l.alpha > 0.5, l.mini > 0.5, items[i].key != chosen {
                let m = chip * Self.miniScale
                pins.insert(CGRect(x: points[i].x - m / 2, y: points[i].y - m / 2, width: m, height: m))
                continue
            }
            plans[i].fits = placePin(i, new: true)
            guard plans[i].fits else { continue }
            placeName(i, staying: true)
            if plans[i].name == nil { placeName(i, staying: false) }
        }

        // The subway's trains, as bullets set side by side along each stretch of track (upright,
        // reading left to right), under everything of ours. They give way to pins, names and each
        // other: one comes and goes with a fade as the room for it does.
        if subway {
            let zoom = Double(sx), seen = bounds.insetBy(dx: -24, dy: -24)
            let letters = Subway.fade(zoom, to: Subway.bulletsAt)
            var live = Set<Int>()
            if letters > 0.01 {
                let level = Int(floor(log2(zoom)))
                var taken: [CGPoint] = []
                let step = Subway.bulletStep, size = Subway.bulletSize
                for (n, spot) in Subway.spots(zoom: zoom).enumerated() {
                    let pt = project(spot.at)
                    guard seen.contains(pt) else { continue }
                    let run = Subway.runs[spot.run]
                    // The track's direction on screen, turned to read left to right (top to bottom when upright).
                    var dx = CGFloat(ma * spot.dx + mb * spot.dy), dy = CGFloat(mc * spot.dx + md * spot.dy)
                    let d = max(hypot(dx, dy), 1e-9)
                    dx /= d; dy /= d
                    if dx < -0.001 || (abs(dx) <= 0.001 && dy < 0) { dx = -dx; dy = -dy }
                    let first = -step * CGFloat(run.routes.count - 1) / 2
                    let centers = run.routes.indices.map { i -> CGPoint in
                        let along = first + step * CGFloat(i)
                        return CGPoint(x: pt.x + dx * along, y: pt.y + dy * along)
                    }
                    let key = (level &* 100_003) &+ n
                    let showing = (bulletLooks[key] ?? 0) > 0.01
                    // One that's showing holds on a little closer to its neighbours than one arriving.
                    let gap: CGFloat = showing ? 0 : 4
                    let clear = centers.allSatisfy { c in
                        let box = CGRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size).insetBy(dx: -gap, dy: -gap)
                        return pins.isFree(box) && names.isFree(box) && !taken.contains { abs($0.x - c.x) < step && abs($0.y - c.y) < step }
                            && !obstacles.contains { $0.intersects(box) }
                    }
                    if clear { taken += centers }
                    var a = bulletLooks[key] ?? 0
                    ease(&a, to: clear ? 1 : 0, rate: 10)
                    guard a > 0.01 else { continue }
                    bulletLooks[key] = a
                    live.insert(key)
                    for (i, c) in centers.enumerated() {
                        guard let e = Subway.bullet(atlas, run: run, index: i) else { continue }
                        let p = CGPoint(x: CGFloat((Float(c.x) * scale).rounded() / scale), y: CGFloat((Float(c.y) * scale).rounded() / scale))
                        transit.append(instance(e, at: p, alpha: a * letters))
                    }
                }
            }
            for k in bulletLooks.keys where !live.contains(k) { bulletLooks[k] = nil }
        }

        // One subtle stock color for every name, leaning blue like the map under it: on the dark map,
        // half way from a light blue-gray to the slate blue of Apple's street names (0.41, 0.46, 0.56);
        // dark on the light one. A closed place's name is the same hue, fainter.
        let stock = dark ? UIColor(red: 0.575, green: 0.635, blue: 0.75, alpha: 1) : UIColor(red: 0.22, green: 0.27, blue: 0.38, alpha: 1)
        let faint = dark ? UIColor(red: 0.36, green: 0.41, blue: 0.52, alpha: 1) : UIColor(red: 0.55, green: 0.59, blue: 0.68, alpha: 1)

        for i in order {
            let item = items[i], pt = points[i], plan = plans[i]
            guard let look = plan.look else { continue }
            let picked = item.key == chosen

            // On its way out: fades where it was, name and all, and takes no room.
            if item.leaving {
                ease(&look.alpha, to: 0)
                ease(&look.name, to: 0)
                if look.alpha <= 0.01 { leavingDone = true; continue }
                if let c = pinSprite(item) {
                    emitPin(chip: c, balloon: look.pop > 0.02 ? Sprites.balloon(atlas, emoji: item.emoji, dark: dark, closed: item.closed, warm: warm, star: item.starred) : nil,
                            at: pt, pop: look.pop, mini: look.mini, alpha: look.alpha)
                }
                if let side = look.side, look.name > 0.01, let l = name(item, side: side, color: look.color, colorKey: look.colorKey) {
                    emit(l, at: CGPoint(x: pt.x + look.offset.x, y: pt.y + look.offset.y), alpha: min(look.name, look.alpha))
                }
                continue
            }

            guard let chipSprite = plan.chip else { continue }
            let balloon = plan.balloon, iconBox = plan.iconBox, fits = plan.fits
            look.named = fits && plan.name != nil
            look.shown = fits && !picked

            // Places never disappear: one with no room shrinks to a mini dot (as Apple Maps does) and
            // only its name gives way. (Which of Apple's are on the map at a zoom is ApplePOIStore's say.)
            // (Except right under the user's dot: there even a mini dot would touch it.)
            let m = chip * Self.miniScale
            let underMe = !fits && !picked && meCore?.intersects(CGRect(x: pt.x - m / 2, y: pt.y - m / 2, width: m, height: m)) == true
            ease(&look.alpha, to: underMe ? 0 : 1)
            ease(&look.mini, to: fits ? 0 : 1, rate: 14)
            #if DEBUG
            if DebugHUD.enabled, !picked {
                notePin(look, full: fits, now: now); noteName(look, wanted: fits && plan.name != nil, now: now)
            }
            #endif

            // Selected: it springs up into a balloon, tip on the place, and the round pin shrinks away
            // under it. Deselected: back down, without the bounce.
            let target: Float = picked ? 1 : 0
            if look.pop != target || look.popSpeed != 0 {
                let (k, c): (Float, Float) = picked ? (260, 19) : (520, 46)   // stiffness, damping
                // A late frame moves it on by one frame's worth, no more: the tap that starts this also
                // opens the place's page, and the frame that pays for that would skip the lift-off.
                var left = min(dt, 1.0 / 60)
                while left > 0 {
                    let h = min(left, 1.0 / 240)
                    look.popSpeed += (-k * (look.pop - target) - c * look.popSpeed) * h
                    look.pop += look.popSpeed * h
                    left -= h
                }
                if abs(look.pop - target) < 0.003, abs(look.popSpeed) < 0.05 { look.pop = target; look.popSpeed = 0 } else { animating = true }
                // A point of the balloon's height, or half a point a frame.
                if abs(look.pop - target) > 0.02 || abs(look.popSpeed) > 0.6 { moving = true }
            }
            emitPin(chip: chipSprite, balloon: balloon, at: pt, pop: look.pop, mini: look.mini,
                    alpha: item.station != nil && !picked ? look.alpha * stationFade : look.alpha)

            guard fits else {
                // No room for the name either.
                ease(&look.name, to: 0)
                if let side = look.side, look.name > 0.01, let l = name(item, side: side, color: look.color, colorKey: look.colorKey) {
                    emit(l, at: CGPoint(x: pt.x + look.offset.x, y: pt.y + look.offset.y), alpha: min(look.name, look.alpha))
                } else if look.name <= 0.01 { look.side = nil }
                look.old = nil
                if underMe { continue }
                newPlaced.append((item.key, item.mark, CGRect(x: pt.x - m / 2, y: pt.y - m / 2, width: m, height: m).insetBy(dx: -6, dy: -6)))
                continue
            }

            let color = item.closed ? faint : stock, colorKey = item.closed ? "tertiary" : "stock"
            if let (box, side) = plan.name {
                let offset = CGPoint(x: box.minX - pt.x, y: box.minY - pt.y)
                var at = offset
                if let was = look.side, look.name > 0.05 {
                    let dx = offset.x - look.offset.x, dy = offset.y - look.offset.y
                    if was == side, abs(dx) <= 24, abs(dy) <= 24 {
                        // The same side, a little way off (under the balloon as it springs up, back
                        // under the pin as it goes down): the name slides there with the pin. (Faded
                        // out and in so close together, it read as the text doubled.)
                        if abs(dx) > 0.5 || abs(dy) > 0.5 {
                            let k = CGFloat(min(1, dt * 16))
                            at = CGPoint(x: look.offset.x + dx * k, y: look.offset.y + dy * k)
                            animating = true
                            if abs(dx) > 2 || abs(dy) > 2 { moving = true }
                        }
                    } else if was != side || abs(dy) > 4 {
                        // Changing sides: the name fades out where it was while it fades in at its new spot.
                        look.old = (look.offset, was, look.color, look.colorKey, look.name)
                        look.name = 0
                        #if DEBUG
                        flicker.sides += 1
                        #endif
                    }
                }
                // The spot is the name's from now on, even if its picture has to wait a frame to be
                // drawn (see SpriteAtlas): otherwise it would have to win the spot again as a newcomer.
                look.side = side; look.offset = at; look.color = color; look.colorKey = colorKey
                if let l = name(item, side: side, color: color, colorKey: colorKey) {
                    ease(&look.name, to: 1)
                    emit(l, at: CGPoint(x: pt.x + at.x, y: pt.y + at.y), alpha: min(look.name, look.alpha))
                }
            } else {
                ease(&look.name, to: 0)
                if let was = look.side, look.name > 0.01, let l = name(item, side: was, color: look.color, colorKey: look.colorKey) {
                    emit(l, at: CGPoint(x: pt.x + look.offset.x, y: pt.y + look.offset.y), alpha: min(look.name, look.alpha))
                } else if look.name <= 0.01 { look.side = nil }
            }
            if var old = look.old {
                ease(&old.alpha, to: 0, rate: 9)
                look.old = old.alpha > 0.01 ? old : nil
                if old.alpha > 0.01, let l = name(item, side: old.side, color: old.color, colorKey: old.colorKey) {
                    emit(l, at: CGPoint(x: pt.x + old.offset.x, y: pt.y + old.offset.y), alpha: min(old.alpha, look.alpha))
                }
            }
            let reach: CGFloat = item.station != nil && !picked ? -13 : -8      // a dot is a small thing to tap
            newPlaced.append((item.key, item.mark, iconBox.insetBy(dx: reach, dy: reach).union(plan.name?.box ?? iconBox)))
        }
        placed = newPlaced
        #if DEBUG
        let total = flicker.brief + flicker.back + flicker.sides + flicker.pins
        if DebugHUD.enabled, total != flicker.said, now - flicker.at > 0.5 {
            flicker.said = total; flicker.at = now
            debugMark("flicker names brief \(flicker.brief) back \(flicker.back) sides \(flicker.sides) pins \(flicker.pins)")
        }
        #endif
        // Places that have finished fading out are dropped, and the rest laid out once more without them.
        if leavingDone { itemsDirty = true; animating = true }
        lastScale = Double(sx)
        lastNorth = view.north
        // Sprites that had to wait for the next frame (see SpriteAtlas): there has to be a next frame.
        if atlas.starved { animating = true }
        // The balloon a pin turns into when it's tapped is drawn ahead of the tap, one a frame while
        // nothing else is going on. (It's a few milliseconds of drawing, and it used to fall in the
        // frame of the tap, on top of everything that opens the place.)
        if !animating, let next = onScreen.first(where: { !Sprites.hasBalloon(atlas, emoji: $0.emoji, dark: dark, closed: $0.closed, warm: warm, star: $0.star) }) {
            _ = Sprites.balloon(atlas, emoji: next.emoji, dark: dark, closed: next.closed, warm: warm, star: next.star)
            animating = true
        }

        // Front-most last: the list is highest priority first, so draw it reversed.
        sprites.reverse()
        // The user's beam goes under everything and the dot over everything.
        if !under.isEmpty || !over.isEmpty || !transit.isEmpty { sprites = transit + under + sprites + over }
        guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        if !track.isEmpty, let linePipeline {
            enc.setRenderPipelineState(linePipeline)
            let buf = device!.makeBuffer(bytes: track, length: MemoryLayout<LineVertex>.stride * track.count)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            var vp = SIMD2(Float(drawableSize.width), Float(drawableSize.height))
            enc.setVertexBytes(&vp, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: track.count)
        }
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
        isMoving = moving || camera != frameSync.reported
        wasAnimating = animating
        if animationLink.isPaused == animating { animationLink.isPaused = !animating }
    }
}

/// Must match `LineVertex` in PlaceLayer.metal.
private struct LineVertex {
    var position: SIMD2<Float>
    var across: Float
    var half: Float
    var color: SIMD4<Float>
}

/// Must match `Sprite` in PlaceLayer.metal.
private struct SpriteInstance {
    var rect: SIMD4<Float>
    var uv: SIMD4<Float>
    var spin: SIMD4<Float>   // cos, sin, and the pivot in pixels
    var alpha: Float
    var page: Float
}

/// Boxes already placed this frame, bucketed by screen area so each check only looks nearby.
private struct CollisionGrid {
    let cell: CGFloat
    private var buckets: [Int: [CGRect]] = [:]

    init(cell: CGFloat) { self.cell = cell }

    private func cells(_ r: CGRect, _ body: (Int) -> Bool) -> Bool {
        let x0 = Int(floor(r.minX / cell)), x1 = Int(floor(r.maxX / cell))
        let y0 = Int(floor(r.minY / cell)), y1 = Int(floor(r.maxY / cell))
        for x in x0...x1 { for y in y0...y1 { if !body(x &* 73_856_093 ^ y &* 19_349_663) { return false } } }
        return true
    }

    func isFree(_ r: CGRect, except own: CGRect? = nil) -> Bool {
        cells(r) { c in buckets[c]?.contains(where: { $0 != own && $0.intersects(r) }) != true }
    }

    mutating func insert(_ r: CGRect) {
        var keys: [Int] = []
        _ = cells(r) { keys.append($0); return true }
        for c in keys { buckets[c, default: []].append(r) }
    }
}
