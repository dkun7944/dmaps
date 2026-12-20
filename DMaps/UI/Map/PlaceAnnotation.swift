import MapKit
import UIKit

final class PlaceAnnotation: NSObject, MKAnnotation {
    let place: Place
    init(_ place: Place) { self.place = place }
    var coordinate: CLLocationCoordinate2D { place.coordinate }
    var title: String? { place.name }
}

/// One accent marker per result. Saved places get a star and the amber label color, so they stand out
/// among results without a second loud color.
final class PlaceAnnotationView: MKMarkerAnnotationView {
    static let id = "place"

    override var annotation: MKAnnotation? { didSet { refresh() } }

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        titleVisibility = .adaptive
        subtitleVisibility = .hidden
        displayPriority = .required
        collisionMode = .circle
        animatesWhenAdded = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        guard let place = (annotation as? PlaceAnnotation)?.place else { return }
        let saved = Favorites.shared.contains(place)
        markerTintColor = saved ? Theme.Color.labelPalette[2] : Theme.Color.accent
        glyphImage = UIImage(systemName: saved ? "star.fill" : Self.symbol(for: place))
    }

    /// A glyph from the place's category, falling back to a plain dot.
    static func symbol(for place: Place) -> String {
        let c = (place.category ?? "").lowercased()
        let table: [(String, String)] = [
            ("coffee", "cup.and.saucer.fill"), ("cafe", "cup.and.saucer.fill"), ("bakery", "birthday.cake.fill"),
            ("bagel", "birthday.cake.fill"), ("bar", "wineglass.fill"), ("pub", "mug.fill"), ("pizza", "fork.knife"),
            ("restaurant", "fork.knife"), ("hardware", "wrench.and.screwdriver.fill"), ("pharmacy", "cross.case.fill"),
            ("drug", "cross.case.fill"), ("grocery", "cart.fill"), ("supermarket", "cart.fill"), ("market", "cart.fill"),
            ("gym", "dumbbell.fill"), ("park", "leaf.fill"), ("book", "book.fill"), ("hotel", "bed.double.fill"),
            ("store", "bag.fill"), ("shop", "bag.fill"),
        ]
        return table.first { c.contains($0.0) }?.1 ?? "mappin"
    }
}
