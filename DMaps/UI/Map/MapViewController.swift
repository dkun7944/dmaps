import MapKit
import UIKit

/// The one main screen: Apple's map, Google's places. A search runs inside what's on screen (NYC is
/// dense, so the usual search covers a few blocks), drops pins, and opens the results sheet.
final class MapViewController: UIViewController, MKMapViewDelegate, CLLocationManagerDelegate {
    let map = MKMapView()
    /// Top right, as in Apple Maps: map style above, my location below.
    private let controls = ChromeCapsule(vertical: true)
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
        // Screenshot runs (DMAPS_SCREEN) never ask for location, so no prompt covers the screen.
        map.showsUserLocation = !Self.screenshotRun
        map.showsCompass = false
        updatePOIFilter()
        // Apple's own places are tappable: they open the matching Google place (see openFeature).
        map.selectableMapFeatures = [.pointsOfInterest]
        map.register(PlaceAnnotationView.self, forAnnotationViewWithReuseIdentifier: PlaceAnnotationView.id)
        view.addSubview(map)
        map.pinEdges(to: view)
        applyStyle()

        let start = ProcessInfo.processInfo.environment["DMAPS_DEMO"] == "1" || PlacesAPI.isDemo ? DemoPlaces.center
            : (location.location?.coordinate ?? DemoPlaces.center)
        map.setRegion(MKCoordinateRegion(center: start, latitudinalMeters: 700, longitudinalMeters: 700), animated: false)

        controls.addButton(symbol: "map", label: "Map style", menu: { [weak self] in self?.styleMenu() ?? [] })
        controls.addButton(symbol: "location", label: "My location") { [weak self] in self?.centerOnUser() }
        view.addSubview(controls)
        NSLayoutConstraint.activate([
            controls.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Theme.Space.s),
            controls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Theme.Space.m),
        ])

        setUpSearchAreaButton()

        location.delegate = self
        if location.authorizationStatus == .notDetermined, !Self.screenshotRun {
            location.requestWhenInUseAuthorization()
        }

        NotificationCenter.default.addObserver(forName: Favorites.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadPins() }
        }
        reloadPins()
    }

    // MARK: Searching

    func search(_ q: String) {
        Recents.add(q)
        query = q
        savedList = nil
        searchedRegion = map.region
        hideSearchAreaButton()
        searchTask?.cancel()
        let sheet = showSheet()
        sheet.results.show(.loading(q))
        sheet.showResults()
        let region = map.region
        searchTask = Task { [weak self] in
            do {
                let places = try await PlacesAPI.search(q, in: region)
                guard !Task.isCancelled, let self else { return }
                self.results = places
                self.reloadPins()
                sheet.results.show(.places(title: q, places))
            } catch {
                guard !Task.isCancelled else { return }
                sheet.results.show(.failed(error.localizedDescription))
            }
        }
    }

    private func clearSearch() {
        searchTask?.cancel()
        query = nil
        results = []
        searchedRegion = nil
        savedList = nil
        hideSearchAreaButton()
        reloadPins()
    }

    // MARK: Sheet

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if sheet == nil, view.bounds.height > 0 { showSheet() }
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
        let hidden = top < controls.frame.maxY + Theme.Space.s
        guard (controls.alpha == 0) != hidden else { return }
        let change = { self.controls.alpha = hidden ? 0 : 1; self.searchAreaButton.alpha = hidden ? 0 : (self.searchAreaButton.isHidden ? 0 : 1) }
        animated ? UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState], animations: change) : change()
    }

    /// A saved list (or all saved places) in the sheet, and only its pins on the map.
    func showSaved(list: String?) {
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

    /// From a pin or a row: the place opens in the sheet and its pin is selected.
    func open(_ place: Place) {
        let s = showSheet()
        if let current = s.nav.topViewController as? PlaceViewController, current.place.id == place.id { return }
        s.openPlace(place)
        if let a = map.annotations.first(where: { ($0 as? PlaceAnnotation)?.place.id == place.id }),
           !map.selectedAnnotations.contains(where: { $0 === a }) {
            map.selectAnnotation(a, animated: true)
        }
        // Keep the pin visible above the sheet.
        let pt = map.convert(place.coordinate, toPointTo: view)
        if pt.y > view.bounds.height * 0.5 || pt.y < view.safeAreaInsets.top || pt.x < 0 || pt.x > view.bounds.width {
            var c = place.coordinate
            c.latitude -= map.region.span.latitudeDelta * 0.2
            map.setCenter(c, animated: true)
        }
    }

    /// The sheet went back to the list: no pin stays selected.
    func placeClosed() {
        map.selectedAnnotations.forEach { map.deselectAnnotation($0, animated: true) }
    }

    // MARK: Pins

    /// Search results when there's a search, otherwise saved places.
    func reloadPins() {
        updatePOIFilter()
        let shown = query != nil ? results
            : Favorites.shared.places.filter { savedList == nil || ($0.lists ?? []).contains(savedList!) }
        let old = map.annotations.compactMap { $0 as? PlaceAnnotation }
        let keep = Set(shown.map(\.id))
        map.removeAnnotations(old.filter { !keep.contains($0.place.id) })
        let have = Set(old.map(\.place.id))
        map.addAnnotations(shown.filter { !have.contains($0.id) }.map(PlaceAnnotation.init))
        for a in old where keep.contains(a.place.id) {
            (map.view(for: a) as? PlaceAnnotationView)?.refresh()
        }
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation is PlaceAnnotation else { return nil }
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: PlaceAnnotationView.id, for: annotation)
        if let v = v as? PlaceAnnotationView {
            // Where pins (with their names) crowd, the map hides some, results last.
            v.displayPriority = query != nil ? MKFeatureDisplayPriority(rawValue: 900) : .defaultHigh
            v.showsName = showsNames
        }
        return v
    }

    /// Names under pins: always for results; for saved places only once zoomed in to a few blocks,
    /// so a city full of saved places doesn't turn into a wall of text.
    private var showsNames: Bool { query != nil || map.region.span.latitudeDelta < 0.012 }

    func mapView(_ mapView: MKMapView, didSelect annotation: MKAnnotation) {
        if let f = annotation as? MKMapFeatureAnnotation { return openFeature(f) }
        guard let a = annotation as? PlaceAnnotation else { return }
        Haptics.select()
        open(a.place)
    }

    /// An Apple place was tapped: find the same place on Google (by name, within ~60m) and open it.
    private func openFeature(_ f: MKMapFeatureAnnotation) {
        guard let name = f.title, !name.isEmpty else { return }
        Haptics.select()
        let region = MKCoordinateRegion(center: f.coordinate, latitudinalMeters: 120, longitudinalMeters: 120)
        Task { [weak self] in
            let found = (try? await PlacesAPI.search(name, in: region)) ?? []
            guard let self else { return }
            let here = CLLocation(latitude: f.coordinate.latitude, longitude: f.coordinate.longitude)
            let best = found.min {
                here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))
                    < here.distance(from: CLLocation(latitude: $1.latitude, longitude: $1.longitude))
            }
            if let best { self.open(best) } else {
                self.map.deselectAnnotation(f, animated: true)
                Toast.show("\(name) isn't on Google Maps", symbol: "questionmark.circle.fill", in: self.view)
            }
        }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        let names = showsNames
        for a in map.annotations { (map.view(for: a) as? PlaceAnnotationView)?.showsName = names }
        guard query != nil, let searched = searchedRegion else { return }
        // Moved or zoomed noticeably since the search: offer to search here instead.
        let r = map.region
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
        searchAreaButton.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        Chrome.ease { self.searchAreaButton.alpha = 1; self.searchAreaButton.transform = .identity }
    }

    private func hideSearchAreaButton() {
        guard !searchAreaButton.isHidden else { return }
        Chrome.ease({ self.searchAreaButton.alpha = 0 }) { self.searchAreaButton.isHidden = true }
    }

    // MARK: Map style & location

    private func styleMenu() -> [MenuSection] {
        [MenuSection(MapStyle.allCases.map { s in
            MenuEntry(title: s.rawValue, symbol: s.symbol, checked: s == style) { [weak self] in
                self?.style = s
                self?.applyStyle()
            }
        })]
    }

    private func applyStyle() {
        switch style {
        case .muted: map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        case .standard: map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        case .satellite: map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .flat)
        }
        map.pointOfInterestFilter = nil
        updatePOIFilter()
    }

    /// Apple's places mustn't sit on top of ours. Normally its food and drink places are hidden (our
    /// saved pins cover those) and everything else shows. During a search only landmarks, parks and
    /// transit stay, so results don't compete with Apple's own businesses.
    private func updatePOIFilter() {
        let food: [MKPointOfInterestCategory] = [.restaurant, .cafe, .bakery, .brewery, .winery, .nightlife, .foodMarket, .distillery]
        let keep: [MKPointOfInterestCategory] = [.publicTransport, .park, .nationalPark, .museum, .landmark, .castle,
                                                  .fortress, .nationalMonument, .beach, .marina, .stadium, .zoo, .aquarium,
                                                  .library, .university, .hospital, .airport]
        let searching = query != nil
        guard searching != poiSearching || map.pointOfInterestFilter == nil else { return }
        poiSearching = searching
        map.pointOfInterestFilter = searching ? MKPointOfInterestFilter(including: keep) : MKPointOfInterestFilter(excluding: food)
    }
    private var poiSearching = false

    private func centerOnUser() {
        switch location.authorizationStatus {
        case .denied, .restricted:
            Toast.show("Location is off for DMaps in Settings", symbol: "location.slash.fill", in: view)
        case .notDetermined:
            location.requestWhenInUseAuthorization()
        default:
            guard let c = map.userLocation.location?.coordinate ?? location.location?.coordinate else { return }
            map.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: 600, longitudinalMeters: 600), animated: true)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard !PlacesAPI.isDemo, manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways,
              query == nil, let c = manager.location?.coordinate else { return }
        map.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: 700, longitudinalMeters: 700), animated: false)
    }

    /// Straight-line walking time, for list rows ("6 min walk").
    func walkText(to place: Place) -> String? {
        guard let here = map.userLocation.location ?? (PlacesAPI.isDemo ? CLLocation(latitude: DemoPlaces.center.latitude, longitude: DemoPlaces.center.longitude) : nil) else { return nil }
        let meters = here.distance(from: CLLocation(latitude: place.latitude, longitude: place.longitude)) * 1.25
        let minutes = max(1, Int((meters / 80).rounded()))
        return minutes > 60 ? String(format: "%.1f mi", meters / 1609) : "\(minutes) min walk"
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
