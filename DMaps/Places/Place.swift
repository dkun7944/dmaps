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
    /// Google's most specific type, e.g. "ramen_restaurant". Picks the pin's emoji.
    var primaryType: String? = nil
    /// All of Google's types for the place.
    var types: [String]? = nil
    /// What Google says it serves: "coffee", "cocktails", "wine", "beer", "dessert", "breakfast"…
    var serves: [String]? = nil
    /// The Google Maps lists this was saved in (from the import), e.g. "Want to go".
    var lists: [String]? = nil
    /// The note saved with it in Google Maps, if any.
    var note: String? = nil
    /// Weekly opening hours, so open/closed is worked out live instead of frozen at save time.
    var periods: [Period]? = nil
    /// Minutes ahead of UTC where the place is. Nil means use the phone's time zone.
    var utcOffset: Int? = nil
    /// Google lists it as permanently closed.
    var closedForGood: Bool? = nil
    /// What a visit costs, in money: "$10–20".
    var priceRange: String? = nil
    /// Google's summaries written by its AI: of the place, and of what its reviews say; and the
    /// line Google asks to be shown with them ("Summarized with Gemini").
    var aiSummary: String? = nil
    var reviewSummary: String? = nil
    var aiCredit: String? = nil
    /// Days in the coming week whose hours aren't the usual ones (holidays), as "2026-12-25".
    var specialDays: [String]? = nil
    /// Hours for something other than being open: the kitchen, happy hour, delivery…
    var otherHours: [OtherHours]? = nil
    var reservable: Bool? = nil
    /// The menu and the booking page, from the place's own website (see SiteLinks); and whether
    /// the site has been looked through for them.
    var menuURL: URL? = nil
    var reserveURL: URL? = nil
    var linksChecked: Bool? = nil

    struct OtherHours: Codable, Hashable {
        /// "Kitchen", "Happy hour"…
        var kind: String
        /// As `weekdayHours`.
        var lines: [String]
    }

    /// One open stretch in the week, in minutes from Sunday 00:00. No close means open around the clock.
    struct Period: Codable, Hashable {
        var open: Int
        var close: Int?
    }

    struct Photo: Codable, Hashable {
        /// Google's resource name, `places/…/photos/…`: what the picture is fetched with. It's a new
        /// one in every response, even for the same picture. Demo photos use a `demo:` name.
        var name: String
        var width: Int
        var height: Int
        var author: String?
        /// Google's own id for the picture, which is the same every time (it's inside the links that
        /// come with each photo). What the picture is cached under. Nil for ones saved before this
        /// was kept.
        var id: String? = nil

        /// The id out of a photo's "report this" or "see on Google Maps" link: the run of id
        /// characters after `marker`.
        static func id(in link: String?, after marker: String) -> String? {
            guard let link, let r = link.range(of: marker) else { return nil }
            let id = link[r.upperBound...].prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            return id.count >= 8 ? String(id) : nil
        }
    }

    struct Review: Codable, Hashable {
        var author: String
        var rating: Int
        var text: String
        var when: String
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    var priceText: String? {
        if let priceRange { return priceRange }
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
    /// Open right now, and when that changes. Uses the weekly hours when we have them.
    var status: (open: Bool, next: Date?)? {
        guard let periods, !periods.isEmpty else { return openNow.map { ($0, nextChange) } }
        let now = Date()
        var cal = Calendar(identifier: .gregorian)
        if let utcOffset, let tz = TimeZone(secondsFromGMT: utcOffset * 60) { cal.timeZone = tz }
        let c = cal.dateComponents([.weekday, .hour, .minute], from: now)
        let week = 7 * 1440
        let w = (c.weekday! - 1) * 1440 + c.hour! * 60 + c.minute!
        var soonest: Int?
        for p in periods {
            guard let close0 = p.close else { return (true, nil) }
            let close = close0 <= p.open ? close0 + week : close0
            for shift in [0, week] where w + shift >= p.open && w + shift < close {
                return (true, now.addingTimeInterval(Double(close - w - shift) * 60))
            }
            let ahead = (p.open - w + week) % week
            soonest = min(soonest ?? ahead, ahead)
        }
        return (false, soonest.map { now.addingTimeInterval(Double($0) * 60) })
    }

    var hoursText: String? {
        if closedForGood == true { return "Closed permanently" }
        guard let (openNow, nextChange) = status else { return nil }
        let head = openNow ? "Open" : "Closed"
        guard let next = nextChange else { return openNow ? "Open 24 hours" : head }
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
        primaryType = j["primaryType"] as? String
        types = j["types"] as? [String]
        let flags = ["coffee": "servesCoffee", "cocktails": "servesCocktails", "wine": "servesWine",
                     "beer": "servesBeer", "dessert": "servesDessert", "breakfast": "servesBreakfast",
                     "brunch": "servesBrunch", "vegetarian": "servesVegetarianFood", "dinner": "servesDinner",
                     "lunch": "servesLunch"]
        let s = flags.filter { j[$0.value] as? Bool == true }.map(\.key)
        serves = s.isEmpty ? nil : s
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
        let rawPeriods = (regular?["periods"] ?? current?["periods"]) as? [[String: Any]] ?? []
        func minute(_ p: Any?) -> Int? {
            guard let p = p as? [String: Any], let d = p["day"] as? Int else { return nil }
            return d * 1440 + (p["hour"] as? Int ?? 0) * 60 + (p["minute"] as? Int ?? 0)
        }
        let ps = rawPeriods.compactMap { r in minute(r["open"]).map { Period(open: $0, close: minute(r["close"])) } }
        periods = ps.isEmpty ? nil : ps
        utcOffset = j["utcOffsetMinutes"] as? Int
        closedForGood = (j["businessStatus"] as? String) == "CLOSED_PERMANENTLY" ? true : nil
        phone = j["nationalPhoneNumber"] as? String
        website = (j["websiteUri"] as? String).flatMap(URL.init(string:))
        googleMapsURL = (j["googleMapsUri"] as? String).flatMap(URL.init(string:))
        summary = (j["editorialSummary"] as? [String: Any])?["text"] as? String
        func text(_ any: Any?) -> String? { (any as? [String: Any])?["text"] as? String }
        let generated = j["generativeSummary"] as? [String: Any], fromReviews = j["reviewSummary"] as? [String: Any]
        aiSummary = text(generated?["overview"])
        reviewSummary = text(fromReviews?["text"])
        aiCredit = text(fromReviews?["disclosureText"]) ?? text(generated?["disclosureText"])
        if let range = j["priceRange"] as? [String: Any] {
            func money(_ any: Any?) -> (String, String)? {
                guard let m = any as? [String: Any], let units = m["units"] as? String else { return nil }
                let code = m["currencyCode"] as? String ?? "USD"
                return (code == "USD" ? "$" : code + " ", units)
            }
            if let lo = money(range["startPrice"]) {
                priceRange = money(range["endPrice"]).map { "\(lo.0)\(lo.1)–\($0.1)" } ?? "\(lo.0)\(lo.1)+"
            }
        }
        let special = (current?["specialDays"] as? [[String: Any]] ?? []).compactMap { d -> String? in
            guard let date = d["date"] as? [String: Any], let y = date["year"] as? Int, let m = date["month"] as? Int, let day = date["day"] as? Int else { return nil }
            return String(format: "%04d-%02d-%02d", y, m, day)
        }
        specialDays = special.isEmpty ? nil : special
        // This week's, where Google has them; otherwise the usual ones.
        let secondary = (j["currentSecondaryOpeningHours"] ?? j["regularSecondaryOpeningHours"]) as? [[String: Any]] ?? []
        let other = secondary.compactMap { h -> OtherHours? in
            guard let lines = h["weekdayDescriptions"] as? [String], !lines.isEmpty, let type = h["secondaryHoursType"] as? String else { return nil }
            return OtherHours(kind: Self.hoursKinds[type] ?? type.replacingOccurrences(of: "_", with: " ").capitalized, lines: lines)
        }
        otherHours = other.isEmpty ? nil : other
        reservable = j["reservable"] as? Bool
        photos = (j["photos"] as? [[String: Any]] ?? []).compactMap { p in
            guard let n = p["name"] as? String else { return nil }
            let author = ((p["authorAttributions"] as? [[String: Any]])?.first?["displayName"]) as? String
            let id = Photo.id(in: p["flagContentUri"] as? String, after: "!2s") ?? Photo.id(in: p["googleMapsUri"] as? String, after: "!1s")
            return Photo(name: n, width: p["widthPx"] as? Int ?? 0, height: p["heightPx"] as? Int ?? 0, author: author, id: id)
        }
        reviews = (j["reviews"] as? [[String: Any]] ?? []).compactMap { r in
            guard let text = (r["text"] as? [String: Any])?["text"] as? String, !text.isEmpty else { return nil }
            return Review(author: (r["authorAttribution"] as? [String: Any])?["displayName"] as? String ?? "Someone",
                          rating: r["rating"] as? Int ?? 0, text: text,
                          when: r["relativePublishTimeDescription"] as? String ?? "")
        }
    }

    private static let hoursKinds = [
        "KITCHEN": "Kitchen", "HAPPY_HOUR": "Happy hour", "BRUNCH": "Brunch", "BREAKFAST": "Breakfast", "LUNCH": "Lunch",
        "DINNER": "Dinner", "DELIVERY": "Delivery", "TAKEOUT": "Takeout", "PICKUP": "Pickup", "DRIVE_THROUGH": "Drive-through",
        "SENIOR_HOURS": "Senior hours", "ACCESS": "Access", "ONLINE_SERVICE_HOURS": "Online service",
    ]

    private static func price(_ s: String) -> Int? {
        ["PRICE_LEVEL_FREE": 0, "PRICE_LEVEL_INEXPENSIVE": 1, "PRICE_LEVEL_MODERATE": 2,
         "PRICE_LEVEL_EXPENSIVE": 3, "PRICE_LEVEL_VERY_EXPENSIVE": 4][s]
    }

    /// Details add what a search leaves out (reviews, summary, phone…). Keeps what the search had.
    func merged(with detail: Place) -> Place {
        var p = detail
        if p.photos.isEmpty { p.photos = photos }
        if p.openNow == nil { p.openNow = openNow; p.nextChange = nextChange }
        p.lists = lists
        p.note = note
        if p.periods == nil { p.periods = periods }
        if p.utcOffset == nil { p.utcOffset = utcOffset }
        if p.types == nil { p.types = types }
        if p.linksChecked == nil { p.menuURL = menuURL; p.reserveURL = reserveURL; p.linksChecked = linksChecked }
        return p
    }
}
