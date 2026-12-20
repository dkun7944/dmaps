import UIKit

/// The search field inside its capsule, with the magnifying glass and clear button centered the same
/// distance from the capsule's ends as a round 44pt button's icon: equal space horizontally and vertically.
final class SearchField: UISearchTextField {
    /// The field sits this far inside the capsule on each side.
    static let inset: CGFloat = 8
    /// Icon centers from the field's ends, so they land 22pt (half the control height) from the capsule's.
    private var iconCenter: CGFloat { Theme.Size.control / 2 - Self.inset }

    override func leftViewRect(forBounds bounds: CGRect) -> CGRect {
        let size = leftView?.intrinsicContentSize ?? .zero
        return CGRect(x: iconCenter - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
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
