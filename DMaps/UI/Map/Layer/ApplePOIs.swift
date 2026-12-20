import MapKit
import UIKit

/// One of Apple's own places, which we now draw ourselves (MapKit's are switched off).
struct ApplePOI: Hashable, Codable {
    let key: String
    let name: String
    let coordinate: CLLocationCoordinate2D
    let category: MKPointOfInterestCategory?
    /// How high Apple ranked it among its kind for the area (1 = first), our stand-in for how well known it is.
    var prominence: Double = 0
    /// The widest map span (latitude degrees) at which it made Apple's top results: zoomed out further
    /// it hides, as minor places do on Apple's map.
    var visibleUpTo: Double = 0

    static func == (a: ApplePOI, b: ApplePOI) -> Bool { a.key == b.key }

    private enum CodingKeys: String, CodingKey { case key, name, lat, lng, category, prominence, visibleUpTo }
    init(key: String, name: String, coordinate: CLLocationCoordinate2D, category: MKPointOfInterestCategory?) {
        self.key = key; self.name = name; self.coordinate = coordinate; self.category = category
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = try c.decode(String.self, forKey: .name)
        coordinate = CLLocationCoordinate2D(latitude: try c.decode(Double.self, forKey: .lat),
                                            longitude: try c.decode(Double.self, forKey: .lng))
        category = try c.decodeIfPresent(String.self, forKey: .category).map(MKPointOfInterestCategory.init(rawValue:))
        prominence = try c.decode(Double.self, forKey: .prominence)
        visibleUpTo = try c.decode(Double.self, forKey: .visibleUpTo)
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key); try c.encode(name, forKey: .name)
        try c.encode(coordinate.latitude, forKey: .lat); try c.encode(coordinate.longitude, forKey: .lng)
        try c.encodeIfPresent(category?.rawValue, forKey: .category)
        try c.encode(prominence, forKey: .prominence); try c.encode(visibleUpTo, forKey: .visibleUpTo)
    }
    func hash(into h: inout Hasher) { h.combine(key) }

    var style: ApplePOIStyle { ApplePOIStyle(category) }
}

/// Apple Maps' look for a category: its glyph and color.
struct ApplePOIStyle {
    let key: String
    let symbol: String
    let color: UIColor
    /// Higher wins when places crowd: transit, then landmarks and parks, then the rest.
    let rank: Int

    init(_ c: MKPointOfInterestCategory?) {
        let food = UIColor(red: 1.00, green: 0.58, blue: 0.16, alpha: 1)
        let night = UIColor(red: 0.71, green: 0.42, blue: 0.93, alpha: 1)
        let shop = UIColor(red: 0.98, green: 0.72, blue: 0.10, alpha: 1)
        let green = UIColor(red: 0.22, green: 0.74, blue: 0.36, alpha: 1)
        let culture = UIColor(red: 0.95, green: 0.35, blue: 0.56, alpha: 1)
        let health = UIColor(red: 0.96, green: 0.30, blue: 0.30, alpha: 1)
        let blue = UIColor(red: 0.22, green: 0.55, blue: 0.97, alpha: 1)
        let purple = UIColor(red: 0.56, green: 0.45, blue: 0.94, alpha: 1)
        let brown = UIColor(red: 0.65, green: 0.50, blue: 0.36, alpha: 1)
        let gray = UIColor(red: 0.55, green: 0.57, blue: 0.62, alpha: 1)
        let table: [MKPointOfInterestCategory: (String, UIColor, Int)] = [
            .restaurant: ("fork.knife", food, 1), .cafe: ("cup.and.saucer.fill", food, 1), .bakery: ("birthday.cake.fill", food, 1),
            .foodMarket: ("basket.fill", food, 1), .brewery: ("mug.fill", night, 1), .winery: ("wineglass.fill", night, 1),
            .nightlife: ("wineglass.fill", night, 1), .distillery: ("wineglass.fill", night, 1),
            .store: ("bag.fill", shop, 1), .pharmacy: ("pills.fill", health, 1), .hospital: ("cross.fill", health, 2),
            .park: ("tree.fill", green, 2), .nationalPark: ("tree.fill", green, 2), .beach: ("beach.umbrella.fill", green, 2),
            .campground: ("tent.fill", green, 1), .zoo: ("pawprint.fill", green, 2),
            .museum: ("building.columns.fill", culture, 2), .theater: ("theatermasks.fill", culture, 2),
            .movieTheater: ("film.fill", culture, 1), .musicVenue: ("music.note", culture, 1), .library: ("books.vertical.fill", brown, 1),
            .landmark: ("star.fill", culture, 2), .castle: ("building.columns.fill", culture, 2), .nationalMonument: ("star.fill", culture, 2),
            .stadium: ("sportscourt.fill", blue, 2), .fitnessCenter: ("figure.run", blue, 1), .publicTransport: ("tram.fill", blue, 3),
            .airport: ("airplane", blue, 3), .parking: ("parkingsign", blue, 0), .gasStation: ("fuelpump.fill", blue, 0),
            .hotel: ("bed.double.fill", purple, 1), .school: ("graduationcap.fill", brown, 1), .university: ("graduationcap.fill", brown, 2),
            .bank: ("dollarsign", gray, 0), .atm: ("dollarsign", gray, 0), .postOffice: ("envelope.fill", gray, 0),
            .police: ("shield.fill", gray, 1), .fireStation: ("flame.fill", health, 1), .laundry: ("washer.fill", gray, 0),
        ]
        let (symbol, color, rank) = c.flatMap { table[$0] } ?? ("mappin", gray, 0)
        key = c?.rawValue ?? "other"
        self.symbol = symbol
        self.color = color
        self.rank = rank
    }
}

/// Fetches Apple's places for the visible area and keeps them, so panning back is instant.
///
/// Apple's map shows its best-known places first and more as you zoom in, but MapKit doesn't say how a
/// place ranks. Its text search does rank: "restaurant" over an area returns that area's top 25 by
/// Apple's own relevance (MKLocalPointsOfInterestRequest just returns the ~50 nearest the middle). So
/// each area is searched by category, a place's spot in the list becomes its prominence, and it's
/// shown only at zooms where it made the list.
@MainActor
final class ApplePOIStore {
    private(set) var all: [String: ApplePOI] = [:]
    private var task: Task<Void, Never>?
    /// Areas already searched, per query, with the span they were searched at.
    private var fetched: [String: [(rect: MKMapRect, span: Double)]] = [:]
    var onChange: (() -> Void)?

    static let maxSpan = 0.06
    /// At most this many of Apple's places for one screen, best first.
    static let maxShown = 45

    init() { restore() }

    /// What to show for a region, from everything loaded so far (nothing is thrown away on zoom-out):
    /// places that made Apple's top list at this zoom or up to ~4x closer, best first, capped. Zoomed
    /// out, the cap makes it stricter; zoomed in, more qualify.
    func shown(in r: MKCoordinateRegion) -> [ApplePOI] {
        let span = r.span.latitudeDelta, pad = 0.75
        func inView(_ p: ApplePOI) -> Bool {
            abs(p.coordinate.latitude - r.center.latitude) < r.span.latitudeDelta * pad
                && abs(p.coordinate.longitude - r.center.longitude) < r.span.longitudeDelta * pad
        }
        // A fixed score (not one that moves with the zoom), so zooming out drops places strictly from the
        // bottom of the same order and zooming back in brings the same ones back: no reshuffling.
        func score(_ p: ApplePOI) -> Double {
            p.prominence + 0.4 * Double(p.style.rank) + 0.5 * log2(max(p.visibleUpTo, 1e-4) / 0.01)
        }
        // Already showing stays showing while it's in view, unless the map zoomed out well past the
        // zoom it appeared at: panning, or new search results arriving, never takes one away.
        var keep: [ApplePOI] = []
        for (key, at) in sticky {
            guard let p = all[key], inView(p), span < at * 1.5 else { sticky[key] = nil; continue }
            keep.append(p)
        }
        let kept = Set(keep.map(\.key))
        let fresh = all.values.filter { !kept.contains($0.key) && $0.visibleUpTo >= span * 0.25 && inView($0) }
            .sorted { score($0) > score($1) }
            .prefix(max(0, Self.maxShown - keep.count))
        for p in fresh { sticky[p.key] = span }
        // Zoomed in, each place's "appeared at" follows the zoom down, so zooming back out is judged
        // from where you are, not from the widest view it was ever seen at.
        for p in keep where span < sticky[p.key]! { sticky[p.key] = span }
        return keep + fresh
    }
    /// Places showing now, and the zoom (span) each appeared at.
    private var sticky: [String: Double] = [:]

    // MARK: Disk

    /// Kept in Caches between launches (a week), so the map fills at once and areas aren't searched twice.
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("apple-pois.json")
    private struct Saved: Codable {
        var pois: [ApplePOI]
        var fetched: [String: [[Double]]]   // query -> [x, y, w, h, span]
    }
    private var saveTask: Task<Void, Never>?

    private func restore() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: Self.file.path),
              let date = attrs[.modificationDate] as? Date, Date().timeIntervalSince(date) < 7 * 86400,
              let data = try? Data(contentsOf: Self.file),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        all = Dictionary(saved.pois.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        fetched = saved.fetched.mapValues { $0.compactMap { v in
            v.count == 5 ? (MKMapRect(x: v[0], y: v[1], width: v[2], height: v[3]), v[4]) : nil
        } }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            let saved = Saved(pois: Array(self.all.values),
                              fetched: self.fetched.mapValues { $0.map { [$0.rect.minX, $0.rect.minY, $0.rect.width, $0.rect.height, $0.span] } })
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: Self.file, options: .atomic) }
        }
    }

    /// What Apple's map labels, as searches: food and drink, then the places that anchor a map.
    private static let queries = ["restaurant", "bar", "coffee", "bakery", "things to do", "park", "museum",
                                  "subway station", "hospital", "school", "store"]
    /// How many of each search's top results show at the zoom it was made at; the rest wait until the
    /// map is zoomed in about twice as far.
    private static let topPerQuery = 8

    func load(_ region: MKCoordinateRegion) {
        guard region.span.latitudeDelta < Self.maxSpan else { return }
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))   // wait for the map to settle
            guard !Task.isCancelled else { return }
            // A little beyond the screen, so short pans don't need another search.
            var r = region
            r.span.latitudeDelta *= 1.4; r.span.longitudeDelta *= 1.4
            let rect = Self.mapRect(r), span = r.span.latitudeDelta
            for q in Self.queries {
                guard let self, !Task.isCancelled else { return }
                // Covered if searched before over an area containing this one at about this zoom
                // (a much wider search doesn't count: zoomed in, the area's top places go deeper).
                if self.fetched[q, default: []].contains(where: { $0.rect.contains(rect) && $0.span < span * 1.6 }) { continue }
                let req = MKLocalSearch.Request()
                req.naturalLanguageQuery = q
                req.region = r
                req.regionPriority = .required
                req.resultTypes = .pointOfInterest
                let resp: MKLocalSearch.Response
                do { resp = try await MKLocalSearch(request: req).start() } catch {
                    // Apple caps requests per minute: on a throttle, stop and let the next map move retry.
                    if (error as? MKError)?.code == .loadingThrottled { return }
                    continue
                }
                guard !Task.isCancelled else { return }
                let n = Double(max(resp.mapItems.count, 1))
                for (i, item) in resp.mapItems.enumerated() {
                    guard let name = item.name, !name.isEmpty, item.pointOfInterestCategory != nil else { continue }
                    let c = item.placemark.coordinate
                    let key = "a:\(name)|\(Int(c.latitude * 1e4))|\(Int(c.longitude * 1e4))"
                    var poi = self.all[key] ?? ApplePOI(key: key, name: name, coordinate: c, category: item.pointOfInterestCategory)
                    poi.prominence = max(poi.prominence, 1 - Double(i) / n)
                    poi.visibleUpTo = max(poi.visibleUpTo, i < Self.topPerQuery ? span : span / 2)
                    self.all[key] = poi
                }
                self.fetched[q, default: []].append((rect, span))
                if self.fetched[q]!.count > 60 { self.fetched[q]!.removeFirst() }
                self.onChange?()
                self.scheduleSave()
            }
        }
    }

    private static func mapRect(_ r: MKCoordinateRegion) -> MKMapRect {
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: r.center.latitude + r.span.latitudeDelta / 2,
                                                  longitude: r.center.longitude - r.span.longitudeDelta / 2))
        let b = MKMapPoint(CLLocationCoordinate2D(latitude: r.center.latitude - r.span.latitudeDelta / 2,
                                                  longitude: r.center.longitude + r.span.longitudeDelta / 2))
        return MKMapRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }
}

extension ApplePOI {
    /// The same emoji pins as ours: from the name first (the rules our places use), else Apple's category.
    var emoji: String {
        let n = " " + name.lowercased().folding(options: .diacriticInsensitive, locale: nil) + " "
        if category == .publicTransport {
            if n.contains(" stop ") || n.contains(" bus") { return "🚏" }
            if n.contains("ferry") { return "⛴️" }
            return "🚇"
        }
        for (word, e) in Place.nameWords where n.contains(word) { return e }
        return category.flatMap { Self.categoryEmoji[$0] } ?? "📍"
    }

    private static let categoryEmoji: [MKPointOfInterestCategory: String] = [
        .restaurant: "🍽️", .cafe: "☕️", .bakery: "🥐", .foodMarket: "🧺", .brewery: "🍺", .winery: "🍷",
        .nightlife: "🍸", .distillery: "🥃", .store: "🛍️", .pharmacy: "💊", .hospital: "🏥",
        .park: "🌳", .nationalPark: "🏞️", .beach: "🏖️", .campground: "⛺️", .zoo: "🦁", .aquarium: "🐠",
        .amusementPark: "🎢", .museum: "🏛️", .theater: "🎭", .movieTheater: "🎬", .musicVenue: "🎵",
        .library: "📚", .landmark: "⭐️", .castle: "🏰", .nationalMonument: "🗽", .stadium: "🏟️",
        .fitnessCenter: "🏋️", .airport: "✈️", .parking: "🅿️", .gasStation: "⛽️", .evCharger: "🔌",
        .hotel: "🏨", .school: "🏫", .university: "🎓", .bank: "🏦", .atm: "🏧", .postOffice: "📮",
        .police: "🚓", .fireStation: "🚒", .laundry: "🧺", .carRental: "🚗", .marina: "⛵️",
    ]
}
