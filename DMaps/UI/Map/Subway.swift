import MapKit

/// The subway, drawn on the map in the MTA's colors: its lines, its stations as dots once the map
/// is close enough to tell them apart, and the trains' letters and numbers along the lines. New
/// York's only so far, from the MTA's schedule data (scripts/subway.py).
enum Subway {
    static var shown: Bool {
        get { (UserDefaults.standard.object(forKey: "subway") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "subway") }
    }

    /// A stretch of one color's track, and the trains that run on it.
    struct Run {
        var color: UIColor
        var routes: [String]
        var points: [MKMapPoint]
        /// How far along the run each point is, in map points.
        var along: [Double]
        var box: MKMapRect
    }

    private struct File: Decodable {
        struct Line: Decodable {
            struct Run: Decodable { var routes: [String]; var points: [Double] }
            var color: String
            var runs: [Run]
        }
        var lines: [Line]
        var stops: [Double]
    }

    private static let file: File? = {
        guard let url = Bundle.main.url(forResource: "subway-nyc", withExtension: "json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(File.self, from: data)
    }()

    private static func color(_ hex: String) -> UIColor {
        var rgb: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&rgb)
        return UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    private static func coordinates(_ flat: [Double]) -> [CLLocationCoordinate2D] {
        stride(from: 0, to: flat.count - 1, by: 2).map { CLLocationCoordinate2D(latitude: flat[$0], longitude: flat[$0 + 1]) }
    }

    static let runs: [Run] = (file?.lines ?? []).flatMap { line -> [Run] in
        let c = color(line.color)
        return line.runs.map { r in
            let points = coordinates(r.points).map(MKMapPoint.init)
            var along = [0.0], box = MKMapRect.null
            for (a, b) in zip(points, points.dropFirst()) { along.append(along.last! + hypot(b.x - a.x, b.y - a.y)) }
            for p in points { box = box.union(MKMapRect(x: p.x, y: p.y, width: 0, height: 0)) }
            return Run(color: c, routes: r.routes, points: points, along: along, box: box)
        }
    }

    static let stops: [MKMapPoint] = coordinates(file?.stops ?? []).map(MKMapPoint.init)

    /// The lines (one overlay per color, its title the color's hex), then the dots and letters over them.
    static let lines: [MKMultiPolyline] = (file?.lines ?? []).map { line in
        let m = MKMultiPolyline(line.runs.map { r in
            let c = coordinates(r.points)
            return MKPolyline(coordinates: c, count: c.count)
        })
        m.title = line.color
        return m
    }
    static func renderer(for overlay: MKOverlay) -> MKOverlayRenderer? {
        guard let lines = overlay as? MKMultiPolyline else { return nil }
        let r = LinesRenderer(multiPolyline: lines)
        r.strokeColor = color(lines.title ?? "")
        r.lineJoin = .round
        r.lineCap = .round
        return r
    }

    /// Line width for how far in a map tile is drawn (`zoom`: points per map point; about 0.027 with
    /// a mile across the screen, 0.0013 with the whole city). MapKit draws a tile at up to twice the
    /// zoom the map is at and shrinks it, so what's asked for is a little more than what's wanted:
    /// about 3 pt on screen close in, thinning to 1 pt over the whole city.
    static func width(at zoom: MKZoomScale) -> CGFloat {
        max(1.4, min(4.2, 4.2 + 0.85 * log2(zoom / 0.03)))
    }
    /// The lines, thinner the farther out the map is.
    final class LinesRenderer: MKMultiPolylineRenderer {
        override func applyStrokeProperties(to context: CGContext, atZoomScale zoomScale: MKZoomScale) {
            super.applyStrokeProperties(to: context, atZoomScale: zoomScale)
            context.setLineWidth(Subway.width(at: zoomScale) / zoomScale)
        }
    }
}

/// Station dots and the trains' bullets (a disc in the line's color with the letter or number in
/// it), over the map and under the pins. Layers placed from the map every frame it moves, so they
/// keep one size on screen at every zoom: drawn into the map's own tiles they'd swell and shrink,
/// since a tile is drawn at one zoom and stretched until the next.
@MainActor
final class SubwayMarks: UIView {
    private let dots = CALayer(), bullets = CALayer()
    private var dotPool: [CALayer] = [], bulletPool: [CALayer] = []
    private var images: [String: CGImage] = [:]
    /// Where each stretch's bullets go, per zoom level (a power of two): they stay put while the
    /// map zooms within a level.
    private var spots: [Int: [(at: MKMapPoint, run: Int)]] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(dots)
        layer.addSublayer(bullets)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Screen points per map point at which stations (about 5 km across the screen) and letters
    /// (about 9 km) are fully there; each fades in over the stretch of zoom before it.
    private static let dotsAt = 0.0078, lettersAt = 0.0044

    func update(_ map: MKMapView) {
        let rect = map.visibleMapRect
        guard !isHidden, rect.width > 0, map.bounds.width > 0 else { return }
        let zoom = Double(map.bounds.width) / rect.width
        let near = rect.insetBy(dx: -30 / zoom, dy: -30 / zoom)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let dotsAlpha = max(0, min(1, (zoom - Self.dotsAt * 0.8) / (Self.dotsAt * 0.2)))
        dots.opacity = Float(dotsAlpha)
        var used = 0
        if dotsAlpha > 0 {
            let size: CGFloat = zoom > 0.02 ? 7 : 5.5
            for p in Subway.stops where near.contains(p) {
                if used == dotPool.count {
                    let l = CALayer()
                    l.backgroundColor = UIColor.white.cgColor
                    l.borderColor = UIColor(white: 0, alpha: 0.8).cgColor
                    l.borderWidth = 1
                    dots.addSublayer(l)
                    dotPool.append(l)
                }
                let l = dotPool[used]
                used += 1
                l.isHidden = false
                l.bounds = CGRect(x: 0, y: 0, width: size, height: size)
                l.cornerRadius = size / 2
                l.position = map.convert(p.coordinate, toPointTo: self)
            }
        }
        for l in dotPool[used...] where !l.isHidden { l.isHidden = true }

        let lettersAlpha = max(0, min(1, (zoom - Self.lettersAt * 0.8) / (Self.lettersAt * 0.2)))
        bullets.opacity = Float(lettersAlpha)
        used = 0
        if lettersAlpha > 0 {
            let level = Int(floor(log2(zoom)))
            let scale = window?.screen.scale ?? 3
            // Where two lines' bullets would land on each other, the first keeps the spot.
            var taken: [CGRect] = []
            for spot in spots(level) where near.contains(spot.at) {
                let run = Subway.runs[spot.run]
                let spot0 = map.convert(spot.at.coordinate, toPointTo: self)
                let wide = 17 * CGFloat(run.routes.count) + 4
                let frame = CGRect(x: spot0.x - wide / 2, y: spot0.y - 10, width: wide, height: 20)
                if taken.contains(where: { $0.intersects(frame) }) { continue }
                taken.append(frame)
                if used == bulletPool.count {
                    let l = CALayer()
                    bullets.addSublayer(l)
                    bulletPool.append(l)
                }
                let l = bulletPool[used]
                used += 1
                let image = self.image(run, scale: scale)
                l.isHidden = false
                l.contents = image
                l.contentsScale = scale
                l.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
                let p = spot0
                // On whole pixels, so the letters stay sharp.
                l.position = CGPoint(x: (p.x * scale).rounded() / scale, y: (p.y * scale).rounded() / scale)
            }
        }
        for l in bulletPool[used...] where !l.isHidden { l.isHidden = true }
    }

    private func spots(_ level: Int) -> [(at: MKMapPoint, run: Int)] {
        if let s = spots[level] { return s }
        let unit = 1 / pow(2, Double(level) + 0.5)     // a screen point in map points, mid-level
        let gap = 340 * unit
        var all: [(at: MKMapPoint, run: Int)] = []
        for (index, run) in Subway.runs.enumerated() {
            let length = run.along.last ?? 0
            guard length > 80 * unit else { continue }
            // Evenly along it, however many fit (one in the middle of a short stretch).
            let n = max(1, Int(length / gap))
            var i = 1
            for k in 0..<n {
                let at = length * (Double(k) + 0.5) / Double(n)
                while i < run.along.count - 1, run.along[i] < at { i += 1 }
                let a = run.points[i - 1], b = run.points[i], span = run.along[i] - run.along[i - 1]
                let t = span > 0 ? (at - run.along[i - 1]) / span : 0
                all.append((MKMapPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), index))
            }
        }
        spots[level] = all
        return all
    }

    /// A stretch's trains side by side, drawn once.
    private func image(_ run: Subway.Run, scale: CGFloat) -> CGImage {
        let key = run.routes.joined(separator: " ") + run.color.description
        if let i = images[key] { return i }
        let size: CGFloat = 16, step: CGFloat = 17, pad: CGFloat = 1.5
        let whole = CGSize(width: step * CGFloat(run.routes.count - 1) + size + 2 * pad, height: size + 2 * pad)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        // The yellow lines' letters are black, as on the trains; the rest white.
        var white: CGFloat = 0
        run.color.getWhite(&white, alpha: nil)
        let ink: UIColor = white > 0.6 ? .black : .white
        let image = UIGraphicsImageRenderer(size: whole, format: format).image { c in
            var x = pad
            for name in run.routes {
                let disc = CGRect(x: x, y: pad, width: size, height: size)
                UIColor(white: 0, alpha: 0.6).setFill()
                c.cgContext.fillEllipse(in: disc.insetBy(dx: -1, dy: -1))
                run.color.setFill()
                c.cgContext.fillEllipse(in: disc)
                let text = NSAttributedString(string: name, attributes: [
                    .font: UIFont.systemFont(ofSize: name.count > 1 ? 8 : 11, weight: .bold), .foregroundColor: ink,
                ])
                let s = text.size()
                text.draw(at: CGPoint(x: disc.midX - s.width / 2, y: disc.midY - s.height / 2))
                x += step
            }
        }
        images[key] = image.cgImage!
        return image.cgImage!
    }
}
