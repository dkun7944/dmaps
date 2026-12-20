import MapKit
import UIKit

/// One of Apple's own places, which we now draw ourselves (MapKit's are switched off).
struct ApplePOI: Hashable {
    let key: String
    let name: String
    let coordinate: CLLocationCoordinate2D
    let category: MKPointOfInterestCategory?

    static func == (a: ApplePOI, b: ApplePOI) -> Bool { a.key == b.key }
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
@MainActor
final class ApplePOIStore {
    private(set) var all: [String: ApplePOI] = [:]
    private var task: Task<Void, Never>?
    private var fetched: [MKMapRect] = []
    private var fetchedLandmarks: [MKMapRect] = []

    /// Places that anchor a map, wanted even where shops and restaurants are dense.
    private static let landmarks = MKPointOfInterestFilter(including: [
        .park, .nationalPark, .museum, .publicTransport, .theater, .library, .university, .stadium,
        .zoo, .aquarium, .amusementPark, .landmark, .musicVenue, .castle, .beach,
    ])
    var onChange: (() -> Void)?

    /// Apple's places only make sense up close: past a neighborhood's width they'd just be noise.
    static let maxSpan = 0.03

    func load(_ region: MKCoordinateRegion) {
        guard region.span.latitudeDelta < Self.maxSpan else { return }
        let rect = Self.mapRect(region)
        // Already covered by earlier fetches: nothing to do.
        if fetched.contains(where: { $0.contains(rect) }) && fetchedLandmarks.contains(where: { $0.contains(rect) }) { return }
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))   // wait for the map to settle
            guard !Task.isCancelled else { return }
            // A little beyond the screen, so short pans don't need another fetch. Apple returns only the
            // ~50 places nearest the middle of a request, so the area goes in 4×4 tiles to cover it all,
            // plus one request for landmarks (parks, museums, transit…), which the busy tiles crowd out.
            var r = region
            r.span.latitudeDelta *= 1.6; r.span.longitudeDelta *= 1.6
            let n = 4
            let dLat = r.span.latitudeDelta / Double(n), dLon = r.span.longitudeDelta / Double(n)
            var tiles: [MKCoordinateRegion] = []
            for row in 0..<n { for col in 0..<n {
                let c = CLLocationCoordinate2D(latitude: r.center.latitude + (Double(row) - Double(n - 1) / 2) * dLat,
                                               longitude: r.center.longitude + (Double(col) - Double(n - 1) / 2) * dLon)
                tiles.append(MKCoordinateRegion(center: c, span: MKCoordinateSpan(latitudeDelta: dLat, longitudeDelta: dLon)))
            } }
            // Middle tile first: it's what's on screen.
            tiles.sort { abs($0.center.latitude - r.center.latitude) + abs($0.center.longitude - r.center.longitude)
                       < abs($1.center.latitude - r.center.latitude) + abs($1.center.longitude - r.center.longitude) }
            var jobs: [(MKCoordinateRegion, MKPointOfInterestFilter, Bool)] = [(r, Self.landmarks, true)]
            jobs += tiles.map { ($0, .includingAll, false) }
            for (tile, filter, isLandmarks) in jobs {
                guard let self, !Task.isCancelled else { return }
                let tr = Self.mapRect(tile)
                let done = isLandmarks ? self.fetchedLandmarks : self.fetched
                if done.contains(where: { $0.contains(tr) }) { continue }
                let req = MKLocalPointsOfInterestRequest(coordinateRegion: tile)
                req.pointOfInterestFilter = filter
                let resp: MKLocalSearch.Response
                do { resp = try await MKLocalSearch(request: req).start() } catch {
                    // Apple caps requests per minute: on a throttle, stop and let the next map move retry
                    // (nothing is marked fetched).
                    if (error as? MKError)?.code == .loadingThrottled { return }
                    continue
                }
                guard !Task.isCancelled else { return }
                for item in resp.mapItems {
                    // Uncategorized results are mostly offices and services, which Apple's map doesn't show.
                    guard let name = item.name, !name.isEmpty, item.pointOfInterestCategory != nil else { continue }
                    let c = item.placemark.coordinate
                    let key = "a:\(name)|\(Int(c.latitude * 1e5))|\(Int(c.longitude * 1e5))"
                    self.all[key] = ApplePOI(key: key, name: name, coordinate: c, category: item.pointOfInterestCategory)
                }
                if isLandmarks {
                    self.fetchedLandmarks.append(tr)
                    if self.fetchedLandmarks.count > 40 { self.fetchedLandmarks.removeFirst() }
                } else {
                    self.fetched.append(tr)
                    if self.fetched.count > 300 { self.fetched.removeFirst() }
                }
                self.onChange?()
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
