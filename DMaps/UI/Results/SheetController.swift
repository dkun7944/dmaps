import UIKit

/// The bottom sheet over the map. It never dims the map, so you can pan and tap pins while it's up.
/// Holds a navigation stack: the results list, then a place pushed on top.
@MainActor
final class SheetController: NSObject, UISheetPresentationControllerDelegate, UINavigationControllerDelegate {
    let nav: UINavigationController
    let results: ResultsViewController
    var onClose: (() -> Void)?
    private weak var map: MapViewController?

    static let peek = UISheetPresentationController.Detent.Identifier("peek")

    init(map: MapViewController) {
        self.map = map
        results = ResultsViewController()
        nav = UINavigationController(rootViewController: results)
        super.init()
        results.sheet = self
        nav.setNavigationBarHidden(true, animated: false)
        nav.delegate = self
        nav.view.backgroundColor = Theme.Color.background
        nav.modalPresentationStyle = .pageSheet
        nav.presentationController?.delegate = self
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.custom(identifier: Self.peek) { _ in 150 }, .medium(), .large()]
            sheet.selectedDetentIdentifier = .medium
            sheet.largestUndimmedDetentIdentifier = .large
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = Theme.Radius.xl
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
            sheet.prefersEdgeAttachedInCompactHeight = true
        }
    }

    var mapController: MapViewController? { map }

    func setDetent(_ id: UISheetPresentationController.Detent.Identifier) {
        guard let sheet = nav.sheetPresentationController, sheet.selectedDetentIdentifier != id else { return }
        sheet.animateChanges { sheet.selectedDetentIdentifier = id }
    }

    func openPlace(_ place: Place) {
        let vc = PlaceViewController(place: place, sheet: self)
        if nav.topViewController is PlaceViewController {
            // Pin to pin: swap the place in place rather than stacking them.
            var stack = nav.viewControllers
            stack[stack.count - 1] = vc
            nav.setViewControllers(stack, animated: false)
        } else {
            nav.pushViewController(vc, animated: true)
        }
        setDetent(.medium)
    }

    func dismiss(animated: Bool) { nav.dismiss(animated: animated) }

    func close() {
        nav.dismiss(animated: true)
        onClose?()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { onClose?() }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        if viewController === results { map?.placeClosed() }
    }
}
