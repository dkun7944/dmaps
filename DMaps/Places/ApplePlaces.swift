import MapKit
import UIKit

/// Apple's own places, for the ones Google doesn't list (new places, mostly). MapKit gives a
/// place's name, address, phone, website and kind as data. Its hours and photos it shows only in
/// its own place card (MKMapItemDetailViewController), so that's what the page's "Hours & more"
/// button opens; the one picture to be had as data is the street outside (Look Around).
@MainActor
enum ApplePlaces {
    /// The map items behind the places made here, by place id, for the card.
    private static var items: [String: MKMapItem] = [:]

    /// As ApplePOI's key, so a place found by search and the same one tapped on the map are one.
    static func id(name: String, at c: CLLocationCoordinate2D) -> String {
        "apple:a:\(name)|\(Int(c.latitude * 1e4))|\(Int(c.longitude * 1e4))"
    }

    static func isApple(_ p: Place) -> Bool { p.id.hasPrefix("apple:") }

    /// A place out of one of Apple's map items. `id`: the one it's known by already, if any.
    static func place(_ item: MKMapItem, id: String? = nil) -> Place? {
        guard let name = item.name, !name.isEmpty else { return nil }
        let c = item.placemark.coordinate
        var p = Place(id: id ?? self.id(name: name, at: c), name: name, latitude: c.latitude, longitude: c.longitude, photos: [], reviews: [])
        let m = item.placemark
        let street = [m.subThoroughfare, m.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let town = [m.locality, [m.administrativeArea, m.postalCode].compactMap { $0 }.joined(separator: " ")].compactMap { $0 }.filter { !$0.isEmpty }
        let address = ([street] + town).filter { !$0.isEmpty }.joined(separator: ", ")
        p.address = address.isEmpty ? nil : address
        p.shortAddress = street.isEmpty ? nil : street
        p.phone = item.phoneNumber
        p.website = item.url
        if let category = item.pointOfInterestCategory {
            // "MKPOICategoryFoodMarket" → "Food Market".
            p.category = category.rawValue.replacingOccurrences(of: "MKPOICategory", with: "")
                .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            // Google's word for the kind, which the pin's emoji is picked by.
            p.primaryType = kinds[category]
            p.types = kinds[category].map { [$0] }
        }
        // The street outside: fetched when it's shown (see PlacesAPI.photo).
        p.photos = [Place.Photo(name: "lookaround:\(c.latitude),\(c.longitude)", width: 1200, height: 800, author: "Apple Look Around")]
        items[p.id] = item
        return p
    }

    private static let kinds: [MKPointOfInterestCategory: String] = [
        .restaurant: "restaurant", .cafe: "cafe", .bakery: "bakery", .nightlife: "bar", .brewery: "brewery", .winery: "winery",
        .foodMarket: "grocery_store", .store: "store", .park: "park", .museum: "museum", .hotel: "hotel", .fitnessCenter: "gym",
        .pharmacy: "pharmacy", .library: "library", .theater: "performing_arts_theater", .movieTheater: "movie_theater",
        .school: "school", .hospital: "hospital", .bank: "bank", .gasStation: "gas_station",
    ]

    /// Apple's item for a place by its name, around a spot.
    static func item(named name: String, at c: CLLocationCoordinate2D) async -> MKMapItem? {
        let request = MKLocalPointsOfInterestRequest(center: c, radius: 80)
        guard let found = try? await MKLocalSearch(request: request).start().mapItems else { return nil }
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        func far(_ i: MKMapItem) -> Double { here.distance(from: CLLocation(latitude: i.placemark.coordinate.latitude, longitude: i.placemark.coordinate.longitude)) }
        return found.filter { NameMatch.score(name, $0.name ?? "") >= NameMatch.enough }.min { far($0) < far($1) }
    }

    /// The item behind a place made here: kept, or looked up again (a saved place opened another day).
    static func item(for p: Place) async -> MKMapItem? {
        if let kept = items[p.id] { return kept }
        let found = await item(named: p.name, at: p.coordinate)
        if let found { items[p.id] = found }
        return found
    }

    /// Apple's places for a search, inside the region.
    static func search(_ query: String, in region: MKCoordinateRegion) async -> [Place] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = region
        request.resultTypes = .pointOfInterest
        guard let found = try? await MKLocalSearch(request: request).start().mapItems else { return [] }
        let half = (lat: region.span.latitudeDelta / 2, lng: region.span.longitudeDelta / 2)
        return found.filter {
            let c = $0.placemark.coordinate
            return abs(c.latitude - region.center.latitude) <= half.lat && abs(c.longitude - region.center.longitude) <= half.lng
        }.compactMap { place($0) }
    }

    /// A search's Google results with Apple's added: the places Google doesn't have. One that
    /// Google has too (the same name, within a few doors) is left out. One whose name is what was
    /// typed goes first; the rest follow Google's.
    static func merged(_ google: [Place], with apple: [Place], for query: String) -> [Place] {
        var first: [Place] = [], rest: [Place] = []
        for a in apple {
            let here = CLLocation(latitude: a.latitude, longitude: a.longitude)
            let dup = google.contains { g in
                here.distance(from: CLLocation(latitude: g.latitude, longitude: g.longitude)) < 120 && NameMatch.score(a.name, g.name) >= NameMatch.enough
            }
            if dup { continue }
            if NameMatch.score(query, a.name) >= 0.7 { first.append(a) } else if rest.count < 8 { rest.append(a) }
        }
        return first + google + rest
    }

    /// The street outside a spot, as a picture.
    static func lookAround(_ c: CLLocationCoordinate2D, pixels: Int) async -> UIImage? {
        guard let scene = try? await MKLookAroundSceneRequest(coordinate: c).scene else { return nil }
        let options = MKLookAroundSnapshotter.Options()
        let width = min(1200, max(400, CGFloat(pixels) / 2))
        options.size = CGSize(width: width, height: width * 2 / 3)
        return try? await MKLookAroundSnapshotter(scene: scene, options: options).snapshot.image
    }
}
