import CoreText
import MapKit
import UIKit

final class PlaceAnnotation: NSObject, MKAnnotation {
    let place: Place
    init(_ place: Place) { self.place = place }
    var coordinate: CLLocationCoordinate2D { place.coordinate }
    var title: String? { place.name }
}

/// A round chip with the place's emoji, named underneath. Saved places get an amber ring; search
/// results an accent ring. Selecting one lifts and enlarges it.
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
            return CTFontCreateWithFontDescriptor(d, 17, nil) as UIFont
        }
        #endif
        return .systemFont(ofSize: 17)
    }()
    static let size: CGFloat = 32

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
        chip.layer.borderWidth = 2
        chip.layer.shadowColor = UIColor.black.cgColor
        chip.layer.shadowOpacity = 0.25
        chip.layer.shadowRadius = 4
        chip.layer.shadowOffset = CGSize(width: 0, height: 2)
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
        let saved = Favorites.shared.contains(place)
        emoji.text = place.emoji
        // Closed for good: kept, but faded so it reads as history.
        chip.alpha = place.closedForGood == true ? 0.45 : 1
        name.alpha = chip.alpha
        chip.backgroundColor = dark ? UIColor(hex: 0x2A2B30) : .white
        chip.layer.borderColor = (saved ? Theme.Color.labelPalette[2] : Theme.Color.accent).resolvedColor(with: traitCollection).cgColor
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
            self.chip.transform = selected ? CGAffineTransform(scaleX: 1.35, y: 1.35).translatedBy(x: 0, y: -6) : .identity
            self.name.transform = selected ? CGAffineTransform(translationX: 0, y: 6) : .identity
        }
        animated ? UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, animations: change) : change()
        name.isHidden = !(showsName || selected)
        // The selected pin stays on top of its neighbors.
        zPriority = selected ? .max : .defaultUnselected
    }
}
