import MapKit
import UIKit

/// The one main screen: Apple's map, Google's places. A search runs inside what's on screen (NYC is
/// dense, so the usual search covers a few blocks), drops pins, and opens the results sheet.
final class MapViewController: UIViewController, MKMapViewDelegate, UITextFieldDelegate, CLLocationManagerDelegate {
    let map = MKMapView()
    private let bar = TopBar()
    private let searchField = SearchField()
    private let location = CLLocationManager()
    private let searchAreaButton = ChromeCapsule()
    private let searchCapsule = ChromeCapsule()

    private var query: String?
    private var results: [Place] = []
    private var searchedRegion: MKCoordinateRegion?
    private var searchTask: Task<Void, Never>?
    private var sheet: SheetController?
    private var style = MapStyle.muted

    enum MapStyle: String, CaseIterable {
        case muted = "Muted", standard = "Standard", satellite = "Satellite"
        var symbol: String { ["map", "map.fill", "globe.americas"][MapStyle.allCases.firstIndex(of: self)!] }
    }

    private static let screenshotRun = ProcessInfo.processInfo.environment["DMAPS_SCREEN"] != nil
    private static let quick = ["Coffee", "Food", "Restaurants", "Hardware store", "Bars", "Pharmacy"]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.Color.background

        map.delegate = self
        // Screenshot runs (DMAPS_SCREEN) never ask for location, so no prompt covers the screen.
        map.showsUserLocation = !Self.screenshotRun
        map.showsCompass = false
        map.pointOfInterestFilter = .includingAll
        // Apple's own places are tappable: they open the matching Google place (see openFeature).
        map.selectableMapFeatures = [.pointsOfInterest]
        map.register(PlaceAnnotationView.self, forAnnotationViewWithReuseIdentifier: PlaceAnnotationView.id)
        view.addSubview(map)
        map.pinEdges(to: view)
        applyStyle()

        let start = ProcessInfo.processInfo.environment["DMAPS_DEMO"] == "1" || PlacesAPI.isDemo ? DemoPlaces.center
            : (location.location?.coordinate ?? DemoPlaces.center)
        map.setRegion(MKCoordinateRegion(center: start, latitudinalMeters: 700, longitudinalMeters: 700), animated: false)

        // Top bar straight on the map: no blur band, just the frosted controls.
        additionalSafeAreaInsets.top = Chrome.barInset
        pinTopBar(bar)
        setUpSearchField()
        bar.set(left: [.button("star", "Saved") { [weak self] in self?.showFavorites() }],
                right: [.menu("square.2.layers.3d", "Map style") { [weak self] in self?.styleMenu() ?? [] },
                        .button("location", "My location") { [weak self] in self?.centerOnUser() }])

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

    // MARK: Search field

    private func setUpSearchField() {
        searchField.placeholder = "Search here"
        searchField.borderStyle = .none
        searchField.backgroundColor = .clear
        searchField.font = Theme.Font.body
        searchField.textColor = Theme.Color.textPrimary
        searchField.attributedPlaceholder = NSAttributedString(string: "Search here", attributes: [
            .font: Theme.Font.body, .foregroundColor: Theme.Color.textTertiary,
        ])
        let glass = UIImageView(image: Theme.symbol("magnifyingglass", size: 16, weight: .medium))
        glass.tintColor = Theme.Color.textPrimary
        glass.contentMode = .center
        searchField.leftView = glass
        searchField.leftViewMode = .always
        searchField.clearButtonMode = .whileEditing
        searchField.delegate = self
        searchField.returnKeyType = .search
        searchField.autocorrectionType = .no
        searchField.addAction(UIAction { [weak self] _ in self?.showSuggestions() }, for: .editingChanged)
        let capsule = searchCapsule
        let content = capsule.stack.superview!
        content.addSubview(searchField)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: SearchField.inset),
            searchField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -SearchField.inset),
            searchField.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            searchField.heightAnchor.constraint(equalToConstant: 36),
        ])
        bar.setCenter(capsule)
    }

    func textFieldDidBeginEditing(_ textField: UITextField) { showSuggestions() }
    func textFieldDidEndEditing(_ textField: UITextField) { ChromeMenu.hideSuggestions() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let q = (textField.text ?? "").trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return false }
        search(q)
        return true
    }

    func textFieldShouldClear(_ textField: UITextField) -> Bool {
        if query != nil { clearSearch() }
        return true
    }

    /// Recent searches first, then the everyday ones, filtered by what's typed.
    private func showSuggestions() {
        guard searchField.isFirstResponder, let window = view.window else { return }
        let capsule = searchCapsule
        let typed = (searchField.text ?? "").lowercased()
        var seen = Set<String>()
        let recent = Recents.all.map { ($0, "clock.arrow.circlepath") }
        let quick = Self.quick.map { ($0, "magnifyingglass") }
        let entries = (recent + quick).filter { item in
            (typed.isEmpty || item.0.lowercased().hasPrefix(typed)) && seen.insert(item.0.lowercased()).inserted
        }.prefix(6).map { item in
            MenuEntry(title: item.0, symbol: item.1) { [weak self] in
                self?.searchField.text = item.0
                self?.search(item.0)
            }
        }
        let rect = capsule.convert(capsule.bounds, to: window).insetBy(dx: 0, dy: -4)
        ChromeMenu.showSuggestions(Array(entries), below: rect, in: window, bottomLimit: nil)
    }

    // MARK: Searching

    func search(_ q: String) {
        searchField.resignFirstResponder()
        ChromeMenu.hideSuggestions()
        Recents.add(q)
        query = q
        searchedRegion = map.region
        hideSearchAreaButton()
        searchTask?.cancel()
        let sheet = showSheet()
        sheet.results.show(.loading(q))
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
        searchField.text = nil
        hideSearchAreaButton()
        reloadPins()
        if let sheet { sheet.dismiss(animated: true); self.sheet = nil }
    }

    // MARK: Sheet

    @discardableResult
    private func showSheet() -> SheetController {
        if let sheet { return sheet }
        let s = SheetController(map: self)
        s.onClose = { [weak self] in
            self?.sheet = nil
            self?.clearSearch()
        }
        sheet = s
        s.show()
        return s
    }

    private func showFavorites() {
        searchTask?.cancel()
        query = nil
        searchField.text = nil
        results = []
        reloadPins()
        let s = showSheet()
        s.nav.popToRootViewController(animated: false)
        s.results.show(.favorites)
        s.setDetent(.medium)
    }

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
        let shown = query != nil ? results : Favorites.shared.places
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
            // Search results always show. Saved places give way to each other where they crowd.
            v.displayPriority = query != nil ? .required : .defaultHigh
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
            searchAreaButton.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: Theme.Space.m),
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
        map.pointOfInterestFilter = .includingAll
    }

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
