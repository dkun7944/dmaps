import CoreText
import MapKit
import UIKit

final class PlaceAnnotation: NSObject, MKAnnotation {
    let place: Place
    init(_ place: Place) { self.place = place }
    var coordinate: CLLocationCoordinate2D { place.coordinate }
    var title: String? { place.name }
}

/// A small frosted chip with the place's emoji, named underneath, styled like the map buttons.
/// Selecting one lifts and enlarges it.
final class PlaceAnnotationView: MKAnnotationView {
    static let id = "place"

    /// The iOS 26.3 simulator looks for the emoji font in Fonts/Core, but ships it in Fonts/CoreAddition,
    /// so every emoji draws as a "?" box. In the simulator, build the font straight from the real file.
    /// Devices use the system font as normal.
    static let emojiFont: UIFont = {
        #if targetEnvironment(simulator)
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        let url = URL(fileURLWithPath: root + "/System/Library/Fonts/CoreAddition/AppleColorEmoji-160px.ttc")
        if let d = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first {
            return CTFontCreateWithFontDescriptor(d, 14, nil) as UIFont
        }
        #endif
        return .systemFont(ofSize: 14)
    }()
    static let size: CGFloat = 28

    private let chip = UIView()
    private let emoji = UILabel()
    private let name = UILabel()

    override var annotation: MKAnnotation? { didSet { refresh() } }
    var showsName = true { didSet { name.isHidden = !(showsName || isSelected) } }

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: Self.size, height: Self.size)
        collisionMode = .circle

        chip.frame = bounds
        chip.layer.cornerRadius = Self.size / 2
        // Same look as the frosted buttons: hairline edge, soft lift. A see-through fill stands in for
        // the blur, since hundreds of live blurs would make panning stutter.
        chip.layer.borderWidth = 1 / UIScreen.main.scale
        chip.layer.shadowColor = UIColor.black.cgColor
        chip.layer.shadowOpacity = 0.18
        chip.layer.shadowRadius = 3
        chip.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(chip)

        emoji.font = Self.emojiFont
        emoji.textAlignment = .center
        emoji.frame = chip.bounds
        chip.addSubview(emoji)

        // Map-label style: small semibold text with a halo in the map's own background color.
        name.font = .systemFont(ofSize: 11, weight: .semibold)
        name.textAlignment = .center
        name.numberOfLines = 2
        name.layer.shadowOpacity = 1
        name.layer.shadowRadius = 1.5
        name.layer.shadowOffset = .zero
        addSubview(name)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: PlaceAnnotationView, _) in self.refresh() }
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        guard let place = (annotation as? PlaceAnnotation)?.place else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        emoji.text = place.emoji
        // Closed for good: kept, but faded so it reads as history.
        chip.alpha = place.closedForGood == true ? 0.45 : 1
        name.alpha = chip.alpha
        chip.backgroundColor = dark ? UIColor(white: 0.1, alpha: 0.82) : UIColor(white: 1, alpha: 0.85)
        chip.layer.borderColor = Chrome.border.resolvedColor(with: traitCollection).cgColor
        name.text = place.name
        name.textColor = Theme.Color.textPrimary.resolvedColor(with: traitCollection)
        name.layer.shadowColor = (dark ? UIColor.black : UIColor.white).cgColor
        let w: CGFloat = 110
        let h = name.sizeThatFits(CGSize(width: w, height: 40)).height
        name.frame = CGRect(x: (Self.size - w) / 2, y: Self.size + 2, width: w, height: h)
        accessibilityLabel = place.name
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        let change = {
            self.chip.transform = selected ? CGAffineTransform(scaleX: 1.4, y: 1.4).translatedBy(x: 0, y: -5) : .identity
            self.name.transform = selected ? CGAffineTransform(translationX: 0, y: 6) : .identity
        }
        animated ? UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, animations: change) : change()
        name.isHidden = !(showsName || selected)
        // The selected pin stays on top of its neighbors.
        zPriority = selected ? .max : .defaultUnselected
    }
}
