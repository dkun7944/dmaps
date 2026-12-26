import MapKit
import SwiftUI

/// The map's color treatment. MKMapView has no color controls, but SwiftUI's color effects
/// (hueRotation, colorMultiply, saturation, contrast) apply to a UIKit view wrapped in a
/// UIViewRepresentable, so the map is hosted through SwiftUI just for them. Only the map tiles
/// are affected: pins and chrome sit above, in UIKit.
@MainActor
final class MapTint: ObservableObject {
    /// Saved places on: the whole map warms slightly toward yellow.
    @Published var warm = false

    func setWarm(_ on: Bool, animated: Bool) {
        guard on != warm else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.6)) { warm = on }
        } else {
            warm = on
        }
    }
}

struct MapEffectsView: View {
    let map: MKMapView
    @ObservedObject var tint: MapTint
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        MapHost(map: map)
            // Hue rotation alone can't color grays and whites, so a faint yellow multiply carries the
            // tint; on the light map a few degrees of rotation pull its own colors the same way. (On the
            // dark map rotation turns the navy teal rather than warm, so not there.)
            .hueRotation(.degrees(tint.warm && !dark ? -3 : 0))
            .colorMultiply(!tint.warm ? .white
                           : dark ? Color(red: 1, green: 0.93, blue: 0.64)
                           : Color(red: 1, green: 0.985, blue: 0.92))
            // A dark map can't be multiplied toward yellow (taking blue out of navy leaves olive), so
            // golden light is screened on top as well.
            .overlay(Color(red: 1, green: 0.78, blue: 0.25)
                .opacity(tint.warm && dark ? 0.06 : 0)
                .blendMode(.screen)
                .allowsHitTesting(false))
            // The dark map as Apple draws it is navy and purple. Most of that is taken out, toward
            // dark gray: not all of it, so parks, water and blocks still tell apart.
            .saturation(dark ? Self.darkSaturation : 1)
            // And a little more contrast, a little darker: streets and blocks stand apart more, on a
            // map nearer black.
            .contrast(dark ? Self.darkContrast : 1)
            .brightness(dark ? Self.darkBrightness : 0)
            .ignoresSafeArea()
    }

    private static func debug(_ name: String) -> Double? {
        #if DEBUG
        return ProcessInfo.processInfo.environment[name].flatMap(Double.init)
        #else
        return nil
        #endif
    }
    /// DEBUG: DMAPS_CONTRAST, DMAPS_BRIGHT to try others.
    private static let darkContrast = debug("DMAPS_CONTRAST") ?? 1.2
    private static let darkBrightness = debug("DMAPS_BRIGHT") ?? -0.02
    /// How much of the dark map's own color is kept (1: all of it). DEBUG: DMAPS_SAT=<0…1> to try others.
    private static let darkSaturation: Double = {
        #if DEBUG
        if let v = ProcessInfo.processInfo.environment["DMAPS_SAT"].flatMap(Double.init) { return v }
        #endif
        return 0.45
    }()
}

private struct MapHost: UIViewRepresentable {
    let map: MKMapView
    func makeUIView(context: Context) -> MKMapView { map }
    func updateUIView(_ view: MKMapView, context: Context) {}
}
