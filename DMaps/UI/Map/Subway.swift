import MapKit

/// The subway, drawn on the map by the pin layer: its lines in the MTA's colors, its stations as
/// dots once the map is close enough to tell them apart, and the trains' letters and numbers along
/// the lines. New York's only so far, from the MTA's schedule data (scripts/subway.py).
enum Subway {
    static var shown: Bool {
        get { (UserDefaults.standard.object(forKey: "subway") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "subway") }
    }

    /// A stretch of one color's track, and the trains that run on it.
    struct Run {
        var color: UIColor
        /// The color as the pin layer's shader takes it.
        var rgba: SIMD4<Float>
        var routes: [String]
        var points: [MKMapPoint]
        /// How far along the run each point is, in map points.
        var along: [Double]
        var box: MKMapRect
        /// Where the line shares a street with lines of other colors, each point's place across the
        /// track, in line widths (±0.5 for two side by side): nil where it runs alone throughout.
        var offsets: [Double]?
        /// What each train's bullet is filed under in the sprite atlas.
        var bulletKeys: [String]
    }

    private struct File: Decodable {
        struct Line: Decodable {
            struct Run: Decodable { var routes: [String]; var points: [Double]; var offsets: [Double]? }
            var color: String
            var runs: [Run]
        }
        var lines: [Line]
        var stops: [Double]
        var stopColors: [String]
        var stopNames: [String]
        var stopIDs: [String]
        var stopTrains: [[String]]?
        var trainColors: [String: String]?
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
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            c.getRed(&red, green: &green, blue: &blue, alpha: nil)
            return Run(color: c, rgba: SIMD4(Float(red), Float(green), Float(blue), 1), routes: r.routes, points: points, along: along, box: box, offsets: r.offsets,
                       bulletKeys: r.routes.map { "subway-bullet4|\($0)|\(line.color)" })
        }
    }

    /// Stations, each in its line's color (`hex` is what its sprite is filed under).
    static let stops: [(at: MKMapPoint, color: UIColor, key: String)] = {
        guard let file else { return [] }
        return zip(coordinates(file.stops), file.stopColors).map { (MKMapPoint($0), color($1), "subway-dot3|\($1)") }
    }()

    /// The trains that stop at the station a place is (a station's listing on Google, say): those of
    /// the nearest station within 250 m, and of any other part of it (the same name, that near too).
    static func trains(at c: CLLocationCoordinate2D) -> [(name: String, color: UIColor)] {
        guard let file, let all = file.stopTrains, let colors = file.trainColors else { return [] }
        let here = MKMapPoint(c), reach = 250 * MKMapPointsPerMeterAtLatitude(c.latitude)
        func far(_ i: Int) -> Double { hypot(stops[i].at.x - here.x, stops[i].at.y - here.y) }
        let near = stops.indices.filter { far($0) < reach }
        guard let nearest = near.min(by: { far($0) < far($1) }) else { return [] }
        var names: [String] = []
        for i in near where i == nearest || file.stopNames[i] == file.stopNames[nearest] {
            for t in all[i] where !names.contains(t) { names.append(t) }
        }
        // Line by line (those of one color together), each line's trains in order.
        func hex(_ t: String) -> String { colors[t] ?? "808183" }
        return names.sorted { hex($0) != hex($1) ? hex($0) < hex($1) : $0 < $1 }.map { ($0, color(hex($0))) }
    }

    /// A train's sign for a line of text: the disc in its line's color, as on the map.
    static func sign(_ name: String, color: UIColor, size: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
            color.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: size, height: size)).fill()
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: nil)
            let light = 0.299 * r + 0.587 * g + 0.114 * b > 0.7
            let ink = light ? UIColor(red: r * 0.3, green: g * 0.3, blue: b * 0.3, alpha: 1) : UIColor.white
            let text = NSAttributedString(string: name, attributes: [
                .font: UIFont.systemFont(ofSize: size * (name.count > 1 ? 0.5 : 0.72), weight: .bold), .foregroundColor: ink,
            ])
            let s = text.size()
            text.draw(at: CGPoint(x: size / 2 - s.width / 2, y: size / 2 - s.height / 2))
        }
    }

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
    static let dotSize: CGFloat = 5.5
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
    static func dot(_ atlas: SpriteAtlas, key: String, color: UIColor) -> SpriteAtlas.Entry? {
        let size = dotSize, pad: CGFloat = 0.75, side = size + 2 * pad
        return atlas.sprite(key, size: CGSize(width: side, height: side), anchor: CGPoint(x: side / 2, y: side / 2)) { ctx in
            ctx.setFillColor(UIColor(white: 0.06, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: pad, y: pad, width: size, height: size))
        }
    }

    /// A train's bullet: a disc in the line's color with its letter or number in white.
    static func bullet(_ atlas: SpriteAtlas, run: Run, index: Int) -> SpriteAtlas.Entry? {
        let size = bulletSize, pad: CGFloat = 1.5, side = size + 2 * pad
        return atlas.sprite(run.bulletKeys[index], size: CGSize(width: side, height: side), anchor: CGPoint(x: side / 2, y: side / 2)) { ctx in
            // An express train ("6X") wears its line's sign in a diamond.
            var name = run.routes[index]
            let express = name.count > 1 && name.hasSuffix("X")
            if express { name.removeLast() }
            ctx.setFillColor(run.color.cgColor)
            if express {
                let r = size / 2 + 1.2, c = side / 2
                ctx.move(to: CGPoint(x: c, y: c - r)); ctx.addLine(to: CGPoint(x: c + r, y: c))
                ctx.addLine(to: CGPoint(x: c, y: c + r)); ctx.addLine(to: CGPoint(x: c - r, y: c))
                ctx.closePath(); ctx.fillPath()
            } else {
                ctx.fillEllipse(in: CGRect(x: pad, y: pad, width: size, height: size))
            }
            // White, except on a light line (the yellow): there a dark shade of the line's own color.
            let c = run.rgba, light = 0.299 * c.x + 0.587 * c.y + 0.114 * c.z > 0.7
            let ink = light ? UIColor(red: CGFloat(c.x) * 0.3, green: CGFloat(c.y) * 0.3, blue: CGFloat(c.z) * 0.3, alpha: 1) : UIColor.white
            let text = NSAttributedString(string: name, attributes: [
                .font: UIFont.systemFont(ofSize: name.count > 1 ? 5.5 : express ? 7.5 : 8, weight: .bold), .foregroundColor: ink,
            ])
            let s = text.size()
            text.draw(at: CGPoint(x: side / 2 - s.width / 2, y: side / 2 - s.height / 2))
        }
    }

    /// Line width on screen for how far in the map is (`zoom`: screen points per map point; about
    /// 0.027 with a mile across the screen, 0.0013 with the whole city): 2.4 pt close in, thinning to
    /// about 1 pt across the whole city.
    static func width(at zoom: Double) -> CGFloat {
        CGFloat(max(0.96, min(2.4, 2.4 + 0.48 * log2(zoom / 0.02))))
    }
}
