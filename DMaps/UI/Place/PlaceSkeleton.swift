import UIKit

/// What a place's page shows while the place is still being looked up: soft rounded shapes where
/// its lines, buttons, photos and hours will be, breathing slowly. They sit where the real things
/// come in, so the page changes as little as it can when they do.
final class PlaceSkeleton: UIView {
    /// How tall the hours table is (seven rows and the lines between them), as HoursView lays it out.
    static var hoursHeight: CGFloat {
        7 * (Theme.Font.body.lineHeight + 2 * (Theme.Space.s + 2)) + 6 / max(UIScreen.main.scale, 1)
    }
    private static var line: CGFloat { Theme.Font.secondary.lineHeight }

    private var shapes: [(view: UIView, frame: (CGFloat) -> CGRect, round: CGFloat?)] = []

    /// The whole page under its name: two lines, the buttons, the photos, the hours.
    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        let g = Theme.Space.gutter, line = Self.line
        func bar(_ y: CGFloat, _ width: CGFloat) { add(4) { _ in CGRect(x: g, y: y + (line - 11) / 2, width: width, height: 11) } }
        // The two lines under the name (as the heading stacks them).
        bar(0, 168)
        bar(line + Theme.Space.xs, 204)
        // The buttons.
        var y = 2 * line + Theme.Space.xs + Theme.Space.l
        var x = g
        for width in [DirectionsButton.width, Theme.Size.control, Theme.Size.control, Theme.Size.control] {
            let at = CGRect(x: x, y: y, width: width, height: Theme.Size.control)
            add(nil) { _ in at }
            x += width + Theme.Space.s
        }
        // The photos: the first, and the start of the next.
        y += Theme.Size.control + Theme.Space.xl
        let photosTop = y
        add(Theme.Radius.m) { _ in CGRect(x: g, y: photosTop, width: 332, height: PhotoStrip.height) }
        add(Theme.Radius.m) { w in CGRect(x: g + 332 + Theme.Space.s, y: photosTop, width: max(0, w - g - 332 - Theme.Space.s) + Theme.Radius.m, height: PhotoStrip.height) }
        // The hours: their heading and the table.
        y += PhotoStrip.height + Theme.Space.xl
        let hoursTop = y
        bar(hoursTop, 52)
        add(Theme.Radius.m) { w in CGRect(x: g, y: hoursTop + line + Theme.Space.s, width: w - 2 * g, height: Self.hoursHeight) }
        heightAnchor.constraint(equalToConstant: hoursTop + line + Theme.Space.s + Self.hoursHeight).isActive = true
        alpha = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    private func add(_ round: CGFloat?, _ frame: @escaping (CGFloat) -> CGRect) {
        let v = UIView()
        v.backgroundColor = Theme.Color.wash
        v.layer.cornerCurve = .continuous
        addSubview(v)
        shapes.append((v, frame, round))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for s in shapes {
            s.view.frame = s.frame(bounds.width)
            s.view.layer.cornerRadius = s.round ?? s.view.bounds.height / 2
        }
    }

    private(set) var showing = false

    func show(animated: Bool) {
        guard !showing else { return }
        showing = true
        Self.breathe(layer)
        UIView.animate(withDuration: animated ? 0.2 : 0, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { self.alpha = 1 }
    }

    func hide(animated: Bool) {
        guard showing else { return }
        showing = false
        UIView.animate(withDuration: animated ? 0.2 : 0, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) { self.alpha = 0 } completion: { _ in
            if !self.showing { self.layer.removeAnimation(forKey: "breathe") }
        }
    }

    /// A slow fade down and back, for as long as it's there.
    static func breathe(_ layer: CALayer) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = 0.45
        a.duration = 0.85
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(a, forKey: "breathe")
    }

    /// The table alone, the size the hours' table will be: for a place whose details are on their way.
    static func hours() -> UIView {
        let v = Breathing()
        v.backgroundColor = Theme.Color.wash
        v.layer.cornerRadius = Theme.Radius.m
        v.layer.cornerCurve = .continuous
        v.heightAnchor.constraint(equalToConstant: hoursHeight).isActive = true
        return v
    }

    /// A small rounded bar the height of a line of the page's small text, to stand in a line of
    /// text for a word that's on its way (the price).
    static func word(width: CGFloat) -> NSAttributedString {
        let size = CGSize(width: width, height: 11)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            UIColor(white: 0.5, alpha: 0.28).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 4).fill()
        }
        let a = NSTextAttachment()
        a.image = image
        a.bounds = CGRect(x: 0, y: -1, width: width, height: 11)
        return NSAttributedString(attachment: a)
    }

    /// Starts breathing whenever it's put on screen (an animation doesn't outlive that).
    private final class Breathing: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { PlaceSkeleton.breathe(layer) }
        }
    }
}
