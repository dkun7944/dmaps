import UIKit

/// The search field inside its capsule, with the magnifying glass and clear button centered the same
/// distance from the capsule's ends as a round 44pt button's icon: equal space horizontally and vertically.
final class SearchField: UISearchTextField {
    /// The field sits this far inside the capsule on each side.
    static let inset: CGFloat = 8
    /// Icon centers from the field's ends, so they land 22pt (half the control height) from the capsule's.
    private var iconCenter: CGFloat { Theme.Size.control / 2 - Self.inset }

    /// Idle and empty: the glass and placeholder sit together in the middle of the bar. Set it inside an
    /// animation block followed by layoutIfNeeded and they slide between the middle and the left.
    var centered = false { didSet { if centered != oldValue { setNeedsLayout() } } }

    /// How far right the glass and placeholder move to sit centered as a group.
    private func centerShift(_ bounds: CGRect) -> CGFloat {
        guard centered, (text ?? "").isEmpty else { return 0 }
        let glass = leftView?.intrinsicContentSize.width ?? 0
        let words = attributedPlaceholder?.size().width ?? 0
        let group = glass + Theme.Space.s + words
        let left = iconCenter - glass / 2
        return max(0, (bounds.width - group) / 2 - left)
    }

    override func leftViewRect(forBounds bounds: CGRect) -> CGRect {
        let size = leftView?.intrinsicContentSize ?? .zero
        return CGRect(x: iconCenter - size.width / 2 + centerShift(bounds), y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    override func clearButtonRect(forBounds bounds: CGRect) -> CGRect {
        let r = super.clearButtonRect(forBounds: bounds)
        return CGRect(x: bounds.maxX - iconCenter - r.width / 2, y: r.minY, width: r.width, height: r.height)
    }

    override func textRect(forBounds bounds: CGRect) -> CGRect { text(in: bounds, clear: false) }
    override func placeholderRect(forBounds bounds: CGRect) -> CGRect { text(in: bounds, clear: false) }
    override func editingRect(forBounds bounds: CGRect) -> CGRect {
        text(in: bounds, clear: !(text ?? "").isEmpty)
    }

    private func text(in bounds: CGRect, clear: Bool) -> CGRect {
        let left = leftViewRect(forBounds: bounds).maxX + Theme.Space.s
        let right = clear ? clearButtonRect(forBounds: bounds).minX - Theme.Space.xs : bounds.maxX - iconCenter + 8
        return CGRect(x: left, y: bounds.minY, width: max(0, right - left), height: bounds.height)
    }
}
