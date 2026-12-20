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

    /// Label color, measured off Apple's own labels: on the dark map a soft, desaturated tint of the
    /// category color (gold #E4CE6E, pink #F58BD3, green #6CA96D); on the light map a deeper shade
    /// (#906B09, #B83882, #49945F).
    func labelColor(dark: Bool) -> UIColor {
        dark ? color.shaded(0.94, saturation: 0.58) : color.shaded(0.70, saturation: 0.98)
    }

    /// Apple's dot fill: vivid on the light map; on the dark map the softened tint, with a dark glyph.
    func dotGradient(dark: Bool) -> [UIColor] {
        dark ? [color.shaded(0.95, saturation: 0.6), color.shaded(0.72, saturation: 0.75)]
             : [color.shaded(1.12), color.shaded(0.88)]
    }

    func glyphColor(dark: Bool) -> UIColor { dark ? color.shaded(0.2, saturation: 0.8) : .white }
}

extension Place {
    /// The Apple category closest to Google's type, so our names take the same colors as Apple's.
    var poiCategory: MKPointOfInterestCategory? {
        let all = ([primaryType] + (types ?? []).map(Optional.some)).compactMap { $0 }
        let nightlife: Set<String> = ["bar", "pub", "irish_pub", "night_club", "brewery", "brewpub", "beer_hall", "beer_garden",
                                      "winery", "karaoke", "speakeasy", "distillery", "cidery", "cocktail_bar", "wine_bar"]
        if let t = primaryType, nightlife.contains(t) || (t.hasSuffix("_bar") && t != "snack_bar") { return .nightlife }
        func any(_ words: [String]) -> Bool { all.contains { t in words.contains { t.contains($0) } } }
        if any(["coffee", "cafe", "tea_house"]) && !any(["restaurant"]) { return .cafe }
        if any(["bakery", "bagel", "donut", "dessert", "ice_cream"]) && !any(["restaurant"]) { return .bakery }
        if any(["restaurant", "food", "diner", "deli", "sandwich", "meal_"]) { return .restaurant }
        if any(["park", "garden", "hiking"]) { return .park }
        if any(["museum", "gallery"]) { return .museum }
        if any(["theater", "theatre", "concert", "venue"]) { return .theater }
        if any(["hotel", "lodging", "motel", "hostel"]) { return .hotel }
        if any(["gym", "fitness", "yoga", "climbing"]) { return .fitnessCenter }
        if any(["pharmacy", "drugstore"]) { return .pharmacy }
        if any(["hospital", "doctor", "clinic"]) { return .hospital }
        if any(["library"]) { return .library }
        if any(["station", "transit"]) { return .publicTransport }
        if any(["store", "shop", "market", "mall", "salon", "barber"]) { return .store }
        return nil
    }
}

/// Fetches Apple's places for the visible area and keeps them, so panning back is instant.
@MainActor
final class ApplePOIStore {
    private(set) var all: [String: ApplePOI] = [:]
    private var task: Task<Void, Never>?
    private var fetched: [MKMapRect] = []
    var onChange: (() -> Void)?

    /// Apple's places only make sense up close: past a neighborhood's width they'd just be noise.
    static let maxSpan = 0.03

    func load(_ region: MKCoordinateRegion) {
        guard region.span.latitudeDelta < Self.maxSpan else { return }
        let rect = Self.mapRect(region)
        // Already covered by an earlier fetch: nothing to do.
        if fetched.contains(where: { $0.contains(rect) }) { return }
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))   // wait for the map to settle
            guard !Task.isCancelled else { return }
            // A little beyond the screen, so short pans don't need another fetch.
            var r = region
            r.span.latitudeDelta *= 1.6; r.span.longitudeDelta *= 1.6
            let req = MKLocalPointsOfInterestRequest(coordinateRegion: r)
            req.pointOfInterestFilter = .includingAll
            guard let resp = try? await MKLocalSearch(request: req).start(), !Task.isCancelled, let self else { return }
            for item in resp.mapItems {
                guard let name = item.name, !name.isEmpty else { continue }
                let c = item.placemark.coordinate
                let key = "a:\(name)|\(Int(c.latitude * 1e5))|\(Int(c.longitude * 1e5))"
                self.all[key] = ApplePOI(key: key, name: name, coordinate: c, category: item.pointOfInterestCategory)
            }
            self.fetched.append(Self.mapRect(r))
            if self.fetched.count > 40 { self.fetched.removeFirst() }
            self.onChange?()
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
