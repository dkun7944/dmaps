import UIKit

/// Small rounded tag used for labels ("Work", "Receipts") and statuses.
final class PillView: UIView {
    private let label = UILabel()

    init(text: String, color: UIColor) {
        super.init(frame: .zero)
        label.text = text
        label.font = Theme.Font.tag
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2.5),
        ])
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        apply(color: color)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(color: UIColor) {
        label.textColor = color
        backgroundColor = color.withAlphaComponent(0.14)
    }
}

/// Marks floating bottom controls (Compose, Reply, selection bar) so toasts layer beneath them.
let bottomActionID = "dmaps.bottomAction"

/// Things-style round accent button. Used for every primary action — Compose, Reply and Send —
/// so they share size, glyph weight and shadow.
final class FloatingActionButton: UIButton {
    let symbol: String
    let nudgeUp: CGFloat

    /// `nudgeUp` raises the glyph for symbols whose visual weight sits low (e.g. the reply arrow).
    init(symbol: String, nudgeUp: CGFloat = 0) {
        self.symbol = symbol
        self.nudgeUp = nudgeUp
        super.init(frame: .zero)
        var config = UIButton.Configuration.filled()
        // White baked into the glyph so nav bars can't re-tint it when used as a bar item.
        config.image = Theme.symbol(symbol, size: 17, weight: .semibold)?.withTintColor(.white, renderingMode: .alwaysOriginal)
        config.baseBackgroundColor = Theme.Color.accent
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: nudgeUp * 2, trailing: 0)
        configuration = config
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 6)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Theme.Size.control),
            heightAnchor.constraint(equalToConstant: Theme.Size.control),
        ])
        addAction(UIAction { _ in Haptics.tap() }, for: .touchDown)
        accessibilityIdentifier = bottomActionID
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Keeps the bottom action in place across a push or pop: the old button scales out where it is
    /// and the new one scales in (the same motion as the top bar's controls). Stand-ins do the
    /// animating while both real buttons ride their sliding screens hidden.
    static func handoff(from old: FloatingActionButton, to new: FloatingActionButton, in host: UIView,
                        coordinator: UIViewControllerTransitionCoordinator) {
        let frame = old.convert(old.bounds, to: host)
        let stand = [old, new].map { b -> FloatingActionButton in
            let c = FloatingActionButton(symbol: b.symbol, nudgeUp: b.nudgeUp)
            c.translatesAutoresizingMaskIntoConstraints = true
            c.isUserInteractionEnabled = false
            c.frame = frame
            host.addSubview(c)
            return c
        }
        let oldAlpha = old.alpha, newAlpha = new.alpha
        old.alpha = 0
        new.alpha = 0
        TopBar.swap(out: [stand[0]], in: [stand[1]])
        coordinator.animate(alongsideTransition: nil) { _ in
            old.alpha = oldAlpha
            new.alpha = newAlpha
            stand.forEach { $0.removeFromSuperview() }
        }
    }
}

extension UIViewController {
    /// The screen's round bottom action (Compose, Reply), if it's showing.
    var bottomActionButton: FloatingActionButton? {
        view.subviews.lazy.compactMap { $0 as? FloatingActionButton }.first { !$0.isHidden && $0.alpha > 0.01 }
    }
}

/// Filled accent pill, used for the single primary action on a screen (e.g. Reply).
func makePrimaryPillButton(title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
    var config = UIButton.Configuration.filled()
    config.title = title
    config.image = Theme.symbol(symbol, size: 15, weight: .semibold)
    config.imagePadding = 7
    config.baseBackgroundColor = Theme.Color.accent
    config.baseForegroundColor = .white
    config.cornerStyle = .capsule
    config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 20)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
        var a = $0; a.font = Theme.Font.bodyStrong; return a
    }
    let b = UIButton(configuration: config, primaryAction: UIAction { _ in Haptics.tap(); action() })
    b.translatesAutoresizingMaskIntoConstraints = false
    b.heightAnchor.constraint(equalToConstant: Theme.Size.control).isActive = true
    b.layer.shadowColor = UIColor.black.cgColor
    b.layer.shadowOpacity = 0.18
    b.layer.shadowRadius = 12
    b.layer.shadowOffset = CGSize(width: 0, height: 6)
    return b
}


/// Circular toolbar-style icon button for custom navigation bars.
func makeCircleIconButton(symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
    var config = UIButton.Configuration.plain()
    config.image = Theme.symbol(symbol, size: 16, weight: .medium)
    config.baseForegroundColor = Theme.Color.textPrimary
    let b = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
    b.accessibilityLabel = label
    return b
}

/// Bottom toast ("Archived · Undo"), modeled on Shopify's "Copied" capsule. A toast can start in a
/// loading state ("Sending…" with a spinner) and later `update` itself in place ("Sent ✓").
enum Toast {
    private static weak var current: ToastView?
    /// Clears the floating round button at the screen edge (its inset + its width + a gap).
    fileprivate static let sideInset = Theme.Space.xl + Theme.Size.control + Theme.Space.m

    @discardableResult
    static func show(_ message: String, symbol: String = "checkmark.circle.fill", in view: UIView,
                     loading: Bool = false, actionTitle: String? = nil, action: (() -> Void)? = nil) -> ToastView {
        current?.removeFromSuperview()
        let toast = ToastView(message: message, symbol: symbol, loading: loading, actionTitle: actionTitle, action: action)
        toast.place(in: view)
        current = toast
        return toast
    }

    /// A screen change is starting: the toast leaves the screen it was on (which may be going away) and
    /// waits above both, in the same spot.
    static func navigationWillChange(in container: UIView) { current?.move(to: container) }

    /// The new screen is showing: the toast settles into it, under its floating buttons, so a send's
    /// "Sending…" stays up (and turns into "Sent") wherever you go.
    static func navigationDidChange(to view: UIView) { current?.move(to: view) }
}

final class ToastView: UIView {
    private let iconSlot = UIView()
    private var icon = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()
    private let stack = UIStackView()
    private var dismissWork: DispatchWorkItem?

    fileprivate init(message: String, symbol: String, loading: Bool, actionTitle: String?, action: (() -> Void)?) {
        super.init(frame: .zero)
        backgroundColor = Theme.Color.dynamic(light: 0x1F2024, dark: 0x34353B)
        layer.cornerRadius = Theme.Size.control / 2
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 6)
        translatesAutoresizingMaskIntoConstraints = false

        // Icon and spinner share one fixed slot so swapping them doesn't move the text.
        iconSlot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([iconSlot.widthAnchor.constraint(equalToConstant: 18), iconSlot.heightAnchor.constraint(equalToConstant: 18)])
        icon = makeIcon(symbol)
        spinner.color = .white
        spinner.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        for v in [icon, spinner] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            iconSlot.addSubview(v)
            NSLayoutConstraint.activate([v.centerXAnchor.constraint(equalTo: iconSlot.centerXAnchor), v.centerYAnchor.constraint(equalTo: iconSlot.centerYAnchor)])
        }
        icon.isHidden = loading
        if loading { spinner.startAnimating() }

        label.text = message
        label.font = Theme.Font.secondaryStrong
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        stack.addArrangedSubview(iconSlot)
        stack.addArrangedSubview(label)
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        if let actionTitle, let action {
            var c = UIButton.Configuration.plain()
            c.title = actionTitle
            c.baseForegroundColor = UIColor(hex: 0x7EAEFF)
            c.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 4)
            c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
                var a = $0; a.font = Theme.Font.secondaryStrong; return a
            }
            stack.addArrangedSubview(UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
                action()
                self?.removeFromSuperview()
            }))
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: Theme.Size.control),
        ])
        // Loading toasts stay until updated (with a safety timeout); others leave on their own.
        scheduleDismiss(after: loading ? 30 : 3.5)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func makeIcon(_ symbol: String, tint: UIColor = Theme.Color.success) -> UIImageView {
        let v = UIImageView(image: Theme.symbol(symbol, size: 15, weight: .semibold))
        v.tintColor = tint
        return v
    }

    /// Places the toast in the screen that will be showing (resolved on the next runloop turn, so a
    /// pop or sheet dismissal started right after `show` has already taken effect), layered beneath
    /// that screen's floating bottom actions so it never covers them.
    fileprivate func place(in host: UIView) {
        DispatchQueue.main.async { [self] in
            let view = Self.container(from: host)
            if let action = view.subviews.first(where: { $0.accessibilityIdentifier == bottomActionID }) {
                view.insertSubview(self, belowSubview: action)
            } else {
                view.addSubview(self)
            }
            layout(in: view)
        }
    }

    private static func container(from host: UIView) -> UIView {
        guard let window = host as? UIWindow ?? host.window, var vc = window.rootViewController else { return host }
        while let presented = vc.presentedViewController, !presented.isBeingDismissed { vc = presented }
        while true {
            if let nav = vc as? UINavigationController, let top = nav.topViewController { vc = top; continue }
            if let nav = vc.children.compactMap({ $0 as? UINavigationController }).first, let top = nav.topViewController { vc = top; continue }
            break
        }
        return vc.view
    }

    /// Re-homes a toast that's already showing, without animating it.
    fileprivate func move(to view: UIView) {
        guard let old = superview, old !== view, view.window != nil else { return }
        removeFromSuperview()
        if let action = view.subviews.first(where: { $0.accessibilityIdentifier == bottomActionID }) {
            view.insertSubview(self, belowSubview: action)
        } else {
            view.addSubview(self)
        }
        activateConstraints(in: view)
    }

    private func layout(in view: UIView) {
        activateConstraints(in: view)
        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: 12)
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseInOut]) {
            self.alpha = 1
            self.transform = .identity
        }
    }

    private func activateConstraints(in view: UIView) {
        NSLayoutConstraint.activate([
            // Same row as the floating Compose / Reply button: same bottom inset, same 44pt height.
            // Symmetric side limits keep it centered without ever running under that button.
            centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Theme.Space.s),
            leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Toast.sideInset),
            trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Toast.sideInset),
        ])
    }

    /// Morphs the toast in place: the spinner/old icon shrinks and fades out as the new icon springs in,
    /// the text crossfades, and the pill resizes to fit — then it dismisses itself.
    func update(_ message: String, symbol: String = "checkmark.circle.fill", tint: UIColor = Theme.Color.success) {
        guard superview != nil else { return }
        let old: UIView = spinner.isAnimating ? spinner : icon
        let new = makeIcon(symbol, tint: tint)
        new.translatesAutoresizingMaskIntoConstraints = false
        iconSlot.addSubview(new)
        NSLayoutConstraint.activate([new.centerXAnchor.constraint(equalTo: iconSlot.centerXAnchor), new.centerYAnchor.constraint(equalTo: iconSlot.centerYAnchor)])
        new.alpha = 0
        new.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)

        UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseIn]) {
            old.alpha = 0
            old.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        } completion: { _ in
            old.removeFromSuperview()
            self.spinner.stopAnimating()
        }
        UIView.animate(withDuration: 0.2, delay: 0.1, options: [.curveEaseInOut]) {
            new.alpha = 1
            new.transform = .identity
        }
        UIView.transition(with: label, duration: 0.2, options: [.transitionCrossDissolve, .allowAnimatedContent]) {
            self.label.text = message
        }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut]) {
            self.superview?.layoutIfNeeded()     // width follows the new text
        }
        icon = new
        Haptics.success()
        scheduleDismiss(after: 2.2)
    }

    private func scheduleDismiss(after seconds: TimeInterval) {
        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25, animations: { self?.alpha = 0 }) { _ in self?.removeFromSuperview() }
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

extension UIView {
    func pinEdges(to other: UIView, insets: UIEdgeInsets = .zero) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: other.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: other.trailingAnchor, constant: -insets.right),
            topAnchor.constraint(equalTo: other.topAnchor, constant: insets.top),
            bottomAnchor.constraint(equalTo: other.bottomAnchor, constant: -insets.bottom),
        ])
    }
}

extension UILabel {
    static func make(_ font: UIFont, _ color: UIColor, lines: Int = 1) -> UILabel {
        let l = UILabel()
        l.font = font
        l.textColor = color
        l.numberOfLines = lines
        l.adjustsFontForContentSizeCategory = true
        return l
    }
}
