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
        var stopColors: [String]
        var stopNames: [String]
        var stopIDs: [String]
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

    /// Stations, each in its line's color (`hex` is what its sprite is filed under).
    static let stops: [(at: MKMapPoint, color: UIColor, hex: String)] = {
        guard let file else { return [] }
        return zip(coordinates(file.stops), file.stopColors).map { (MKMapPoint($0), color($1), $1) }
    }()

    /// The stations as places on the map, in the same order: named, and tapped like any other
    /// (the map then finds the station's listing on Google).
    static let places: [ApplePOI] = {
        guard let file else { return [] }
        return zip(zip(file.stopIDs, file.stopNames), coordinates(file.stops)).map {
            ApplePOI(key: stationKey + $0.0.0, name: $0.0.1, coordinate: $0.1, category: .publicTransport)
        }
    }()
    static let stationKey = "subway:"
    /// A station's dot, and how far in the map has to be for stations' names (about 2.5 km across).
    static let dotSize: CGFloat = 7
    static let namesAt = 0.016

    // MARK: Dots and bullets (drawn by the pin layer, in step with the map)

    /// Screen points per map point at which stations (about 5 km across the screen) and the trains'
    /// bullets (about 9 km) are fully there; each fades in over the stretch of zoom before it.
    static let dotsAt = 0.0078, bulletsAt = 0.0044
    static func fade(_ zoom: Double, to full: Double) -> Float { Float(max(0, min(1, (zoom - full * 0.8) / (full * 0.2)))) }
    static let bulletSize: CGFloat = 11, bulletStep: CGFloat = 13.5

    /// Where each stretch's bullets go and which way the track runs there, per zoom level (a power
    /// of two): they stay put while the map zooms within a level.
    struct Spot { var at: MKMapPoint; var run: Int; var dx: Double; var dy: Double }
    @MainActor private static var spotsByLevel: [Int: [Spot]] = [:]
    @MainActor static func spots(zoom: Double) -> [Spot] {
        let level = Int(floor(log2(zoom)))
        if let s = spotsByLevel[level] { return s }
        let unit = 1 / pow(2, Double(level) + 0.5)     // a screen point in map points, mid-level
        let gap = 340 * unit
        var all: [Spot] = []
        for (index, run) in runs.enumerated() {
            let length = run.along.last ?? 0
            guard length > 80 * unit else { continue }
            // Evenly along it, however many fit (one in the middle of a short stretch).
            let n = max(1, Int(length / gap))
            var i = 1
            for k in 0..<n {
                let at = length * (Double(k) + 0.5) / Double(n)
                while i < run.along.count - 1, run.along[i] < at { i += 1 }
                // The way the track runs, over about the bullets' own length (not one short piece of a curve).
                func point(_ d: Double) -> MKMapPoint {
                    let d = max(0, min(length, d))
                    var j = 1
                    while j < run.along.count - 1, run.along[j] < d { j += 1 }
                    let a = run.points[j - 1], b = run.points[j], span = run.along[j] - run.along[j - 1]
                    let t = span > 0 ? (d - run.along[j - 1]) / span : 0
                    return MKMapPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                }
                let half = Double(bulletStep) * Double(run.routes.count) / 2 * unit
                let a = point(at - half), b = point(at + half), p = point(at)
                let d = hypot(b.x - a.x, b.y - a.y)
                all.append(Spot(at: p, run: index, dx: d > 0 ? (b.x - a.x) / d : 1, dy: d > 0 ? (b.y - a.y) / d : 0))
            }
        }
        spotsByLevel[level] = all
        return all
    }

    /// A station: a dot in its line's color, ringed dark so it shows on the line.
    static func dot(_ atlas: SpriteAtlas, hex: String, color: UIColor, size: CGFloat) -> SpriteAtlas.Entry? {
        let pad: CGFloat = 0.75, side = size + 2 * pad
        return atlas.sprite("subway-dot2|\(hex)|\(size)", size: CGSize(width: side, height: side), anchor: CGPoint(x: side / 2, y: side / 2)) { ctx in
            ctx.setFillColor(UIColor(white: 0.06, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: pad, y: pad, width: size, height: size))
        }
    }

    /// A train's bullet: a disc in the line's color with its letter or number in white.
    static func bullet(_ atlas: SpriteAtlas, name: String, run: Run) -> SpriteAtlas.Entry? {
        let size = bulletSize, pad: CGFloat = 0.5, side = size + 2 * pad
        var hue: CGFloat = 0, bright: CGFloat = 0
        run.color.getHue(&hue, saturation: nil, brightness: &bright, alpha: nil)
        return atlas.sprite("subway-bullet2|\(name)|\(Int(hue * 360))|\(Int(bright * 100))", size: CGSize(width: side, height: side), anchor: CGPoint(x: side / 2, y: side / 2)) { ctx in
            ctx.setFillColor(run.color.cgColor)
            ctx.fillEllipse(in: CGRect(x: pad, y: pad, width: size, height: size))
            let text = NSAttributedString(string: name, attributes: [
                .font: UIFont.systemFont(ofSize: name.count > 1 ? 5.5 : 8, weight: .bold), .foregroundColor: UIColor.white,
            ])
            let s = text.size()
            text.draw(at: CGPoint(x: side / 2 - s.width / 2, y: side / 2 - s.height / 2))
        }
    }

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
