import CryptoKit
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
    static let apiKey: String? = {
        let k = (Bundle.main.object(forInfoDictionaryKey: "GooglePlacesAPIKey") as? String)?.trimmingCharacters(in: .whitespaces)
        return (k?.isEmpty ?? true) ? nil : k
    }()

    /// No key (or DMAPS_DEMO=1): everything comes from `DemoPlaces`. (Read once: asked for every row
    /// of a list, and reading the environment builds a dictionary each time.)
    static let isDemo: Bool = apiKey == nil || ProcessInfo.processInfo.environment["DMAPS_DEMO"] == "1"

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
        "regularSecondaryOpeningHours", "currentSecondaryOpeningHours", "generativeSummary", "reviewSummary", "priceRange", "reservable",
    ]

    /// Searches inside `region` only: results never come from outside what's on screen.
    /// `around`: instead, results near the region's middle first, from as far as Google likes (it
    /// places some things a little way from where Apple does).
    /// `type`: only places of that Google type ("subway_station").
    static func search(_ query: String, in region: MKCoordinateRegion, around: Bool = false, type: String? = nil) async throws -> [Place] {
        if isDemo { return DemoPlaces.search(query, in: region) }
        let c = region.center, s = region.span
        var body: [String: Any] = ["textQuery": query, "pageSize": 20]
        if let type { body["includedType"] = type }
        if around {
            body["locationBias"] = ["circle": ["center": ["latitude": c.latitude, "longitude": c.longitude],
                                               "radius": s.latitudeDelta * 111_000 / 2]]
        } else {
            body["locationRestriction"] = ["rectangle": [
                "low": ["latitude": c.latitude - s.latitudeDelta / 2, "longitude": c.longitude - s.longitudeDelta / 2],
                "high": ["latitude": c.latitude + s.latitudeDelta / 2, "longitude": c.longitude + s.longitudeDelta / 2],
            ]]
        }
        var req = request("https://places.googleapis.com/v1/places:searchText",
                          fields: searchFields.map { "places.\($0)" })
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let json = try await send(req)
        return (json["places"] as? [[String: Any]] ?? []).compactMap(Place.init(google:))
    }

    /// The best-known places around a spot, with only what it takes to tell whether each is open
    /// (for Apple's places, see HoursStore). One Nearby Search request, 20 places at the most.
    /// `types`: only places of these Google types (nil: any).
    static func hoursNearby(_ center: CLLocationCoordinate2D, radius: Double, types: [String]? = nil) async throws -> [Place] {
        var body: [String: Any] = [
            "maxResultCount": 20,
            "rankPreference": "POPULARITY",
            "locationRestriction": ["circle": ["center": ["latitude": center.latitude, "longitude": center.longitude], "radius": radius]],
        ]
        if let types { body["includedTypes"] = types }
        var req = request("https://places.googleapis.com/v1/places:searchNearby",
                          fields: ["id", "displayName", "location", "regularOpeningHours.periods", "utcOffsetMinutes", "businessStatus", "primaryType", "types", "priceLevel", "servesBeer", "servesCocktails", "servesWine"].map { "places.\($0)" })
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let json = try await send(req)
        return (json["places"] as? [[String: Any]] ?? []).compactMap(Place.init(google:))
    }

    static func details(_ place: Place) async throws -> Place {
        if isDemo {
            // As long as the real thing takes, so the page fills in at the same moment it would.
            try? await Task.sleep(nanoseconds: 300_000_000)
            return DemoPlaces.details(place)
        }
        let json = try await send(request("https://places.googleapis.com/v1/places/\(place.id)", fields: detailFields))
        return Place(google: json).map(place.merged(with:)) ?? place
    }

    /// Photo bytes at most `pixels` wide.
    static func photo(_ photo: Place.Photo, pixels: Int) async throws -> Data {
        if photo.name.hasPrefix("demo:") { return DemoPlaces.photo(photo) }
        // One of Apple's places: the street outside it (see ApplePlaces).
        if photo.name.hasPrefix("lookaround:") {
            let at = photo.name.dropFirst("lookaround:".count).split(separator: ",").compactMap { Double($0) }
            guard at.count == 2, let image = await ApplePlaces.lookAround(CLLocationCoordinate2D(latitude: at[0], longitude: at[1]), pixels: pixels),
                  let data = image.jpegData(compressionQuality: 0.85) else { throw Failure.http(404, "no look around") }
            return data
        }
        await debugWait()
        let px = min(4800, pixels)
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

    /// DMAPS_SLOW=<seconds>: every answer from Google comes that much later, to watch the page wait.
    static func debugWait() async {
        #if DEBUG
        if let s = ProcessInfo.processInfo.environment["DMAPS_SLOW"].flatMap(Double.init) { try? await Task.sleep(for: .seconds(s)) }
        #endif
    }

    private static func send(_ req: URLRequest) async throws -> [String: Any] {
        await debugWait()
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
    private nonisolated let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("photos")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private init() {
        let dir = dir
        Task.detached(priority: .utility) { Self.trim(dir) }
    }

    /// What a photo is kept under: its size bucket and Google's id for the picture, which is the
    /// same from one response to the next. (Its name isn't: keyed by name, a photo was fetched again,
    /// and paid for again, every time its place turned up in a new search.)
    private nonisolated static func key(_ photo: Place.Photo, _ bucket: String) -> String { "\(bucket)-\(photo.id ?? photo.name)" }

    /// The file for a key: the bucket and a digest. (Google's names run to 470 characters, and a file
    /// name stops at 255: named after the photo, the file was never written.)
    private nonisolated func file(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(key.prefix(1))-\(digest)")
    }

    /// Keeps the folder under `most` by removing the photos not looked at for the longest (a file's
    /// date is moved up when it's read). Also clears out files from before the names were digests.
    private nonisolated static func trim(_ dir: URL, most: Int = 400 << 20, downTo: Int = 300 << 20) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let all = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) else { return }
        var kept: [(url: URL, size: Int, date: Date)] = []
        for url in all {
            let name = url.lastPathComponent
            let ours = name.count == 34 && name.dropFirst(2).allSatisfy(\.isHexDigit)
            guard ours, let v = try? url.resourceValues(forKeys: keys) else { try? fm.removeItem(at: url); continue }
            kept.append((url, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast))
        }
        var total = kept.reduce(0) { $0 + $1.size }
        guard total > most else { return }
        for f in kept.sorted(by: { $0.date < $1.date }) where total > downTo {
            try? fm.removeItem(at: f.url)
            total -= f.size
        }
    }

    /// A photo's bytes from disk, if it's there; its date is moved up now and then so the ones still
    /// being looked at aren't the ones cleared out.
    private nonisolated static func read(_ file: URL) -> Data? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           date.timeIntervalSinceNow < -86_400 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        }
        return data
    }

    /// One size bucket per request width, so a thumbnail never stands in for a full-screen photo.
    /// "m" covers the list's photo strip (116 by 88pt tiles, about 350 by 260px); "l" the place page
    /// and full screen. `pixels`: the longest side kept in memory, and the width asked of Google.
    private nonisolated static func bucket(_ width: CGFloat) -> (key: String, pixels: Int) {
        width > 200 ? ("l", 1320) : width > 70 ? ("m", 480) : ("s", 240)
    }

    /// Decodes a photo, scaled down to what's shown, into the screen's own pixel format: plain 8-bit
    /// sRGB, no alpha. Done off the main thread. (An image merely "prepared for display" keeps the
    /// file's size and color profile, and Core Animation then redraws it on the main thread the first
    /// time it's shown: 2 to 3 ms a photo, which is what made the lists stutter.)
    private nonisolated static func decode(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: small.width, height: small.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return UIImage(cgImage: small) }
        ctx.interpolationQuality = .high
        ctx.draw(small, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
        return ctx.makeImage().map { UIImage(cgImage: $0) }
    }

    /// Already in memory: returned at once, so a row being reused or a screen coming back shows its
    /// photos in the same frame instead of blank-then-pop.
    nonisolated func cached(_ photo: Place.Photo, width: CGFloat) -> UIImage? {
        memory.object(forKey: Self.key(photo, Self.bucket(width).key) as NSString)
    }

    /// Any size of this photo already in memory, the wanted size first, then larger, then smaller: a
    /// stand-in to show at once while the right size loads.
    nonisolated func cachedAny(_ photo: Place.Photo, width: CGFloat) -> UIImage? {
        let order = ["s", "m", "l"]
        let want = order.firstIndex(of: Self.bucket(width).key) ?? 1
        for k in [want] + Array(order.indices.filter { $0 > want }) + Array(order.indices.filter { $0 < want }.reversed()) {
            if let img = memory.object(forKey: Self.key(photo, order[k]) as NSString) { return img }
        }
        return nil
    }

    func image(_ photo: Place.Photo, width: CGFloat) async -> UIImage? {
        let (bucket, pixels) = Self.bucket(width)
        let key = Self.key(photo, bucket)
        if let img = memory.object(forKey: key as NSString) { return img }
        if let task = inFlight[key] { return await task.value }
        let file = file(key)
        let task = Task<UIImage?, Never> {
            // Read and decoded here, off the main thread, so scrolling never pays for it.
            if let img = await Task.detached(operation: { Self.read(file).flatMap { Self.decode($0, pixels: pixels) } }).value {
                return img
            }
            guard let data = try? await PlacesAPI.photo(photo, pixels: pixels) else { return nil }
            return await Task.detached {
                try? data.write(to: file, options: .atomic)
                return Self.decode(data, pixels: pixels)
            }.value
        }
        inFlight[key] = task
        let img = await task.value
        inFlight[key] = nil
        if let img { memory.setObject(img, forKey: key as NSString) }
        return img
    }
}

extension PhotoCache {
    /// Gets photos into memory ahead of being shown (rows about to scroll into view, a list about to
    /// appear), so they're there in the frame their row is.
    nonisolated func warm(_ photos: [Place.Photo], width: CGFloat) {
        for p in photos where cached(p, width: width) == nil {
            Task.detached(priority: .userInitiated) { _ = await self.image(p, width: width) }
        }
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

/// Place details that have been fetched, kept in memory and on disk: a place opened before shows
/// everything at once (hours, reviews, the full photo list), with no request. Kept two months;
/// after a few days a place is fetched again when it's opened, behind what's already showing.
@MainActor
final class DetailsCache {
    static let shared = DetailsCache()
    private struct Entry: Codable { var at: TimeInterval; var place: Place }
    private var known: [String: Entry] = [:]
    private static let refreshAfter: TimeInterval = 3 * 86400
    private static let keepFor: TimeInterval = 60 * 86400
    private static let most = 1500
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("place-details-2.json")
    private var saveTask: Task<Void, Never>?

    private init() {
        let file = Self.file
        Task { [weak self] in
            let saved = await Task.detached(priority: .userInitiated) {
                (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
            }.value
            guard let self else { return }
            let now = Date().timeIntervalSince1970
            for e in saved where now - e.at < Self.keepFor && self.known[e.place.id] == nil { self.known[e.place.id] = e }
        }
    }

    /// Read from disk in the background at launch.
    static func preload() { _ = shared }

    /// The place with its details, if they've been fetched before; otherwise as given.
    func full(_ p: Place) -> Place {
        known[p.id].map { p.merged(with: $0.place) } ?? p
    }

    /// Fetched recently enough that there's nothing to ask for.
    func isFresh(_ id: String) -> Bool {
        known[id].map { Date().timeIntervalSince1970 - $0.at < Self.refreshAfter } ?? false
    }

    func store(_ p: Place) {
        guard !PlacesAPI.isDemo else { return }
        known[p.id] = Entry(at: Date().timeIntervalSince1970, place: p)
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            var all = Array(self.known.values)
            if all.count > Self.most { all = Array(all.sorted { $0.at > $1.at }.prefix(Self.most)) }
            let file = Self.file
            Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(all) { try? data.write(to: file, options: .atomic) }
            }
        }
    }
}
