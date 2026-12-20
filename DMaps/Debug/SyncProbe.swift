#if DEBUG
import MapKit
import MetalKit
import ObjectiveC
import os

/// Debug only (`DMAPS_SYNCLOG=1`): records when the map and the pin layer each put a frame on screen and
/// the camera each frame was drawn for, so whether the two are in step is measured, not eyeballed.
///
/// It hooks, for measuring only: `CAMetalLayer.nextDrawable` (when a frame starts), the drawable's
/// `present` (when and on which thread it's handed over), touch delivery, the run loop's passes, and
/// MapKit's "did draw". Each drawable reports the time it actually reached the glass. The log is written
/// to Documents/sync.log when the app goes to the background (and every 10s).
final class SyncProbe: NSObject {
    static let enabled = ProcessInfo.processInfo.environment["DMAPS_SYNCLOG"] == "1"
    static let shared = SyncProbe()
    /// `DMAPS_PIXELS=1`: MapKit draws one red circle, and every frame the map hands over is read back to
    /// find where that circle really landed, against where the map's camera said it would be.
    static let pixels = ProcessInfo.processInfo.environment["DMAPS_PIXELS"] == "1"
    private var target: CLLocationCoordinate2D?
    private var annotation: MKPointAnnotation?
    /// "V": where MapKit has its own annotation view for the target right now (its centre, in the map view).
    private func logAnnotationView(_ kind: Character, n: Int32) {
        guard Self.pixels, let map, let annotation, let v = map.view(for: annotation), let sup = v.superview else { return }
        let c = sup.convert(v.center, to: map)
        log(kind, n: n, Double(c.x), Double(c.y), Double(v.layer.presentation()?.position.x ?? -1))
    }
    private var blitQueue: MTLCommandQueue?

    struct Event {
        var t: Double
        var kind: UInt8
        var main: Bool
        var n: Int32
        var a: Double, b: Double, c: Double
    }

    private var events: [Event] = []
    private var lock = os_unfair_lock()
    private weak var map: MKMapView?
    private weak var mapLayer: CAMetalLayer?
    private weak var ourLayer: CAMetalLayer?
    private var mapSerial: Int32 = 0
    private var ourSerial: Int32 = 0
    private var header: [String] = []
    private var link: CADisplayLink?
    private var hookedDrawable = false
    private let t0 = CACurrentMediaTime()

    func log(_ kind: Character, n: Int32 = 0, _ a: Double = 0, _ b: Double = 0, _ c: Double = 0) {
        let e = Event(t: CACurrentMediaTime(), kind: kind.asciiValue ?? 63, main: Thread.isMainThread, n: n, a: a, b: b, c: c)
        os_unfair_lock_lock(&lock)
        if events.count < 600_000 { events.append(e) }
        os_unfair_lock_unlock(&lock)
    }

    /// The map's camera as three numbers: the map point at the view's top-left, and points per map point.
    func camera() -> (Double, Double, Double) {
        guard Thread.isMainThread, let map, map.bounds.width > 0 else { return (0, 0, 0) }
        let a = MKMapPoint(map.convert(CGPoint.zero, toCoordinateFrom: map))
        let b = MKMapPoint(map.convert(CGPoint(x: map.bounds.width, y: map.bounds.height), toCoordinateFrom: map))
        return (a.x, a.y, Double(map.bounds.width) / max(b.x - a.x, 1e-9))
    }

    func start(map: MKMapView, ours: CAMetalLayer?) {
        guard Self.enabled, self.map == nil else { return }
        self.map = map
        ourLayer = ours
        events.reserveCapacity(600_000)
        hookNextDrawable()
        hookDidDraw()
        hookTouches()
        addRunLoopObservers()
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.dump() }
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.dump() }
        header.append("screen maxFPS \(UIScreen.main.maximumFramesPerSecond) scale \(UIScreen.main.scale)")
        header.append("minFrameDurationDisabled \(Bundle.main.object(forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone") ?? "nil")")
    }

    @objc private func tick(_ l: CADisplayLink) {
        findMapLayer()
        let c = camera()
        log("L", c.0, c.1, l.targetTimestamp - l.timestamp)
        watchCommit()
        if Self.pixels, target == nil, let map, CACurrentMediaTime() - t0 > 1.5 {
            let c = map.convert(CGPoint(x: map.bounds.width * 0.25, y: map.bounds.height * 0.3), toCoordinateFrom: map)
            target = c
            let m = MKMapPoint(c)
            header.append(String(format: "target %.6f %.6f", m.x, m.y))
            map.addOverlay(MKCircle(center: c, radius: 30))
            // One of MapKit's own annotation views at the same spot: does MapKit keep *it* on the pixels?
            let pin = MKPointAnnotation()
            pin.coordinate = c
            map.addAnnotation(pin)
            annotation = pin
        }
    }

    /// Copies the part of the map's finished frame around the red circle and measures the circle's centre.
    /// "E": where the camera says the circle is, in points; "M": where the frame really has it.
    private func samplePixels(_ d: AnyObject, n: Int32) {
        guard Self.pixels, let map, let mapLayer, let target, let drawable = d as? CAMetalDrawable else { return }
        let tex = drawable.texture
        let p = mapLayer.convert(map.convert(target, toPointTo: map), from: map.layer)
        let s = CGFloat(tex.width) / max(mapLayer.bounds.width, 1)
        log("E", n: n, Double(p.x), Double(p.y), Double(s))
        let cx = Int((p.x * s).rounded()), cy = Int((p.y * s).rounded()), half = 270
        let x0 = max(0, cx - half), y0 = max(0, cy - half)
        let x1 = min(tex.width, cx + half), y1 = min(tex.height, cy + half)
        guard x1 - x0 > 60, y1 - y0 > 60 else { return }
        if blitQueue == nil {
            blitQueue = tex.device.makeCommandQueue()
            header.append("map texture format \(tex.pixelFormat.rawValue) size \(tex.width)x\(tex.height) storage \(tex.storageMode.rawValue) layer frame \(mapLayer.frame) in map \(map.bounds)")
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: tex.pixelFormat, width: x1 - x0, height: y1 - y0, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard let dst = tex.device.makeTexture(descriptor: desc), let cmd = blitQueue?.makeCommandBuffer(),
              let blit = cmd.makeBlitCommandEncoder() else { return }
        blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: x0, y: y0, z: 0),
                  sourceSize: MTLSize(width: x1 - x0, height: y1 - y0, depth: 1),
                  to: dst, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        let scale = Double(s)
        cmd.addCompletedHandler { [weak self] _ in self?.measure(dst, n: n, x0: x0, y0: y0, scale: scale) }
        cmd.commit()
    }

    private func measure(_ t: MTLTexture, n: Int32, x0: Int, y0: Int, scale: Double) {
        let w = t.width, h = t.height
        var sx = 0.0, sy = 0.0, count = 0.0
        func add(_ x: Int, _ y: Int, _ r: Double, _ g: Double, _ b: Double) {
            if r > 0.7, g < 0.45 * r, b < 0.45 * r { sx += Double(x); sy += Double(y); count += 1 }
        }
        switch t.pixelFormat {
        case .bgra8Unorm, .bgra8Unorm_srgb:
            var px = [UInt8](repeating: 0, count: w * h * 4)
            t.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            for y in 0..<h { for x in 0..<w {
                let i = (y * w + x) * 4
                add(x, y, Double(px[i + 2]) / 255, Double(px[i + 1]) / 255, Double(px[i]) / 255)
            } }
        case .bgr10_xr, .bgr10_xr_srgb, .bgr10a2Unorm:
            let xr = t.pixelFormat != .bgr10a2Unorm
            var px = [UInt32](repeating: 0, count: w * h)
            t.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            func v(_ c: UInt32) -> Double { xr ? (Double(c) - 384) / 510 : Double(c) / 1023 }
            for y in 0..<h { for x in 0..<w {
                let p = px[y * w + x]
                add(x, y, v((p >> 20) & 0x3ff), v((p >> 10) & 0x3ff), v(p & 0x3ff))
            } }
        case .bgra10_xr, .bgra10_xr_srgb:
            var px = [UInt16](repeating: 0, count: w * h * 4)
            t.getBytes(&px, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            func v(_ c: UInt16) -> Double { (Double(c >> 6) - 384) / 510 }
            for y in 0..<h { for x in 0..<w {
                let i = (y * w + x) * 4
                add(x, y, v(px[i + 2]), v(px[i + 1]), v(px[i]))
            } }
        default:
            log("M", n: n, -1, -1, -1)
            return
        }
        guard count > 0 else { log("M", n: n, 0, 0, 0); return }
        log("M", n: n, (Double(x0) + sx / count + 0.5) / scale, (Double(y0) + sy / count + 0.5) / scale, count)
    }

    /// Where Core Animation really commits: handlers on the current transaction, re-armed whenever
    /// something happens ("1" before layout, "2" before commit, "3" after).
    private var armed = false
    func watchCommit() {
        guard !armed else { return }
        armed = true
        // Not in the SDK headers; reached through the runtime, for this measurement only.
        let sel = NSSelectorFromString("addCommitHandler:forPhase:")
        guard let m = class_getClassMethod(CATransaction.self, sel) else { header.append("no addCommitHandler"); return }
        typealias Fn = @convention(c) (AnyClass, Selector, @escaping @convention(block) () -> Void, Int32) -> Void
        let add = unsafeBitCast(method_getImplementation(m), to: Fn.self)
        add(CATransaction.self, sel, { [unowned self] in self.log("1", n: self.contentsID()) }, 0)
        add(CATransaction.self, sel, { [unowned self] in self.log("2", n: self.contentsID()); self.logAnnotationView("V", n: self.mapSerial) }, 1)
        add(CATransaction.self, sel, { [unowned self] in self.log("3", n: self.contentsID()); self.armed = false }, 2)
    }

    /// A small number that changes when the map layer's contents object changes (a new frame attached).
    private var contentsSeen: [UnsafeMutableRawPointer: Int32] = [:]
    func contentsID() -> Int32 {
        guard Thread.isMainThread, let c = mapLayer?.contents else { return 0 }
        let p = Unmanaged.passUnretained(c as AnyObject).toOpaque()
        if let n = contentsSeen[p] { return n }
        let n = Int32(contentsSeen.count + 1)
        contentsSeen[p] = n
        return n
    }

    private func findMapLayer() {
        guard mapLayer == nil, let map else { return }
        var found: [CAMetalLayer] = []
        func walk(_ l: CALayer) {
            if let m = l as? CAMetalLayer { found.append(m) }
            l.sublayers?.forEach(walk)
        }
        walk(map.layer)
        guard let m = found.first else { return }
        mapLayer = m
        header.append("map metal layers \(found.count): \(found.map { "\(type(of: $0)) transaction=\($0.presentsWithTransaction) max=\($0.maximumDrawableCount) size=\($0.drawableSize) fbOnly=\($0.framebufferOnly)" })")
        if let o = ourLayer { header.append("our layer transaction=\(o.presentsWithTransaction) max=\(o.maximumDrawableCount) size=\(o.drawableSize)") }
        for key in ["_desiredDisplayRate", "_useNativeDisplayRate", "_displayRate"] {
            if map.responds(to: NSSelectorFromString(key)) { header.append("\(key) = \(String(describing: map.value(forKey: key)))") }
        }
    }

    // MARK: Hooks

    private func hookNextDrawable() {
        let sel = #selector(CAMetalLayer.nextDrawable)
        guard let m = class_getInstanceMethod(CAMetalLayer.self, sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector) -> AnyObject?
        let orig = unsafeBitCast(method_getImplementation(m), to: Fn.self)
        let block: @convention(block) (AnyObject) -> AnyObject? = { [unowned self] layer in
            let before = CACurrentMediaTime()
            let d = orig(layer, sel)
            self.gotDrawable(layer, d, waited: CACurrentMediaTime() - before)
            return d
        }
        method_setImplementation(m, imp_implementationWithBlock(block))
    }

    private func gotDrawable(_ layer: AnyObject, _ d: AnyObject?, waited: Double) {
        guard let d = d as? CAMetalDrawable else { return }
        hookPresent(on: d)
        if layer === mapLayer {
            os_unfair_lock_lock(&lock); mapSerial += 1; let n = mapSerial; os_unfair_lock_unlock(&lock)
            let c = camera()
            log("N", n: n, c.0, c.1, c.2)
            objc_setAssociatedObject(d, &Self.serialKey, NSNumber(value: n), .OBJC_ASSOCIATION_RETAIN)
            #if !targetEnvironment(simulator)
            d.addPresentedHandler { [weak self] dr in guard let self else { return }; self.log("G", n: n, dr.presentedTime - self.t0) }
            #endif
        }
    }

    private static var serialKey = 0

    /// Our own frame: the camera it was drawn for.
    func ourFrame(_ d: CAMetalDrawable, x: Double, y: Double, scale: Double, depth: Int = 0) {
        guard Self.enabled else { return }
        os_unfair_lock_lock(&lock); ourSerial += 1; let n = ourSerial; os_unfair_lock_unlock(&lock)
        log("O", n: n, x, y, scale)
        log("k", n: Int32(depth))
        objc_setAssociatedObject(d, &Self.serialKey, NSNumber(value: -n), .OBJC_ASSOCIATION_RETAIN)
        #if !targetEnvironment(simulator)
        d.addPresentedHandler { [weak self] dr in guard let self else { return }; self.log("H", n: n, dr.presentedTime - self.t0) }
        #endif
    }

    func region() {
        guard Self.enabled else { return }
        let c = camera()
        log("R", c.0, c.1, c.2)
        watchCommit()
    }

    private func hookPresent(on d: AnyObject) {
        guard !hookedDrawable, let cls = object_getClass(d) else { return }
        hookedDrawable = true
        header.append("drawable class \(cls)")
        let plain = NSSelectorFromString("present")
        if let m = class_getInstanceMethod(cls, plain) {
            typealias Fn = @convention(c) (AnyObject, Selector) -> Void
            let orig = unsafeBitCast(method_getImplementation(m), to: Fn.self)
            let block: @convention(block) (AnyObject) -> Void = { [unowned self] me in
                self.presenting(me, at: 0)
                orig(me, plain)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
        for name in ["presentAtTime:", "presentAfterMinimumDuration:"] {
            let sel = NSSelectorFromString(name)
            guard let m = class_getInstanceMethod(cls, sel) else { continue }
            typealias Fn = @convention(c) (AnyObject, Selector, Double) -> Void
            let orig = unsafeBitCast(method_getImplementation(m), to: Fn.self)
            let block: @convention(block) (AnyObject, Double) -> Void = { [unowned self] me, time in
                self.presenting(me, at: time)
                orig(me, sel, time)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
    }

    private func presenting(_ d: AnyObject, at time: Double) {
        guard let n = (objc_getAssociatedObject(d, &Self.serialKey) as? NSNumber)?.int32Value else { return }
        let c = camera()
        // P: the map's frame is handed over; Q: ours.
        log(n > 0 ? "P" : "Q", n: abs(n), c.0, c.1, time)
        if n > 0 { log("p", n: contentsID()); samplePixels(d, n: n) }
    }

    private func hookDidDraw() {
        let sel = NSSelectorFromString("mapLayerDidDraw:")
        guard let m = class_getInstanceMethod(MKMapView.self, sel) else { header.append("no mapLayerDidDraw:"); return }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let orig = unsafeBitCast(method_getImplementation(m), to: Fn.self)
        let block: @convention(block) (AnyObject, AnyObject?) -> Void = { [unowned self] me, layer in
            orig(me, sel, layer)
            let c = self.camera()
            self.log("D", n: self.contentsID(), c.0, c.1, c.2)
        }
        method_setImplementation(m, imp_implementationWithBlock(block))
    }

    private func hookTouches() {
        let sel = #selector(UIApplication.sendEvent(_:))
        guard let m = class_getInstanceMethod(UIApplication.self, sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, UIEvent) -> Void
        let orig = unsafeBitCast(method_getImplementation(m), to: Fn.self)
        let block: @convention(block) (AnyObject, UIEvent) -> Void = { [unowned self] app, event in
            if event.type == .touches, let t = event.allTouches?.first {
                let p = t.location(in: nil)
                self.log("T", n: Int32(t.phase.rawValue), Double(p.x), Double(p.y), t.timestamp)
            }
            orig(app, sel, event)
            if event.type == .touches { self.log("t") }
        }
        method_setImplementation(m, imp_implementationWithBlock(block))
    }

    private func addRunLoopObservers() {
        // Core Animation commits the main thread's transaction in a before-waiting observer of order
        // 2,000,000: "C" is logged just before it and "c" just after.
        let before = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 1_999_999) { [unowned self] _, activity in
            switch activity {
            case .beforeWaiting: self.log("C")
            case .afterWaiting: self.log("A")
            case .beforeSources: self.log("S")
            default: break
            }
        }
        let after = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { [unowned self] _, _ in self.log("c") }
        CFRunLoopAddObserver(CFRunLoopGetMain(), before, .commonModes)
        CFRunLoopAddObserver(CFRunLoopGetMain(), after, .commonModes)
    }

    // MARK: Output

    func dump() {
        os_unfair_lock_lock(&lock)
        let copy = events
        os_unfair_lock_unlock(&lock)
        var out = header.map { "# " + $0 }.joined(separator: "\n") + "\n"
        out.reserveCapacity(copy.count * 60)
        for e in copy {
            out += String(format: "%.6f %c %d %d %.6f %.6f %.9f\n", e.t - t0, e.kind, e.main ? 1 : 0, e.n, e.a, e.b, e.c)
        }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("sync.log")
        try? out.write(to: url, atomically: true, encoding: .utf8)
        print("SYNCLOG wrote \(copy.count) events to \(url.path)")
    }
}
#endif
