import MapKit

/// Opening hours for Apple's places, which come without any, and what kind of place each is
/// (Apple says "restaurant"; Google says "ramen restaurant", which picks the pin's emoji). Google is asked for the places in each
/// square of the map being looked at (its 20 best known, one paid request a square), and each of
/// Apple's places takes the hours of the Google place with its name on the same spot.
///
/// Google gives 20 places a request, and a square of the East Village has far more: with one
/// request a square, 4 in 10 of Apple's places to eat and drink were found. So each square is asked
/// for four times: its best known places of any kind, then its restaurants, its bars, and its
/// cafes and bakeries (`kinds`).
///
/// Every request is paid for, so: each is made once and kept on disk for a month; only while
/// looking at a few blocks, with the map at rest; and never more than `perDay` in a day.
@MainActor
final class HoursStore {
    /// Called when hours for more places have arrived.
    var onChange: (() -> Void)?

    typealias Tile = ApplePOIStore.Tile
    /// Squares about 210m across in New York: a block or two, so the 20 places Google gives for
    /// one are most of what's there. (At twice the size, most closed places were missed.)
    private static let z = 17
    private static let keepFor: TimeInterval = 30 * 86400
    static let perDay = 2400
    private static let atOnce = 6
    /// What each square is asked for, in this order (nil: places of any kind).
    private static let kinds: [[String]?] = [nil, ["restaurant"], ["bar", "pub", "night_club"], ["cafe", "coffee_shop", "bakery"]]
    /// One request: a square, and which of `kinds`.
    private struct Ask: Hashable { var tile: Tile; var kind: Int }

    private var done: [Ask: TimeInterval] = [:]
    private var running: Set<Ask> = []
    private var failed: [Ask: Int] = [:]
    /// Google's places by the square they're in.
    private var cells: [Tile: [Place]] = [:]
    private var restored = false
    /// What was last asked for: gone on with as answers come in, and once what's on disk is back.
    private var wanted: MKMapRect?

    init() { restore() }

    // MARK: Asking

    /// The map shows this rectangle, at rest: hours for the squares it touches are fetched if missing.
    func want(_ visible: MKMapRect) {
        wanted = visible
        guard restored, !PlacesAPI.isDemo else { return }
        let mid = MKMapPoint(x: visible.midX, y: visible.midY)
        func far(_ t: Tile) -> Double { hypot(t.rect.midX - mid.x, t.rect.midY - mid.y) }
        let tiles = Tile.over(visible, z: Self.z)
        guard !tiles.isEmpty, tiles.count <= 80 else { return }
        let now = Date().timeIntervalSince1970
        // Every square's best known places first, then the rest, nearest the middle first.
        let near = tiles.sorted(by: { far($0) < far($1) })
        for kind in Self.kinds.indices {
            for t in near {
                guard running.count < Self.atOnce else { return }
                let ask = Ask(tile: t, kind: kind)
                if let at = done[ask], now - at < Self.keepFor { continue }
                if running.contains(ask) || failed[ask, default: 0] >= 2 { continue }
                guard spend() else { return }
                run(ask)
            }
        }
    }

    /// Counts a request against the day's allowance; false when it's used up.
    private func spend() -> Bool {
        let d = UserDefaults.standard
        let today = Int(Date().timeIntervalSince1970 / 86400)
        var n = d.integer(forKey: "hours.day") == today ? d.integer(forKey: "hours.count") : 0
        guard n < Self.perDay else { return false }
        n += 1
        d.set(today, forKey: "hours.day")
        d.set(n, forKey: "hours.count")
        return true
    }

    private func run(_ t: Ask) {
        running.insert(t)
        Task { [weak self] in
            let r = t.tile.rect
            let center = MKMapPoint(x: r.midX, y: r.midY).coordinate
            // A circle over the whole square, corners included.
            let radius = r.width / MKMapPointsPerMeterAtLatitude(center.latitude) * 0.71
            let found = try? await PlacesAPI.hoursNearby(center, radius: radius, types: Self.kinds[t.kind])
            guard let self else { return }
            self.running.remove(t)
            defer { if let w = self.wanted { self.want(w) } }
            guard let found else { self.failed[t, default: 0] += 1; return }
            self.done[t] = Date().timeIntervalSince1970
            for p in found { self.note(p) }
            self.matches = [:]
            self.scheduleSave()
            self.onChange?()
        }
    }

    private func tile(_ p: MKMapPoint) -> Tile {
        let side = MKMapSize.world.width / Double(1 << Self.z)
        return Tile(z: Self.z, x: Int(p.x / side), y: Int(p.y / side))
    }

    private func note(_ p: Place) {
        let t = tile(MKMapPoint(p.coordinate))
        if let i = cells[t]?.firstIndex(where: { $0.id == p.id }) { cells[t]![i] = p } else { cells[t, default: []].append(p) }
    }

    /// One of Apple's places was opened and found on Google: that's the surest match there is, so
    /// it's kept (on disk too) and the map shows its hours from now on.
    func learn(_ p: Place, for appleKey: String) {
        pinned[appleKey] = p
        matches = [:]
        scheduleSave()
        onChange?()
    }
    private var pinned: [String: Place] = [:]
    /// The Google place one of Apple's was found to be, the last time it was opened.
    func known(_ appleKey: String) -> Place? { pinned[appleKey] }

    /// The Google place that one of Apple's is, as far as what's been fetched for its square can
    /// say: no request is made.
    func guess(_ a: ApplePOI) -> Place? { match(a) }

    // MARK: Answering

    /// Closed right now, as far as is known (false when nothing is known about it).
    func isClosed(_ a: ApplePOI) -> Bool {
        let minute = Int(Date().timeIntervalSince1970 / 60)
        if minute != answersFor { answers = [:]; answersFor = minute }
        if let known = answers[a.key] { return known }
        let closed = match(a).map { $0.closedForGood == true || $0.status?.open == false } ?? false
        answers[a.key] = closed
        return closed
    }
    /// Answers given this minute, and the Google place found for each of Apple's (nil: none).
    private var answers: [String: Bool] = [:]
    private var answersFor = 0
    private var matches: [String: Place?] = [:] { didSet { answers = [:]; emojis = [:] } }

    /// A more telling emoji for one of Apple's places whose own only says its kind ("restaurant"),
    /// from the Google place it is. Nil when there's none, or Google's says no more.
    func emoji(_ a: ApplePOI) -> String? {
        guard Place.vague.contains(a.emoji) else { return nil }
        if let known = emojis[a.key] { return known }
        let e = match(a).map(\.emoji).flatMap { Place.vague.contains($0) ? nil : $0 }
        emojis[a.key] = .some(e)
        return e
    }
    private var emojis: [String: String?] = [:]

    /// The Google place that is this one: the same name (or one name starting with the other), within 60m.
    private func match(_ a: ApplePOI) -> Place? {
        if let m = matches[a.key] { return m }
        if let p = pinned[a.key] { matches[a.key] = .some(p); return p }
        let home = tile(a.mapPoint)
        let here = CLLocation(latitude: a.coordinate.latitude, longitude: a.coordinate.longitude)
        // The best name close by; of two as good, the nearer.
        var best: (place: Place, score: Double, far: Double)?
        for dx in -1...1 { for dy in -1...1 {
            for p in cells[Tile(z: home.z, x: home.x + dx, y: home.y + dy)] ?? [] {
                // Roughly near first (a subtraction), before the exact distance.
                guard abs(p.latitude - a.coordinate.latitude) < 0.001, abs(p.longitude - a.coordinate.longitude) < 0.0014 else { continue }
                let d = here.distance(from: CLLocation(latitude: p.latitude, longitude: p.longitude))
                guard d < 80 else { continue }
                let s = NameMatch.score(a.name, p.name)
                guard s >= NameMatch.enough else { continue }
                if let b = best, (b.score, -b.far) >= (s, -d) { continue }
                best = (p, s, d)
            }
        } }
        matches[a.key] = .some(best?.place)
        return best?.place
    }

    // MARK: Disk

    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("google-hours-4.json")
    /// Before places' types, prices and drinks were asked for: only their tapped places are carried over.
    private static let oldFiles = ["google-hours-3.json", "google-hours-2.json"].map {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent($0)
    }
    private struct Saved: Codable {
        struct Square: Codable { var x: Int, y: Int, at: TimeInterval; var kind: Int? }
        var squares: [Square]
        var places: [Place]
        var pinned: [String: Place]?
    }
    private var saveTask: Task<Void, Never>?

    private func restore() {
        let file = Self.file
        Task { [weak self] in
            let old = Self.oldFiles
            let saved = await Task.detached(priority: .utility) { () -> Saved? in
                if let s = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(Saved.self, from: $0) }) { return s }
                var pinned: [String: Place] = [:]
                for f in old {
                    let before = (try? Data(contentsOf: f)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
                    for (k, p) in before?.pinned ?? [:] where pinned[k] == nil { pinned[k] = p }
                }
                return pinned.isEmpty ? nil : Saved(squares: [], places: [], pinned: pinned)
            }.value
            guard let self else { return }
            self.restored = true
            defer { if let w = self.wanted { self.want(w) } }
            guard let saved else { return }
            let now = Date().timeIntervalSince1970
            for s in saved.squares where now - s.at < Self.keepFor { self.done[Ask(tile: Tile(z: Self.z, x: s.x, y: s.y), kind: s.kind ?? 0)] = s.at }
            for p in saved.places { self.note(p) }
            for (k, p) in saved.pinned ?? [:] where self.pinned[k] == nil { self.pinned[k] = p }
            self.matches = [:]
            self.onChange?()
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            let saved = Saved(squares: self.done.map { Saved.Square(x: $0.key.tile.x, y: $0.key.tile.y, at: $0.value, kind: $0.key.kind) },
                              places: self.cells.values.flatMap { $0 }, pinned: self.pinned)
            let file = Self.file
            Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
            }
        }
    }
}
