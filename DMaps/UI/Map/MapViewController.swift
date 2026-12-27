import MapKit
import SwiftUI
import UIKit

/// The one main screen: Apple's map, Google's places. A search runs inside what's on screen (NYC is
/// dense, so the usual search covers a few blocks), drops pins, and opens the results sheet.
final class MapViewController: UIViewController, MKMapViewDelegate, CLLocationManagerDelegate, UIGestureRecognizerDelegate {
    let map = MKMapView()
    /// The map hosted through SwiftUI for its color effects (see MapEffects).
    private let tint = MapTint()
    private lazy var mapHost: UIHostingController<MapEffectsView> = {
        let h = UIHostingController(rootView: MapEffectsView(map: map, tint: tint))
        h.safeAreaRegions = []
        h.view.backgroundColor = .clear
        return h
    }()
    /// Every place on the map, ours and Apple's, drawn in Metal with no overlaps (MapKit's own are off).
    private(set) lazy var placeLayer = PlaceLayer(map: map)
    /// A finger is down on the map.
    private(set) var isTouched = false
    /// The map is moving (under a finger or on its own) or a pin is visibly changing size. Both are
    /// drawn on the main thread, so work that holds it up for more than a frame shows as a stutter
    /// while this is true, and doesn't show a moment later.
    var isMoving: Bool { isTouched || placeLayer.isMoving }
    private let applePOIs = ApplePOIStore()
    /// Google's opening hours for Apple's places.
    private let hours = HoursStore()
    /// Top right, as in Apple Maps: map style above, my location below.
    private let controls = ChromeCapsule(vertical: true)
    /// The Saved toggle under the map controls: on shows only saved places, off only Apple's.
    private let savedToggle = ChromeCapsule()
    private var savedButton: UIButton?
    /// Under the star: which kinds of Apple's places show.
    private let kindFilter = ChromeCapsule()
    /// The location button is a compass too: its dial turns with the map (N marks north), and the
    /// arrow in it points the way the phone faces.
    private let dial = CompassDial()
    private var facing: Double?
    private weak var locateButton: UIButton?
    /// Saved places on the map (rather than Apple's). Asked every frame while the map moves, so it's
    /// read once and kept here; the star writes it back to defaults.
    private var savedOn: Bool {
        get { savedState }
        set {
            savedState = newValue
            #if DEBUG
            if savedForced { return }
            #endif
            UserDefaults.standard.set(newValue, forKey: "mapShowsSaved")
        }
    }
    private lazy var savedState: Bool = {
        #if DEBUG
        // DMAPS_SAVED=0/1 forces the toggle for test runs, whatever is stored (and stores nothing).
        if let v = ProcessInfo.processInfo.environment["DMAPS_SAVED"] { savedForced = true; return v == "1" }
        #endif
        return UserDefaults.standard.object(forKey: "mapShowsSaved") as? Bool ?? true
    }()
    #if DEBUG
    private var savedForced = false
    #endif
    private let location = CLLocationManager()
    private let searchAreaButton = ChromeCapsule()

    private var query: String?
    private var results: [Place] = []
    private var searchedRegion: MKCoordinateRegion?
    private var searchTask: Task<Void, Never>?
    private var sheet: SheetController?
    /// The saved list being shown (nil: all saved places).
    private var savedList: String?
    private var style = MapStyle.muted

    enum MapStyle: String, CaseIterable {
        case muted = "Muted", standard = "Standard", satellite = "Satellite"
        var symbol: String { ["map", "map.fill", "globe.americas"][MapStyle.allCases.firstIndex(of: self)!] }
    }

    private static let screenshotRun = ProcessInfo.processInfo.environment["DMAPS_SCREEN"] != nil

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.Color.background

        map.delegate = self
        // Where the user is is drawn by our layer too (see `startLocation`), not by MapKit.
        map.showsUserLocation = false
        map.showsCompass = false
        // Apple's places are drawn by our layer instead, alongside ours, so the two never collide.
        map.pointOfInterestFilter = Self.nativePOIs ? .includingAll : .excludingAll
        map.selectableMapFeatures = []
        // Flat: the layer's projection is a scale and a turn of the visible map. Two fingers turn it.
        map.isRotateEnabled = true
        map.isPitchEnabled = false
        addChild(mapHost)
        view.addSubview(mapHost.view)
        mapHost.view.pinEdges(to: view)
        mapHost.didMove(toParent: self)
        // Right above the map, under the buttons and the sheet.
        view.insertSubview(placeLayer, aboveSubview: mapHost.view)
        placeLayer.isHidden = Self.nativePOIs
        placeLayer.pinEdges(to: view)
        // Behind the status bar the map and its pins blur away toward the top, a little, with a
        // faint wash of the page color, so the clock stays readable over busy ground.
        let statusBlur = ProgressiveBlurBackdrop(radius: 6, washed: 0.35)
        view.insertSubview(statusBlur, aboveSubview: placeLayer)
        NSLayoutConstraint.activate([
            statusBlur.topAnchor.constraint(equalTo: view.topAnchor),
            statusBlur.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBlur.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBlur.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Theme.Space.m),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(mapTapped(_:)))
        tap.delegate = self
        map.addGestureRecognizer(tap)
        let touches = TouchWatcher()
        touches.onChange = { [weak self] down in
            self?.isTouched = down
            self?.placeLayer.touching(down)
        }
        map.addGestureRecognizer(touches)
        applePOIs.onChange = { [weak self] in self?.refreshApplePOIs() }
        hours.onChange = { [weak self] in self?.hoursChanged() }
        applyStyle()

        let start = ProcessInfo.processInfo.environment["DMAPS_DEMO"] == "1" || PlacesAPI.isDemo ? DemoPlaces.center
            : (location.location?.coordinate ?? DemoPlaces.center)
        map.setRegion(MKCoordinateRegion(center: start, latitudinalMeters: 700, longitudinalMeters: 700), animated: false)
        #if DEBUG
        // DMAPS_APPLE=<name>@<lat>,<lng>: opens Apple's place of that name around there, as a tap on it would.
        if let spec = ProcessInfo.processInfo.environment["DMAPS_APPLE"]?.split(separator: "@"), spec.count == 2 {
            let at = spec[1].split(separator: ",").compactMap { Double($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                Task {
                    let req = MKLocalSearch.Request()
                    req.naturalLanguageQuery = String(spec[0])
                    req.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: at[0], longitude: at[1]), latitudinalMeters: 4000, longitudinalMeters: 4000)
                    guard let item = try? await MKLocalSearch(request: req).start().mapItems.first, let self else { debugMark("DMAPS_APPLE: not found"); return }
                    let c = item.placemark.coordinate
                    debugMark("DMAPS_APPLE: \(item.name ?? "") \(c.latitude),\(c.longitude)")
                    self.map.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: 500, longitudinalMeters: 500), animated: false)
                    // DMAPS_APPLE_ROW=1: as one of Apple's rows in a search's results, rather than its pin.
                    if ProcessInfo.processInfo.environment["DMAPS_APPLE_ROW"] != nil, let p = ApplePlaces.place(item) {
                        self.open(p, centered: true)
                        return
                    }
                    self.openApple(ApplePOI(key: "a:debug|\(item.name ?? "")", name: item.name ?? "", coordinate: c, category: item.pointOfInterestCategory))
                    // DMAPS_CARD=1: and then Apple's card for it.
                    if ProcessInfo.processInfo.environment["DMAPS_CARD"] != nil {
                        try? await Task.sleep(for: .seconds(5))
                        (self.sheet?.nav.topViewController as? PlaceViewController)?.showAppleCard()
                    }
                }
            }
        }
        // DMAPS_TURN=degrees: the map starts turned, for screenshots.
        if let turn = ProcessInfo.processInfo.environment["DMAPS_TURN"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [map] in
                guard let c = map.camera.copy() as? MKMapCamera else { return }
                c.heading = turn
                map.setCamera(c, animated: false)
            }
        }
        #endif

        controls.addButton(symbol: "map", label: "Map style", menu: { [weak self] in self?.styleMenu() ?? [] })
        let locate = controls.addButton(symbol: "location", label: "My location") { [weak self] in self?.centerOnUser() }
        locate.configuration?.image = nil
        locateButton = locate
        locate.addSubview(dial)
        NSLayoutConstraint.activate([dial.centerXAnchor.constraint(equalTo: locate.centerXAnchor), dial.centerYAnchor.constraint(equalTo: locate.centerYAnchor)])
        view.addSubview(controls)
        savedButton = savedToggle.addButton(symbol: "star", label: "Saved places") { [weak self] in self?.toggleSaved() }
        updateSavedButton()
        view.addSubview(savedToggle)
        kindFilter.addButton(symbol: "line.3.horizontal.decrease", label: "Kinds of places", menu: { [weak self] in self?.kindMenu() ?? [] })
        view.addSubview(kindFilter)
        NSLayoutConstraint.activate([
            kindFilter.topAnchor.constraint(equalTo: savedToggle.bottomAnchor, constant: Theme.Space.s),
            kindFilter.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
            controls.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Theme.Space.s),
            controls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Theme.Space.m),
            savedToggle.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: Theme.Space.s),
            savedToggle.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
        ])

        setUpSearchAreaButton()
        #if DEBUG
        // DMAPS_SPAN=<meters>[@lat,lng]: the map opens showing that much, there.
        if let v = ProcessInfo.processInfo.environment["DMAPS_SPAN"] {
            let parts = v.split(separator: "@"), at = parts.dropFirst().first?.split(separator: ",").compactMap { Double($0) } ?? []
            if let span = Double(parts[0]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let c = at.count == 2 ? CLLocationCoordinate2D(latitude: at[0], longitude: at[1]) : self.map.centerCoordinate
                    self.map.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: span, longitudinalMeters: span), animated: false)
                }
            }
        }
        // For UI tests: the middle of the map as something to pinch (a pinch on the whole screen
        // starts with a finger on the search bar). Touches go through it.
        let pinchArea = UIView()
        pinchArea.isUserInteractionEnabled = false
        pinchArea.isAccessibilityElement = true
        pinchArea.accessibilityIdentifier = "map middle"
        pinchArea.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(pinchArea, aboveSubview: placeLayer)
        NSLayoutConstraint.activate([
            pinchArea.centerXAnchor.constraint(equalTo: view.centerXAnchor), pinchArea.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.62),
            pinchArea.topAnchor.constraint(equalTo: view.topAnchor, constant: 150), pinchArea.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.5),
        ])
        SyncProbe.shared.start(map: map, ours: placeLayer.layer as? CAMetalLayer)
        #endif

        location.delegate = self
        // Screenshot runs (DMAPS_SCREEN) never ask for location, so no prompt covers the screen.
        if location.authorizationStatus == .notDetermined, !Self.screenshotRun {
            location.requestWhenInUseAuthorization()
        }
        startLocation()

        NotificationCenter.default.addObserver(forName: Favorites.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.savedFor = [:]; self?.placeLayer.favoritesChanged(); self?.reloadPins(); self?.refreshApplePOIs() }
        }
        reloadPins()
    }

    // MARK: Searching

    /// Runs a search in what's on screen. `live`: while typing (the sheet and keyboard stay as they are);
    /// otherwise it's committed: the sheet drops to half height to show the pins.
    func search(_ q: String, live: Bool = false) {
        if !live { Recents.add(q) }
        query = q
        savedList = nil
        searchedRegion = map.region
        hideSearchAreaButton()
        searchTask?.cancel()
        liftTask?.cancel()
        if !live { lifted = false }
        refreshApplePOIs()
        let sheet = showSheet()
        sheet.home.showSearch(.loading(q))
        if !live { sheet.showHome() }
        let region = map.region
        searchTask = Task { [weak self] in
            do {
                // Google's, and with them the places only Apple has.
                async let apple = PlacesAPI.isDemo ? [] : ApplePlaces.search(q, in: region)
                // And the same search not held to what's on screen: a place asked for by name
                // ("equinox orchard st") is wanted wherever the map happens to be.
                async let wide = PlacesAPI.isDemo ? nil : try? PlacesAPI.search(q, in: region, around: true)
                let inView = try await PlacesAPI.search(q, in: region)
                let google = Self.withNamed(inView, from: await wide ?? [], for: q)
                let places = await Self.resolved(ApplePlaces.merged(google, with: await apple, for: q))
                guard !Task.isCancelled, let self else { return }
                // The top rows' photos start loading before the rows are even laid out.
                PlaceCell.warm(Array(places.prefix(4)))
                self.results = places
                self.reloadPins()
                sheet.home.showSearch(.places(q, places))
                self.liftIfElsewhere(q, live: live)
            } catch {
                guard !Task.isCancelled else { return }
                sheet.home.showSearch(.failed(error.localizedDescription))
            }
        }
    }

    /// What's on screen, led by any place elsewhere whose name fits what was typed better than
    /// anything on screen does. Nothing on screen at all: whatever's nearest.
    private static func withNamed(_ inView: [Place], from wide: [Place], for q: String) -> [Place] {
        if inView.isEmpty { return wide }
        guard q.split(separator: " ").count >= 2 else { return inView }
        let best = inView.map { NameMatch.score(q, $0.name) }.max() ?? 0
        let named = wide.filter { w in
            NameMatch.score(q, w.name) >= 0.8 && NameMatch.score(q, w.name) > best && !inView.contains { $0.id == w.id }
        }
        return named + inView
    }

    /// The search key on results already showing for that query: no new request, just commit.
    func commitSearch(_ q: String) {
        Recents.add(q)
        showSheet().showHome()
    }

    // MARK: Results off the map

    private var liftTask: Task<Void, Never>?
    /// The sheet went up by itself for this search already: it doesn't again until the next one
    /// (pulled back down, it stays down).
    private var lifted = false

    /// Some result's pin is on the part of the map the half-height sheet leaves showing.
    private var resultsInSight: Bool {
        guard let sheet else { return true }
        let sight = CGRect(x: 0, y: view.safeAreaInsets.top, width: view.bounds.width,
                           height: sheet.restingTop(.medium) - view.safeAreaInsets.top)
        return results.contains { p in sight.contains(map.convert(CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude), toPointTo: view)) }
    }

    /// A search at half height whose results are all somewhere else: the map has nothing to show
    /// for it, so the sheet goes up to full and the list does the showing. It waits a moment first
    /// (longer while typing), and goes only if by then nothing has changed: same query, same
    /// height, no finger on the sheet, still nothing in sight. Once a search; never back down.
    private func liftIfElsewhere(_ q: String, live: Bool) {
        liftTask?.cancel()
        guard !lifted, !results.isEmpty, !resultsInSight else { return }
        liftTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(live ? 600 : 250))
            guard let self, !Task.isCancelled, let sheet = self.sheet, self.query == q,
                  sheet.showingHome, sheet.home.typedQuery == q, sheet.detent == .medium, !sheet.touched,
                  !self.results.isEmpty, !self.resultsInSight else { return }
            self.lifted = true
            sheet.lift()
        }
    }

    func clearSearch() {
        searchTask?.cancel()
        liftTask?.cancel()
        lifted = false
        query = nil
        results = []
        searchedRegion = nil
        savedList = nil
        hideSearchAreaButton()
        reloadPins()
        refreshApplePOIs()
    }

    // MARK: Sheet

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if sheet == nil, view.bounds.height > 0 { showSheet() }
        updateObstacles()
        hideMapCredits()
    }

    /// MapKit's logo and "Legal" link, at the bottom left, are hidden: the search bar sits there.
    /// They are plain subviews of the map, found by their class names (the map's size and its
    /// rectangles stay exactly as they are, which stretching the map past the screen would change).
    /// MapKit can show them again when it lays out, so this runs on every layout.
    private func hideMapCredits() {
        for v in map.subviews {
            let name = NSStringFromClass(type(of: v))
            if name.contains("AppleLogo") || name.contains("Attribution"), !v.isHidden { v.isHidden = true }
        }
    }

    /// The sheet is always there: collapsed to the search bar when nothing else is showing.
    @discardableResult
    private func showSheet() -> SheetController {
        if let sheet { return sheet }
        let s = SheetController(map: self)
        s.onReturnHome = { [weak self] in self?.clearSearch() }
        sheet = s
        s.show()
        return s
    }

    /// The map buttons step aside once the sheet comes up past them, as in Apple Maps.
    func sheetTopChanged(_ top: CGFloat, animated: Bool) {
        let hidden = top < kindFilter.frame.maxY + Theme.Space.s
        guard (controls.alpha == 0) != hidden else { return }
        let change = { self.controls.alpha = hidden ? 0 : 1; self.savedToggle.alpha = hidden ? 0 : 1; self.kindFilter.alpha = hidden ? 0 : 1; self.searchAreaButton.alpha = hidden ? 0 : (self.searchAreaButton.isHidden ? 0 : 1) }
        animated ? UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState], animations: change) : change()
        updateObstacles()
    }

    /// A saved list (or all saved places) in the sheet, and only its pins on the map.
    func showSaved(list: String?) {
        if !savedOn { savedOn = true; updateSavedButton(); refreshApplePOIs() }
        searchTask?.cancel()
        query = nil
        results = []
        savedList = list
        hideSearchAreaButton()
        reloadPins()
        let s = showSheet()
        s.results.show(.saved(list))
        s.showResults()
    }

    #if DEBUG
    var debugMap: MKMapView { map }

    func debugHome() -> HomeViewController { showSheet().home }
    func debugOpenResult(_ i: Int) { if results.indices.contains(i) { open(results[i], centered: true) } }
    func debugBack() { sheet?.nav.popViewController(animated: true) }

    func debugFocusSearch() {
        showSheet().home.field.becomeFirstResponder()
    }

    func debugExpandHome(typing: String?) {
        let s = showSheet()
        s.setDetent(.large)
        if let typing {
            s.home.field.becomeFirstResponder()
            s.home.field.text = typing
            s.home.field.sendActions(for: .editingChanged)
        }
    }
    #endif

    /// From a pin or a row: the place opens in the sheet and its pin is selected. `centered` (from a
    /// row): the map moves to put the place in the middle of what shows above the sheet.
    func open(_ place: Place, centered: Bool = false, fromMap: Bool = false) {
        debugMark("open \(place.name)")
        let s = showSheet()
        if let current = s.nav.topViewController as? PlaceViewController, current.place.id == place.id { return }
        placeLayer.select(.ours(place))
        // One of Apple's from a search (Google's own results for the search didn't have it): Google
        // may still list it, under its name. The page opens with Apple's and fills in if so.
        var find: Task<Place?, Never>?
        if ApplePlaces.isApple(place) {
            find = Task { await Self.google(named: place.name, at: place.coordinate) ?? place }
        }
        // (While it's looked up the page has only the name: Apple's picture of the street isn't
        // shown first and then swapped for Google's photos.)
        var shown = place
        if find != nil { shown.photos = [] }
        s.openPlace(shown, finding: find, fromMap: fromMap)
        keepVisible(place.coordinate, centered: true)
    }

    /// One of Apple's places was tapped. Its pin is selected and its page opens at once, with what
    /// Apple gave (the name); the rest fills in when the same place is found on Google (by name, close
    /// by). The pin stays Apple's own throughout, so it doesn't move or change.
    private func openApple(_ a: ApplePOI) {
        debugMark("tap apple \(a.name)")
        Haptics.select()
        let s = showSheet()
        if placeLayer.selectedKey == a.key, s.nav.topViewController is PlaceViewController { return }
        placeLayer.select(.apple(a))
        // Opened before: it's known which Google place this is, so the page opens whole, at once.
        // Or it's among Google's places already fetched for this part of the map: the same, with no request.
        let already = hours.known(a.key) ?? hours.guess(a)
        if let known = already {
            hours.learn(known, for: a.key)
            placeLayer.keepEmoji(a.emoji, for: known.id)
            s.openPlace(known, title: a.name, fromMap: true)
            keepVisible(a.coordinate, centered: true)
            return
        }
        let stub = Place(id: "apple:" + a.key, name: a.name, latitude: a.coordinate.latitude, longitude: a.coordinate.longitude,
                         photos: [], reviews: [])
        let find = Task { [weak self] () -> Place? in
            // Not on Google (a place that's new, say): then what Apple has for it.
            guard let best = await Self.google(for: a) else { return await Self.apple(for: a, as: stub) }
            self?.placeLayer.keepEmoji(a.emoji, for: best.id)
            self?.hours.learn(best, for: a.key)
            return best
        }
        s.openPlace(stub, finding: find, fromMap: true)
        keepVisible(a.coordinate, centered: true)
    }

    /// The Google place that one of Apple's is, asked for by name.
    ///
    /// First among what Google has within a few doors of Apple's spot. Then, as Google puts some
    /// places further off than that, among what it has by that name around there. In both the name
    /// has to be the place's (see NameMatch): the nearest thing of any name was often the shop next
    /// door. Failing that, the first answer if it's on the very spot (the two sometimes call a
    /// place by quite different names).
    /// A request that fails is made once more: a failure isn't "Google doesn't have it".
    private static func google(for a: ApplePOI) async -> Place? {
        a.key.hasPrefix(Subway.stationKey) ? await station(a) : await google(named: a.name, at: a.coordinate)
    }

    /// A subway station's listing on Google: the nearest subway station to it that Google has by
    /// that name. (Google uses the MTA's names. A big station has a listing for each line's part
    /// of it, so the nearest is the one for the dot that was tapped.)
    private static func station(_ a: ApplePOI) async -> Place? {
        let here = CLLocation(latitude: a.coordinate.latitude, longitude: a.coordinate.longitude)
        func far(_ p: Place) -> Double { here.distance(from: CLLocation(latitude: p.latitude, longitude: p.longitude)) }
        let region = MKCoordinateRegion(center: a.coordinate, latitudinalMeters: 500, longitudinalMeters: 500)
        for attempt in 0..<2 {
            if let found = try? await PlacesAPI.search(a.name + " subway station", in: region, around: true, type: "subway_station") {
                return found.filter { far($0) < 350 }.min { far($0) < far($1) }
            }
            if Task.isCancelled { return nil }
            if attempt == 0 { try? await Task.sleep(for: .milliseconds(500)) }
        }
        return nil
    }

    /// A search's results with each of Apple's places swapped for the Google place it is, where
    /// Google has it: Google's answer to the search itself is twenty places at the most, and leaves
    /// out plenty that it does list. All looked up at once; one that takes over 1.2 seconds stays
    /// Apple's for now (and is looked up again when it's opened).
    private static func resolved(_ places: [Place]) async -> [Place] {
        let apples = places.filter { ApplePlaces.isApple($0) }
        guard !apples.isEmpty else { return places }
        let found = LockedBox<[String: Place]>([:])
        let looking = Task {
            await withTaskGroup(of: Void.self) { group in
                for a in apples {
                    group.addTask {
                        if let g = await google(named: a.name, at: a.coordinate) { found.change { $0[a.id] = g } }
                    }
                }
            }
        }
        let limit = Task { try? await Task.sleep(for: .milliseconds(1200)); looking.cancel() }
        await looking.value
        limit.cancel()
        let swaps = found.value
        var seen = Set(places.filter { !ApplePlaces.isApple($0) }.map(\.id))
        return places.compactMap { p in
            guard ApplePlaces.isApple(p), let g = swaps[p.id] else { return p }
            // (Google had it in its answer after all, under a name too different to tell: once is enough.)
            return seen.insert(g.id).inserted ? g : nil
        }
    }

    private static func google(named name: String, at coordinate: CLLocationCoordinate2D) async -> Place? {
        struct Spot { var name: String; var coordinate: CLLocationCoordinate2D }
        let a = Spot(name: name, coordinate: coordinate)
        let here = CLLocation(latitude: a.coordinate.latitude, longitude: a.coordinate.longitude)
        func far(_ p: Place) -> Double { here.distance(from: CLLocation(latitude: p.latitude, longitude: p.longitude)) }
        func ask(_ meters: Double, around: Bool) async -> [Place] {
            let region = MKCoordinateRegion(center: a.coordinate, latitudinalMeters: meters, longitudinalMeters: meters)
            for attempt in 0..<2 {
                if let found = try? await PlacesAPI.search(a.name, in: region, around: around) { return found }
                if Task.isCancelled { return [] }
                if attempt == 0 { try? await Task.sleep(for: .milliseconds(500)) }
            }
            return []
        }
        func pick(_ found: [Place], within: Double) -> Place? {
            // Right at the spot, a name that's only partly the same will do ("OS" / "OS NYC"). Further
            // off than a few doors it has to be all but the same: "Sushi" was taken for "Red Coral
            // Sushi Omakase" a block away, "Tompkins Square Partners" for the park.
            func need(_ d: Double) -> Double { d < 40 ? 0.5 : d < 80 ? NameMatch.enough : 0.9 }
            return found.filter { far($0) < within && NameMatch.score(a.name, $0.name) >= need(far($0)) }
                .max { (NameMatch.score(a.name, $0.name), -far($0)) < (NameMatch.score(a.name, $1.name), -far($1)) }
        }
        let close = await ask(160, around: false)
        if let p = pick(close, within: 250) { return p }
        if Task.isCancelled { return nil }
        if let p = pick(await ask(400, around: true), within: 250) { return p }
        if let first = close.first, far(first) < 15 { return first }
        return nil
    }

    /// What Apple itself has for one of its places, for when Google doesn't list it (see
    /// ApplePlaces). Nil if Apple has nothing to say about it either.
    private static func apple(for a: ApplePOI, as stub: Place) async -> Place? {
        guard let item = await ApplePlaces.item(named: a.name, at: a.coordinate), var p = ApplePlaces.place(item, id: stub.id) else { return nil }
        p.name = stub.name
        return p
    }

    /// Brings a selected place's pin (the balloon, and the name under it) clear of the sheet, the
    /// buttons and the screen's edges. The map moves no further than that takes; a place that was
    /// off screen altogether goes to the middle of the map that's left above the sheet.
    private func keepVisible(_ c: CLLocationCoordinate2D, centered: Bool = false) {
        let pt = map.convert(c, toPointTo: view)
        let top = view.safeAreaInsets.top + Theme.Space.s
        let bottom = (sheet?.restingTop(.medium) ?? view.bounds.height * 0.58) - Theme.Space.l
        let free = CGRect(x: Theme.Space.l, y: top, width: view.bounds.width - 2 * Theme.Space.l, height: bottom - top)
        guard free.height > 120 else { return }
        // What the pin takes once it's a balloon: 30pt either side of the spot, from the balloon's
        // top down to a line of name under it.
        let up = Sprites.balloonHead + Sprites.balloonTip + 4, down: CGFloat = 24, half: CGFloat = 30
        var to = pt
        if centered || !view.bounds.insetBy(dx: -40, dy: -40).contains(pt) {
            to = CGPoint(x: free.midX, y: free.midY + (up - down) / 2)
        } else {
            to.x = min(max(to.x, free.minX + half), free.maxX - half)
            to.y = min(max(to.y, free.minY + up), free.maxY - down)
            // The buttons run down the right edge: step out to their left, or to under them,
            // whichever is nearer.
            let buttons = controls.alpha > 0.01 ? controls.frame.union(kindFilter.frame).insetBy(dx: -Theme.Space.s, dy: -Theme.Space.s) : .null
            let box = CGRect(x: to.x - half, y: to.y - up, width: 2 * half, height: up + down)
            if box.intersects(buttons) {
                let left = box.maxX - buttons.minX, under = buttons.maxY - box.minY
                if under < left, to.y + under <= free.maxY - down { to.y += under } else { to.x -= left }
            }
        }
        guard abs(to.x - pt.x) > 1 || abs(to.y - pt.y) > 1 else { return }
        let middle = map.convert(map.centerCoordinate, toPointTo: view)
        let center = map.convert(CGPoint(x: middle.x - (to.x - pt.x), y: middle.y - (to.y - pt.y)), toCoordinateFrom: view)
        ownMove = CACurrentMediaTime()
        map.setCenter(center, animated: true)
    }
    /// When the app last moved the map itself (to bring a pin into view). Coming to rest from that
    /// isn't the user going somewhere else, and doesn't offer "Search this area".
    private var ownMove: CFTimeInterval = 0

    /// The sheet went back to the list: no pin stays selected.
    func placeClosed() {
        placeLayer.select(nil)
    }

    /// Debug (DMAPS_NATIVE=1): MapKit draws its own places and our layer is hidden, to compare against.
    static let nativePOIs = ProcessInfo.processInfo.environment["DMAPS_NATIVE"] == "1"

    // MARK: Pins

    /// Saved on: only saved places. Off: only Apple's. (Search results show either way.)
    private func toggleSaved() {
        savedOn.toggle()
        updateSavedButton()
        reloadPins()
        refreshApplePOIs()
        wantApplePOIs()
    }

    /// Each kind with a check, and one row that checks or unchecks them all. The menu stays open
    /// while kinds are picked, and the map follows.
    private func kindMenu() -> [MenuSection] {
        let off = PlaceKind.hidden
        func set(_ hidden: Set<PlaceKind>) {
            PlaceKind.hidden = hidden
            refreshApplePOIs()
        }
        let all = MenuEntry(title: off.isEmpty ? "Hide all" : "Show all", symbol: off.isEmpty ? "eye.slash" : "eye", keepsOpen: true) {
            set(off.isEmpty ? Set(PlaceKind.allCases) : [])
        }
        return [MenuSection([all]), MenuSection(PlaceKind.allCases.map { k in
            MenuEntry(title: k.rawValue, symbol: k.symbol, checked: !off.contains(k), keepsOpen: true) {
                set(off.symmetricDifference([k]))
            }
        })]
    }

    private func updateSavedButton() {
        guard let b = savedButton, var c = b.configuration else { return }
        c.image = Theme.symbol(savedOn ? "star.fill" : "star", size: 16, weight: .medium)
        c.baseForegroundColor = savedOn ? Theme.Color.star : Theme.Color.textPrimary
        b.configuration = c
        b.accessibilityValue = savedOn ? "On" : "Off"
    }

    /// Search results when there's a search, otherwise saved places.
    func reloadPins() {
        // Saved places are always on the map, as themselves: the same pin, in the same spot, with the
        // same face, whether or not only they are showing. (They used to show among Apple's places
        // only where Apple had the place too and it could be told to be the same one: some never
        // showed, and some changed face or doubled up.)
        // Zoomed out past where Apple's places show, they go too, unless they're what's being looked
        // at (Saved on, or one of its lists).
        let shown = query != nil ? results
            : savedFar && !savedOn && savedList == nil ? []
            : Favorites.shared.places.filter { savedList == nil || ($0.lists ?? []).contains(savedList!) }
        placeLayer.setOurs(shown, results: query != nil)
        #if DEBUG
        probeIfAsked()
        #endif
    }

    /// Apple's places near what's on screen, from what's been looked up so far; none while zoomed out,
    /// and none during a search: then the map shows the results and nothing else.
    /// Google's places come in a square at a time, a few a second while an area loads, and showing
    /// each lot means going over every place on the map again (60 ms). So what's come is shown
    /// together: at most twice a second, and not while the map is moving or under a finger.
    private func hoursChanged() {
        guard !hoursWaiting else { return }
        hoursWaiting = true
        func later(_ wait: TimeInterval) {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self else { return }
                if self.isMoving || self.isTouched { return later(0.25) }
                self.hoursWaiting = false
                self.refreshApplePOIs()
            }
        }
        later(0.5)
    }
    private var hoursWaiting = false

    /// The saved place that one of Apple's is: the same name, within 80m. (Remembered: the saved
    /// places only change when one is added or taken away.)
    private func saved(_ a: ApplePOI) -> Place? {
        if let known = savedFor[a.key] { return known }
        let here = CLLocation(latitude: a.coordinate.latitude, longitude: a.coordinate.longitude)
        let found = Favorites.shared.places.first { p in
            abs(p.latitude - a.coordinate.latitude) < 0.001 && abs(p.longitude - a.coordinate.longitude) < 0.0014
                && here.distance(from: CLLocation(latitude: p.latitude, longitude: p.longitude)) < 80
                && NameMatch.score(a.name, p.name) >= NameMatch.enough
        }
        savedFor[a.key] = .some(found)
        return found
    }
    private var savedFor: [String: Place?] = [:]
    /// The map is zoomed out too far for places to show (see `reloadPins`).
    private var savedFar = false

    private func refreshApplePOIs() {
        let r = flatRegion
        let far = r.span.latitudeDelta >= ApplePOIStore.maxSpan
        if far != savedFar { savedFar = far; reloadPins() }
        guard r.span.latitudeDelta < ApplePOIStore.maxSpan, !savedOn, query == nil else { return placeLayer.setApple([]) }
        heldBack = zoomAhead > 1.03
        let all = applePOIs.shown(in: r, zoomingOutBy: zoomAhead), off = PlaceKind.hidden
        let list = off.isEmpty ? all : all.filter { !off.contains(PlaceKind.of($0.category)) }
        var emoji: [String: String] = [:]
        for a in list { if let e = hours.emoji(a) { emoji[a.key] = e } }
        // One of the saved places is on the map already, as the saved place: Apple's pin for it is
        // left out. (Except the one that's open: starring a place mustn't move or swap the pin being
        // looked at. It wears the star, and the saved pin waits until it's closed.)
        var starred: Set<String> = []
        let placed = list.filter { a in
            guard saved(a) != nil else { return true }
            guard a.key == placeLayer.selectedKey else { return false }
            starred.insert(a.key)
            return true
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["DMAPS_SAVED_LOG"] == "1" {
            for a in list { if let s = saved(a) { debugMark("saved match \(a.name) = \(s.name)") } }
        }
        #endif
        placeLayer.setApple(placed, closed: Set(list.filter(hours.isClosed).map(\.key)), emoji: emoji, starred: starred)
    }
    /// The last look was taken on the way out, so places coming into view were held to the zoom ahead.
    private var heldBack = false
    /// The map is on its way somewhere: between its first frame of a move and coming to rest.
    private var mapMoving = false
    /// While the map zooms out: how many times further out it will be in half a second at the rate
    /// it's going (1 when it isn't zooming out). Worked out from one frame of the map to the next.
    private var zoomAhead = 1.0
    private var lastFrame: (at: CFTimeInterval, span: Double) = (0, 0)

    /// A zoom out that stops with the fingers still down doesn't come to rest (the map says so only
    /// when they lift): this notices, and lets the places for where it stopped come in.
    private func checkZoomStopped() {
        guard !zoomCheck else { return }
        zoomCheck = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.zoomCheck = false
            guard self.mapMoving, self.heldBack else { return }
            guard CACurrentMediaTime() - self.lastFrame.at > 0.2 else { return self.checkZoomStopped() }
            self.zoomAhead = 1
            self.refreshApplePOIs()
        }
    }
    private var zoomCheck = false

    /// Has Apple's places for what's on screen looked up, where they haven't been yet. With Saved on
    /// they aren't showing, so only a little is fetched ahead, for when the star is tapped.
    private func wantApplePOIs(moving: Bool = false) {
        let r = map.visibleMapRect
        let span = flatRegion.span.latitudeDelta
        guard map.bounds.width > 0, r.width > 0, span < ApplePOIStore.maxSpan else { return }
        applePOIs.want(r, scale: placeLayer.frameSync.reported?.scale ?? Double(map.bounds.width) / r.width, eager: !savedOn, moving: moving)
        // Their hours (paid for): only for what is being looked at, up close, with the map at rest.
        if !moving, !savedOn, query == nil, span < 0.02 { hours.want(r) } else { hours.want(.null) }
    }
    private var lastAppleLook: CFTimeInterval = 0
    private var lastAppleSpan = Double.infinity

    /// The buttons over the map, for the layer: names keep out from under them.
    private func updateObstacles() {
        var list: [CGRect] = []
        if controls.alpha > 0.01 { list += [controls.frame, savedToggle.frame, kindFilter.frame] }
        if !searchAreaButton.isHidden, searchAreaButton.alpha > 0.01 { list.append(searchAreaButton.frame) }
        placeLayer.obstacles = list.map { view.convert($0, to: placeLayer) }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func mapTapped(_ g: UITapGestureRecognizer) {
        tapped(placeLayer.mark(at: g.location(in: placeLayer)))
    }

    private func tapped(_ mark: PlaceLayer.Mark?) {
        switch mark {
        case .ours(let p):
            Haptics.select()
            open(p, fromMap: true)
        case .apple(let a):
            openApple(a)
        case nil:
            break
        }
    }

    #if DEBUG
    /// DMAPS_PROBE=1: MapKit draws a small red dot at each of our places' coordinates, under our pins,
    /// to check the layer's projection against MapKit's own.
    func probeIfAsked() {
        guard ProcessInfo.processInfo.environment["DMAPS_PROBE"] == "1" else { return }
        map.removeOverlays(map.overlays.filter { $0 is MKCircle })
        map.addOverlays(placeLayer.shownPlaces.map { MKCircle(center: $0.coordinate, radius: 1.5) })
    }

    #endif

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        let r = MKCircleRenderer(overlay: overlay)
        r.fillColor = .systemRed
        return r
    }

    /// The subway's lines, over the roads and under the map's own labels (and our pins).
    private func applySubway() {
        placeLayer.subway = Subway.shown
    }

    /// Every frame of a pan or zoom: the layer follows the map.
    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        #if DEBUG
        SyncProbe.shared.region()
        #endif
        placeLayer.regionChanged()
        updateCompass()
        // Apple's places follow the map as it moves, not only when it comes to rest: what's already
        // known for the new ground shows straight away. A few times a second is plenty for a pan; a
        // zoom out is followed closely, so that places thin a few at a time as it goes.
        mapMoving = true
        guard !savedOn else { return }
        let now = CACurrentMediaTime(), span = flatRegion.span.latitudeDelta
        let dt = now - lastFrame.at
        if dt > 0.004 {   // (the map sometimes reports one frame twice)
            if lastFrame.span > 0, span > lastFrame.span * 1.0005 {
                // The first frame after a pause has no rate yet: taken as a moderate one.
                zoomAhead = dt < 0.1 ? min(8, pow(span / lastFrame.span, 0.5 / dt)) : 1.3
                checkZoomStopped()
            } else {
                zoomAhead = 1
            }
            lastFrame = (now, span)
        }
        if now - lastAppleLook > 0.12 {
            lastAppleLook = now
            lastAppleSpan = span
            refreshApplePOIs()
            wantApplePOIs(moving: true)
        } else if span > lastAppleSpan * 1.02 {
            lastAppleSpan = span
            refreshApplePOIs()
        }
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        MapFrameSync.view(for: annotation, in: mapView)
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        mapMoving = false
        zoomAhead = 1
        placeLayer.frameSync.settled()
        placeLayer.redraw()
        updateCompass()
        refreshApplePOIs()
        wantApplePOIs()
        let own = CACurrentMediaTime() - ownMove < 1.5
        ownMove = 0
        guard query != nil, !own, let searched = searchedRegion else { return }
        // Moved or zoomed noticeably since the search: offer to search here instead.
        let r = flatRegion
        let moved = abs(r.center.latitude - searched.center.latitude) > searched.span.latitudeDelta * 0.3
            || abs(r.center.longitude - searched.center.longitude) > searched.span.longitudeDelta * 0.3
            || abs(r.span.latitudeDelta / searched.span.latitudeDelta - 1) > 0.4
        moved ? showSearchAreaButton() : hideSearchAreaButton()
    }

    // MARK: Search this area

    private func setUpSearchAreaButton() {
        var c = UIButton.Configuration.plain()
        c.title = "Search this area"
        c.image = Theme.symbol("arrow.clockwise", size: 13, weight: .semibold)
        c.imagePadding = 6
        c.baseForegroundColor = Theme.Color.textPrimary
        c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 18)
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var a = $0; a.font = Theme.Font.secondaryStrong; return a }
        let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
            guard let self, let q = self.query else { return }
            Haptics.tap()
            self.search(q)
        })
        b.accessibilityLabel = "Search this area"
        searchAreaButton.stack.addArrangedSubview(b)
        searchAreaButton.alpha = 0
        searchAreaButton.isHidden = true
        view.addSubview(searchAreaButton)
        NSLayoutConstraint.activate([
            searchAreaButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            searchAreaButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Theme.Space.s),
        ])
    }

    private func showSearchAreaButton() {
        guard searchAreaButton.isHidden else { return }
        searchAreaButton.isHidden = false
        // With the sheet up over the map's buttons it waits, unseen and out of the way of touches (it
        // would sit on the sheet's own top bar): it comes in with them when the sheet comes down.
        guard controls.alpha > 0 else { return }
        searchAreaButton.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        Chrome.ease { self.searchAreaButton.alpha = 1; self.searchAreaButton.transform = .identity }
        updateObstacles()
    }

    private func hideSearchAreaButton() {
        guard !searchAreaButton.isHidden else { return }
        Chrome.ease({ self.searchAreaButton.alpha = 0 }) { self.searchAreaButton.isHidden = true; self.updateObstacles() }
    }

    // MARK: Map style & location

    private func styleMenu() -> [MenuSection] {
        [MenuSection(MapStyle.allCases.map { s in
            MenuEntry(title: s.rawValue, symbol: s.symbol, checked: s == style) { [weak self] in
                self?.style = s
                self?.applyStyle()
            }
        }), MenuSection([MenuEntry(title: "Subway lines", symbol: "tram", checked: Subway.shown) { [weak self] in
            Subway.shown.toggle()
            self?.applySubway()
        }])]
    }

    private func applyStyle() {
        applySubway()
        switch style {
        case .muted: map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        case .standard: map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        case .satellite: map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .flat)
        }
        map.pointOfInterestFilter = Self.nativePOIs ? .includingAll : .excludingAll
    }

    private func centerOnUser() {
        switch location.authorizationStatus {
        case .denied, .restricted:
            Toast.show("Location is off for DMaps in Settings", symbol: "location.slash.fill", in: view)
        case .notDetermined:
            location.requestWhenInUseAuthorization()
        default:
            guard let c = location.location?.coordinate else { return }
            // Already there, on a turned map: the tap turns it north-up, as a compass's does.
            let at = map.convert(c, toPointTo: map), mid = CGPoint(x: map.bounds.midX, y: map.bounds.midY)
            if turned, hypot(at.x - mid.x, at.y - mid.y) < 40 { return faceNorth() }
            show(c, across: 600, animated: true)
        }
    }

    /// Centers the map on a spot with about this many meters across the screen, turned as it is.
    private func show(_ c: CLLocationCoordinate2D, across meters: Double, animated: Bool) {
        guard turned, let cam = placeLayer.frameSync.reported, let next = map.camera.copy() as? MKMapCamera else {
            return map.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: meters, longitudinalMeters: meters), animated: animated)
        }
        let now = Double(map.bounds.width) / cam.scale / MKMapPointsPerMeterAtLatitude(map.centerCoordinate.latitude)
        next.centerCoordinate = c
        next.centerCoordinateDistance *= meters / max(now, 1)
        map.setCamera(next, animated: animated)
    }

    // MARK: Turning

    /// What the map shows as if it were north-up: the same center and zoom. (`map.region` grows as
    /// the map turns, since it's the box around a turned screen, and would read as zooming out.)
    private var flatRegion: MKCoordinateRegion {
        guard turned, let cam = placeLayer.frameSync.reported else { return map.region }
        let w = Double(map.bounds.width) / cam.scale, h = Double(map.bounds.height) / cam.scale
        let mid = MKMapPoint(map.centerCoordinate)
        return MKCoordinateRegion(MKMapRect(x: mid.x - w / 2, y: mid.y - h / 2, width: w, height: h))
    }

    /// The map isn't north-up.
    private var turned = false

    private func updateCompass() {
        let h = map.camera.heading
        dial.set(map: h, facing: facing)
        turned = min(h, 360 - h) > 0.5
        let value = turned ? "Turned" : "North up"
        if locateButton?.accessibilityValue != value { locateButton?.accessibilityValue = value }
    }

    private func faceNorth() {
        guard let next = map.camera.copy() as? MKMapCamera else { return }
        next.heading = 0
        ownMove = CACurrentMediaTime()
        map.setCamera(next, animated: true)
    }

    // MARK: Where the user is

    /// Position and compass heading go to the layer, which draws the dot and its beam.
    private func startLocation() {
        #if DEBUG
        // DMAPS_ME=lat,lng,heading[,meters]: a made-up position and heading, for screenshots.
        if let v = ProcessInfo.processInfo.environment["DMAPS_ME"]?.split(separator: ",").compactMap({ Double($0) }), v.count >= 3 {
            placeLayer.setMe(CLLocationCoordinate2D(latitude: v[0], longitude: v[1]), accuracy: v.count > 3 ? v[3] : 5)
            placeLayer.setHeading(v[2], accuracy: 15)
            facing = v[2]
            updateCompass()
            return
        }
        #endif
        guard location.authorizationStatus == .authorizedWhenInUse || location.authorizationStatus == .authorizedAlways else {
            return placeLayer.setMe(nil)
        }
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.distanceFilter = 1
        location.headingFilter = 1
        location.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { location.startUpdatingHeading() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0 else { return }
        placeLayer.setMe(l.coordinate, accuracy: l.horizontalAccuracy)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading h: CLHeading) {
        guard h.headingAccuracy >= 0 else { facing = nil; updateCompass(); return placeLayer.setHeading(nil) }
        facing = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
        updateCompass()
        placeLayer.setHeading(h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading, accuracy: h.headingAccuracy)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        startLocation()
        guard !PlacesAPI.isDemo, manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways,
              query == nil, let c = manager.location?.coordinate else { return }
        map.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: 700, longitudinalMeters: 700), animated: false)
    }

    /// How far off it is in a straight line, in feet and miles ("400 ft", "0.6 mi"), for list rows
    /// and the place page. (It used to be a walking time guessed from this distance, which ran well
    /// short of the real one; the time is now on the directions button, from Apple's routes.)
    func walkText(to place: Place) -> String? {
        guard let here = location.location ?? (PlacesAPI.isDemo ? CLLocation(latitude: DemoPlaces.center.latitude, longitude: DemoPlaces.center.longitude) : nil) else { return nil }
        let meters = here.distance(from: CLLocation(latitude: place.latitude, longitude: place.longitude))
        let miles = meters / 1609.344
        if miles < 0.1 { return "\(max(50, Int((meters * 3.28084 / 50).rounded()) * 50)) ft" }
        return miles < 10 ? String(format: "%.1f mi", miles) : "\(Int(miles.rounded())) mi"
    }
}

// MARK: - Recent searches

enum Recents {
    private static let key = "recentSearches"
    static var all: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ q: String) {
        var list = all.filter { $0.lowercased() != q.lowercased() }
        list.insert(q, at: 0)
        UserDefaults.standard.set(Array(list.prefix(8)), forKey: key)
    }
}

/// A value shared between tasks, behind a lock.
final class LockedBox<T>: @unchecked Sendable {
    private var held: T
    private let lock = NSLock()
    init(_ v: T) { held = v }
    var value: T { lock.lock(); defer { lock.unlock() }; return held }
    func change(_ f: (inout T) -> Void) { lock.lock(); f(&held); lock.unlock() }
}

/// The location button's face: a compass dial that turns with the map (an N at north, ticks at the
/// other points), around the location arrow, which points the way the phone faces (up the screen
/// when that isn't known).
final class CompassDial: UIView {
    private let ring = UIView()
    private let arrow = UIImageView(image: CompassDial.arrowImage())

    /// The location arrow, drawn so that its weight sits on the middle of the image: it then looks
    /// centered in the dial, and turns about that spot. (The system's symbol is centered by its
    /// outline's box, and the arrow is heavier at the back, so it looked low and off to one side
    /// as it turned.)
    private static func arrowImage() -> UIImage {
        // Tip up; the two barbs; the notch between them.
        let shape = [CGPoint(x: 0, y: -7), CGPoint(x: 5.2, y: 5.6), CGPoint(x: 0, y: 2.7), CGPoint(x: -5.2, y: 5.6)]
        var area: CGFloat = 0, cy: CGFloat = 0
        for (a, b) in zip(shape, shape.dropFirst() + [shape[0]]) {
            let cross = a.x * b.y - b.x * a.y
            area += cross
            cy += (a.y + b.y) * cross
        }
        cy /= 3 * area
        let side: CGFloat = 18
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { c in
            let path = UIBezierPath()
            for (i, p) in shape.enumerated() {
                // A little below its weight's middle: the long tip reads as high otherwise.
                let q = CGPoint(x: side / 2 + p.x, y: side / 2 + p.y - cy + 0.9)
                i == 0 ? path.move(to: q) : path.addLine(to: q)
            }
            path.close()
            path.lineJoinStyle = .round
            path.lineWidth = 1.2
            UIColor.black.setFill(); UIColor.black.setStroke()
            path.fill(); path.stroke()
            _ = c
        }.withRenderingMode(.alwaysTemplate)
    }
    private static let side: CGFloat = 36

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: Self.side), heightAnchor.constraint(equalToConstant: Self.side)])
        ring.frame = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        addSubview(ring)
        let mid = Self.side / 2, out = mid - 1
        // A tick every 30°, longer at east, south and west; north is the letter.
        for step in 1..<12 {
            let main = step % 3 == 0
            let tick = UIView(frame: CGRect(x: 0, y: 0, width: main ? 1.5 : 1, height: main ? 4 : 2.5))
            tick.backgroundColor = main ? Theme.Color.textSecondary : Theme.Color.textTertiary
            tick.layer.cornerRadius = 0.5
            let a = CGFloat(step) * .pi / 6, r = out - tick.bounds.height / 2
            tick.center = CGPoint(x: mid + sin(a) * r, y: mid - cos(a) * r)
            tick.transform = CGAffineTransform(rotationAngle: a)
            ring.addSubview(tick)
        }
        let n = UILabel()
        n.text = "N"
        // A little taller than a long tick, and out at the edge where the ticks are.
        n.font = .systemFont(ofSize: 7, weight: .heavy)
        n.textColor = Theme.Color.destructive
        n.sizeToFit()
        let cap: CGFloat = n.font.capHeight, rise: CGFloat = n.font.ascender
        // The letter's middle sits where a 6 pt letter's did with its top at the ticks' outer ends.
        let middle: CGFloat = 1 + UIFont.systemFont(ofSize: 6, weight: .heavy).capHeight / 2
        let toMiddle: CGFloat = n.bounds.height / 2 - rise + cap / 2      // from the label's middle up to the letter's
        n.center = CGPoint(x: mid, y: middle + toMiddle)
        ring.addSubview(n)
        arrow.tintColor = Theme.Color.textPrimary
        arrow.sizeToFit()
        arrow.center = CGPoint(x: mid, y: mid)
        addSubview(arrow)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// `map`: the heading at the top of the map. `facing`: the phone's, if known. Both in degrees from north.
    func set(map: Double, facing: Double?) {
        ring.transform = CGAffineTransform(rotationAngle: -map * .pi / 180)
        arrow.transform = CGAffineTransform(rotationAngle: ((facing ?? map) - map) * .pi / 180)
    }
}
