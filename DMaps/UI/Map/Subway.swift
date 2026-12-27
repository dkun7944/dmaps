import MapKit

/// The subway's lines, drawn on the map in the MTA's colors. New York's only so far: the track for
/// each color (1/2/3 red, A/C/E blue…), from the MTA's schedule data (scripts/subway.py).
enum Subway {
    static var shown: Bool {
        get { (UserDefaults.standard.object(forKey: "subway") as? Bool) ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "subway") }
    }

    /// One overlay per color, its title the color's hex.
    static let overlays: [MKMultiPolyline] = {
        struct Group: Decodable { var color: String; var lines: [[Double]] }
        guard let url = Bundle.main.url(forResource: "subway-nyc", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let groups = try? JSONDecoder().decode([Group].self, from: data) else { return [] }
        return groups.map { g in
            let lines = g.lines.map { flat -> MKPolyline in
                let points = stride(from: 0, to: flat.count - 1, by: 2).map { CLLocationCoordinate2D(latitude: flat[$0], longitude: flat[$0 + 1]) }
                return MKPolyline(coordinates: points, count: points.count)
            }
            let m = MKMultiPolyline(lines)
            m.title = g.color
            return m
        }
    }()

    static func renderer(for lines: MKMultiPolyline) -> MKOverlayRenderer {
        let r = MKMultiPolylineRenderer(multiPolyline: lines)
        var rgb: UInt64 = 0
        Scanner(string: lines.title ?? "").scanHexInt64(&rgb)
        r.strokeColor = UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        r.lineWidth = 3
        r.lineJoin = .round
        r.lineCap = .round
        return r
    }
}
