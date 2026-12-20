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
            // dark map rotation turns the navy teal rather than warm, so it's multiply only.)
            .hueRotation(.degrees(tint.warm && !dark ? -3 : 0))
            .colorMultiply(!tint.warm ? .white
                           : dark ? Color(red: 1, green: 0.97, blue: 0.86)
                           : Color(red: 1, green: 0.985, blue: 0.92))
            .ignoresSafeArea()
    }
}

private struct MapHost: UIViewRepresentable {
    let map: MKMapView
    func makeUIView(context: Context) -> MKMapView { map }
    func updateUIView(_ view: MKMapView, context: Context) {}
}
