import CoreText
import MapKit
import UIKit

final class PlaceAnnotation: NSObject, MKAnnotation {
    let place: Place
    init(_ place: Place) { self.place = place }
    var coordinate: CLLocationCoordinate2D { place.coordinate }
    var title: String? { place.name }
}

/// Laid out like Apple Maps' own places, in the frosted-button look. Resting: a small dark chip with a
/// hairline edge and the emoji, the name beside it with a halo. Selected: the chip grows into Apple's
/// balloon marker shape, same dark fill, and the name moves underneath.
final class PlaceAnnotationView: MKAnnotationView {
    static let id = "place"
    /// The resting dot's diameter (Apple's place dots are about this size).
    static let size: CGFloat = 24

    /// The iOS 26.3 simulator looks for the emoji font in Fonts/Core, but ships it in Fonts/CoreAddition,
    /// so every emoji draws as a "?" box. In the simulator, build the font straight from the real file.
    /// Devices use the system font as normal.
    static let emojiFont: UIFont = {
        #if targetEnvironment(simulator)
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        let url = URL(fileURLWithPath: root + "/System/Library/Fonts/CoreAddition/AppleColorEmoji-160px.ttc")
        if let d = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first {
            return CTFontCreateWithFontDescriptor(d, 10.5, nil) as UIFont
        }
        #endif
        return .systemFont(ofSize: 10.5)
    }()

    // Resting dot
    private let dot = UIView()
    private let dotFill = CAGradientLayer()
    private let dotEmoji = UILabel()
    // Selected balloon: 40pt head, tip at the place.
    private let balloon = UIView()
    private let balloonShape = CAShapeLayer()      // shadow
    private let balloonFill = CAGradientLayer()
    private let balloonRing = CAShapeLayer()
    private let balloonEmoji = UILabel()
    private static let head: CGFloat = 40
    private static let tipLength: CGFloat = 12

    private let name = UILabel()
    var showsName = true { didSet { updateName() } }
    override var annotation: MKAnnotation? { didSet { refresh() } }

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        let s = Self.size
        frame = CGRect(x: 0, y: 0, width: s, height: s)
        collisionMode = .circle

        dot.frame = bounds
        dot.layer.cornerRadius = s / 2
        // Apple's dots: a ~2pt ring around a top-lit gradient.
        dot.layer.borderWidth = 2
        dot.layer.shadowColor = UIColor.black.cgColor
        dot.layer.shadowOpacity = 0.22
        dot.layer.shadowRadius = 1.5
        dot.layer.shadowOffset = CGSize(width: 0, height: 0.5)
        dotFill.frame = dot.bounds
        dotFill.cornerRadius = s / 2
        dotFill.startPoint = CGPoint(x: 0.5, y: 0)
        dotFill.endPoint = CGPoint(x: 0.5, y: 1)
        dot.layer.addSublayer(dotFill)
        dotEmoji.font = Self.emojiFont
        dotEmoji.textAlignment = .center
        // Emoji glyphs sit low in their line box: lift them a touch so they look centered.
        dotEmoji.frame = dot.bounds.offsetBy(dx: 0, dy: -0.5)
        dot.addSubview(dotEmoji)
        addSubview(dot)

        let h = Self.head
        balloon.bounds = CGRect(x: 0, y: 0, width: h, height: h + Self.tipLength)
        // Anchored at the tip, which sits on the place (the dot's center).
        balloon.layer.anchorPoint = CGPoint(x: 0.5, y: 1)
        balloon.center = CGPoint(x: s / 2, y: s / 2)
        balloonShape.path = Self.balloonPath(head: h, tip: Self.tipLength)
        balloonShape.fillColor = UIColor.black.cgColor
        balloonShape.shadowColor = UIColor.black.cgColor
        balloonShape.shadowOpacity = 0.3
        balloonShape.shadowRadius = 4
        balloonShape.shadowOffset = CGSize(width: 0, height: 2)
        balloonShape.shadowPath = balloonShape.path
        balloon.layer.addSublayer(balloonShape)
        balloonFill.frame = balloon.bounds
        balloonFill.startPoint = CGPoint(x: 0.5, y: 0)
        balloonFill.endPoint = CGPoint(x: 0.5, y: 1)
        let mask = CAShapeLayer()
        mask.path = balloonShape.path
        balloonFill.mask = mask
        balloon.layer.addSublayer(balloonFill)
        balloonRing.path = balloonShape.path
        balloonRing.fillColor = nil
        balloonRing.lineWidth = 2
        balloon.layer.addSublayer(balloonRing)
        balloonEmoji.font = Self.emojiFont.withSize(18)
        balloonEmoji.textAlignment = .center
        balloonEmoji.frame = CGRect(x: 0, y: -1, width: h, height: h)
        balloon.addSubview(balloonEmoji)
        balloon.alpha = 0
        balloon.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        addSubview(balloon)

        // Apple's map-label style: small semibold text in the category color, with a halo in the map's color.
        name.font = .systemFont(ofSize: 11, weight: .semibold)
        name.numberOfLines = 2
        name.layer.shadowOpacity = 1
        name.layer.shadowRadius = 1.2
        name.layer.shadowOffset = .zero
        addSubview(name)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: PlaceAnnotationView, _) in self.refresh() }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A circle with a short point underneath, the shape of Apple's marker balloon.
    private static func balloonPath(head h: CGFloat, tip: CGFloat) -> CGPath {
        let r = h / 2
        let p = CGMutablePath()
        let spread: CGFloat = .pi / 4.2   // where the point leaves the circle, either side of straight down
        p.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .pi / 2 + spread, endAngle: .pi / 2 - spread, clockwise: false)
        p.addQuadCurve(to: CGPoint(x: r, y: h + tip), control: CGPoint(x: r + 3, y: h + tip * 0.45))
        p.addQuadCurve(to: CGPoint(x: r - r * sin(spread), y: r + r * cos(spread)), control: CGPoint(x: r - 3, y: h + tip * 0.45))
        p.closeSubpath()
        return p
    }

    func refresh() {
        guard let place = (annotation as? PlaceAnnotation)?.place else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        let closed = place.closedForGood == true
        // Apple's dot construction in our neutral colors: top-lit gradient, 2pt ring. The ring is white
        // on the light map and a deep navy close to the dark map's own color, as Apple's are.
        let gradient = dark ? [UIColor(red: 0.27, green: 0.28, blue: 0.31, alpha: 1), UIColor(red: 0.11, green: 0.115, blue: 0.13, alpha: 1)]
                            : [UIColor.white, UIColor(red: 0.90, green: 0.90, blue: 0.92, alpha: 1)]
        let ring = (dark ? UIColor(red: 0.09, green: 0.11, blue: 0.16, alpha: 1) : UIColor.white).cgColor
        dotFill.colors = gradient.map(\.cgColor)
        dot.layer.borderColor = ring
        dot.layer.shadowOpacity = dark ? 0.35 : 0.28
        balloonFill.colors = gradient.map(\.cgColor)
        balloonRing.strokeColor = ring
        dotEmoji.text = place.emoji
        balloonEmoji.text = place.emoji
        dot.alpha = isSelected ? 0 : (closed ? 0.45 : 1)

        name.text = place.name
        // Darker text than the dot on a light map, lighter on a dark one, so it reads.
        name.textColor = (closed ? Theme.Color.textTertiary : Theme.Color.textPrimary).resolvedColor(with: traitCollection)
        name.layer.shadowColor = (dark ? UIColor(white: 0.08, alpha: 1) : UIColor.white).cgColor
        accessibilityLabel = place.name
        layoutName()
        updateName()
    }

    /// Beside the dot when resting; centered under the balloon's tip when selected.
    private func layoutName() {
        let s = Self.size
        if isSelected {
            let w: CGFloat = 130
            name.textAlignment = .center
            let h = name.sizeThatFits(CGSize(width: w, height: 40)).height
            name.frame = CGRect(x: (s - w) / 2, y: s / 2 + 3, width: w, height: h)
        } else {
            let w: CGFloat = 110
            name.textAlignment = .left
            let fit = name.sizeThatFits(CGSize(width: w, height: 40))
            name.frame = CGRect(x: s + 3, y: (s - fit.height) / 2, width: min(w, fit.width), height: fit.height)
        }
    }

    private func updateName() {
        name.isHidden = !(showsName || isSelected)
        // A resting pin's name counts as part of it, so the map hides crowded pins instead of
        // letting names overlap (Apple's own labels behave the same). The dot stays on the place.
        let s = Self.size
        if !isSelected && !name.isHidden {
            let w = s + 3 + name.frame.width
            bounds = CGRect(x: 0, y: 0, width: w, height: s)
            centerOffset = CGPoint(x: (w - s) / 2, y: 0)
            collisionMode = .rectangle
        } else {
            bounds = CGRect(x: 0, y: 0, width: s, height: s)
            centerOffset = .zero
            collisionMode = .circle
        }
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        let closed = (annotation as? PlaceAnnotation)?.place.closedForGood == true
        let change = {
            self.balloon.alpha = selected ? 1 : 0
            self.balloon.transform = selected ? .identity : CGAffineTransform(scaleX: 0.4, y: 0.4)
            self.dot.alpha = selected ? 0 : (closed ? 0.45 : 1)
            self.dot.transform = selected ? CGAffineTransform(scaleX: 0.6, y: 0.6) : .identity
            self.layoutName()
        }
        if animated {
            UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.68, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState], animations: change)
        } else { change() }
        updateName()
        // The selected place stays on top of its neighbors, and is never hidden.
        zPriority = selected ? .max : .defaultUnselected
        if selected { displayPriority = .required }
    }
}

