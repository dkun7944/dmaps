import CoreLocation
import Foundation

/// A place as DMaps shows it. Decoded straight from Google's Places API (New) JSON, and also what
/// favorites are saved as, so a saved place opens instantly without a network call.
struct Place: Codable, Hashable, Identifiable {
    let id: String
    var name: String
    var category: String?
    var address: String?
    var shortAddress: String?
    var latitude: Double
    var longitude: Double
    var rating: Double?
    var ratingCount: Int?
    /// 0 (free) … 4 (very expensive).
    var priceLevel: Int?
    var openNow: Bool?
    /// "Monday: 7:00 AM – 7:00 PM", Monday first.
    var weekdayHours: [String]?
    var nextChange: Date?
    var phone: String?
    var website: URL?
    var googleMapsURL: URL?
    var summary: String?
    var photos: [Photo]
    var reviews: [Review]

    struct Photo: Codable, Hashable {
        /// Google's resource name, `places/…/photos/…`. Demo photos use a `demo:` name.
        var name: String
        var width: Int
        var height: Int
        var author: String?
    }

    struct Review: Codable, Hashable {
        var author: String
        var rating: Int
        var text: String
        var when: String
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    var priceText: String? {
        guard let p = priceLevel, p > 0 else { return nil }
        return String(repeating: "$", count: p)
    }

    var ratingText: String? {
        guard let rating else { return nil }
        let r = String(format: "%.1f", rating)
        guard let n = ratingCount else { return r }
        return "\(r) (\(Self.compact(n)))"
    }

    static func compact(_ n: Int) -> String {
        n >= 1000 ? String(format: n >= 10_000 ? "%.0fk" : "%.1fk", Double(n) / 1000).replacingOccurrences(of: ".0k", with: "k") : "\(n)"
    }

    /// "Open · Closes 7 PM", "Closed · Opens 8 AM".
    var hoursText: String? {
        guard let openNow else { return nil }
        let head = openNow ? "Open" : "Closed"
        guard let next = nextChange else { return head }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.component(.minute, from: next) == 0 ? "h a" : "h:mm a"
        var when = f.string(from: next)
        if !Calendar.current.isDate(next, inSameDayAs: Date()) && !openNow {
            let d = DateFormatter(); d.dateFormat = "EEE"
            when = "\(d.string(from: next)) \(when)"
        }
        return "\(head) · \(openNow ? "Closes" : "Opens") \(when)"
    }
}

// MARK: - Decoding Google's JSON

extension Place {
    init?(google j: [String: Any]) {
        guard let id = j["id"] as? String,
              let name = (j["displayName"] as? [String: Any])?["text"] as? String,
              let loc = j["location"] as? [String: Any],
              let lat = loc["latitude"] as? Double, let lng = loc["longitude"] as? Double else { return nil }
        self.id = id
        self.name = name
        category = (j["primaryTypeDisplayName"] as? [String: Any])?["text"] as? String
        address = j["formattedAddress"] as? String
        shortAddress = j["shortFormattedAddress"] as? String
        latitude = lat
        longitude = lng
        rating = j["rating"] as? Double
        ratingCount = j["userRatingCount"] as? Int
        priceLevel = (j["priceLevel"] as? String).flatMap(Self.price)
        let current = j["currentOpeningHours"] as? [String: Any]
        let regular = j["regularOpeningHours"] as? [String: Any]
        openNow = (current?["openNow"] ?? regular?["openNow"]) as? Bool
        weekdayHours = (current?["weekdayDescriptions"] ?? regular?["weekdayDescriptions"]) as? [String]
        let iso = ISO8601DateFormatter()
        nextChange = ((current?["nextCloseTime"] ?? current?["nextOpenTime"]) as? String).flatMap { iso.date(from: $0) }
        phone = j["nationalPhoneNumber"] as? String
        website = (j["websiteUri"] as? String).flatMap(URL.init(string:))
        googleMapsURL = (j["googleMapsUri"] as? String).flatMap(URL.init(string:))
        summary = (j["editorialSummary"] as? [String: Any])?["text"] as? String
        photos = (j["photos"] as? [[String: Any]] ?? []).compactMap { p in
            guard let n = p["name"] as? String else { return nil }
            let author = ((p["authorAttributions"] as? [[String: Any]])?.first?["displayName"]) as? String
            return Photo(name: n, width: p["widthPx"] as? Int ?? 0, height: p["heightPx"] as? Int ?? 0, author: author)
        }
        reviews = (j["reviews"] as? [[String: Any]] ?? []).compactMap { r in
            guard let text = (r["text"] as? [String: Any])?["text"] as? String, !text.isEmpty else { return nil }
            return Review(author: (r["authorAttribution"] as? [String: Any])?["displayName"] as? String ?? "Someone",
                          rating: r["rating"] as? Int ?? 0, text: text,
                          when: r["relativePublishTimeDescription"] as? String ?? "")
        }
    }

    private static func price(_ s: String) -> Int? {
        ["PRICE_LEVEL_FREE": 0, "PRICE_LEVEL_INEXPENSIVE": 1, "PRICE_LEVEL_MODERATE": 2,
         "PRICE_LEVEL_EXPENSIVE": 3, "PRICE_LEVEL_VERY_EXPENSIVE": 4][s]
    }

    /// Details add what a search leaves out (reviews, summary, phone…). Keeps what the search had.
    func merged(with detail: Place) -> Place {
        var p = detail
        if p.photos.isEmpty { p.photos = photos }
        if p.openNow == nil { p.openNow = openNow; p.nextChange = nextChange }
        return p
    }
}
