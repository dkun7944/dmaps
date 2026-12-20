import UIKit

/// The bottom sheet over the map: our own view (not a system sheet), so it can be frosted all the way
/// through and its bottom corners can run parallel to the screen's. It never blocks the map above it.
/// Holds a navigation stack: the results list, then a place pushed on top.
///
/// Dragging: the sheet moves until it's fully up, then the list scrolls. Pulling down on a list that's
/// at its top moves the sheet again. Below the lowest stop, letting go closes it.
@MainActor
final class SheetController: NSObject, UINavigationControllerDelegate, UIGestureRecognizerDelegate {
    enum Detent: CaseIterable { case peek, medium, large }

    let nav: UINavigationController
    let home = HomeViewController()
    let results = ResultsViewController()
    /// Back on the home screen (closed, or swiped back): the map drops the search.
    var onReturnHome: (() -> Void)?
    private weak var map: MapViewController?
    private let container = SheetView()
    private var topConstraint: NSLayoutConstraint!
    private(set) var detent = Detent.medium

    /// Distance from the screen's sides and bottom (the same gap as iOS's own floating sheets).
    static let inset: CGFloat = 8
    /// Collapsed, the search bar is a short pill this wide, centered; it widens to the full sheet as the
    /// sheet opens.
    static let collapsedWidth: CGFloat = 200
    private var collapsedSide: CGFloat { max(Self.inset, ((map?.view.bounds.width ?? 402) - Self.collapsedWidth) / 2) }
    private var leading: NSLayoutConstraint!
    private var trailing: NSLayoutConstraint!
    static var peekHeight: CGFloat { HomeViewController.collapsedHeight }

    init(map: MapViewController) {
        self.map = map
        nav = UINavigationController(rootViewController: home)
        super.init()
        home.sheet = self
        results.sheet = self
        nav.setNavigationBarHidden(true, animated: false)
        nav.delegate = self
        nav.view.backgroundColor = .clear
        // Room for the grabber above each screen's top bar.
        nav.additionalSafeAreaInsets.top = 10
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        container.addGestureRecognizer(pan)
    }

    var mapController: MapViewController? { map }

    // MARK: Showing

    func show() {
        guard let map, container.superview == nil else { return }
        map.addChild(nav)
        container.content.addSubview(nav.view)
        nav.view.pinEdges(to: container.content)
        map.view.insertSubview(container, aboveSubview: map.placeLayer)
        nav.didMove(toParent: map)
        container.translatesAutoresizingMaskIntoConstraints = false
        topConstraint = container.topAnchor.constraint(equalTo: map.view.topAnchor, constant: map.view.bounds.height)
        leading = container.leadingAnchor.constraint(equalTo: map.view.leadingAnchor, constant: collapsedSide)
        trailing = container.trailingAnchor.constraint(equalTo: map.view.trailingAnchor, constant: -collapsedSide)
        NSLayoutConstraint.activate([
            leading,
            trailing,
            container.bottomAnchor.constraint(equalTo: map.view.bottomAnchor, constant: -Self.inset),
            topConstraint,
        ])
        map.view.layoutIfNeeded()
        move(to: .peek, velocity: 0)
    }

    /// Search results show on home, under the search bar: back to it, at half height so the pins show.
    func showHome() {
        if nav.topViewController !== home { nav.popToRootViewController(animated: true) }
        if detent != .medium { setDetent(.medium) }
    }

    /// A saved list, on top of home (replacing any place on top of it).
    func showResults() {
        if nav.viewControllers.contains(results) {
            nav.popToViewController(results, animated: true)
        } else {
            nav.setViewControllers([home, results], animated: nav.topViewController === home)
        }
        if detent == .peek { setDetent(.medium) }
    }

    func setDetent(_ d: Detent) { move(to: d, velocity: 0) }

    func dismiss(animated: Bool) {
        guard let host = map?.view else { return }
        let done = { [self] in
            nav.willMove(toParent: nil)
            container.removeFromSuperview()
            nav.view.removeFromSuperview()
            nav.removeFromParent()
        }
        guard animated else { return done() }
        topConstraint.constant = host.bounds.height
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            host.layoutIfNeeded()
        } completion: { _ in done() }
    }

    /// Back to the search bar: home screen, collapsed.
    func close() {
        nav.popToRootViewController(animated: true)
        move(to: .peek, velocity: 0)
    }

    func openPlace(_ place: Place) {
        let vc = PlaceViewController(place: place, sheet: self)
        if nav.topViewController is PlaceViewController {
            // Pin to pin: swap the place rather than stacking them.
            var stack = nav.viewControllers
            stack[stack.count - 1] = vc
            nav.setViewControllers(stack, animated: false)
        } else {
            nav.pushViewController(vc, animated: true)
        }
        if detent == .peek { setDetent(.medium) }
    }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        if viewController === results || viewController === home { map?.placeClosed() }
        if viewController === home, !home.hasSearch { onReturnHome?() }
    }

    // MARK: Stops

    private func top(for d: Detent) -> CGFloat {
        guard let host = map?.view else { return 0 }
        let h = host.bounds.height
        switch d {
        case .large: return host.safeAreaInsets.top + Theme.Space.xs
        case .medium: return (h * 0.48).rounded()
        case .peek: return h - Self.inset - Self.peekHeight
        }
    }

    /// 0 at the collapsed search bar, 1 once the sheet is 80pt taller.
    private var openness: CGFloat {
        max(0, min(1, (top(for: .peek) - topConstraint.constant) / 80))
    }

    /// Everything that follows how open the sheet is: its width and the search bar's insets.
    private func applyOpenness() {
        let p = openness
        let side = collapsedSide + (Self.inset - collapsedSide) * p
        leading.constant = side
        trailing.constant = -side
        home.setOpenness(p)
    }

    private func move(to d: Detent, velocity: CGFloat) {
        guard let host = map?.view else { return }
        detent = d
        if d != .large { nav.view.endEditing(true) }
        topConstraint.constant = top(for: d)
        applyOpenness()
        map?.sheetTopChanged(topConstraint.constant, animated: true)
        let distance = abs(container.frame.minY - topConstraint.constant)
        // Settling into the bar: no overshoot, which would squash the pill below its height.
        let spring = UISpringTimingParameters(dampingRatio: d == .peek ? 1 : 0.88,
                                              initialVelocity: CGVector(dx: 0, dy: distance > 1 ? velocity / distance : 0))
        let anim = UIViewPropertyAnimator(duration: 0.42, timingParameters: spring)
        anim.addAnimations { host.layoutIfNeeded() }
        anim.isUserInteractionEnabled = true
        anim.startAnimation()
    }

    // MARK: Dragging

    private weak var scroll: UIScrollView?
    private var lastY: CGFloat = 0
    private var movedSheet = false
    static let scrollID = "sheet.scroll"

    /// The screen's main vertical list (marked by the screens themselves), not the photo or button rows.
    private func mainScroll() -> UIScrollView? {
        func find(_ v: UIView) -> UIScrollView? {
            if let s = v as? UIScrollView, s.accessibilityIdentifier == Self.scrollID { return s }
            return v.subviews.lazy.compactMap(find).first
        }
        return nav.topViewController.flatMap { find($0.view) }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other.view is UIScrollView
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        // Leave sideways swipes to the photo strip, row actions and the back gesture.
        guard let pan = g as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: container)
        return abs(v.y) > abs(v.x)
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard let host = map?.view else { return }
        let y = g.translation(in: host).y
        switch g.state {
        case .began:
            scroll = mainScroll()
            if let s = scroll, let sv = s.superview, !s.frame.contains(g.location(in: sv)) { scroll = nil }
            lastY = y
            movedSheet = false
        case .changed:
            let delta = y - lastY
            lastY = y
            let large = top(for: .large)
            let atListTop = scroll.map { $0.contentOffset.y <= -$0.adjustedContentInset.top + 0.5 } ?? true
            let current = topConstraint.constant
            guard current > large + 0.5 || (delta > 0 && atListTop) else { return }
            movedSheet = true
            var next = current + delta
            // Resist past the top stop.
            if next < large { next = large - (large - next) * 0.3 }
            // Never below the collapsed bar: dragging further would squash the pill.
            topConstraint.constant = min(max(next, large - 24), top(for: .peek))
            applyOpenness()
            host.layoutIfNeeded()
            map?.sheetTopChanged(topConstraint.constant, animated: false)
            if let s = scroll { s.contentOffset.y = -s.adjustedContentInset.top }
        case .ended, .cancelled:
            guard movedSheet else { return }
            let v = g.velocity(in: host).y
            if let s = scroll { s.setContentOffset(CGPoint(x: 0, y: -s.adjustedContentInset.top), animated: false) }
            let projected = topConstraint.constant + v * 0.18
            let target = Detent.allCases.min { abs(top(for: $0) - projected) < abs(top(for: $1) - projected) } ?? .medium
            move(to: target, velocity: -v)
        default: break
        }
    }
}

// MARK: - Sheet view

/// Frosted panel, 8pt from the screen's edges: 26pt top corners, and bottom corners concentric with the
/// screen's (its radius minus the 8pt gap: 62 − 8 = 54pt on iPhone 17 Pro). Same hairline and shadow as
/// the frosted bar capsules.
final class SheetView: UIView {
    let content = UIView()
    private let frost = Chrome.blur()
    private let clip = UIView()
    private let shape = CAShapeLayer()
    private let edge = CAShapeLayer()
    private let grabber = UIView()

    init() {
        super.init(frame: .zero)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: 4)

        addSubview(clip)
        clip.pinEdges(to: self)
        clip.layer.mask = shape
        clip.addSubview(frost)
        frost.pinEdges(to: clip)
        clip.addSubview(content)
        content.pinEdges(to: clip)

        edge.fillColor = nil
        edge.lineWidth = 2 / UIScreen.main.scale   // half of it falls outside the clip: a 1px line
        clip.layer.addSublayer(edge)

        grabber.backgroundColor = Theme.Color.textTertiary.withAlphaComponent(0.6)
        grabber.layer.cornerRadius = 2.5
        grabber.isUserInteractionEnabled = false
        grabber.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(grabber)
        NSLayoutConstraint.activate([
            grabber.centerXAnchor.constraint(equalTo: centerXAnchor),
            grabber.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            grabber.widthAnchor.constraint(equalToConstant: 36),
            grabber.heightAnchor.constraint(equalToConstant: 5),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: SheetView, _) in self.updateEdge() }
        updateEdge()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateEdge() { edge.strokeColor = Chrome.border.resolvedColor(with: traitCollection).cgColor }

    override func layoutSubviews() {
        super.layoutSubviews()
        clip.bringSubviewToFront(grabber)
        let bottom = max(Theme.Radius.xl, Chrome.displayCornerRadius - SheetController.inset)
        // The top corners stay concentric with the search bar and X: the bar's radius plus the gap around
        // it, which follows the sheet as it opens (7pt collapsed, a capsule; 16pt open, 40pt corners).
        // The grabber fades in over the same first 80pt.
        let open = max(0, min(1, (bounds.height - SheetController.peekHeight) / 80))
        let gap = HomeViewController.collapsedPad + (HomeViewController.openPad - HomeViewController.collapsedPad) * open
        let top = HomeViewController.fieldHeight / 2 + gap
        grabber.alpha = open
        // Radii never exceed what the shape can hold, so the pill stays a pill at any size.
        let t = min(top, bounds.height / 2, bounds.width / 2)
        let path = Self.path(in: bounds, top: t, bottom: min(bottom, bounds.height - t, bounds.width / 2))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.path = path
        edge.path = path
        layer.shadowPath = path
        CATransaction.commit()
    }

    /// Rounded rect with one radius on top and another at the bottom.
    static func path(in r: CGRect, top: CGFloat, bottom: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let b = min(bottom, r.height / 2, r.width / 2), t = min(top, r.height / 2)
        p.move(to: CGPoint(x: r.minX, y: r.minY + t))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + t, y: r.minY), radius: t)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + t), radius: t)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - b, y: r.maxY), radius: b)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - b), radius: b)
        p.closeSubpath()
        return p
    }
}
