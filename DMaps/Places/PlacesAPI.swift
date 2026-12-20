import MapKit
import UIKit

/// Google Places API (New), called directly over REST with an API key.
///
/// Cost notes (Google's pricing tiers are set by the most expensive field in the field mask):
/// - Search asks for list fields only: name, location, category, rating, price, hours and photo names.
///   That's the "Enterprise" Text Search tier.
/// - Opening a place adds reviews, summary, phone and website ("Enterprise + Atmosphere" Place Details).
/// - Each photo shown is one Place Photos call. Photos are cached on disk, so a place you reopen is free.
enum PlacesAPI {
    static var apiKey: String? {
        let k = (Bundle.main.object(forInfoDictionaryKey: "GooglePlacesAPIKey") as? String)?.trimmingCharacters(in: .whitespaces)
        return (k?.isEmpty ?? true) ? nil : k
    }

    /// No key (or DMAPS_DEMO=1): everything comes from `DemoPlaces`.
    static var isDemo: Bool { apiKey == nil || ProcessInfo.processInfo.environment["DMAPS_DEMO"] == "1" }

    enum Failure: LocalizedError {
        case http(Int, String)
        var errorDescription: String? {
            switch self { case .http(let code, let msg): return "Google said \(code): \(msg)" }
        }
    }

    private static let searchFields = [
        "id", "displayName", "location", "primaryType", "types", "formattedAddress", "shortFormattedAddress", "primaryTypeDisplayName",
        "rating", "userRatingCount", "priceLevel", "currentOpeningHours", "regularOpeningHours", "utcOffsetMinutes",
        "businessStatus", "photos", "googleMapsUri",
    ]
    private static let detailFields = searchFields + [
        "nationalPhoneNumber", "websiteUri", "editorialSummary", "reviews",
        "servesCoffee", "servesCocktails", "servesWine", "servesBeer", "servesDessert", "servesBreakfast",
        "servesBrunch", "servesVegetarianFood", "servesDinner", "servesLunch",
    ]

    /// Searches inside `region` only: results never come from outside what's on screen.
    static func search(_ query: String, in region: MKCoordinateRegion) async throws -> [Place] {
        if isDemo { return DemoPlaces.search(query, in: region) }
        let c = region.center, s = region.span
        let body: [String: Any] = [
            "textQuery": query,
            "pageSize": 20,
            "locationRestriction": ["rectangle": [
                "low": ["latitude": c.latitude - s.latitudeDelta / 2, "longitude": c.longitude - s.longitudeDelta / 2],
                "high": ["latitude": c.latitude + s.latitudeDelta / 2, "longitude": c.longitude + s.longitudeDelta / 2],
            ]],
        ]
        var req = request("https://places.googleapis.com/v1/places:searchText",
                          fields: searchFields.map { "places.\($0)" })
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let json = try await send(req)
        return (json["places"] as? [[String: Any]] ?? []).compactMap(Place.init(google:))
    }

    static func details(_ place: Place) async throws -> Place {
        if isDemo { return DemoPlaces.details(place) }
        let json = try await send(request("https://places.googleapis.com/v1/places/\(place.id)", fields: detailFields))
        return Place(google: json).map(place.merged(with:)) ?? place
    }

    /// Photo bytes at about `width` points wide (for this screen's scale).
    static func photo(_ photo: Place.Photo, width: CGFloat) async throws -> Data {
        if photo.name.hasPrefix("demo:") { return DemoPlaces.photo(photo) }
        let px = min(4800, Int(width * 3))
        var comps = URLComponents(string: "https://places.googleapis.com/v1/\(photo.name)/media")!
        comps.queryItems = [URLQueryItem(name: "maxWidthPx", value: "\(px)"), URLQueryItem(name: "key", value: apiKey)]
        var req = URLRequest(url: comps.url!)
        req.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let code = (resp as? HTTPURLResponse)?.statusCode, code >= 300 { throw Failure.http(code, "photo") }
        return data
    }

    private static func request(_ url: String, fields: [String]) -> URLRequest {
        var req = URLRequest(url: URL(string: url)!)
        req.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        req.setValue(fields.joined(separator: ","), forHTTPHeaderField: "X-Goog-FieldMask")
        // Lets the key be restricted to this app in Google Cloud.
        req.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        req.timeoutInterval = 15
        return req
    }

    private static func send(_ req: URLRequest) async throws -> [String: Any] {
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let code = (resp as? HTTPURLResponse)?.statusCode, code >= 300 {
            let msg = ((json["error"] as? [String: Any])?["message"] as? String) ?? HTTPURLResponse.localizedString(forStatusCode: code)
            throw Failure.http(code, msg)
        }
        return json
    }
}

/// Memory + disk cache for place photos. Disk lives in Caches, so iOS can clear it when space is low.
actor PhotoCache {
    static let shared = PhotoCache()
    nonisolated(unsafe) private let memory = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("photos")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// One size bucket per request width, so a thumbnail never stands in for a full-screen photo.
    /// "m" covers the list's photo strip (116pt wide, ~350px at 3x); "l" the place page.
    private nonisolated static func bucket(_ width: CGFloat) -> (key: String, pixels: Int) {
        width > 200 ? ("l", 440) : width > 70 ? ("m", 360) : ("s", 120)
    }

    /// Already in memory: returned at once, so a row being reused or a screen coming back shows its
    /// photos in the same frame instead of blank-then-pop.
    nonisolated func cached(_ photo: Place.Photo, width: CGFloat) -> UIImage? {
        memory.object(forKey: "\(Self.bucket(width).key)-\(photo.name)" as NSString)
    }

    /// Any size of this photo already in memory, the wanted size first, then larger, then smaller: a
    /// stand-in to show at once while the right size loads.
    nonisolated func cachedAny(_ photo: Place.Photo, width: CGFloat) -> UIImage? {
        let order = ["s", "m", "l"]
        let want = order.firstIndex(of: Self.bucket(width).key) ?? 1
        for k in [want] + Array(order.indices.filter { $0 > want }) + Array(order.indices.filter { $0 < want }.reversed()) {
            if let img = memory.object(forKey: "\(order[k])-\(photo.name)" as NSString) { return img }
        }
        return nil
    }

    func image(_ photo: Place.Photo, width: CGFloat) async -> UIImage? {
        let (bucket, pixels) = Self.bucket(width)
        let key = "\(bucket)-\(photo.name)"
        if let img = memory.object(forKey: key as NSString) { return img }
        if let task = inFlight[key] { return await task.value }
        let file = dir.appendingPathComponent(key.replacingOccurrences(of: "/", with: "_"))
        let task = Task<UIImage?, Never> {
            // Decoded here, off the main thread, so scrolling never pays for it.
            if let data = try? Data(contentsOf: file), let img = UIImage(data: data) {
                return await img.byPreparingForDisplay() ?? img
            }
            guard let data = try? await PlacesAPI.photo(photo, width: CGFloat(pixels)),
                  let img = UIImage(data: data) else { return nil }
            try? data.write(to: file)
            return await img.byPreparingForDisplay() ?? img
        }
        inFlight[key] = task
        let img = await task.value
        inFlight[key] = nil
        if let img { memory.setObject(img, forKey: key as NSString) }
        return img
    }
}

extension UIImageView {
    /// Shows a place photo without snapping: the right size if it's in memory (same frame); else any
    /// size in memory at once, or nothing, and the right one cross-fades in when it arrives.
    @discardableResult
    func showPhoto(_ photo: Place.Photo, width: CGFloat) -> Task<Void, Never>? {
        if let img = PhotoCache.shared.cached(photo, width: width) { image = img; return nil }
        image = PhotoCache.shared.cachedAny(photo, width: width)
        return Task { [weak self] in
            let img = await PhotoCache.shared.image(photo, width: width)
            guard !Task.isCancelled, let self, let img else { return }
            UIView.transition(with: self, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) { self.image = img }
        }
    }
}
