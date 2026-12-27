import MapKit
import UIKit

/// One of Apple's own places, which we now draw ourselves (MapKit's are switched off).
struct ApplePOI: Hashable, Codable {
    let key: String
    let name: String
    let coordinate: CLLocationCoordinate2D
    let category: MKPointOfInterestCategory?
    /// How high Apple ranked it among its kind nearby (1 = first in a list), our stand-in for how well
    /// known it is.
    var prominence: Double = 0
    /// How far it is (map points) to the nearest better-known place, as far as is known: of its own
    /// kind, and of any kind. A place shows once both are a fair part of the screen, so places are
    /// spread evenly at every zoom, the best known first; zoomed out further it hides, as minor places
    /// do on Apple's map. Nothing about it depends on where the screen is, so moving the map, or
    /// zooming out and back, always comes to the same places. (Worked out from the places around it,
    /// not kept on disk.)
    var reach = ApplePOI.alone
    var reachAll = ApplePOI.alone
    static let alone = 1e9
    /// Worked out once (they take string matching): the pin's emoji, and how the category ranks when
    /// places crowd (transit, then landmarks and parks, then the rest).
    let emoji: String
    let rank: Int
    let mapPoint: MKMapPoint
    /// Decides between two places Apple ranked the same; fixed for a place, and unrelated to its name.
    let tie: UInt32

    static func == (a: ApplePOI, b: ApplePOI) -> Bool { a.key == b.key }

    private enum CodingKeys: String, CodingKey { case key, name, lat, lng, category, prominence }
    init(key: String, name: String, coordinate: CLLocationCoordinate2D, category: MKPointOfInterestCategory?) {
        self.key = key; self.name = name; self.coordinate = coordinate; self.category = category
        emoji = Self.emoji(name: name, category: category)
        rank = ApplePOIStyle.rank(category)
        mapPoint = MKMapPoint(coordinate)
        var h: UInt32 = 2166136261
        for b in key.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        tie = h
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        try self.init(key: c.decode(String.self, forKey: .key), name: c.decode(String.self, forKey: .name),
                      coordinate: CLLocationCoordinate2D(latitude: c.decode(Double.self, forKey: .lat), longitude: c.decode(Double.self, forKey: .lng)),
                      category: c.decodeIfPresent(String.self, forKey: .category).map(MKPointOfInterestCategory.init(rawValue:)))
        prominence = try c.decode(Double.self, forKey: .prominence)
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key); try c.encode(name, forKey: .name)
        try c.encode(coordinate.latitude, forKey: .lat); try c.encode(coordinate.longitude, forKey: .lng)
        try c.encodeIfPresent(category?.rawValue, forKey: .category)
        try c.encode(prominence, forKey: .prominence)
    }
    func hash(into h: inout Hasher) { h.combine(key) }

    /// The same place, shown somewhere else (where the saved place it is sits: see the map).
    func at(_ c: CLLocationCoordinate2D) -> ApplePOI {
        var p = ApplePOI(key: key, name: name, coordinate: c, category: category)
        p.prominence = prominence; p.reach = reach; p.reachAll = reachAll
        return p
    }

    /// Places of one kind keep their distance from each other; other kinds don't count.
    var kind: String { category?.rawValue ?? "" }

    /// How well known it counts as, against any other place: its kind first (transit, then landmarks
    /// and parks, then the rest), then Apple's ranking within the kind.
    var weight: Double { prominence + 0.4 * Double(rank) }
}

/// The broad kinds of place the map can show or leave out (the filter button under the star).
enum PlaceKind: String, CaseIterable {
    case food = "Restaurants", cafes = "Cafes & bakeries", bars = "Bars", shops = "Shops", parks = "Parks",
         sights = "Sights & culture", transit = "Transit & parking", schools = "Schools", other = "Everything else"

    var symbol: String {
        switch self {
        case .food: return "fork.knife"
        case .cafes: return "cup.and.saucer"
        case .bars: return "wineglass"
        case .shops: return "bag"
        case .parks: return "tree"
        case .sights: return "building.columns"
        case .transit: return "tram"
        case .schools: return "graduationcap"
        case .other: return "ellipsis"
        }
    }

    private static let kinds: [MKPointOfInterestCategory: PlaceKind] = [
        .restaurant: .food, .cafe: .cafes, .bakery: .cafes,
        .nightlife: .bars, .brewery: .bars, .winery: .bars, .distillery: .bars,
        .store: .shops, .foodMarket: .shops, .pharmacy: .shops, .laundry: .shops,
        .park: .parks, .nationalPark: .parks, .beach: .parks, .campground: .parks,
        .museum: .sights, .theater: .sights, .movieTheater: .sights, .musicVenue: .sights, .library: .sights, .landmark: .sights,
        .castle: .sights, .nationalMonument: .sights, .zoo: .sights, .aquarium: .sights, .amusementPark: .sights, .stadium: .sights,
        .publicTransport: .transit, .airport: .transit, .parking: .transit, .gasStation: .transit, .evCharger: .transit, .carRental: .transit,
        .school: .schools, .university: .schools,
    ]
    static func of(_ c: MKPointOfInterestCategory?) -> PlaceKind { c.flatMap { kinds[$0] } ?? .other }

    /// The kinds switched off, kept between launches.
    static var hidden: Set<PlaceKind> = Set((UserDefaults.standard.stringArray(forKey: "hiddenKinds") ?? []).compactMap(PlaceKind.init(rawValue:))) {
        didSet { UserDefaults.standard.set(hidden.map(\.rawValue), forKey: "hiddenKinds") }
    }
}

/// How Apple's categories rank when places crowd: transit, then landmarks and parks, then the rest.
enum ApplePOIStyle {
    private static let ranks: [MKPointOfInterestCategory: Int] = [
        .restaurant: 1, .cafe: 1, .bakery: 1, .foodMarket: 1, .brewery: 1, .winery: 1, .nightlife: 1, .distillery: 1,
        .store: 1, .pharmacy: 1, .hospital: 2, .park: 2, .nationalPark: 2, .beach: 2, .campground: 1, .zoo: 2,
        .museum: 2, .theater: 2, .movieTheater: 1, .musicVenue: 1, .library: 1, .landmark: 2, .castle: 2, .nationalMonument: 2,
        .stadium: 2, .fitnessCenter: 1, .publicTransport: 3, .airport: 3, .parking: 0, .gasStation: 0,
        .hotel: 1, .school: 1, .university: 2, .bank: 0, .atm: 0, .postOffice: 0, .police: 1, .fireStation: 1, .laundry: 0,
    ]
    static func rank(_ c: MKPointOfInterestCategory?) -> Int { c.flatMap { ranks[$0] } ?? 0 }
}

/// Apple's places for the map, fetched once per area and kept, so moving around shows them at once.
///
/// Apple's map shows its best-known places first and more as you zoom in, but MapKit doesn't say how a
/// place ranks. Its text search does, a little: "restaurant" over an area returns up to 25, the ones
/// nearest the middle, most relevant first (MKLocalPointsOfInterestRequest returns the ~50 nearest in
/// no order). So each area is searched by category, and a place's spot in its list is how well known
/// it's taken to be.
///
/// Which show at a zoom: a place shows when no better-known place is within a set part of the screen's
/// height (see `spacing`). Looking at a few blocks, that's everything known; further out the lesser
/// ones thin away. It only ever adds places on the way in, and it doesn't depend on where the screen
/// is: going away and coming back, or out and back in, comes to the same places.
///
/// Apple allows an app 50 searches a minute and refuses the rest (measured: the 51st fails). So the
/// searches are rationed, and never repeated:
/// - The world is cut into fixed square tiles, a size for each zoom range. A tile is searched once per
///   category and remembered on disk for a month, wherever the map happens to stop.
/// - Where a list comes back full and bunched in the middle of its tile (restaurants in Manhattan fill
///   a list within 300m), the tile is searched again in quarters, down to a quarter of a screen. Where
///   a list comes back short, that's everything, and it's never asked for again however far in.
/// - What's on screen is searched first, nearest the middle first, and the categories a map needs most
///   (food, drink, parks, transit) before the rest.
/// - A search already under way is never dropped because the map moved: its answer is still kept.
/// - A few searches are held back each minute for the next place the map goes.
@MainActor
final class ApplePOIStore {
    /// Every place found so far (none is ever dropped).
    private var index = Index()
    /// Called (at most a few times a second) when more places have arrived.
    var onChange: (() -> Void)?

    static let maxSpan = 0.06
    /// A place shows when no better-known one is within this much of the screen's height. Looking at
    /// a few blocks that's the width of a small pin, so everything known shows (the map layer draws
    /// the ones without room as small pins, without their names). Further out it grows, and the
    /// lesser places thin away a few at a time.
    private static func spacing(span: Double) -> Double {
        let t = max(0, min(1, (span - 0.012) / (0.04 - 0.012)))
        return 0.02 + (0.075 - 0.02) * t
    }
    /// A stop for the worst case.
    static let maxShown = 400

    init() { restore() }

    // MARK: Places

    /// The places, findable by where they are. A value, so the one read from disk can be put together
    /// off the main thread.
    private struct Index: Sendable {
        private(set) var places: [ApplePOI] = []
        private(set) var slots: [String: Int] = [:]
        /// Places by small squares of the world, so nothing here walks all of them: every kind together
        /// (for what's in view), and each kind apart (for keeping a kind spread out).
        private(set) var cells: [Int64: [Int]] = [:]
        private var kinds: [String: [Int64: [Int]]] = [:]
        static let cellSide = 4096.0   // map points: about 450m in New York
        /// Places of a kind more than this many squares apart don't crowd each other at any zoom they
        /// show at; nor do places of different kinds half as far.
        private static let near: Int64 = 4

        /// A place from one of Apple's lists: new, or one already known that this list ranks higher.
        /// False if it changes nothing.
        mutating func note(_ p: ApplePOI) -> Bool {
            if let slot = slots[p.key] {
                guard p.prominence > places[slot].prominence else { return false }
                places[slot].prominence = p.prominence
                space(slot)
            } else if let twin = twin(of: p) {
                // Apple gives the same place a slightly different spot from one list to the next (a few
                // meters), which made a second place of it. It's the one already known, under both keys.
                slots[p.key] = twin
                guard p.prominence > places[twin].prominence else { return false }
                places[twin].prominence = p.prominence
                space(twin)
            } else {
                let slot = places.count
                places.append(p)
                slots[p.key] = slot
                let cell = Int64(p.mapPoint.x / Self.cellSide) << 32 | Int64(p.mapPoint.y / Self.cellSide)
                cells[cell, default: []].append(slot)
                kinds[p.kind, default: [:]][cell, default: []].append(slot)
                space(slot)
            }
            return true
        }

        /// A place already known with this one's name, within about 40 m of it.
        private func twin(of p: ApplePOI) -> Int? {
            let reach = 40 * MKMapPointsPerMeterAtLatitude(p.coordinate.latitude)
            let cx = Int64(p.mapPoint.x / Self.cellSide), cy = Int64(p.mapPoint.y / Self.cellSide)
            for x in (cx - 1)...(cx + 1) {
                for y in (cy - 1)...(cy + 1) {
                    for j in cells[x << 32 | y] ?? [] where places[j].name == p.name
                        && abs(places[j].mapPoint.x - p.mapPoint.x) < reach && abs(places[j].mapPoint.y - p.mapPoint.y) < reach { return j }
                }
            }
            return nil
        }

        /// Works out how far this place is from a better-known one (of its kind, and of any kind), and
        /// brings in the lesser ones around it, which now have this one that close.
        private mutating func space(_ slot: Int) {
            let p = places[slot], w = p.weight
            let cx = Int64(p.mapPoint.x / Self.cellSide), cy = Int64(p.mapPoint.y / Self.cellSide)
            var mine = ApplePOI.alone, mineAll = ApplePOI.alone
            for (grid, near, all) in [(kinds[p.kind] ?? [:], Self.near, false), (cells, Self.near / 2, true)] {
                let limit = Double(near) * Self.cellSide
                for x in max(0, cx - near)...(cx + near) {
                    for y in max(0, cy - near)...(cy + near) {
                        for j in grid[x << 32 | y] ?? [] where j != slot {
                            let d = hypot(places[j].mapPoint.x - p.mapPoint.x, places[j].mapPoint.y - p.mapPoint.y)
                            guard d < limit else { continue }
                            let theirs = places[j].weight
                            let better = theirs != w ? theirs > w : places[j].tie != p.tie ? places[j].tie > p.tie : places[j].key < p.key
                            if all {
                                if better { mineAll = min(mineAll, d) } else if d < places[j].reachAll { places[j].reachAll = d }
                            } else {
                                if better { mine = min(mine, d) } else if d < places[j].reach { places[j].reach = d }
                            }
                        }
                    }
                }
            }
            places[slot].reach = mine
            places[slot].reachAll = mineAll
        }
    }

    // MARK: What to show

    /// What to show for a region, from everything found so far: the places far enough from a better
    /// one for this zoom. `ahead`: while the map is zooming out, how many times further out it will be
    /// in half a second at the rate it's going (1 when it isn't zooming out).
    func shown(in r: MKCoordinateRegion, zoomingOutBy ahead: Double = 1) -> [ApplePOI] {
        let span = r.span.latitudeDelta, pad = 0.75
        let a = MKMapPoint(CLLocationCoordinate2D(latitude: r.center.latitude + r.span.latitudeDelta * pad, longitude: r.center.longitude - r.span.longitudeDelta * pad))
        let b = MKMapPoint(CLLocationCoordinate2D(latitude: r.center.latitude - r.span.latitudeDelta * pad, longitude: r.center.longitude + r.span.longitudeDelta * pad))
        func inView(_ p: MKMapPoint) -> Bool { p.x > a.x && p.x < b.x && p.y > a.y && p.y < b.y }
        let height = (b.y - a.y) / (2 * pad)
        let need = Self.spacing(span: span) * height, needAll = need
        // Already showing stays showing while it's in view, unless the map zoomed out well past the
        // zoom it appeared at: panning, or new search results arriving, never takes one away. (Each
        // lets go at its own point on the way out, so they thin a few at a time, not all at once.)
        //
        // That's for what has been seen. While the map zooms out, a place that wasn't showing on
        // screen at the last look is judged afresh instead, and for the zoom the map is heading to:
        // the ones just past the screen's edge otherwise slide in with the map and fade out a moment
        // later, as the zoom passes the point where each lets go. So a quick zoom out brings in only
        // what will still belong when it's over, and the rest of what belongs at the zoom the map
        // stops at fades in there, once it has stopped.
        let zoomingOut = ahead > 1.03
        let seen = lastScreen
        var keep: [ApplePOI] = []
        /// Was showing on screen, and has just reached the zoom where it lets go: it stays if it
        /// belongs at this zoom as it is (not at the one ahead).
        var lettingGo: Set<String> = []
        for (key, at) in sticky {
            guard let slot = index.slots[key] else { sticky[key] = nil; continue }
            let p = index.places[slot]
            guard inView(p.mapPoint), !zoomingOut || seen.contains(p.mapPoint) else { sticky[key] = nil; continue }
            guard span < at * (1.3 + 0.4 * Double(p.tie & 0xff) / 255) else {
                sticky[key] = nil
                if zoomingOut { lettingGo.insert(key) }
                continue
            }
            keep.append(p)
        }
        var fresh: [ApplePOI] = []
        let places = index.places, cells = index.cells, side = Index.cellSide
        let x0 = Int64(a.x / side), x1 = Int64(b.x / side), y0 = Int64(a.y / side), y1 = Int64(b.y / side)
        if x1 >= x0, y1 >= y0, (x1 - x0 + 1) * (y1 - y0 + 1) < 4000 {
            for x in x0...x1 { for y in y0...y1 {
                for slot in cells[x << 32 | y] ?? [] where places[slot].reach >= need && places[slot].reachAll >= needAll && inView(places[slot].mapPoint) {
                    let p = places[slot]
                    guard sticky[p.key] == nil else { continue }
                    if zoomingOut, !lettingGo.contains(p.key), p.reach < need * ahead || p.reachAll < needAll * ahead { continue }
                    fresh.append(p)
                }
            } }
        }
        let room = max(0, Self.maxShown - keep.count)
        if fresh.count > room {
            fresh.sort { $0.weight != $1.weight ? $0.weight > $1.weight : $0.key < $1.key }
            fresh.removeLast(fresh.count - room)
        }
        for p in fresh { sticky[p.key] = span }
        // Zoomed in, each place's "appeared at" follows the zoom down, so zooming back out is judged
        // from where you are, not from the widest view it was ever seen at.
        for p in keep where span < sticky[p.key]! { sticky[p.key] = span }
        let mx = (a.x + b.x) / 2, my = (a.y + b.y) / 2, hw = (b.x - a.x) / (4 * pad), hh = (b.y - a.y) / (4 * pad)
        #if DEBUG
        if logging || DebugHUD.enabled {
            // The rule this file exists for: a place that was showing and is still on screen, at the
            // same zoom, is still showing. (Zooming out is meant to thin them, a few at each step of
            // the way, so a step of a zoom isn't counted.)
            let now = Set((keep + fresh).map(\.key))
            for (key, at) in lastKeys where !now.contains(key) && abs(at.x - mx) < hw && abs(at.y - my) < hh && span < lastSpan * 1.003 {
                log("LOST \(key)")
                debugMark("LOST \(key)")
            }
            lastKeys = Dictionary(uniqueKeysWithValues: (keep + fresh).map { ($0.key, $0.mapPoint) })
        }
        #endif
        // The screen, and a pin's width over.
        lastScreen = MKMapRect(x: mx - hw * 1.1, y: my - hh * 1.06, width: hw * 2.2, height: hh * 2.12)
        #if DEBUG
        lastSpan = span
        if logging, keep.count + fresh.count != lastShown {
            lastShown = keep.count + fresh.count
            var by: [String: Int] = [:]
            for p in keep + fresh { by[p.kind.replacingOccurrences(of: "MKPOICategory", with: ""), default: 0] += 1 }
            log("shown \(lastShown) of \(index.places.count): " + by.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        #endif
        return keep + fresh
    }
    /// Places showing now, and the zoom (span) each appeared at.
    private var sticky: [String: Double] = [:]
    /// The screen at the last look.
    private var lastScreen = MKMapRect.null
    #if DEBUG
    private var lastShown = -1
    private var lastKeys: [String: MKMapPoint] = [:]
    private var lastSpan = Double.infinity
    #endif

    // MARK: Tiles

    /// A square of the world at one of the fixed sizes (side = the world's width / 2^z).
    struct Tile: Hashable {
        let z: Int, x: Int, y: Int
        var side: Double { MKMapSize.world.width / Double(1 << z) }
        var rect: MKMapRect { MKMapRect(x: Double(x) * side, y: Double(y) * side, width: side, height: side) }
        var parent: Tile { Tile(z: z - 1, x: x >> 1, y: y >> 1) }

        /// The tiles of one size that a rectangle touches.
        static func over(_ r: MKMapRect, z: Int) -> [Tile] {
            guard !r.isNull, r.width > 0, r.height > 0 else { return [] }
            let side = MKMapSize.world.width / Double(1 << z), last = (1 << z) - 1
            let x0 = max(0, Int(r.minX / side)), x1 = min(last, max(x0, Int((r.maxX / side).rounded(.up)) - 1))
            let y0 = max(0, Int(r.minY / side)), y1 = min(last, max(y0, Int((r.maxY / side).rounded(.up)) - 1))
            guard x1 >= x0, y1 >= y0, (x1 - x0 + 1) * (y1 - y0 + 1) <= 64 else { return [] }
            var out: [Tile] = []
            for x in x0...x1 { for y in y0...y1 { out.append(Tile(z: z, x: x, y: y)) } }
            return out
        }
    }

    /// What Apple's map labels, as searches, most needed first. The first few are searched for
    /// everything on screen before the rest are searched for anything.
    private static let queries = ["restaurant", "coffee", "bar", "park", "subway station",
                                  "things to do", "store", "museum", "bakery", "school", "hospital"]
    private static let firstTier = 5
    /// The biggest tiles searched at a zoom are this many screen points across at the least (and under
    /// twice that); the smallest, a quarter of it.
    private static let tileScreenSide = 830.0
    private static let deepest = 2
    /// Apple lists 25 at the most; a list about that long was cut off, and there's more to find.
    private static let fullList = 20

    /// One search: a tile and which of the queries.
    private struct Ask: Hashable {
        let tile: Tile, query: Int
    }
    /// What a search found out about its tile, besides the places.
    private struct Answer {
        var at: TimeInterval
        /// -1: the list was short, so that's all there is of this kind here, however far in.
        /// 0: a full list, spread over the tile: more will turn up only closer in.
        /// n: a full list bunched in the tile's middle: its edges are bare until it's searched n sizes smaller.
        var finer: Int
    }
    private var done: [Ask: Answer] = [:]
    private static let keepFor: TimeInterval = 30 * 86400
    private var running: Set<Ask> = []
    /// Searches that failed for some reason of their own (not the limit, not the network), by how often.
    private var failed: [Ask: Int] = [:]
    private var wanted: [Ask] = []
    /// When each of the last minute's searches was sent. Kept between launches: Apple's count doesn't
    /// start again because the app did.
    private var sent: [Date] = (UserDefaults.standard.array(forKey: "apple.sent") as? [Double] ?? []).map(Date.init(timeIntervalSince1970:)) {
        didSet { if sent != oldValue { UserDefaults.standard.set(sent.map(\.timeIntervalSince1970), forKey: "apple.sent") } }
    }
    private static let perMinute = 46          // Apple's limit is 50
    private static let heldBack = 10           // kept for the first searches of wherever the map goes next
    private static let atOnce = 4
    private var retry: Task<Void, Never>?
    private var notify: Task<Void, Never>?

    /// What the map shows: a rectangle of the world, at so many screen points per map point.
    private var view: (rect: MKMapRect, scale: Double, eager: Bool)?
    private var reserve = heldBack
    private var lastLook: (mid: MKMapPoint, scale: Double, at: CFTimeInterval)?
    private var restored = false

    /// The map shows this rectangle at this scale (screen points per map point): search what's missing.
    /// `eager` false: only the first-tier searches at the biggest size, and only with most of the
    /// minute's searches unspent (for when Apple's places aren't showing but might be asked for).
    /// `moving`: the map is on its way somewhere. Going fast, nothing is searched for the ground it
    /// passes over (and what was still wanted for where it left is dropped): the searches are too few
    /// to spend on ground nobody is looking at.
    func want(_ visible: MKMapRect, scale: Double, eager: Bool = true, moving: Bool = false) {
        guard scale > 0, visible.width > 0 else { return }
        let now = CACurrentMediaTime(), mid = MKMapPoint(x: visible.midX, y: visible.midY)
        defer { lastLook = (mid, scale, now) }
        if moving, let last = lastLook, now - last.at < 0.5, now > last.at {
            let speed = hypot(mid.x - last.mid.x, mid.y - last.mid.y) * scale / (now - last.at)      // screen points a second
            let zoom = abs(log2(scale / last.scale)) / (now - last.at)                               // doublings a second
            if speed > 250 || zoom > 0.6 {
                wanted = []
                return
            }
        }
        view = (visible, scale, eager)
        reserve = eager ? Self.heldBack : 25
        // Not before what's on disk is back: it would search again for what's already known.
        guard restored else { return }
        plan()
        pump()
    }

    /// Lists the searches still needed for what's on screen, in the order to make them.
    private func plan() {
        guard let view else { return }
        let top = max(3, min(20, Int(floor(log2(MKMapSize.world.width * view.scale / Self.tileScreenSide)))))
        let finest = top + Self.deepest
        let mid = MKMapPoint(x: view.rect.midX, y: view.rect.midY)
        func far(_ t: Tile) -> Double { let r = t.rect; return hypot(r.midX - mid.x, r.midY - mid.y) }
        let tiles = Tile.over(view.rect, z: top).sorted { far($0) < far($1) }
        guard !tiles.isEmpty, tiles.count <= 12 else { return }
        let now = Date().timeIntervalSince1970

        var part: [(ask: Ask, order: Double)] = []
        func answer(_ t: Tile, _ q: Int) -> Answer? {
            guard let a = done[Ask(tile: t, query: q)], now - a.at < Self.keepFor else { return nil }
            return a
        }
        /// The tiles of a smaller size inside `t` that matter now: those whose middle is on screen, or nearly.
        func inside(_ t: Tile, z: Int) -> [Tile] {
            let side = MKMapSize.world.width / Double(1 << z)
            let reach = view.rect.insetBy(dx: -side / 4, dy: -side / 4)
            return Tile.over(view.rect.intersection(t.rect), z: z)
                .filter { reach.contains(MKMapPoint(x: $0.rect.midX, y: $0.rect.midY)) }
                .sorted { far($0) < far($1) }
        }
        /// What the tiles around `t` (its own size) say. `bunched`: all of those searched came back
        /// bunched, by at least this much, so `t` would too. `waiting`: none is searched yet, but one
        /// is about to be.
        var asked: Set<Ask> = []
        func around(_ t: Tile, _ q: Int) -> (bunched: Int?, waiting: Bool) {
            var least = Int.max, pending = false
            for dx in -1...1 { for dy in -1...1 where dx != 0 || dy != 0 {
                let n = Ask(tile: Tile(z: t.z, x: t.x + dx, y: t.y + dy), query: q)
                if let a = answer(n.tile, q) { least = min(least, a.finer) }
                else if running.contains(n) || asked.contains(n) { pending = true }
            } }
            return (least != .max && least >= 1 ? least : nil, least == .max && pending)
        }
        func cover(_ t: Tile, _ q: Int) {
            let ask = Ask(tile: t, query: q)
            if let a = answer(t, q) {
                // Searched. Bunched in the middle: its smaller tiles are wanted too.
                let z = min(t.z + a.finer, finest)
                if a.finer > 0, z > t.z, view.eager { for u in inside(t, z: z) { cover(u, q) } }
                return
            }
            if running.contains(ask) || failed[ask, default: 0] >= 3 { return }
            // Not searched itself. A bigger tile over it may have said there's nothing more to find
            // here, or how small the tiles need to be.
            var up = t
            for _ in 0..<8 where up.z > 3 {
                up = up.parent
                guard let a = answer(up, q) else { continue }
                if a.finer < 0 { return }
                let z = min(up.z + a.finer, finest)
                if z > t.z {
                    if view.eager { for u in inside(t, z: z) { cover(u, q) } }
                    return
                }
                break
            }
            // Its neighbours may save the search. All bunched: this one would be too, so go straight
            // to its smaller tiles. One being searched and nothing known yet: wait for what it says.
            if t.z < finest, view.eager {
                let (bunched, waiting) = around(t, q)
                if let bunched {
                    for u in inside(t, z: min(t.z + bunched, finest)) { cover(u, q) }
                    return
                }
                if waiting { return }
            }
            // Whole tiles before the smaller ones, each lot from the middle of the screen out.
            part.append((ask, (t.z > top ? 1e12 : 0) + far(t)))
            asked.insert(ask)
        }

        var list: [Ask] = []
        for tier in [0..<Self.firstTier, Self.firstTier..<Self.queries.count] {
            if !view.eager, tier.lowerBound > 0 { break }
            part = []
            for q in tier { for t in tiles { cover(t, q) } }
            list += part.sorted { $0.order < $1.order }.map(\.ask)
        }
        wanted = list
    }

    private func pump() {
        let now = Date()
        sent.removeAll { now.timeIntervalSince($0) > 60 }
        while running.count < Self.atOnce, let next = wanted.first {
            // The first-tier searches may use the whole minute; the rest leave some for the next move.
            let limit = next.query < Self.firstTier && reserve == Self.heldBack ? Self.perMinute : Self.perMinute - reserve
            guard sent.count < limit else { break }
            wanted.removeFirst()
            sent.append(now)
            run(next)
        }
        // Out of searches for now with work left: come back when the oldest one is a minute old.
        retry?.cancel()
        if !wanted.isEmpty, running.count < Self.atOnce, let oldest = sent.first {
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(1, 60 - now.timeIntervalSince(oldest) + 0.5)))
                guard !Task.isCancelled else { return }
                self?.plan()
                self?.pump()
            }
        }
    }

    private func run(_ ask: Ask) {
        running.insert(ask)
        Task { [weak self] in
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = Self.queries[ask.query]
            req.region = MKCoordinateRegion(ask.tile.rect)
            req.regionPriority = .required
            req.resultTypes = .pointOfInterest
            var items: [MKMapItem] = []
            do {
                items = try await MKLocalSearch(request: req).start().mapItems
            } catch {
                guard let self else { return }
                self.running.remove(ask)
                let code = (error as? MKError)?.code
                #if DEBUG
                self.log("\(ask.tile.z)/\(ask.tile.x)/\(ask.tile.y) \(Self.queries[ask.query]): FAILED \((error as NSError).domain) \((error as NSError).code)")
                #endif
                if code == .placemarkNotFound {
                    // Nothing of that kind there: that's an answer, and not to be asked again.
                    self.done[ask] = Answer(at: Date().timeIntervalSince1970, finer: -1)
                    self.scheduleSave()
                } else {
                    // Refused (over Apple's limit after all) or no network: it's asked again later,
                    // and nothing more is sent for a minute, or a few seconds.
                    if code != .loadingThrottled, (error as NSError).domain != NSURLErrorDomain { self.failed[ask, default: 0] += 1 }
                    let stamp = code == .loadingThrottled ? Date() : Date().addingTimeInterval(-55)
                    self.sent += Array(repeating: stamp, count: max(0, Self.perMinute - self.sent.count))
                    self.sent.sort()
                }
                self.plan()
                self.pump()
                return
            }
            guard let self else { return }
            self.running.remove(ask)
            #if DEBUG
            self.log("\(ask.tile.z)/\(ask.tile.x)/\(ask.tile.y) \(Self.queries[ask.query]): \(items.count) finer \(Self.finer(items.map { MKMapPoint($0.placemark.coordinate) }, side: ask.tile.side)) sent \(self.sent.count) left \(self.wanted.count)")
            #endif
            let n = Double(max(items.count, 1))
            var changed = false
            for (i, item) in items.enumerated() {
                guard let name = item.name, !name.isEmpty, item.pointOfInterestCategory != nil else { continue }
                let c = item.placemark.coordinate
                let key = "a:\(name)|\(Int(c.latitude * 1e4))|\(Int(c.longitude * 1e4))"
                var p = ApplePOI(key: key, name: name, coordinate: c, category: item.pointOfInterestCategory)
                p.prominence = 1 - Double(i) / n
                if self.index.note(p) { changed = true }
            }
            self.done[ask] = Answer(at: Date().timeIntervalSince1970,
                                    finer: Self.finer(items.map { MKMapPoint($0.placemark.coordinate) }, side: ask.tile.side))
            self.scheduleSave()
            if changed { self.changedSoon() }
            self.plan()
            self.pump()
        }
    }

    /// What a list says about the tile it was for: all there is (-1), spread over it (0), or bunched
    /// in its middle, and by how many halvings (see `Answer.finer`).
    private static func finer(_ points: [MKMapPoint], side: Double) -> Int {
        guard points.count >= fullList else { return -1 }
        // How much of the tile the middle 80% of the list covers each way (one stray result far out
        // doesn't count), scaled back up to the whole list.
        let xs = points.map(\.x).sorted(), ys = points.map(\.y).sorted()
        let lo = points.count / 10, hi = points.count - 1 - lo
        let extent = max(((xs[hi] - xs[lo]) * (ys[hi] - ys[lo])).squareRoot() / 0.8, side / 64)
        guard extent * 1.6 < side else { return 0 }
        return max(1, Int(log2(side / (2 * extent)).rounded()))
    }

    #if DEBUG
    /// DMAPS_APPLELOG=1: every search and what came of it, in Documents/apple.log.
    private let logging = ProcessInfo.processInfo.environment["DMAPS_APPLELOG"] != nil
    private var logged = ""
    private let began = CACurrentMediaTime()
    private func log(_ line: String) {
        guard logging else { return }
        logged += String(format: "%7.2f ", CACurrentMediaTime() - began) + line + "\n"
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("apple.log")
        try? logged.write(to: url, atomically: true, encoding: .utf8)
    }
    #endif

    /// Several searches finishing together are reported as one change.
    private func changedSoon() {
        guard notify == nil else { return }
        notify = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self else { return }
            self.notify = nil
            self.onChange?()
        }
    }

    // MARK: Disk

    /// Kept in Caches between launches, so the map fills at once and no area is searched twice.
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("apple-places-3.json")
    private struct Saved: Codable {
        struct Search: Codable {
            var z: Int, x: Int, y: Int, query: String, at: TimeInterval, finer: Int
        }
        var pois: [ApplePOI]
        var done: [Search]
    }
    private var saveTask: Task<Void, Never>?

    /// Read and decoded off the main thread; the map shows what's there a moment after launch.
    private func restore() {
        let file = Self.file
        Task { [weak self] in
            let saved = await Task.detached(priority: .userInitiated) { () -> (index: Index, done: [Saved.Search])? in
                // The files from before (kept differently) are no use any more.
                for old in ["apple-pois.json", "apple-places.json", "apple-places-2.json"] {
                    try? FileManager.default.removeItem(at: file.deletingLastPathComponent().appendingPathComponent(old))
                }
                guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
                var index = Index()
                for p in saved.pois { _ = index.note(p) }
                return (index, saved.done)
            }.value
            guard let self else { return }
            self.restored = true
            if let saved {
                self.index = saved.index
                let now = Date().timeIntervalSince1970
                for s in saved.done where now - s.at < Self.keepFor {
                    guard let q = Self.queries.firstIndex(of: s.query) else { continue }
                    self.done[Ask(tile: Tile(z: s.z, x: s.x, y: s.y), query: q)] = Answer(at: s.at, finer: s.finer)
                }
                self.onChange?()
            }
            self.plan()
            self.pump()
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            let saved = Saved(pois: self.index.places, done: self.done.map {
                Saved.Search(z: $0.key.tile.z, x: $0.key.tile.x, y: $0.key.tile.y, query: Self.queries[$0.key.query], at: $0.value.at, finer: $0.value.finer)
            })
            let file = Self.file
            Task.detached(priority: .utility) {
                if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
            }
        }
    }
}

extension ApplePOI {
    /// The same emoji pins as ours: from the name first (the rules our places use), else Apple's category.
    static func emoji(name: String, category: MKPointOfInterestCategory?) -> String {
        let n = " " + name.lowercased().folding(options: .diacriticInsensitive, locale: nil) + " "
        if category == .publicTransport {
            if n.contains(" stop ") || n.contains(" bus") { return "🚏" }
            if n.contains("ferry") { return "⛴️" }
            return "🚇"
        }
        for (word, e) in Place.nameWords where n.contains(word) { return e }
        // A cocktail until Google says what kind of bar it is (see HoursStore.emoji).
        if n.contains(" bar") { return "🍸" }
        return category.flatMap { Self.categoryEmoji[$0] } ?? "📍"
    }

    private static let categoryEmoji: [MKPointOfInterestCategory: String] = [
        .restaurant: "🥘", .cafe: "☕️", .bakery: "🥐", .foodMarket: "🧺", .brewery: "🍺", .winery: "🍷",
        .nightlife: "🍸", .distillery: "🥃", .store: "🛍️", .pharmacy: "💊", .hospital: "🏥",
        .park: "🌳", .nationalPark: "🏞️", .beach: "🏖️", .campground: "⛺️", .zoo: "🦁", .aquarium: "🐠",
        .amusementPark: "🎢", .museum: "🏛️", .theater: "🎭", .movieTheater: "🎬", .musicVenue: "🎵",
        .library: "📚", .landmark: "⭐️", .castle: "🏰", .nationalMonument: "🗽", .stadium: "🏟️",
        .fitnessCenter: "🏋️", .airport: "✈️", .parking: "🅿️", .gasStation: "⛽️", .evCharger: "🔌",
        .hotel: "🏨", .school: "🏫", .university: "🎓", .bank: "🏦", .atm: "🏧", .postOffice: "📮",
        .police: "🚓", .fireStation: "🚒", .laundry: "🧺", .carRental: "🚗", .marina: "⛵️",
    ]
}
