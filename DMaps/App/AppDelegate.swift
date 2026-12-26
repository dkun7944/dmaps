import UIKit
import MapKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Read in the background while the first screen is being put together.
        Favorites.preload()
        DetailsCache.preload()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        #if DEBUG
        let window: UIWindow = DebugWindow(windowScene: scene)
        DebugHUD.shared.install(in: scene)
        MainSampler.start(clock: DebugHUD.shared.start)
        #else
        let window = UIWindow(windowScene: scene)
        #endif
        window.tintColor = Theme.Color.accent
        window.backgroundColor = Theme.Color.background
        let map = MapViewController()
        window.rootViewController = map
        self.window = window
        window.makeKeyAndVisible()
        #if DEBUG
        // DMAPS_SLOW=1: every UIKit/Core Animation animation at 30% speed, for frame-by-frame recordings.
        if ProcessInfo.processInfo.environment["DMAPS_SLOW"] == "1" { window.layer.speed = 0.3 }
        #endif
        #if DEBUG
        DebugScreens.run(ProcessInfo.processInfo.environment["DMAPS_SCREEN"], map: map)
        #endif
    }
}

#if DEBUG
/// `DMAPS_SCREEN` opens a screen at launch for screenshots (see scripts/shots.sh):
/// `map`, `home`, `home:<typed>`, `results:<query>`, `place:<query>` (first result), `saved`, `saved:<list>`,
/// `photos:<query>`, `details:<query>` (first result, sheet all the way up), `peek:<query>` and `peekplace:<query>` (the sheet let down to its bar), `focus` (the search field,
/// keyboard up); or moves the map on its own for recordings
/// (see scripts/record-app.sh): `tour` (search, two places, back), `roam`, `zoom`, `pan`, `throttle`.
enum DebugScreens {
    static func run(_ screen: String?, map: MapViewController) {
        guard let screen, screen != "map" else { return }
        let parts = screen.split(separator: ":", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : "coffee"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            switch parts[0] {
            case "results":
                map.search(arg)
            case "place", "photos":
                map.search(arg)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    let first = map.placeLayer.shownPlaces.sorted { $0.name < $1.name }.first
                    if let p = first { map.open(p) }
                    if parts[0] == "photos" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            let nav = map.children.compactMap { $0 as? UINavigationController }.first
                            if let pv = nav?.topViewController as? PlaceViewController, let p = first {
                                pv.present(PhotoViewer(photos: p.photos, start: 0), animated: false)
                            }
                        }
                    }
                }
            case "details":
                // A place opened with the sheet all the way up, to watch its details come in.
                map.search(arg)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    map.debugHome().sheet?.setDetent(.large)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { map.debugOpenResult(0) }
                }
            case "peek", "peekplace":
                // A search (or its first result's page) with the sheet let down to its bar.
                map.search(arg)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if parts[0] == "peekplace" { map.debugOpenResult(0) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { map.debugHome().sheet?.setDetent(.peek) }
                }
            case "saved":
                map.showSaved(list: arg == "coffee" ? nil : arg)
            case "focus":
                // As a tap on the search bar: the keyboard, and the sheet at half above it.
                map.debugFocusSearch()
            case "home":
                map.debugExpandHome(typing: parts.count > 1 ? arg : nil)
            case "tour":
                // Scripted taps through search and places, for recording (times in seconds after launch).
                let slow = ProcessInfo.processInfo.environment["DMAPS_SLOW"] == "1" ? 1 / 0.3 : 1.0
                func at(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t * slow, execute: f) }
                let home = map.debugHome()
                at(2) { home.field.becomeFirstResponder() }
                for (i, n) in (1...6).enumerated() { at(3 + Double(i) * 0.25) { home.debugType(String("coffee".prefix(n))) } }
                at(6) { home.debugReturn() }
                at(9) { map.debugOpenResult(0) }
                at(12) { map.debugBack() }
                at(14) { map.debugOpenResult(1) }
                at(17) { map.debugBack() }
                at(19) { home.debugClear() }
            case "roam":
                // Moves the map about on its own (the simulator's screen recorder loses frames while a
                // test drags): down two screens and back, sideways and back, twice over; out and in;
                // then a slow steady drift, as under a finger.
                let m = map.debugMap
                var t = 4.0
                func at(_ wait: Double, _ f: @escaping @MainActor () -> Void) {
                    t += wait
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated { f() } }
                }
                @MainActor func shift(_ dx: Double, _ dy: Double) {
                    let r = m.region
                    debugMark("move \(dx),\(dy)")
                    m.setCenter(CLLocationCoordinate2D(latitude: r.center.latitude - r.span.latitudeDelta * dy,
                                                       longitude: r.center.longitude + r.span.longitudeDelta * dx), animated: true)
                }
                @MainActor func zoom(_ by: Double) {
                    var r = m.region
                    r.span.latitudeDelta *= by; r.span.longitudeDelta *= by
                    debugMark("zoom \(by)")
                    m.setRegion(r, animated: true)
                }
                for _ in 0..<2 {
                    for (dx, dy) in [(0.0, 0.7), (0, 0.7), (0, -0.7), (0, -0.7), (0.7, 0), (-0.7, 0)] { at(2.4) { shift(dx, dy) } }
                }
                at(2.4) { zoom(2) }
                at(3) { zoom(0.5) }
                at(3) {
                    debugMark("drift")
                    var n = 0
                    Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { timer in
                        MainActor.assumeIsolated {
                            n += 1
                            if n > 360 { timer.invalidate(); debugMark("drift end"); return }
                            var c = m.centerCoordinate
                            c.latitude -= m.region.span.latitudeDelta * (70.0 / 874) / 60
                            m.setCenter(c, animated: false)
                        }
                    }
                }
            case "zoom":
                // Out two steps and back in two, three seconds apart, for watching which places stay.
                let m = map.debugMap
                for (i, by) in [2.0, 2, 0.5, 0.5, 1.4, 1 / 1.4, 1.4, 1 / 1.4].enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4 + Double(i) * 3) {
                        MainActor.assumeIsolated {
                            var r = m.region
                            r.span.latitudeDelta *= by; r.span.longitudeDelta *= by
                            debugMark("zoom \(by)")
                            m.setRegion(r, animated: true)
                        }
                    }
                }
            case "busy":
                // Quick zooms and moves one on top of the other, as impatient fingers do: four in a row,
                // each starting before the last has finished, then a rest. For counting names that flash
                // (see PlaceLayer's "flicker").
                let m = map.debugMap
                let steps: [(Double, Double, Double)] = [(2, 0, 0), (0.5, 0, 0), (2.5, 0, 0), (0.4, 0, 0), (1, 0, 0.8), (1, 0, -0.8), (1, 0.8, 0), (1, -0.8, 0),
                                                         (0.5, 0, 0), (2, 0, 0), (0.6, 0, 0.5), (1.7, 0.5, -0.5), (2, 0, 0), (0.5, -0.5, 0), (1, 0, 1), (1, 0, -1)]
                for round in 0..<2 {
                    for (i, s) in steps.enumerated() {
                        let wait: Double = 5.0 + Double(round) * 15.0 + Double(i) * 0.4 + Double(i / 4) * 2.0
                        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                            MainActor.assumeIsolated {
                                var r = m.region
                                r.center.latitude -= r.span.latitudeDelta * s.2
                                r.center.longitude += r.span.longitudeDelta * s.1
                                r.span.latitudeDelta *= s.0; r.span.longitudeDelta *= s.0
                                debugMark("busy \(s)")
                                m.setRegion(r, animated: true)
                            }
                        }
                    }
                }
            case "pan":
                // Pans back and forth on its own, to measure whether pins keep up with the map.
                var east = true
                Timer.scheduledTimer(withTimeInterval: 1.6, repeats: true) { _ in
                    MainActor.assumeIsolated {
                        let r = map.debugMap.region
                        let d = r.span.longitudeDelta * 0.5 * (east ? 1 : -1)
                        east.toggle()
                        map.debugMap.setCenter(CLLocationCoordinate2D(latitude: r.center.latitude, longitude: r.center.longitude + d), animated: true)
                    }
                }
            case "throttle":
                // How many place searches Apple allows before it throttles, and what the error says.
                Task { @MainActor in
                    var log = ""
                    let t0 = Date()
                    let words = ["restaurant", "bar", "coffee", "bakery", "park", "museum", "store", "school", "hospital", "pizza"]
                    for i in 0..<Int(arg == "coffee" ? "70" : arg)! {
                        let req = MKLocalSearch.Request()
                        req.naturalLanguageQuery = words[i % words.count]
                        var r = map.debugMap.region
                        r.center.latitude += Double(i / words.count) * 0.004
                        req.region = r
                        req.resultTypes = .pointOfInterest
                        let s = Date()
                        do {
                            let resp = try await MKLocalSearch(request: req).start()
                            log += String(format: "%d ok %d results %.0fms at %.1fs\n", i, resp.mapItems.count, Date().timeIntervalSince(s) * 1000, Date().timeIntervalSince(t0))
                        } catch {
                            log += String(format: "%d FAILED at %.1fs: %@\n", i, Date().timeIntervalSince(t0), "\(error as NSError) \((error as NSError).userInfo)")
                            if (error as? MKError)?.code == .loadingThrottled { break }
                        }
                    }
                    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("throttle.log")
                    try? log.write(to: url, atomically: true, encoding: .utf8)
                }
            case "focus":
                // The collapsed bar, then 2s later the field takes focus: for recording the slide.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { map.debugFocusSearch() }
            default: break
            }
        }
    }
}

#endif
