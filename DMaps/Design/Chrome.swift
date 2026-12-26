import UIKit

/// App chrome without Liquid Glass: frosted blur (UIVisualEffectView) with a hairline border, the same
/// 44pt geometry the system bars used, and plain ease-in-out fades for every transition.
enum Chrome {
    /// Very light edge: white in dark mode, a whisper of black in light mode (white would vanish there).
    static let border = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : UIColor(white: 0, alpha: 0.08) }
    static let fade: TimeInterval = 0.15
    /// Room the top bar takes below the status bar (44pt bar + margins).
    static let barInset: CGFloat = 52

    /// The screen's own corner radius (55pt on iPhone 16 Pro and 17 Pro). Not public API, so it falls
    /// back to 0 if Apple renames it.
    static var displayCornerRadius: CGFloat {
        (UIScreen.main.value(forKey: ["_display", "CornerRadius"].joined()) as? CGFloat) ?? 0
    }

    /// Dark mode only: darkens the frost so controls stand off the map. Clear in light mode.
    static let darkTint = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0, alpha: 0.4) : .clear }

    /// The thinnest system material (the least blur iOS offers publicly), plus the dark-mode tint.
    static func blur() -> UIVisualEffectView {
        let v = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        let tint = UIView()
        tint.backgroundColor = darkTint
        tint.isUserInteractionEnabled = false
        v.contentView.addSubview(tint)
        tint.pinEdges(to: v.contentView)
        return v
    }

    static func ease(_ animations: @escaping () -> Void, completion: (() -> Void)? = nil) {
        UIView.animate(withDuration: fade, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
                       animations: animations) { _ in completion?() }
    }
}

// MARK: - Capsule

/// A frosted capsule hosting icon buttons (one button makes a circle).
final class ChromeCapsule: UIView {
    let stack = UIStackView()
    private let effectView = Chrome.blur()
    /// Brightens the capsule while pressed.
    private let highlight = UIView()
    /// Buttons stacked top to bottom (the map's control pill) instead of side by side.
    let vertical: Bool
    // The two ends of the stack along its axis: they get a little padding once there are several buttons.
    private lazy var stackLeading = vertical ? stack.topAnchor.constraint(equalTo: effectView.contentView.topAnchor)
        : stack.leadingAnchor.constraint(equalTo: effectView.contentView.leadingAnchor)
    private lazy var stackTrailing = vertical ? stack.bottomAnchor.constraint(equalTo: effectView.contentView.bottomAnchor)
        : stack.trailingAnchor.constraint(equalTo: effectView.contentView.trailingAnchor)

    init(vertical: Bool = false) {
        self.vertical = vertical
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityIdentifier = bottomActionID
        effectView.translatesAutoresizingMaskIntoConstraints = false
        effectView.clipsToBounds = true
        effectView.layer.cornerCurve = .continuous
        effectView.layer.borderWidth = 1 / UIScreen.main.scale
        addSubview(effectView)
        stack.axis = vertical ? .vertical : .horizontal
        stack.alignment = .center
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        highlight.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.1) : UIColor(white: 1, alpha: 0.5) }
        highlight.alpha = 0
        highlight.isUserInteractionEnabled = false
        effectView.contentView.addSubview(highlight)
        highlight.pinEdges(to: effectView.contentView)
        effectView.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stackLeading,
            stackTrailing,
        ])
        NSLayoutConstraint.activate(vertical ? [
            stack.leadingAnchor.constraint(equalTo: effectView.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effectView.contentView.trailingAnchor),
            widthAnchor.constraint(equalToConstant: Theme.Size.control),
            heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Size.control),
        ] : [
            stack.topAnchor.constraint(equalTo: effectView.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effectView.contentView.bottomAnchor),
            heightAnchor.constraint(equalToConstant: Theme.Size.control),
            widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.Size.control),
        ])
        updateBorder()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: ChromeCapsule, _) in self.updateBorder() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateBorder() {
        effectView.layer.borderColor = Chrome.border.resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        effectView.layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    @discardableResult
    func addButton(symbol: String, label: String, menu: (() -> [MenuSection])? = nil, action: (() -> Void)? = nil) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = Theme.symbol(symbol, size: 16, weight: .medium)
        config.baseForegroundColor = Theme.Color.textPrimary
        config.contentInsets = .zero
        let button = UIButton(configuration: config)
        button.accessibilityLabel = label
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Theme.Size.control),
            button.heightAnchor.constraint(equalToConstant: Theme.Size.control),
        ])
        button.addAction(UIAction { [weak button] _ in
            Haptics.tap()
            if let menu, let button { ChromeMenu.present(menu(), from: button, rebuild: menu) } else { action?() }
        }, for: .touchUpInside)
        // Leaving the button counts as letting go (and coming back presses again).
        button.addTarget(self, action: #selector(pressDown(_:event:)), for: [.touchDown, .touchDragEnter])
        button.addTarget(self, action: #selector(pressUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        stack.addArrangedSubview(button)
        // A little breathing room at the ends once a capsule holds several buttons.
        let multi = stack.arrangedSubviews.count > 1
        stackLeading.constant = multi ? 2 : 0
        stackTrailing.constant = multi ? -2 : 0
        return button
    }

    // MARK: Press feedback

    /// Touch down: the capsule scales down slightly (less when it holds several buttons). 0.1s in and
    /// out. (A capsule of several used to tilt in 3D toward the touch: the frost behind it can't be
    /// drawn tilted, and broke up into triangles for a frame or two.)
    @objc private func pressDown(_ sender: UIButton, event: UIEvent?) {
        let s: CGFloat = stack.arrangedSubviews.count > 1 ? 0.96 : 0.92
        animatePress(to: CATransform3DMakeScale(s, s, 1), pressed: true)
    }

    @objc private func pressUp() {
        animatePress(to: CATransform3DIdentity, pressed: false)
    }

    private func animatePress(to t: CATransform3D, pressed: Bool) {
        UIView.animate(withDuration: 0.1, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.layer.transform = t
            self.highlight.alpha = pressed ? 1 : 0
        }
    }
}

// MARK: - Top bar

/// Replaces UINavigationBar: a left group, a centered title (or a custom center view like the search
/// field), and a right group. Lives in the screen's own view, so it moves with push/pop transitions.
final class TopBar: UIView {
    enum Item {
        case button(String, String, () -> Void)                 // symbol, label, action
        case menu(String, String, () -> [MenuSection])          // symbol, label, sections (built on tap)
        case send(() -> Void)                                   // the filled accent circle
        case gap                                                // ends the current capsule: next buttons get their own
    }

    let titleLabel = UILabel.make(Theme.Font.bodyStrong, Theme.Color.textPrimary)
    private let left = UIView()
    private let right = UIView()
    private var centerContent: UIView?
    private var centerLeading: NSLayoutConstraint?
    private lazy var leftLeading = left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.gutter)
    private lazy var rightTrailing = right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.gutter)
    /// How far the groups sit in from the bar's ends.
    var gutter: CGFloat = Theme.Space.gutter {
        didSet { leftLeading.constant = gutter; rightTrailing.constant = -gutter }
    }

    /// Title constraints only apply while there is a title, so an empty one never limits the groups.
    private var titleConstraints: [NSLayoutConstraint] = []
    /// The title's width, said outright: all the room between the two groups, the same on both
    /// sides of the middle. Left to work it out from its text, a two-line label went by the width
    /// it was last laid out at, and a page laid out while the sheet was still the small search bar
    /// kept its name squeezed into a few letters a line once the sheet was wide.
    private lazy var titleWidth: NSLayoutConstraint = {
        let c = titleLabel.widthAnchor.constraint(equalToConstant: 0)
        c.priority = UILayoutPriority(999)
        return c
    }()

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = max(left.frame.maxX, bounds.width - right.frame.minX) + Theme.Space.s
        let room = max(0, bounds.width - 2 * side)
        if abs(titleWidth.constant - room) > 0.5 {
            titleWidth.constant = room
            titleLabel.preferredMaxLayoutWidth = room
            super.layoutSubviews()
        }
    }

    var title: String? {
        get { titleLabel.text }
        set {
            titleLabel.text = newValue
            let show = !(newValue ?? "").isEmpty && centerContent == nil
            titleLabel.isHidden = !show
            if show { NSLayoutConstraint.activate(titleConstraints) } else { NSLayoutConstraint.deactivate(titleConstraints) }
        }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        titleLabel.textAlignment = .center
        for v in [left, right, titleLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Theme.Size.control),
            leftLeading,
            left.topAnchor.constraint(equalTo: topAnchor),
            left.bottomAnchor.constraint(equalTo: bottomAnchor),
            rightTrailing,
            right.topAnchor.constraint(equalTo: topAnchor),
            right.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        titleConstraints = [
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: Theme.Space.s),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -Theme.Space.s),
            titleWidth,
        ]
        // Groups hug their buttons (an empty group collapses to nothing).
        for g in [left, right] {
            let w = g.widthAnchor.constraint(equalToConstant: 0)
            w.priority = .defaultLow
            w.isActive = true
        }
        title = nil
        // Above the empty groups' zero width (which is at .defaultLow): at the same priority the
        // layout could as well widen an empty group as give the title its room, and at times it did,
        // squeezing a name into a few letters a line.
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    #if DEBUG
    /// Presses the bar button with this accessibility label (design-review automation).
    func debugTap(_ label: String) {
        func find(_ v: UIView) -> UIButton? {
            if let b = v as? UIButton, b.accessibilityLabel == label { return b }
            return v.subviews.lazy.compactMap(find).first
        }
        // Go through hit-testing like a real finger, so a covered button isn't "tapped".
        guard let b = find(self), let window else { return }
        let point = b.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), to: window)
        let hit = window.hitTest(point, with: nil)
        print("[tap] \(label): hit \(hit.map { String(describing: type(of: $0)) } ?? "nil"), reaches button: \(hit?.isDescendant(of: b) ?? false)")
        if hit?.isDescendant(of: b) == true { b.sendActions(for: .touchUpInside) }
    }
    #endif

    /// A view that fills the space between the groups (e.g. the search field); hides the title.
    func setCenter(_ view: UIView) {
        centerContent?.removeFromSuperview()
        centerContent = view
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        let leading = view.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: left.subviews.isEmpty ? 0 : Theme.Space.s)
        centerLeading = leading
        NSLayoutConstraint.activate([
            leading,
            view.trailingAnchor.constraint(equalTo: right.leadingAnchor, constant: -Theme.Space.s),
            view.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        title = nil
    }

    /// Removes the center view (restoring the title).
    func clearCenter() {
        centerContent?.removeFromSuperview()
        centerContent = nil
        let t = titleLabel.text
        title = t
    }

    func set(left l: [Item], right r: [Item], animated: Bool = false) {
        let apply = {
            self.fill(self.left, with: l)
            self.fill(self.right, with: r)
            // Same margin on both sides when nothing sits left of the center view.
            self.centerLeading?.constant = l.isEmpty ? 0 : Theme.Space.s
        }
        animated ? transition(apply) : apply()
    }

    private var transitioning = false

    /// Scrolled out of the way: 50pt up and faded over 0.15s (see `HeaderAutoHide`).
    private(set) var isRetracted = false

    /// The blur/backdrop behind the bar, moved along with it when it retracts.
    weak var backdrop: UIView?

    func setRetracted(_ retracted: Bool, animated: Bool) {
        guard retracted != isRetracted else { return }
        isRetracted = retracted
        let apply = {
            self.alpha = retracted ? 0 : 1
            self.transform = retracted ? CGAffineTransform(translationX: 0, y: -50) : .identity
            // The blur behind it moves up the same distance (staying visible, just higher).
            self.backdrop?.transform = self.transform
        }
        guard animated else { return apply() }
        UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction], animations: apply)
    }

    /// Swaps the bar's contents in two quick overlapping steps: every old element (each capsule, the
    /// title, the center view) scales down and fades out, then the new ones scale up into place.
    /// Wrap several changes (title, center, groups) in one call so they move together.
    func transition(_ changes: () -> Void) {
        guard window != nil, !transitioning else { return changes() }
        if isRetracted {
            // Scrolled away: nothing to scale out, so the new controls just scale in (no slide down).
            setRetracted(false, animated: false)
            transitioning = true
            changes()
            transitioning = false
            layoutIfNeeded()
            return Self.swap(out: [], in: elements())
        }
        layoutIfNeeded()
        // The outgoing buttons themselves (not snapshots, which flatten the frosted blur) are lifted
        // out of their rows and animated away; the title and center view, which may be reused, are
        // snapshotted.
        let reused: [UIView] = [centerContent, titleLabel].compactMap { $0 }
        let outgoing = elements().compactMap { v -> UIView? in
            let frame = v.convert(v.bounds, to: self)
            let out: UIView
            if reused.contains(v) {
                guard let s = v.snapshotView(afterScreenUpdates: false) else { return nil }
                out = s
            } else {
                v.removeFromSuperview()
                v.translatesAutoresizingMaskIntoConstraints = true
                out = v
            }
            out.frame = frame
            out.isUserInteractionEnabled = false
            addSubview(out)
            return out
        }
        transitioning = true
        changes()
        transitioning = false
        layoutIfNeeded()
        let news = elements()
        Self.swap(out: outgoing, in: news) { outgoing.forEach { $0.removeFromSuperview() } }
    }

    /// The shared motion: `outs` scale down and fade, then `ins` scale up into place, overlapping.
    static func swap(out outs: [UIView], in ins: [UIView], completion: (() -> Void)? = nil) {
        let small = CGAffineTransform(scaleX: 0.9, y: 0.9)
        ins.forEach { $0.alpha = 0; $0.transform = small }
        UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseInOut, .allowUserInteraction], animations: {
            outs.forEach { $0.alpha = 0; $0.transform = small }
        }, completion: { _ in completion?() })
        UIView.animate(withDuration: 0.15, delay: 0.05, options: [.curveEaseInOut, .allowUserInteraction], animations: {
            ins.forEach { $0.alpha = 1; $0.transform = .identity }
        })
    }

    /// Keeps the header still across a push or pop: both bars are lifted out of their sliding screens
    /// into `host`, the outgoing controls scale out and the incoming ones scale in, and each bar goes
    /// back to its screen when the transition ends (or the swipe-back is cancelled).
    /// If the outgoing header was scrolled away, only the incoming controls scale in; a header being
    /// returned to is always shown.
    static func handoff(from old: TopBar, to new: TopBar, in host: UIView, coordinator: UIViewControllerTransitionCoordinator) {
        guard let oldScreen = old.superview, let newScreen = new.superview else { return }
        new.setRetracted(false, animated: false)
        let oldRetracted = old.isRetracted
        // Where the bar sits at rest (the retract transform doesn't count).
        let frame = oldScreen.convert(CGRect(x: old.center.x - old.bounds.midX, y: old.center.y - old.bounds.midY,
                                             width: old.bounds.width, height: old.bounds.height), to: host)
        let lifted = oldRetracted ? [new] : [old, new]
        for bar in lifted {
            bar.removeFromSuperview()
            bar.translatesAutoresizingMaskIntoConstraints = true
            bar.frame = frame
            host.addSubview(bar)
            bar.layoutIfNeeded()
        }
        let outs = oldRetracted ? [] : old.elements(), ins = new.elements()
        swap(out: outs, in: ins)
        coordinator.animate(alongsideTransition: nil) { ctx in
            (outs + ins).forEach { $0.layer.removeAllAnimations(); $0.alpha = 1; $0.transform = .identity }
            for (bar, screen) in [(old, oldScreen), (new, newScreen)] where lifted.contains(bar) {
                bar.layer.removeAllAnimations()
                bar.removeFromSuperview()
                (screen.next as? UIViewController)?.pinTopBar(bar)
            }
            // Swipe-back abandoned: bring the controls that stayed back the same way.
            if ctx.isCancelled && !oldRetracted { swap(out: [], in: outs) }
        }
    }

    /// The individually animated pieces: each capsule or button in the groups, plus title and center view.
    func elements() -> [UIView] {
        let groups = [left, right].flatMap { host in
            host.subviews.flatMap { ($0 as? UIStackView)?.arrangedSubviews ?? [$0] }
        }
        let extras = [centerContent, titleLabel.isHidden ? nil : titleLabel].compactMap { $0 }
        return (groups + extras).filter { !$0.isHidden && $0.window != nil }
    }

    private func fill(_ host: UIView, with items: [Item]) {
        host.subviews.forEach { $0.removeFromSuperview() }
        let row = UIStackView()
        row.spacing = Theme.Space.s
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(row)
        row.pinEdges(to: host)
        // Consecutive buttons share one capsule; the send circle stands alone.
        var capsule: ChromeCapsule?
        for item in items {
            switch item {
            case .gap:
                capsule = nil
            case .send(let action):
                capsule = nil
                let send = FloatingActionButton(symbol: "arrow.up")
                send.accessibilityLabel = "Send"
                send.layer.shadowOpacity = 0
                send.addAction(UIAction { _ in action() }, for: .touchUpInside)
                row.addArrangedSubview(send)
            case .button(let symbol, let label, let action):
                if capsule == nil { capsule = ChromeCapsule(); row.addArrangedSubview(capsule!) }
                capsule!.addButton(symbol: symbol, label: label, action: action)
            case .menu(let symbol, let label, let sections):
                if capsule == nil { capsule = ChromeCapsule(); row.addArrangedSubview(capsule!) }
                capsule!.addButton(symbol: symbol, label: label, menu: sections)
            }
        }
    }
}


extension UIViewController {
    /// Hides the system navigation bar and installs a TopBar (plus the fade behind it) at the top of
    /// this screen. Content starts below it via `additionalSafeAreaInsets` and scrolls underneath.
    func installTopBar(progressiveBlur: Bool = true) -> TopBar {
        navigationController?.setNavigationBarHidden(true, animated: false)
        additionalSafeAreaInsets.top = Chrome.barInset
        // In a sheet there's no status bar above the bar: give it the same room on top as on the sides.
        if (navigationController ?? self).presentingViewController != nil {
            additionalSafeAreaInsets.top += Theme.Space.gutter - (Chrome.barInset - Theme.Size.control) / 2
        }
        let backdrop: UIView = progressiveBlur ? ProgressiveBlurBackdrop() : TopBackdrop()
        let bar = TopBar()
        bar.backdrop = backdrop
        view.addSubview(backdrop)
        backdrop.layer.zPosition = 100
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: view.topAnchor),
            backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        if progressiveBlur {
            // From the top of the screen to the bottom of the controls, then 20% further: the blur and
            // fade taper off a little below the controls.
            let toControls = UILayoutGuide()
            view.addLayoutGuide(toControls)
            NSLayoutConstraint.activate([
                toControls.topAnchor.constraint(equalTo: view.topAnchor),
                toControls.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor,
                                                   constant: -(Chrome.barInset - Theme.Size.control) / 2),
                backdrop.heightAnchor.constraint(equalTo: toControls.heightAnchor, multiplier: 1.2),
            ])
        } else {
            backdrop.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Theme.Space.m).isActive = true
        }
        pinTopBar(bar)
        DispatchQueue.main.async { [weak self, weak bar, weak backdrop] in
            guard let self, let bar, let backdrop else { return }
            self.view.bringSubviewToFront(backdrop)
            self.view.bringSubviewToFront(bar)
        }
        return bar
    }

    /// Places the bar in this screen's view (also used to put it back after a navigation handoff).
    func pinTopBar(_ bar: TopBar) {
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        // Above the content both visually and for touches. zPosition only affects drawing, and hit-testing
        // follows subview order, so the bar is also brought to the front once the screen has added its content.
        bar.layer.zPosition = 101
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: -(Chrome.barInset - Theme.Size.control) / 2),
        ])
    }

    /// The screen's own top bar, if it installed one.
    var topBarView: TopBar? { view.subviews.lazy.compactMap { $0 as? TopBar }.first }
}

/// Retracts a screen's top bar while the person scrolls down through content and brings it back on
/// any scroll up, or at the top. Only finger-driven scrolling counts, not programmatic jumps.
@MainActor
final class HeaderAutoHide {
    /// When false (selecting, replying, searching) the bar stays put.
    var isEnabled: () -> Bool = { true }
    private weak var bar: TopBar?
    private var observation: NSKeyValueObservation?
    private var last: CGFloat = 0

    init(scrollView: UIScrollView, bar: TopBar) {
        self.bar = bar
        observation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] s, _ in
            MainActor.assumeIsolated { self?.update(s) }
        }
    }

    private func update(_ s: UIScrollView) {
        let y = s.contentOffset.y
        defer { last = y }
        guard let bar else { return }
        let top = -s.adjustedContentInset.top
        let bottom = max(top, s.contentSize.height + s.adjustedContentInset.bottom - s.bounds.height)
        if y <= top + 4 || !isEnabled() { return bar.setRetracted(false, animated: true) }
        // Ignore bounces past the end and anything not driven by a finger.
        guard y < bottom, s.isDragging || s.isDecelerating else { return }
        let dy = y - last
        if dy > 2 { bar.setRetracted(true, animated: true) } else if dy < -2 { bar.setRetracted(false, animated: true) }
    }
}

/// The page's own background color behind the status bar and top bar, fading to clear over its last
/// few points, so content scrolling underneath disappears without any tint.
final class TopBackdrop: UIView {
    private let gradient = CAGradientLayer()

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false
        layer.addSublayer(gradient)
        gradient.locations = [0, 0.82, 1]
        updateColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: TopBackdrop, _) in self.updateColors() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateColors() {
        let bg = Theme.Color.background.resolvedColor(with: traitCollection)
        gradient.colors = [bg.cgColor, bg.cgColor, bg.withAlphaComponent(0).cgColor]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }
}

/// Progressive blur behind the top bar using Core Animation's private `variableBlur` filter: full
/// strength at the top, tapering to none at the bottom edge (a little below the controls), with no material tint — combined with a
/// fade-out to the page color on the same eased curve. (Private API — fine for a personal build.)
final class ProgressiveBlurBackdrop: UIView {
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
    private let wash = CAGradientLayer()
    /// Blur at the very top of the screen; it eases down to zero at the backdrop's bottom edge.
    private let maxRadius: CGFloat
    /// How much of the page color is washed over it at the very top (1: solid there).
    private let washStrength: CGFloat

    init(radius: CGFloat = 10, washed: CGFloat = 1) {
        maxRadius = radius
        washStrength = washed
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)
        blur.pinEdges(to: self)
        layer.addSublayer(wash)
        // Returning from the background can rebuild the effect view; reapply then too.
        // (A mask on the effect view would disable the variable-blur filter, so robustness comes from
        // re-applying instead.)
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.applyFilter()
        }
        wash.locations = Self.rampStops.map { NSNumber(value: Double($0.location)) }
        updateWash()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: ProgressiveBlurBackdrop, _) in
            self.updateWash()
            self.applyFilter()      // the effect view rebuilds its layers on appearance changes
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateWash() {
        let bg = Theme.Color.background.resolvedColor(with: traitCollection)
        // Progressive fade-out on the same eased curve as the blur: clear at the bottom edge, the solid
        // page color at the top of the screen.
        wash.colors = Self.rampStops.map { bg.withAlphaComponent($0.strength * washStrength).cgColor }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.frame = bounds
        CATransaction.commit()
        applyFilter()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyFilter()
    }

    private var appliedSize: CGSize = .zero

    private func applyFilter() {
        guard bounds.height > 0, let backdrop = blur.subviews.first?.layer,
              let filterClass = NSClassFromString("CAFilter") as? NSObject.Type else { return }
        let sel = NSSelectorFromString("filterWithType:")
        guard filterClass.responds(to: sel),
              let filter = filterClass.perform(sel, with: "variableBlur")?.takeUnretainedValue() as? NSObject else { return }
        filter.setValue(maxRadius, forKey: "inputRadius")
        filter.setValue(Self.mask(height: bounds.height), forKey: "inputMaskImage")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        backdrop.filters = [filter]
        if let scale = window?.screen.scale { backdrop.setValue(scale, forKey: "scale") }
        // Hide the material's tint/saturation layers; keep only the blurred backdrop. Done on every
        // layout pass: the effect view can recreate these at any time (launch, foregrounding).
        for sub in blur.subviews.dropFirst() { sub.alpha = 0; sub.isHidden = true }
        appliedSize = bounds.size
    }

    /// Ease-in ramp sampled into gradient stops. `location` runs top (0) → bottom (1); strength is t²
    /// where t is the distance up from the bottom edge, so blur stays faint just above the controls and
    /// builds toward the top of the screen.
    static let rampStops: [(location: CGFloat, strength: CGFloat)] = (0...32).map { i in
        let location = CGFloat(i) / 32
        let t = 1 - location
        return (location, t * t)
    }

    /// Alpha mask: opaque (full blur) at the top, eased down to transparent (no blur) at the bottom.
    private static func mask(height: CGFloat) -> CGImage? {
        let h = max(Int(height), 2)
        let space = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: nil, width: 1, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let gradient = CGGradient(colorsSpace: space,
                                        colors: rampStops.map { UIColor(white: 0, alpha: $0.strength).cgColor } as CFArray,
                                        locations: rampStops.map(\.location)) else { return nil }
        // CGContext's origin is bottom-left: draw from top (y = h) to bottom (y = 0).
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(h)), end: .zero, options: [])
        return ctx.makeImage()
    }
}

// MARK: - Menu

struct MenuEntry {
    var title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    var destructive = false
    var checked = false
    /// Picking it leaves the menu open (checkmarks update in place), for options you try in a row.
    var keepsOpen = false
    var action: () -> Void
}

struct MenuSection {
    var entries: [MenuEntry]
    init(_ entries: [MenuEntry]) { self.entries = entries }
}

/// A simple popover menu: frosted panel with a hairline border, rows grouped into sections, fades in/out.
final class ChromeMenu: UIControl {
    private let panel = UIView()
    private var rebuild: (() -> [MenuSection])?
    private static weak var current: ChromeMenu?

    /// From a bar button: the menu lines up with the edge of the button's capsule (so its margin
    /// matches the bar's) and grows out of the button itself.
    /// `rebuild` re-reads the sections after an entry that keeps the menu open is picked.
    static func present(_ sections: [MenuSection], from anchor: UIView, rebuild: (() -> [MenuSection])? = nil) {
        guard let window = anchor.window else { return }
        var capsule: UIView? = anchor
        while let c = capsule, !(c is ChromeCapsule) { capsule = c.superview }
        let edge = (capsule ?? anchor).convert((capsule ?? anchor).bounds, to: window)
        present(sections, at: edge, in: window, origin: anchor.convert(anchor.bounds, to: window), rebuild: rebuild)
    }

    /// `rect` (window coordinates) is what the menu attaches to: it opens below it, or above when there's no room.
    /// `origin` is where it grows from (defaults to `rect`).
    static func present(_ sections: [MenuSection], at rect: CGRect, in window: UIWindow, origin: CGRect? = nil,
                        rebuild: (() -> [MenuSection])? = nil) {
        current?.dismiss(animated: false)
        let sections = sections.filter { !$0.entries.isEmpty }
        guard !sections.isEmpty else { return }
        let menu = ChromeMenu(sections: sections)
        menu.rebuild = rebuild
        menu.frame = window.bounds
        window.addSubview(menu)
        menu.layout(attachedTo: rect, in: window)
        // Scale out of the source: anchor the panel's transform at the source's center.
        let o = origin ?? rect, f = menu.panel.frame
        menu.panel.layer.anchorPoint = CGPoint(x: (o.midX - f.minX) / f.width, y: (o.midY - f.minY) / f.height)
        menu.panel.frame = f
        current = menu
        menu.panel.alpha = 0
        menu.panel.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        // Ease-out cubic: fast off the mark, settles gently.
        let open = UIViewPropertyAnimator(duration: 0.15, timingParameters: UICubicTimingParameters(
            controlPoint1: CGPoint(x: 0.33, y: 1), controlPoint2: CGPoint(x: 0.68, y: 1)))
        open.isUserInteractionEnabled = true
        open.addAnimations {
            menu.panel.alpha = 1
            menu.panel.transform = .identity
        }
        open.startAnimation()
    }

    // MARK: Suggestions (non-modal)

    /// Typing suggestions in the same panel: it floats over the content directly below `rect` (the
    /// caller trims it to the room above the keyboard), updates in place as you type, and lets touches
    /// outside it through.
    static func showSuggestions(_ entries: [MenuEntry], below rect: CGRect, in window: UIWindow, bottomLimit: CGFloat?) {
        guard !entries.isEmpty else { return hideSuggestions() }
        if let menu = current, menu.passthrough {
            menu.setSections([MenuSection(entries)])
            menu.layout(attachedTo: rect, in: window, width: rect.width, bottomLimit: bottomLimit)
            return
        }
        current?.dismiss(animated: false)
        let menu = ChromeMenu(sections: [MenuSection(entries)])
        menu.passthrough = true
        menu.frame = window.bounds
        window.addSubview(menu)
        menu.layout(attachedTo: rect, in: window, width: rect.width, bottomLimit: bottomLimit)
        current = menu
        menu.panel.alpha = 0
        UIView.animate(withDuration: 0.1, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { menu.panel.alpha = 1 }
    }

    static func hideSuggestions() {
        guard let menu = current, menu.passthrough else { return }
        current = nil
        UIView.animate(withDuration: 0.1, delay: 0, options: [.curveEaseIn], animations: { menu.panel.alpha = 0 },
                       completion: { _ in menu.removeFromSuperview() })
    }

    /// Non-modal: only the panel takes touches.
    private var passthrough = false
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        passthrough ? panel.frame.contains(point) : super.point(inside: point, with: event)
    }

    private let stack = UIStackView()

    private init(sections: [MenuSection]) {
        super.init(frame: .zero)
        addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)

        panel.layer.cornerRadius = Theme.Radius.l
        panel.layer.cornerCurve = .continuous
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowOpacity = 0.18
        panel.layer.shadowRadius = 20
        panel.layer.shadowOffset = CGSize(width: 0, height: 8)
        let blur = Chrome.blur()
        blur.layer.cornerRadius = Theme.Radius.l
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        blur.layer.borderWidth = 1 / UIScreen.main.scale
        blur.layer.borderColor = Chrome.border.resolvedColor(with: traitCollection).cgColor
        panel.addSubview(blur)
        blur.pinEdges(to: panel)

        stack.axis = .vertical
        blur.contentView.addSubview(stack)
        stack.pinEdges(to: blur.contentView, insets: UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0))
        setSections(sections)
        addSubview(panel)
    }

    private func setSections(_ sections: [MenuSection]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, section) in sections.enumerated() {
            if i > 0 {
                let gap = UIView()
                gap.backgroundColor = Chrome.border
                gap.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale).isActive = true
                let wrap = UIView()
                wrap.addSubview(gap)
                gap.pinEdges(to: wrap, insets: UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0))
                stack.addArrangedSubview(wrap)
            }
            for entry in section.entries { stack.addArrangedSubview(row(entry)) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func row(_ e: MenuEntry) -> UIView {
        let tint = e.destructive ? Theme.Color.destructive : Theme.Color.textPrimary
        // One icon column for every menu (symbols and account pictures alike), so text always lines up.
        let icon: UIView
        let i = UIImageView(image: e.symbol.flatMap { Theme.symbol($0, size: 16, weight: .regular) })
        i.tintColor = tint
        i.contentMode = .center
        i.widthAnchor.constraint(equalToConstant: Self.iconColumn).isActive = true
        icon = i
        let title = UILabel.make(Theme.Font.body, tint)
        title.text = e.title
        let text = UIStackView(arrangedSubviews: [title])
        text.axis = .vertical
        text.spacing = 1
        if let sub = e.subtitle {
            let s = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary)
            s.text = sub
            text.addArrangedSubview(s)
        }
        let check = UIImageView(image: Theme.symbol("checkmark", size: 13, weight: .semibold))
        check.tintColor = Theme.Color.accent
        check.isHidden = !e.checked
        check.setContentHuggingPriority(.required, for: .horizontal)
        let h = UIStackView(arrangedSubviews: [icon, text, check])
        h.spacing = Theme.Space.m
        h.alignment = .center
        h.isUserInteractionEnabled = false

        let control = MenuRow(action: { [weak self] in
            guard e.keepsOpen else {
                self?.dismiss(animated: true)
                return e.action()
            }
            Haptics.select()
            e.action()
            guard let self, let sections = self.rebuild?() else { return }
            self.setSections(sections.filter { !$0.entries.isEmpty })   // same rows, new checkmarks
        })
        control.addSubview(h)
        h.pinEdges(to: control, insets: UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16))
        control.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Size.control).isActive = true
        return control
    }

    private static let iconColumn: CGFloat = 24

    private func layout(attachedTo rect: CGRect, in window: UIWindow, width: CGFloat = 260, bottomLimit: CGFloat? = nil) {
        panel.frame.size = CGSize(width: width, height: 10)
        let size = panel.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                 withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        var safe = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: Theme.Space.gutter, dy: Theme.Space.s)
        if let bottomLimit { safe.size.height = min(safe.height, bottomLimit - Theme.Space.s - safe.minY) }
        var x = rect.midX > window.bounds.midX ? rect.maxX - width : rect.minX
        x = min(max(x, safe.minX), safe.maxX - width)
        var y = rect.maxY + 6
        // Suggestions always sit under their field (never covering it); menus flip above when needed.
        if !passthrough, y + size.height > safe.maxY { y = max(safe.minY, rect.minY - 6 - size.height) }
        panel.frame = CGRect(x: x, y: y, width: width, height: size.height)
    }

    func dismiss(animated: Bool) {
        guard animated else { return removeFromSuperview() }
        isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseIn], animations: {
            self.panel.alpha = 0
            self.panel.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        }, completion: { _ in self.removeFromSuperview() })
    }
}

private final class MenuRow: UIControl {
    private let action: () -> Void
    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        addAction(UIAction { [weak self] _ in self?.action() }, for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isHighlighted: Bool { didSet { backgroundColor = isHighlighted ? Theme.Color.wash : .clear } }
}

extension UITableView {
    /// The row that was tapped to leave this list lets go of its tint as the list comes back, in
    /// step with the page sliding away (and takes it up again if a swipe back is called off).
    func releaseSelection(alongside coordinator: UIViewControllerTransitionCoordinator?) {
        guard let path = indexPathForSelectedRow else { return }
        guard let coordinator else { return deselectRow(at: path, animated: false) }
        coordinator.animate(alongsideTransition: { _ in self.deselectRow(at: path, animated: true) }) { context in
            if context.isCancelled { self.selectRow(at: path, animated: false, scrollPosition: .none) }
        }
    }
}

extension UITableViewCell {
    /// See-through on the sheet's frost, tinted only while pressed. A background configuration,
    /// since iOS ignores a plain backgroundColor when the list style supplies its own.
    func clearListBackground(highlight: UIColor) {
        backgroundColor = .clear
        configurationUpdateHandler = { cell, state in
            var bg = UIBackgroundConfiguration.clear()
            bg.backgroundColor = state.isHighlighted || state.isSelected ? highlight : .clear
            cell.backgroundConfiguration = bg
        }
    }
}
