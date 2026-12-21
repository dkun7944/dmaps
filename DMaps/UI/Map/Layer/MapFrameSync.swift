import MapKit
import ObjectiveC
import QuartzCore
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Keeps drawing that sits over an MKMapView glued to the map, frame for frame.
///
/// Three facts about MapKit decide how. All were measured on an iPhone and in the simulator by reading
/// back the map's finished frames and the time each frame reached the screen (Debug/SyncProbe.swift).
///
/// 1. **When.** The map draws a frame on its display tick, on the main thread, and presents it with the
///    main thread's Core Animation transaction. A frame of ours presented in that same transaction
///    reaches the screen together with it. So we draw exactly when the map does: `onFrame` is called
///    each time the map's Metal layer starts a frame.
/// 2. **With which camera.** The camera MKMapView reports is not always the one in the picture. While a
///    finger pans or pinches, and while the map coasts afterwards, each frame shows the camera reported
///    at the map's *previous* frame: MKMapView runs one frame ahead of its own picture (5 to 25 points
///    in an ordinary drag). During a programmatic move (`setRegion(animated:)`) the frame shows the
///    camera reported at that frame. Both hold on the phone and in the simulator.
/// 3. **MapKit knows.** It places its own annotation views with the camera in the picture, to the pixel.
///
/// So the camera reported at each of the map's frames is kept, and for every frame of ours the one
/// that puts two invisible annotations where MapKit has just put them is used. That keeps the exact
/// numbers (annotation views are rounded to whole pixels) and lets MapKit say which frame they belong to.
@MainActor
final class MapFrameSync {
    /// A flat view of the map, turned any way: the map point at the map view's top-left corner, and
    /// the matrix that takes a step in map points to a step in screen points (a scale, and a turn
    /// when the map isn't north-up).
    struct Camera: Hashable {
        var x: Double, y: Double
        var a: Double, b: Double, c: Double, d: Double

        func point(_ m: MKMapPoint) -> CGPoint {
            let dx = m.x - x, dy = m.y - y
            return CGPoint(x: a * dx + b * dy, y: c * dx + d * dy)
        }
        /// The map point at a spot on screen.
        func mapPoint(at s: CGPoint) -> MKMapPoint {
            let det = a * d - b * c
            return MKMapPoint(x: x + (d * Double(s.x) - b * Double(s.y)) / det, y: y + (-c * Double(s.x) + a * Double(s.y)) / det)
        }
        /// Screen points per map point.
        var scale: Double { (a * d - b * c).squareRoot() }
        /// Which way north is on screen, clockwise from up, in radians (0 when the map is north-up).
        var north: Double { atan2(-b, d) }
        /// The same view with everything on screen moved by `s` points.
        func moved(by s: CGPoint) -> Camera {
            let det = a * d - b * c
            var n = self
            n.x -= (d * Double(s.x) - b * Double(s.y)) / det
            n.y -= (-c * Double(s.x) + a * Double(s.y)) / det
            return n
        }
    }

    /// Called on the main thread when the map starts a frame, inside the map's own display tick.
    var onFrame: (() -> Void)?

    /// Fingers are on the map (see `TouchWatcher`).
    var fingersDown = false {
        didSet {
            // A touch on a still map: what follows is a gesture, whose frames run one behind.
            if fingersDown, Set(ring).count <= 1 { depth = 1 }
        }
    }

    private weak var map: MKMapView?
    private weak var mapLayer: CAMetalLayer?
    private weak var otherLayer: CAMetalLayer?
    /// The camera MKMapView reported at each of the map's last few frames, newest last.
    private var ring: [Camera] = []
    private var lastFrame: CFTimeInterval = 0
    /// How many of its own frames the map's picture is behind the reported camera right now: 0 or 1
    /// (2 is allowed for, never seen). Re-read from the anchors every frame the map moves.
    private(set) var depth = 0
    private let anchors = [Anchor(), Anchor()]
    /// After the anchors are moved, MapKit needs a moment to move their views: they're trusted again
    /// two map frames later, or a tenth of a second if the map isn't drawing.
    private var anchorsSettling = 0
    private var anchorsMoved: CFTimeInterval = 0

    init(map: MKMapView) {
        self.map = map
        Self.all.append(Weak(self))
        Self.install()
    }

    /// The map drew a frame a moment ago. False while the map is still (it stops drawing), and if its
    /// frames can't be seen at all: then the reported camera is used, and the layer redraws when MapKit
    /// says the region changed.
    var isLive: Bool { CACurrentMediaTime() - lastFrame < 0.25 }

    /// What MKMapView reports right now.
    var reported: Camera? {
        guard let map, map.bounds.width > 0, map.bounds.height > 0 else { return nil }
        let w = Double(map.bounds.width), h = Double(map.bounds.height)
        let o = MKMapPoint(map.convert(CGPoint.zero, toCoordinateFrom: map))
        let r = MKMapPoint(map.convert(CGPoint(x: w, y: 0), toCoordinateFrom: map))
        let l = MKMapPoint(map.convert(CGPoint(x: 0, y: h), toCoordinateFrom: map))
        // Map points per screen point, across and down; the camera is the inverse.
        let ux = (r.x - o.x) / w, uy = (r.y - o.y) / w, vx = (l.x - o.x) / h, vy = (l.y - o.y) / h
        let det = ux * vy - vx * uy
        guard det > 0, det.isFinite else { return nil }
        return Camera(x: o.x, y: o.y, a: vy / det, b: -vx / det, c: -uy / det, d: ux / det)
    }

    /// The camera the map's latest frame shows. Call once per frame drawn, while Core Animation commits
    /// (MapKit has placed its annotation views for the frame by then).
    func frameCamera() -> Camera? {
        guard let now = reported else { return nil }
        guard isLive, !ring.isEmpty else {
            // Still: the picture has caught up with the camera. Remembered, so the first frame of the
            // next movement has "the camera of the frame before" to draw.
            ring = [now]
            depth = fingersDown ? 1 : 0
            placeAnchors(now)
            return now
        }
        let candidates = Array(ring.reversed().prefix(3))     // by depth: 0, 1, 2
        depth = min(depth, candidates.count - 1)
        guard let seen = anchorPositions() else { return candidates[depth] }
        func miss(_ c: Camera) -> Double {
            seen.map { a in let p = c.point(a.mapPoint); return hypot(p.x - a.view.x, p.y - a.view.y) }.max() ?? 0
        }
        // Annotation views sit on whole pixels (a third of a point), so "there" is within 0.7 points.
        // The current answer stands while it fits, which keeps it steady when the candidates are close.
        let misses = candidates.map(miss)
        if misses[depth] <= 0.7 { return candidates[depth] }
        if let best = misses.indices.min(by: { misses[$0] < misses[$1] }), misses[best] <= 0.7 {
            depth = best
            return candidates[best]
        }
        // None fits (not seen in testing): take the nearest and slide it onto MapKit's views.
        let best = misses.indices.min(by: { misses[$0] < misses[$1] }) ?? depth
        let c = candidates[best]
        let dx = seen.map { $0.view.x - c.point($0.mapPoint).x }.reduce(0, +) / Double(seen.count)
        let dy = seen.map { $0.view.y - c.point($0.mapPoint).y }.reduce(0, +) / Double(seen.count)
        return c.moved(by: CGPoint(x: dx, y: dy))
    }

    private func mapStartedFrame() {
        guard let now = reported else { return }
        ring.append(now)
        if ring.count > 4 { ring.removeFirst() }
        lastFrame = CACurrentMediaTime()
        if anchorsSettling > 0 { anchorsSettling -= 1 }
        onFrame?()
    }

    // MARK: Anchors

    /// An annotation with nothing to see: MapKit keeps its view on the map's picture, which is the point.
    final class Anchor: NSObject, MKAnnotation {
        @objc dynamic var coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        var placed = false
    }

    /// The view for one of the anchors (for `mapView(_:viewFor:)`), or nil for any other annotation.
    static func view(for annotation: MKAnnotation, in map: MKMapView) -> MKAnnotationView? {
        guard annotation is Anchor else { return nil }
        let v = map.dequeueReusableAnnotationView(withIdentifier: "anchor") ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "anchor")
        v.annotation = annotation
        v.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        v.centerOffset = .zero
        v.isEnabled = false
        v.canShowCallout = false
        v.isUserInteractionEnabled = false
        v.displayPriority = .required
        v.collisionMode = .none
        v.isAccessibilityElement = false
        v.accessibilityElementsHidden = true
        return v
    }

    /// The map settled after moving: time to bring the anchors back into view if they've drifted off.
    func settled() {
        guard let now = reported else { return }
        placeAnchors(now)
    }

    /// Puts the anchors at two well-separated spots in view (so a pinch can't sit on both), unless
    /// they're still comfortably there.
    private func placeAnchors(_ camera: Camera) {
        guard let map else { return }
        let b = map.bounds, safe = b.insetBy(dx: b.width * 0.12, dy: b.height * 0.12)
        let fine = anchors.allSatisfy { a in a.placed && safe.contains(camera.point(MKMapPoint(a.coordinate))) && map.view(for: a) != nil }
        guard !fine else { return }
        for (a, f) in zip(anchors, [0.3, 0.7]) {
            a.coordinate = map.convert(CGPoint(x: b.width * f, y: b.height * f), toCoordinateFrom: map)
            if !a.placed { a.placed = true; map.addAnnotation(a) }
        }
        anchorsSettling = 2
        anchorsMoved = CACurrentMediaTime()
    }

    /// Where MapKit has each anchor's view right now, in the map view. Nil when they can't be trusted:
    /// just moved, no view yet, or out of sight.
    private func anchorPositions() -> [(mapPoint: MKMapPoint, view: CGPoint)]? {
        guard let map, anchorsSettling == 0 || CACurrentMediaTime() - anchorsMoved > 0.1 else { return nil }
        var out: [(MKMapPoint, CGPoint)] = []
        for a in anchors where a.placed {
            guard let v = map.view(for: a), let sup = v.superview else { continue }
            let p = sup.convert(v.center, to: map)
            guard map.bounds.contains(p) else { continue }
            out.append((MKMapPoint(a.coordinate), p))
        }
        return out.isEmpty ? nil : out
    }

    private func owns(_ layer: CAMetalLayer) -> Bool {
        if layer === mapLayer { return true }
        if layer === otherLayer { return false }
        guard let root = map?.layer else { return false }
        var l: CALayer? = layer
        for _ in 0..<24 {
            guard let cur = l else { break }
            if cur === root { mapLayer = layer; return true }
            l = cur.superlayer
        }
        otherLayer = layer
        return false
    }

    // MARK: Seeing the map's frames

    private struct Weak { weak var sync: MapFrameSync?; init(_ s: MapFrameSync) { sync = s } }
    private static var all: [Weak] = []
    private static var installed = false

    /// MapKit has no "I'm drawing a frame" callback, so this watches for its Metal layer asking for its
    /// next drawable, which it does once per frame on the main thread. (`nextDrawable` is public; only
    /// calls made by a layer inside the map view are acted on.)
    private static func install() {
        guard !installed else { return }
        installed = true
        let sel = #selector(CAMetalLayer.nextDrawable)
        guard let method = class_getInstanceMethod(CAMetalLayer.self, sel) else { return }
        typealias Original = @convention(c) (AnyObject, Selector) -> AnyObject?
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (AnyObject) -> AnyObject? = { layer in
            let drawable = original(layer, sel)
            if drawable != nil, Thread.isMainThread, let layer = layer as? CAMetalLayer {
                MainActor.assumeIsolated {
                    all.removeAll { $0.sync == nil }
                    for w in all { if let s = w.sync, s.owns(layer) { s.mapStartedFrame() } }
                }
            }
            return drawable
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}

/// Reports fingers going down on and lifting off a view, without getting in any other recognizer's way.
/// (A touch lands a few frames before a pan starts moving the map: time to get ready.)
final class TouchWatcher: UIGestureRecognizer {
    var onChange: ((_ down: Bool) -> Void)?
    private var count = 0

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        count += touches.count
        onChange?(true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches.count) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches.count) }

    private func lifted(_ n: Int) {
        count = max(0, count - n)
        guard count == 0 else { return }
        onChange?(false)
        state = .failed
    }

    override func reset() { count = 0 }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}
