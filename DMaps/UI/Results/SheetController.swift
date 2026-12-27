import UIKit

/// The bottom sheet over the map: our own view (not a system sheet), so it can be frosted all the way
/// through and its bottom corners can run parallel to the screen's. It never blocks the map above it.
/// Holds a navigation stack: the results list, then a place pushed on top.
///
/// Dragging: the sheet moves until it's fully up, then the list scrolls. Pulling down on a list that's
/// at its top moves the sheet again. Below the lowest stop, letting go closes it.
/// A screen in the sheet: it follows how open the sheet is (0 collapsed to its bar … 1). `side`: how far
/// in from the screen's own sides the sheet's edges are just now.
@MainActor
protocol SheetPage: AnyObject {
    func setOpenness(_ p: CGFloat, side: CGFloat)
}

/// The bar at the top of a page in the sheet. It sits where the search bar sits, at the same distance
/// from the sheet's edges, whether the sheet is open or collapsed to just this bar.
@MainActor
final class SheetBar {
    let bar = TopBar()
    private let top: NSLayoutConstraint, leading: NSLayoutConstraint, trailing: NSLayoutConstraint

    init(in vc: UIViewController) {
        let view = vc.view!
        // What's under the bar starts below it, wherever the bar is.
        vc.additionalSafeAreaInsets.top = HomeViewController.openPad + Theme.Size.control + Theme.Space.s
        bar.gutter = 0
        bar.layer.zPosition = 101
        view.addSubview(bar)
        top = bar.topAnchor.constraint(equalTo: view.topAnchor)
        leading = bar.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        trailing = bar.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        NSLayoutConstraint.activate([top, leading, trailing])
        set(1, side: 0)
    }

    func set(_ p: CGFloat, side: CGFloat) {
        let edge = HomeViewController.collapsedPad + (HomeViewController.openPad - HomeViewController.collapsedPad) * p
        top.constant = edge
        leading.constant = side + edge
        trailing.constant = -(side + edge)
    }
}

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
    static let collapsedWidth: CGFloat = 148
    private var collapsedSide: CGFloat {
        wide ? Self.inset : max(Self.inset, ((map?.view.bounds.width ?? 402) - Self.collapsedWidth) / 2)
    }
    /// With a search or a place in it, the collapsed bar keeps the sheet's full width (the query, or
    /// the page's header); only the empty search bar is the short pill.
    private var wide: Bool { home.hasSearch || nav.topViewController !== home }
    /// Collapsed, the bar sits this far above the bottom of the screen: on the bottom safe area, above the home indicator.
    /// Open, the sheet goes down to `inset` from it.
    private var peekGap: CGFloat { max(Self.inset, map?.view.safeAreaInsets.bottom ?? 0) }
    private func gap(_ p: CGFloat) -> CGFloat { peekGap + (Self.inset - peekGap) * p }
    /// The gap under the sheet. All the way up, the sheet takes the whole width of the screen and
    /// goes down to its bottom edge: the gap closes as the sides do.
    private func gap(_ p: CGFloat, side: CGFloat) -> CGFloat { gap(p) * max(0, min(1, side / Self.inset)) }
    /// The sheet spreads to the screen's edges over the last stretch of the way up.
    private static let spread: CGFloat = 100
    private var leading: NSLayoutConstraint!
    private var bottom: NSLayoutConstraint!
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
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        container.addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        container.addGestureRecognizer(tap)
    }

    /// A page collapsed to its header: a tap on it brings the page back up.
    @objc private func tapped() { setDetent(.medium) }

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
        bottom = container.bottomAnchor.constraint(equalTo: map.view.bottomAnchor, constant: -peekGap)
        NSLayoutConstraint.activate([
            leading,
            trailing,
            bottom,
            topConstraint,
        ])
        container.contentFloor = { [weak self] in self?.contentFloor ?? .zero }
        setOpenness(0)
        map.view.layoutIfNeeded()
        move(to: .peek, velocity: 0)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.prepareSpare() }
    }

    /// The size of what's in the sheet at the middle stop: it's never smaller (see SheetView.contentFloor).
    private var contentFloor: CGSize {
        guard let host = map?.view else { return .zero }
        return CGSize(width: host.bounds.width - Self.inset * 2, height: host.bounds.height - Self.inset - top(for: .medium))
    }

    /// Search results show on home, under the search bar: back to it, at half height so the pins show.
    func showHome() {
        if nav.topViewController !== home { nav.popToRootViewController(animated: true) }
        setDetent(.medium)
    }

    /// A saved list, on top of home (replacing any place on top of it).
    func showResults() {
        if nav.viewControllers.contains(results) {
            nav.popToViewController(results, animated: true)
        } else if detent == .peek {
            rise { self.nav.setViewControllers([self.home, self.results], animated: false) }
        } else {
            nav.setViewControllers([home, results], animated: nav.topViewController === home)
        }
    }

    func setDetent(_ d: Detent) { move(to: d, velocity: 0) }

    /// Up to full to show results that aren't on the map's visible part. The keyboard, if it's up,
    /// stays up (typing goes on at full).
    func lift() { move(to: .large, velocity: 0) }

    // MARK: Typing

    /// The search field has the keyboard (or is about to): half height is then measured from the
    /// keyboard's top, not the screen's bottom.
    var typing = false
    /// The keyboard's height the last time it was up: known before it comes up again, so the sheet
    /// goes straight to where it will sit.
    private var keyboardHeight: CGFloat {
        get { CGFloat(UserDefaults.standard.double(forKey: "keyboardHeight")).clamped(to: 250...460, or: 346) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "keyboardHeight") }
    }
    /// How much of the sheet shows above the keyboard at half: the search bar and a row and a bit.
    private static let aboveKeyboard: CGFloat = 68

    @objc private func keyboardChanged(_ n: Notification) {
        guard let end = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue,
              let host = map?.view, end.minY < host.bounds.height - 100, end.height > 200 else { return }
        let was = keyboardHeight
        keyboardHeight = end.height
        if typing, detent == .medium, abs(end.height - was) > 1 { move(to: .medium, velocity: 0) }
    }

    /// The keyboard went away with the sheet at half: back to plain half if there are results to
    /// look at, and otherwise up to full (half is only for a search).
    func typingEnded() {
        guard nav.topViewController === home, !home.field.isFirstResponder, detent == .medium else { return }
        move(to: home.hasSearch ? .medium : .large, velocity: 0)
    }
    /// Down to the bar, carrying on at the speed of the swipe that sent it.
    func drop(velocity: CGFloat) { move(to: .peek, velocity: velocity) }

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

    /// Back to the search bar: home screen, collapsed, and any search over (the X on a place opened
    /// from the results closes the search too; Back is the way to the results). The page fades away and home fades in after it
    /// while the sheet drops. (Sliding sideways while dropping was two movements fighting, and a plain
    /// cross-fade showed both screens' text on top of each other.)
    func close(velocity: CGFloat = 0) {
        guard nav.topViewController !== home else { return move(to: .peek, velocity: velocity) }
        fadeThrough {
            // Home goes back in at the sheet's present size, so that it's then carried along as the
            // sheet shrinks into the bar.
            UIView.performWithoutAnimation {
                nav.popToRootViewController(animated: false)
                home.endSearch()
                nav.view.layoutIfNeeded()
            }
            move(to: .peek, velocity: velocity)
        }
    }

    /// One step back, as the back button does.
    func back() {
        nav.popViewController(animated: true)
    }

    /// `finding`: the place is only a name so far (one of Apple's); the page fills in when this ends.
    /// `title`: the name to show it under, if not its own (the one on the map).
    /// `fromMap`: tapped on the map, not picked from a list. Then the page has a back button only
    /// if a search is under it to go back to.
    func openPlace(_ place: Place, finding: Task<Place?, Never>? = nil, title: String? = nil, fromMap: Bool = false) {
        if let page = nav.topViewController as? PlaceViewController {
            // Pin to pin: the page that's open turns into the other place, rather than stacking them.
            page.show(place, finding: finding, title: title)
            if detent == .peek { setDetent(.medium) }
            return
        }
        let vc = page()
        vc.setBack(!fromMap || nav.viewControllers.count > 1 || home.searching)
        vc.load(place, finding: finding, title: title)
        spare = vc
        if detent == .peek { vc.setOpenness(1, side: 0) } else { vc.setOpenness(shownOpenness, side: max(0, shownSide - Self.inset)) }
        if detent == .peek {
            rise { self.nav.pushViewController(vc, animated: false) }
        } else {
            nav.pushViewController(vc, animated: true)
            // Picked from a list at full height: down to half, so the place shows on the map too.
            if detent == .large, !fromMap { setDetent(.medium) }
        }
    }

    /// The place page: one is made ahead of time and then used for every place, each one closed
    /// becoming the next one's. (Building a page takes 15 ms on a phone, and that fell in the frame of
    /// the tap that opens the place, before anything could move.)
    private var spare: PlaceViewController?

    /// A page to open a place in: the kept one, unless it's still on its way off the screen.
    private func page() -> PlaceViewController {
        if let spare, !nav.viewControllers.contains(spare), spare.viewIfLoaded?.superview == nil { return spare }
        return PlaceViewController(sheet: self)
    }

    /// Makes the first page while nothing is going on: built, and laid out at the size it will have.
    /// (Keeping it in the window between places as well was tried: on a phone it opens no sooner.)
    private func prepareSpare() {
        guard spare == nil else { return }
        // Not under a finger or in the middle of a move: it takes a frame or two.
        guard isStill else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.prepareSpare() }
            return
        }
        let vc = PlaceViewController(sheet: self)
        vc.view.frame = CGRect(origin: .zero, size: contentFloor)
        vc.view.layoutIfNeeded()
        spare = vc
    }

    /// Nothing on the screen is moving: no page is sliding in or out, the sheet is at a stop, and the
    /// map is at rest under no finger with no pin changing size.
    var isStill: Bool {
        if nav.transitionCoordinator != nil { return false }
        if mover?.isRunning == true || widener?.isRunning == true { return false }
        return !(map?.isMoving ?? false)
    }

    /// Up from the bar with a new screen in the sheet. The sheet takes its new size first and the
    /// screen goes in after, already laid out at that size: put in while the sheet was still the bar,
    /// it stayed the bar's size until the move was over, and the sheet came up empty. It fades in
    /// rather than sliding in from the side, which fought with the rise.
    private func rise(with change: @escaping () -> Void) {
        fadeThrough {
            move(to: .medium, velocity: 0)
            UIView.performWithoutAnimation {
                change()
                nav.view.layoutIfNeeded()
            }
        }
    }

    /// Changes what's in the sheet without a slide: what was showing fades away, and what `change`
    /// put there fades in after it.
    private func fadeThrough(_ change: () -> Void) {
        // The picture of what was showing is the render server's own (a transition on the layer, from
        // what's on screen to nothing). Asking for one here, as a snapshot view, holds the main thread
        // until the server has answered: 10 ms on a phone, in the frame of the tap.
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.1
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        container.content.layer.add(fade, forKey: "fadeThrough")
        change()
        nav.view.alpha = 0
        UIView.animate(withDuration: 0.16, delay: 0.08, options: [.curveEaseOut, .allowUserInteraction]) { self.nav.view.alpha = 1 }
    }

    /// Going back to a list: the pin lets go as the page starts to leave, not once it has gone.
    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        guard viewController === results || viewController === home else { return }
        if let c = navigationController.transitionCoordinator, c.isInteractive {
            // A swipe back can be let go of half way: then the place is still open.
            c.notifyWhenInteractionChanges { [weak self] context in
                if !context.isCancelled { self?.map?.placeClosed() }
            }
        } else {
            map?.placeClosed()
        }
    }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        if viewController === results || viewController === home { map?.placeClosed() }
        if viewController === home, !home.hasSearch { onReturnHome?() }
    }

    // MARK: Stops

    /// Where the sheet's top edge rests at a stop, in the map's view.
    func restingTop(_ d: Detent) -> CGFloat { top(for: d) }

    private func top(for d: Detent) -> CGFloat {
        guard let host = map?.view else { return 0 }
        let h = host.bounds.height
        switch d {
        case .large: return host.safeAreaInsets.top + Theme.Space.xs
        case .medium:
            let base = (h * 0.58).rounded()
            // While typing, the search bar and a row or two under it stay clear of the keyboard.
            guard typing, nav.topViewController === home else { return base }
            return min(base, h - keyboardHeight - Self.aboveKeyboard)
        case .peek: return h - peekGap - Self.peekHeight
        }
    }

    /// 0 at the collapsed search bar, 1 once the sheet is 80pt taller.
    private var openness: CGFloat {
        max(0, min(1, (top(for: .peek) - topConstraint.constant) / 80))
    }

    /// Everything that follows how open the sheet is: its width and the search bar's insets.
    private func applyOpenness() { setOpenness(openness) }

    /// `side`: the sheet's distance from the screen's sides, if not the one that goes with `p`.
    private func setOpenness(_ p: CGFloat, side given: CGFloat? = nil) {
        shownOpenness = p
        let side = given ?? side(at: p, top: topConstraint.constant)
        shownSide = side
        leading.constant = side
        trailing.constant = -side
        bottom.constant = -gap(p, side: side)
        var pages = nav.viewControllers
        if let spare, !pages.contains(spare) { pages.append(spare) }
        for case let page as SheetPage in pages { page.setOpenness(p, side: max(0, side - Self.inset)) }
    }
    /// The sheet's distance from the screen's sides when it's `p` open with its top at `top`: from
    /// the collapsed bar's to `inset`, and from there to nothing over the last stretch up to the top stop.
    private func side(at p: CGFloat, top: CGFloat) -> CGFloat {
        let full = max(0, min(1, (self.top(for: .large) + Self.spread - top) / Self.spread))
        return (collapsedSide + (Self.inset - collapsedSide) * p) * (1 - full)
    }
    private var shownOpenness: CGFloat = 0
    private var shownSide: CGFloat = 0

    /// Moves to a stop. `velocity`: how fast the sheet is already going (points a second, downward
    /// positive), from the finger that let go of it.
    private func move(to d: Detent, velocity: CGFloat) {
        guard let host = map?.view else { return }
        detent = d
        // Typing goes on at half and at full; the bar has no keyboard.
        if d == .peek || !typing { nav.view.endEditing(true) }
        // Anything still moving stops where it is on screen, and this move carries its speed on.
        let carried = halt()
        let speed = velocity != 0 ? velocity : carried
        let from = topConstraint.constant, target = top(for: d)
        // Going down, what's inside keeps its height until the sheet has got there.
        let inside = container.content.bounds.height
        container.heldHeight = inside > max(host.bounds.height - Self.inset - target, contentFloor.height) + 0.5 ? inside : 0
        var m = Motion(began: CACurrentMediaTime(), fromTop: from, toTop: target, fromOpen: shownOpenness, toOpen: shownOpenness,
                       fromSide: shownSide, toSide: shownSide)

        // The width (and the search bar's insets that go with it) moves on its own, quicker than the
        // height: opening, the bar is full width almost at once and then rises; closing, the sheet
        // comes down first and narrows into the bar at the end. (Tied to the rise, it was a thin
        // column half way up.)
        let p = max(0, min(1, (top(for: .peek) - target) / 80))
        let toSide = side(at: p, top: target)
        if p != shownOpenness || abs(toSide - shownSide) > 0.5 {
            let opening = p > shownOpenness || (p == shownOpenness && toSide < shownSide)
            m.toOpen = p
            m.toSide = toSide
            m.widenDelay = opening ? 0 : 0.1
            m.widenTime = opening ? 0.16 : 0.22
            m.curve = opening ? (0, 0, 0.58, 1) : (0.42, 0, 0.58, 1)
            let a = UIViewPropertyAnimator(duration: m.widenTime, controlPoint1: CGPoint(x: m.curve.0, y: m.curve.1),
                                           controlPoint2: CGPoint(x: m.curve.2, y: m.curve.3))
            a.addAnimations {
                self.setOpenness(p, side: toSide)
                host.layoutIfNeeded()
            }
            a.startAnimation(afterDelay: m.widenDelay)
            widener = a
        }

        topConstraint.constant = target
        map?.sheetTopChanged(target, animated: true)
        // A spring given by its physics (not by a duration), so the shadow can be told where the sheet
        // will be at every moment. Settling into the bar: no overshoot, which would squash the pill.
        (m.stiffness, m.damping) = d == .peek ? (483.3, 43.97) : (414.5, 35.83)
        m.kick = abs(target - from) > 1 ? Double(speed / (target - from)) : 0
        let spring = UISpringTimingParameters(mass: 1, stiffness: m.stiffness, damping: m.damping,
                                              initialVelocity: CGVector(dx: m.kick, dy: m.kick))
        let anim = UIViewPropertyAnimator(duration: 0, timingParameters: spring)
        anim.addAnimations { host.layoutIfNeeded() }
        anim.addCompletion { [weak self, weak anim] _ in
            guard let self, self.mover === anim, self.container.heldHeight > 0 else { return }
            self.container.heldHeight = 0
            self.container.setNeedsLayout()
            UIView.performWithoutAnimation { host.layoutIfNeeded() }
        }
        anim.startAnimation()
        mover = anim
        motion = m

        // The shadow's outline, moment by moment (see SheetView.animateShadow).
        let width = host.bounds.width
        let time = max(0.6, m.widenDelay + m.widenTime + 0.05), step = 1.0 / 120
        container.animateShadow((0...Int(time / step)).map { i in
            let t = Double(i) * step
            let f = m.widened(after: t)
            let side = m.fromSide + (m.toSide - m.fromSide) * f
            let bottom = host.bounds.height - self.gap(m.fromOpen + (m.toOpen - m.fromOpen) * f, side: side)
            return CGSize(width: width - side * 2, height: max(0, bottom - m.top(after: t)))
        }, over: time)
        debugMark("sheet → \(d)")
    }

    /// The sheet's move to a stop, while it runs: its rise or fall, and its width.
    private var mover: UIViewPropertyAnimator?
    private var widener: UIViewPropertyAnimator?
    private var motion: Motion?

    /// Stops a move in mid-air, leaving the sheet exactly where it is on screen. Returns how fast it
    /// was going (points a second, downward positive).
    @discardableResult
    private func halt() -> CGFloat {
        let moving = [mover, widener].compactMap { $0 }.filter { $0.state == .active }
        mover = nil
        widener = nil
        guard let host = map?.view, !moving.isEmpty else { return 0 }
        let speed = motion?.speed(at: CACurrentMediaTime()) ?? 0
        let shown = container.layer.presentation()?.frame ?? container.frame
        moving.forEach { $0.stopAnimation(true) }
        container.stopShadow()
        // Whatever the animations left behind, the layout is set to what was on screen.
        topConstraint.constant = shown.minY
        // How open it looked: from the gap under it, which follows the width.
        let room = peekGap - Self.inset
        let p = room > 0 ? max(0, min(1, (peekGap - (host.bounds.height - shown.maxY)) / room)) : openness
        setOpenness(p, side: shown.minX)
        container.heldHeight = 0
        container.setNeedsLayout()
        host.layoutIfNeeded()
        return speed
    }

    /// Where a move puts the sheet at each moment, worked out from the same curves the animations use.
    private struct Motion {
        var began: CFTimeInterval
        var fromTop: CGFloat, toTop: CGFloat
        var fromOpen: CGFloat, toOpen: CGFloat
        var fromSide: CGFloat, toSide: CGFloat
        var widenDelay = 0.0, widenTime = 0.0
        var curve = (0.0, 0.0, 1.0, 1.0)
        var stiffness = 400.0, damping = 40.0
        /// Speed at the start, as a share of the whole distance per second (toward the stop: positive).
        var kick = 0.0

        /// How far along the spring is (0 at the start, 1 at rest) and how fast, `t` seconds in.
        private func spring(_ t: Double) -> (at: Double, speed: Double) {
            guard t > 0 else { return (0, kick) }
            let w = stiffness.squareRoot(), z = damping / (2 * w)
            if z < 0.999 {
                let wd = w * (1 - z * z).squareRoot(), b = (z * w - kick) / wd
                let e = exp(-z * w * t), c = cos(wd * t), s = sin(wd * t)
                return (1 - e * (c + b * s), e * (z * w * (c + b * s) + wd * s - b * wd * c))
            }
            let e = exp(-w * t)
            return (1 - e * (1 + (w - kick) * t), e * (kick + w * (w - kick) * t))
        }

        func top(after t: Double) -> CGFloat { fromTop + (toTop - fromTop) * CGFloat(spring(t).at) }
        func speed(at time: CFTimeInterval) -> CGFloat { (toTop - fromTop) * CGFloat(spring(time - began).speed) }

        /// How far the change of width has got (0 … 1).
        func widened(after t: Double) -> CGFloat {
            guard widenTime > 0 else { return 1 }
            let x = max(0, min(1, (t - widenDelay) / widenTime))
            // The curve's time for this x (Newton's method on the cubic), then its y.
            func bez(_ u: Double, _ a: Double, _ b: Double) -> Double { 3 * (1 - u) * (1 - u) * u * a + 3 * (1 - u) * u * u * b + u * u * u }
            var u = x
            for _ in 0..<8 {
                let d = 3 * (1 - u) * (1 - u) * curve.0 + 6 * (1 - u) * u * (curve.2 - curve.0) + 3 * u * u * (1 - curve.2)
                guard abs(d) > 1e-6 else { break }
                u = max(0, min(1, u - (bez(u, curve.0, curve.2) - x) / d))
            }
            return CGFloat(bez(u, curve.1, curve.3))
        }
    }

    // MARK: Dragging

    private weak var scroll: UIScrollView?
    private var lastY: CGFloat = 0
    private var movedSheet = false
    /// The drag is moving the sheet right now (rather than scrolling the list in it).
    private var sheetLed = false
    /// While a drag moves the sheet, the list under the finger is held at its top. Its own pan is
    /// live too, and would scroll it by each move's worth before it was put back: the rows slipped
    /// under the bar as the sheet came up.
    private var held = false
    private var holder: NSKeyValueObservation?
    private var holding = false

    private func hold(_ s: UIScrollView?) {
        holder = s?.observe(\.contentOffset) { [weak self] s, _ in
            MainActor.assumeIsolated {
                guard let self, self.held, !self.holding else { return }
                // (To within a pixel, and never from inside itself: a list rounds where it's put to
                // whole pixels, and with a top that wasn't one this put it back for ever.)
                let top = -s.adjustedContentInset.top
                if abs(s.contentOffset.y - top) > 0.5 {
                    self.holding = true
                    s.contentOffset.y = top
                    self.holding = false
                }
            }
        }
    }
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
        if g is UITapGestureRecognizer { return detent == .peek && nav.topViewController !== home && !(mover?.isRunning ?? false) }
        // Leave sideways swipes to the photo strip, row actions and the back gesture.
        guard let pan = g as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: container)
        return abs(v.y) > abs(v.x)
    }

    /// A finger is moving the sheet.
    private(set) var touched = false
    /// Home (the search and its results) is what's showing, not a place or a list on top of it.
    var showingHome: Bool { nav.topViewController === home }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        touched = g.state == .began || g.state == .changed
        guard let host = map?.view else { return }
        let y = g.translation(in: host).y
        switch g.state {
        case .began:
            // Caught mid-move: it stops where it is and follows the finger from there.
            halt()
            scroll = mainScroll()
            if let s = scroll, let sv = s.superview, !s.frame.contains(g.location(in: sv)) { scroll = nil }
            lastY = y
            movedSheet = false
            sheetLed = false
            hold(scroll)
            // Below its top stop any drag moves the sheet; at the top stop, a pull down on a list
            // that's at its start does.
            let atListTop = scroll.map { $0.contentOffset.y <= -$0.adjustedContentInset.top + 0.5 } ?? true
            held = scroll != nil && (topConstraint.constant > top(for: .large) + 0.5 || (atListTop && g.velocity(in: host).y > 0))
        case .changed:
            let delta = y - lastY
            lastY = y
            let large = top(for: .large)
            let atListTop = scroll.map { $0.contentOffset.y <= -$0.adjustedContentInset.top + 0.5 } ?? true
            let current = topConstraint.constant
            guard current > large + 0.5 || (delta > 0 && atListTop) else {
                // At the top stop and not coming down: the rest of the drag is the list's.
                sheetLed = false
                held = false
                return
            }
            movedSheet = true
            sheetLed = true
            held = scroll != nil
            var next = current + delta
            // Past the top stop: with a list under the finger the sheet stops dead and the list takes
            // over; otherwise it gives a little.
            if next < large { next = scroll == nil ? large - (large - next) * 0.3 : large }
            // Never below the collapsed bar: dragging further would squash the pill.
            topConstraint.constant = min(max(next, large - 24), top(for: .peek))
            applyOpenness()
            host.layoutIfNeeded()
            map?.sheetTopChanged(topConstraint.constant, animated: false)
            if let s = scroll { s.contentOffset.y = -s.adjustedContentInset.top }
        case .ended, .cancelled:
            let wasHeld = held, s = scroll
            defer {
                if wasHeld, let s {
                    // The flick went into the sheet, so the list doesn't coast on it as well. Its own
                    // pan may only now be starting that: it's stopped once it has.
                    DispatchQueue.main.async { [weak self] in
                        s.setContentOffset(CGPoint(x: 0, y: -s.adjustedContentInset.top), animated: false)
                        self?.held = false
                        self?.holder = nil
                    }
                } else {
                    held = false
                    holder = nil
                }
            }
            guard movedSheet else { return }
            // Let go while the list was the one moving: the sheet stays at the stop it's at.
            let v = sheetLed ? g.velocity(in: host).y : 0
            let projected = topConstraint.constant + v * 0.18
            // On the search screen with nothing searched, or while typing, there's no half way:
            // up is full (and typing), down is the bar (and the search closed).
            let entering = nav.topViewController === home && home.entering
            var target = Detent.allCases.min { abs(top(for: $0) - projected) < abs(top(for: $1) - projected) } ?? .medium
            if entering {
                // A quarter of the way is enough to go on to the next stop: a swipe, not a haul.
                // Down from full is all the way to the bar (the search closes); half is where a tap
                // on the bar puts it, with the keyboard.
                let full = top(for: .large), bar = top(for: .peek), half = top(for: .medium)
                switch detent {
                case .large: target = projected - full > (bar - full) * 0.2 ? .peek : .large
                case .medium: target = half - projected > (half - full) * 0.25 ? .large : projected - half > (bar - half) * 0.25 ? .peek : .medium
                case .peek: target = bar - projected < (bar - half) * 0.25 ? .peek : abs(projected - full) < abs(projected - half) ? .large : .medium
                }
            }
            if entering, target == .peek, home.hasSearch || home.field.isFirstResponder {
                home.closeSearch(velocity: v)
                return
            }
            // Down to the bar keeps what's showing: the search stays in the bar, a page shows its header.
            if entering, target != .peek { typing = true }
            move(to: target, velocity: v)
            if entering, target != .peek, !home.field.isFirstResponder { home.focus() }
        default: break
        }
    }
}

// MARK: - Sheet view

/// Frosted panel, 8pt from the screen's edges: 26pt top corners, and bottom corners concentric with the
/// screen's (its radius minus the 8pt gap: 62 − 8 = 54pt on iPhone 17 Pro). Same hairline and shadow as
/// the frosted bar capsules.
///
/// The shape is two nested clips, one rounding the bottom corners and one the top, each with a plain
/// corner radius. Corner radii belong to the layers, so the shape follows the sheet through an animation
/// frame by frame. (A mask path doesn't: it jumped to the final shape at the start, and the sheet
/// opened and closed as a hard-edged rectangle.)
final class SheetView: UIView {
    let content = UIView()
    /// What's inside keeps one size however the sheet is cut: this wide (the open sheet's width) and
    /// at least this tall (its height at the middle stop). The sheet is a window onto it. Collapsed, it
    /// shows the search bar at the top of it; opening and closing move the window, and nothing inside
    /// is laid out again. (Sized to the sheet, the whole list was laid out twice in every move, once
    /// for the new width and once for the new height: 25 ms on a phone, in the frame of the tap.)
    var contentFloor: () -> CGSize = { .zero }
    /// While a move takes the sheet down, what's inside keeps the height it had and the window closes
    /// over it. (Cut to the new height at the start, the rows still in view below it were gone at once.)
    var heldHeight: CGFloat = 0
    private let frost = Chrome.blur()
    private let lower = UIView()
    private let upper = UIView()
    private let edgeTop = EdgeHalf(top: true)
    private let edgeBottom = EdgeHalf(top: false)
    private let grabber = UIView()

    init() {
        super.init(frame: .zero)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: 4)

        addSubview(lower)
        lower.addSubview(upper)
        lower.clipsToBounds = true
        lower.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        upper.clipsToBounds = true
        upper.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        for v in [frost, content, edgeTop, edgeBottom, grabber] as [UIView] { upper.addSubview(v) }

        grabber.backgroundColor = Theme.Color.textTertiary.withAlphaComponent(0.6)
        grabber.layer.cornerRadius = 2.5
        grabber.isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: SheetView, _) in self.updateEdge() }
        updateEdge()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateEdge() {
        let c = Chrome.border.resolvedColor(with: traitCollection).cgColor
        edgeTop.line.layer.borderColor = c
        edgeBottom.line.layer.borderColor = c
    }

    /// Everything here is set by frame, so a layout pass inside an animation animates all of it together.
    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        let (top, bottom, open) = Self.radii(b.size)

        lower.frame = b
        lower.layer.cornerRadius = bottom
        upper.frame = b
        upper.layer.cornerRadius = top
        frost.frame = b
        // Centered: while the sheet is narrower than at its middle stop (the collapsed bar), what's
        // inside keeps that stop's width and stays where it is on the screen. Wider than that (the
        // last stretch up to the top, where the sheet spreads to the screen's edges) it widens with
        // the sheet, so its margins from the sheet's sides are the same at every stop.
        let floor = contentFloor()
        let width = max(floor.width, b.width)
        content.frame = CGRect(x: (b.width - width) / 2, y: 0, width: width, height: max(b.height, floor.height, heldHeight))
        grabber.frame = CGRect(x: (b.width - 36) / 2, y: 5, width: 36, height: 5)
        grabber.alpha = open

        // The hairline, in two halves that meet in the middle: each follows its own corner radius.
        let scale = max(traitCollection.displayScale, 1)
        let half = (b.height / 2 * scale).rounded() / scale
        edgeTop.frame = CGRect(x: 0, y: 0, width: b.width, height: half)
        edgeTop.line.frame = b
        edgeTop.line.layer.cornerRadius = top
        edgeBottom.frame = CGRect(x: 0, y: half, width: b.width, height: b.height - half)
        edgeBottom.line.frame = CGRect(x: 0, y: -half, width: b.width, height: b.height)
        edgeBottom.line.layer.cornerRadius = bottom

        layer.shadowPath = Self.path(in: b, top: top, bottom: bottom)
    }

    /// The shadow's outline is a path, and a path doesn't follow the view through an animation: it
    /// jumps to the end. So the sheet's moves hand over the sizes the sheet will pass through, evenly
    /// spaced over `time`, and the shadow is walked through them alongside.
    func animateShadow(_ sizes: [CGSize], over time: CFTimeInterval) {
        guard sizes.count > 1 else { return stopShadow() }
        let walk = CAKeyframeAnimation(keyPath: "shadowPath")
        walk.values = sizes.map { size in
            let r = Self.radii(size)
            return Self.path(in: CGRect(origin: .zero, size: size), top: r.top, bottom: r.bottom)
        }
        walk.duration = time
        walk.calculationMode = .linear
        layer.add(walk, forKey: "shadowPath")
    }

    func stopShadow() { layer.removeAnimation(forKey: "shadowPath") }

    /// The corner radii for a size, and how open the sheet is at it (0 the bar … 1).
    /// The top corners stay concentric with the search bar and X: the bar's radius plus the gap around
    /// it, which follows the sheet as it opens (7pt collapsed, a capsule; 16pt open, 40pt corners).
    /// The grabber fades in over the same first 80pt.
    private static func radii(_ size: CGSize) -> (top: CGFloat, bottom: CGFloat, open: CGFloat) {
        let open = max(0, min(1, (size.height - SheetController.peekHeight) / 80))
        let gap = HomeViewController.collapsedPad + (HomeViewController.openPad - HomeViewController.collapsedPad) * open
        // Radii never exceed what the shape can hold, so the pill stays a pill at any size.
        let most = max(0, min(size.height, size.width) / 2)
        // The bottom corners stay concentric with the screen's as the sheet spreads to its edges.
        let side = max(0, min(SheetController.inset, (UIScreen.main.bounds.width - size.width) / 2))
        return (min(HomeViewController.fieldHeight / 2 + gap, most),
                min(max(Theme.Radius.xl, Chrome.displayCornerRadius - side), most), open)
    }

    /// Rounded rect with one radius on top and another at the bottom. Always the same elements in the
    /// same order (four curves and four lines), so two of these can be animated from one to the other.
    static func path(in r: CGRect, top t: CGFloat, bottom b: CGFloat) -> CGPath {
        let k: CGFloat = 0.5523   // a quarter circle as one curve
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX, y: r.minY + t))
        p.addCurve(to: CGPoint(x: r.minX + t, y: r.minY), control1: CGPoint(x: r.minX, y: r.minY + t - t * k), control2: CGPoint(x: r.minX + t - t * k, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + t), control1: CGPoint(x: r.maxX - t + t * k, y: r.minY), control2: CGPoint(x: r.maxX, y: r.minY + t - t * k))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - b))
        p.addCurve(to: CGPoint(x: r.maxX - b, y: r.maxY), control1: CGPoint(x: r.maxX, y: r.maxY - b + b * k), control2: CGPoint(x: r.maxX - b + b * k, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + b, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.minX, y: r.maxY - b), control1: CGPoint(x: r.minX + b - b * k, y: r.maxY), control2: CGPoint(x: r.minX, y: r.maxY - b + b * k))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + t))
        p.closeSubpath()
        return p
    }

    /// Half of the sheet's hairline: a full-size bordered outline with its own corner radius, of which
    /// only the top or bottom half shows.
    private final class EdgeHalf: UIView {
        let line = UIView()

        init(top: Bool) {
            super.init(frame: .zero)
            clipsToBounds = true
            isUserInteractionEnabled = false
            line.isUserInteractionEnabled = false
            line.layer.borderWidth = 1 / UIScreen.main.scale
            line.layer.maskedCorners = top ? [.layerMinXMinYCorner, .layerMaxXMinYCorner] : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            addSubview(line)
        }

        required init?(coder: NSCoder) { fatalError() }
    }
}

private extension CGFloat {
    /// Itself if it's within the range, and otherwise the fallback (a value never stored, say).
    func clamped(to r: ClosedRange<CGFloat>, or fallback: CGFloat) -> CGFloat { r.contains(self) ? self : fallback }
}
