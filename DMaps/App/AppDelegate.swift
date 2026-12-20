import UIKit
import MapKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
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
/// `photos:<query>`.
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
            case "saved":
                map.showSaved(list: arg == "coffee" ? nil : arg)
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
            case "focus":
                // The collapsed bar, then 2s later the field takes focus: for recording the slide.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { map.debugFocusSearch() }
            default: break
            }
        }
    }
}

#endif
