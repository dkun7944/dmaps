import MapKit
import UIKit

/// One place: photos first (they show the vibe), then the facts you act on, then hours and reviews.
final class PlaceViewController: UIViewController {
    private(set) var place: Place
    private weak var sheet: SheetController?
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private var bar: TopBar!
    private let photos = PhotoStrip()
    private let name = UILabel.make(Theme.Font.title, Theme.Color.textPrimary, lines: 0)
    private let meta = UILabel.make(Theme.Font.secondary, Theme.Color.textSecondary, lines: 0)
    private let status = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary, lines: 0)
    private let actions = UIStackView()
    private let details = UIStackView()

    init(place: Place, sheet: SheetController) {
        self.place = place
        self.sheet = sheet
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        scroll.alwaysBounceVertical = true
        scroll.accessibilityIdentifier = SheetController.scrollID
        view.addSubview(scroll)
        scroll.pinEdges(to: view)

        stack.axis = .vertical
        stack.spacing = Theme.Space.l
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Theme.Space.s),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Theme.Space.xxxl),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
        ])

        let heading = UIStackView(arrangedSubviews: [name, meta, status])
        heading.axis = .vertical
        heading.spacing = Theme.Space.xs
        heading.setCustomSpacing(Theme.Space.s, after: name)

        actions.spacing = Theme.Space.s
        actions.alignment = .center
        let actionScroll = UIScrollView()
        actionScroll.showsHorizontalScrollIndicator = false
        actionScroll.clipsToBounds = false
        actionScroll.addSubview(actions)
        actions.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            actions.leadingAnchor.constraint(equalTo: actionScroll.contentLayoutGuide.leadingAnchor, constant: Theme.Space.gutter),
            actions.trailingAnchor.constraint(equalTo: actionScroll.contentLayoutGuide.trailingAnchor, constant: -Theme.Space.gutter),
            actions.topAnchor.constraint(equalTo: actionScroll.contentLayoutGuide.topAnchor),
            actions.bottomAnchor.constraint(equalTo: actionScroll.contentLayoutGuide.bottomAnchor),
            actionScroll.heightAnchor.constraint(equalToConstant: Theme.Size.control),
            actions.heightAnchor.constraint(equalTo: actionScroll.frameLayoutGuide.heightAnchor),
        ])

        details.axis = .vertical
        details.spacing = Theme.Space.xl

        stack.addArrangedSubview(inset(heading))
        stack.addArrangedSubview(actionScroll)
        stack.addArrangedSubview(photos)
        stack.addArrangedSubview(inset(details))
        stack.setCustomSpacing(Theme.Space.xl, after: actionScroll)
        stack.setCustomSpacing(Theme.Space.xl, after: photos)

        photos.onTap = { [weak self] i in
            guard let self else { return }
            self.present(PhotoViewer(photos: self.place.photos, start: i), animated: true)
        }

        bar = installTopBar(progressiveBlur: false)
        bar.backdrop?.isHidden = true   // the sheet's frost is the backdrop
        let back: [TopBar.Item] = navigationController?.viewControllers.first === self ? []
            : [.button("chevron.left", "Back") { [weak self] in self?.navigationController?.popViewController(animated: true) }]
        bar.set(left: back, right: [.button("xmark", "Close") { [weak self] in self?.sheet?.close() }])

        render()
        Task { [weak self] in
            guard let self else { return }
            do {
                let full = try await PlacesAPI.details(self.place)
                self.place = full
                Favorites.shared.refresh(full)
                self.render()
            } catch {
                // The search already gave the essentials; details are a bonus.
            }
        }
    }

    private func inset(_ v: UIView) -> UIView {
        let wrap = UIView()
        wrap.addSubview(v)
        v.pinEdges(to: wrap, insets: UIEdgeInsets(top: 0, left: Theme.Space.gutter, bottom: 0, right: Theme.Space.gutter))
        return wrap
    }

    private func render() {
        name.text = place.name
        meta.attributedText = PlaceCell.metaLine(place)
        status.attributedText = PlaceCell.statusLine(place, walk: sheet?.mapController?.walkText(to: place))
        photos.photos = place.photos
        photos.isHidden = place.photos.isEmpty

        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        actions.addArrangedSubview(directionsButton())
        let saved = Favorites.shared.contains(place)
        actions.addArrangedSubview(Self.secondaryPill(saved ? "Saved" : "Save", symbol: saved ? "star.fill" : "star",
                                                     tint: saved ? Theme.Color.labelPalette[2] : nil) { [weak self] in
            guard let self else { return }
            let now = Favorites.shared.toggle(self.place)
            Toast.show(now ? "Saved" : "Removed from Saved", symbol: now ? "star.fill" : "star.slash.fill", in: self.view)
            self.render()
        })
        if let phone = place.phone, let url = URL(string: "tel:\(phone.filter { $0.isNumber || $0 == "+" })") {
            actions.addArrangedSubview(Self.secondaryPill("Call", symbol: "phone") { UIApplication.shared.open(url) })
        }
        if let site = place.website {
            actions.addArrangedSubview(Self.secondaryPill("Website", symbol: "safari") { UIApplication.shared.open(site) })
        }

        // Each pill is as wide as its label, never stretched to share the row.
        for case let b as UIButton in actions.arrangedSubviews {
            b.configuration?.titleLineBreakMode = .byClipping
            b.titleLabel?.numberOfLines = 1
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        details.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let summary = place.summary {
            let l = UILabel.make(Theme.Font.body, Theme.Color.textPrimary, lines: 0)
            l.text = summary
            details.addArrangedSubview(l)
        }
        if let hours = place.weekdayHours, !hours.isEmpty { details.addArrangedSubview(section("Hours", hoursView(hours))) }
        if let address = place.address { details.addArrangedSubview(section("Address", addressView(address))) }
        if !place.reviews.isEmpty { details.addArrangedSubview(section("Reviews", reviewsView())) }
        details.addArrangedSubview(footer())
    }

    // MARK: Actions

    private func directionsButton() -> UIButton {
        let b = makePrimaryPillButton(title: "Directions", symbol: "arrow.triangle.turn.up.right.diamond.fill") {}
        b.layer.shadowOpacity = 0
        b.addAction(UIAction { [weak self, weak b] _ in
            guard let self, let b else { return }
            ChromeMenu.present(self.directionsMenu(), from: b)
        }, for: .touchUpInside)
        return b
    }

    private func directionsMenu() -> [MenuSection] {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: place.coordinate))
        item.name = place.name
        func apple(_ mode: String) { item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: mode]) }
        var google: [MenuEntry] = []
        if let url = URL(string: "comgooglemaps://"), UIApplication.shared.canOpenURL(url) {
            let q = place.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            google.append(MenuEntry(title: "Google Maps", subtitle: "Transit", symbol: "arrow.up.forward.app") { [place] in
                let u = URL(string: "comgooglemaps://?daddr=\(q)&center=\(place.latitude),\(place.longitude)&directionsmode=transit")!
                UIApplication.shared.open(u)
            })
        } else if let web = place.googleMapsURL {
            google.append(MenuEntry(title: "Google Maps", subtitle: "In Safari", symbol: "arrow.up.forward.app") {
                UIApplication.shared.open(web)
            })
        }
        return [
            MenuSection([
                MenuEntry(title: "Subway", subtitle: "Apple Maps", symbol: "tram") { apple(MKLaunchOptionsDirectionsModeTransit) },
                MenuEntry(title: "Walk", subtitle: "Apple Maps", symbol: "figure.walk") { apple(MKLaunchOptionsDirectionsModeWalking) },
                MenuEntry(title: "Drive", subtitle: "Apple Maps", symbol: "car") { apple(MKLaunchOptionsDirectionsModeDriving) },
            ]),
            MenuSection(google),
        ]
    }

    /// Quiet capsule for the other actions: surface fill, primary text.
    static func secondaryPill(_ title: String, symbol: String, tint: UIColor? = nil, action: @escaping () -> Void) -> UIButton {
        var c = UIButton.Configuration.filled()
        c.title = title
        c.image = Theme.symbol(symbol, size: 15, weight: .semibold)
        c.imagePadding = 7
        c.baseBackgroundColor = Theme.Color.surface
        c.baseForegroundColor = Theme.Color.textPrimary
        c.cornerStyle = .capsule
        c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 18)
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var a = $0; a.font = Theme.Font.bodyStrong; return a }
        if let tint { c.imageColorTransformer = UIConfigurationColorTransformer { _ in tint } }
        let b = UIButton(configuration: c, primaryAction: UIAction { _ in Haptics.tap(); action() })
        b.heightAnchor.constraint(equalToConstant: Theme.Size.control).isActive = true
        return b
    }

    // MARK: Sections

    private func section(_ title: String, _ body: UIView) -> UIView {
        let header = UILabel.make(Theme.Font.secondaryStrong, Theme.Color.textTertiary)
        header.text = title.uppercased()
        let s = UIStackView(arrangedSubviews: [header, body])
        s.axis = .vertical
        s.spacing = Theme.Space.s
        return s
    }

    /// Google's lines ("Monday: 7:00 AM – 7:00 PM") as a two-column table, today in bold.
    private func hoursView(_ lines: [String]) -> UIView {
        let s = UIStackView()
        s.axis = .vertical
        s.spacing = Theme.Space.xs
        // Google lists Monday first; Calendar's weekday is 1 = Sunday.
        let today = (Calendar.current.component(.weekday, from: Date()) + 5) % 7
        for (i, line) in lines.enumerated() {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let isToday = i == today
            let day = UILabel.make(isToday ? Theme.Font.secondaryStrong : Theme.Font.secondary, isToday ? Theme.Color.textPrimary : Theme.Color.textSecondary)
            day.text = parts.first
            day.widthAnchor.constraint(equalToConstant: 96).isActive = true
            let time = UILabel.make(isToday ? Theme.Font.secondaryDigitsStrong : Theme.Font.secondaryDigits,
                                    isToday ? Theme.Color.textPrimary : Theme.Color.textSecondary, lines: 0)
            time.text = parts.count > 1 ? parts[1].replacingOccurrences(of: ", ", with: "\n") : ""
            let row = UIStackView(arrangedSubviews: [day, time])
            row.alignment = .top
            s.addArrangedSubview(row)
        }
        return s
    }

    private func addressView(_ address: String) -> UIView {
        var c = UIButton.Configuration.plain()
        c.title = address
        c.contentInsets = .zero
        c.titleAlignment = .leading
        c.baseForegroundColor = Theme.Color.textPrimary
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var a = $0; a.font = Theme.Font.body; return a }
        let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
            UIPasteboard.general.string = address
            if let v = self?.view { Toast.show("Address copied", symbol: "doc.on.doc.fill", in: v) }
        })
        b.contentHorizontalAlignment = .leading
        return b
    }

    private func reviewsView() -> UIView {
        let s = UIStackView()
        s.axis = .vertical
        s.spacing = Theme.Space.l
        for r in place.reviews.prefix(5) {
            let head = NSMutableAttributedString(string: String(repeating: "★", count: r.rating) + String(repeating: "☆", count: max(0, 5 - r.rating)),
                                                 attributes: [.foregroundColor: Theme.Color.labelPalette[2], .font: Theme.Font.secondary])
            head.append(NSAttributedString(string: "  \(r.author) · \(r.when)",
                                           attributes: [.foregroundColor: Theme.Color.textTertiary, .font: Theme.Font.secondary]))
            let top = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary)
            top.attributedText = head
            let body = UILabel.make(Theme.Font.body, Theme.Color.textPrimary, lines: 5)
            body.text = r.text
            let tap = UITapGestureRecognizer(target: self, action: #selector(expand(_:)))
            body.isUserInteractionEnabled = true
            body.addGestureRecognizer(tap)
            let one = UIStackView(arrangedSubviews: [top, body])
            one.axis = .vertical
            one.spacing = Theme.Space.xs
            s.addArrangedSubview(one)
        }
        return s
    }

    @objc private func expand(_ g: UITapGestureRecognizer) {
        guard let l = g.view as? UILabel else { return }
        UIView.animate(withDuration: Theme.Motion.quick) {
            l.numberOfLines = l.numberOfLines == 0 ? 5 : 0
            self.view.layoutIfNeeded()
        }
    }

    /// Google's terms ask for attribution when their data shows on another map.
    private func footer() -> UIView {
        let l = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary, lines: 0)
        var text = PlacesAPI.isDemo ? "Sample data" : "Place data and photos from Google"
        if let author = place.photos.first?.author { text += " · Photo: \(author)" }
        l.text = text
        return l
    }
}
