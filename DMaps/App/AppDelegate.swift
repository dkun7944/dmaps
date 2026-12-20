import UIKit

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
        DebugScreens.run(ProcessInfo.processInfo.environment["DMAPS_SCREEN"], map: map)
        #endif
    }
}

#if DEBUG
/// `DMAPS_SCREEN` opens a screen at launch for screenshots (see scripts/shots.sh):
/// `map`, `results:<query>`, `place:<query>` (first result), `saved`, `photos:<query>`.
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
                    let first = map.map.annotations.compactMap { $0 as? PlaceAnnotation }.sorted { $0.place.name < $1.place.name }.first
                    if let p = first?.place { map.open(p) }
                    if parts[0] == "photos" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            var top = map.presentedViewController
                            while let n = top as? UINavigationController { top = n.topViewController }
                            if let pv = top as? PlaceViewController, let p = first?.place {
                                pv.present(PhotoViewer(photos: p.photos, start: 0), animated: false)
                            }
                        }
                    }
                }
            case "saved":
                map.perform(Selector(("debugShowFavorites")))
            default: break
            }
        }
    }
}

extension MapViewController {
    @objc func debugShowFavorites() {
        topBarView?.debugTap("Saved")
    }
}
#endif
