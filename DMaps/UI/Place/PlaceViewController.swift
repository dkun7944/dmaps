import MapKit
import UIKit

/// One place: photos first (they show the vibe), then the facts you act on, then hours and reviews.
final class PlaceViewController: UIViewController, SheetPage {
    private(set) var place: Place
    private weak var sheet: SheetController?
    private let scroll = UIScrollView()
    private var underBar: NSKeyValueObservation?
    /// Shapes where the page's parts will be, while the place is being looked up.
    private let skeleton = PlaceSkeleton()
    /// The place's details (hours, price in dollars, reviews…) have been asked for and aren't in yet.
    private var detailsPending = false
    private let stack = UIStackView()
    private var bar: TopBar!
    private var sheetBar: SheetBar!
    private var openness: CGFloat = 1
    private let photos = PhotoStrip()
    private let name = UILabel.make(Theme.Font.title, Theme.Color.textPrimary, lines: 0)
    private let meta = UILabel.make(Theme.Font.secondary, Theme.Color.textSecondary, lines: 0)
    private let status = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary, lines: 0)
    private let actions = UIStackView()
    private let details = BleedStack()

    /// A place tapped as one of Apple's is only a name and a spot on the map at first. The page opens
    /// at once with that, while `finding` looks for it on Google; then it either fills in, or stays as
    /// the name and directions.
    private enum Lookup { case none, pending, missing }
    private var lookup = Lookup.none
    private var finding: Task<Place?, Never>?
    /// The name it was tapped under, kept as the title even if Google calls it something else: the
    /// page goes on saying what the map says.
    private var tappedName: String?

    init(place: Place, sheet: SheetController, finding: Task<Place?, Never>? = nil) {
        self.place = finding == nil ? DetailsCache.shared.full(place) : place
        self.sheet = sheet
        self.finding = finding
        if finding != nil {
            lookup = .pending
            tappedName = place.name
        }
        super.init(nibName: nil, bundle: nil)
    }

    /// A page with no place in it yet, made ahead of time (see SheetController.spare): `load` fills it.
    convenience init(sheet: SheetController) {
        self.init(place: Place(id: "", name: "", latitude: 0, longitude: 0, photos: [], reviews: []), sheet: sheet)
        blank = true
    }
    private var blank = false

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        scroll.alwaysBounceVertical = true
        scroll.showsVerticalScrollIndicator = false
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

        scroll.addSubview(skeleton)
        skeleton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            skeleton.topAnchor.constraint(equalTo: stack.topAnchor),
            skeleton.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            skeleton.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
        ])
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

        sheetBar = SheetBar(in: self)
        bar = sheetBar.bar
        // What's scrolled up under the bar blurs away behind the name, rather than running through it.
        let veil = ProgressiveBlurBackdrop(radius: 12, washed: 0.8)
        view.insertSubview(veil, belowSubview: bar)
        NSLayoutConstraint.activate([
            veil.topAnchor.constraint(equalTo: view.topAnchor),
            veil.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            veil.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            veil.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: Theme.Space.l),
        ])
        veil.alpha = 0
        // Only once something is under it.
        underBar = scroll.observe(\.contentOffset) { [weak veil] scroll, _ in
            let past = scroll.contentOffset.y + scroll.adjustedContentInset.top
            veil?.alpha = max(0, min(1, past / 16))
        }
        // The name is the bar's title, not a heading in the page.
        name.isHidden = true
        bar.titleLabel.numberOfLines = 2
        bar.titleLabel.lineBreakMode = .byTruncatingTail
        setBack(false)

        // (A page made ahead of time gets the buttons every place has, and asks for nothing.)
        render()
        if !blank { begin() }
    }

    /// Whether the bar has a back button: it does when there's a list to go back to, not for a
    /// place tapped on the map with nothing but the search field under it.
    func setBack(_ on: Bool) {
        loadViewIfNeeded()
        let back: [TopBar.Item] = on
            ? [.button("chevron.left", "Back") { [weak self] in self?.navigationController?.popViewController(animated: true) }] : []
        bar.set(left: back, right: [.button("xmark", "Close") { [weak self] in self?.sheet?.close() }])
    }

    /// The place's name is in the bar, between the buttons; collapsed, the page is just that bar.
    func setOpenness(_ p: CGFloat, side: CGFloat) {
        openness = p
        guard isViewLoaded else { return }
        sheetBar.set(p, side: side)
        scroll.alpha = p
    }

    /// Which place the page is on, counting from the first: an answer that comes back for an
    /// earlier one is dropped.
    private var turn = 0

    /// Fetches what the page doesn't have yet: the place itself if it's only a name, then its details.
    private func begin() {
        guard let finding else { return loadDetails() }
        let turn = self.turn
        Task { [weak self] in
            let found = await finding.value
            guard let self, self.turn == turn else { return }
            await self.stillness()
            guard self.turn == turn else { return }
            self.finding = nil
            if let found { self.place = DetailsCache.shared.full(found) }
            self.lookup = found == nil ? .missing : .none
            self.reveal()
            if found != nil { self.loadDetails() }
        }
    }

    /// Makes the page another place's while it isn't showing: a page kept from the place before, or
    /// made ahead of time.
    func load(_ next: Place, finding: Task<Place?, Never>? = nil, title: String? = nil) {
        loadViewIfNeeded()
        turn += 1
        detailsPending = false
        self.finding?.cancel()
        blank = false
        place = finding == nil ? DetailsCache.shared.full(next) : next
        self.finding = finding
        lookup = finding == nil ? .none : .pending
        tappedName = finding == nil ? title : next.name
        UIView.performWithoutAnimation {
            // Whatever the last place left half done is finished.
            for v in [name, meta, status, photos, details] + actions.arrangedSubviews {
                v.layer.removeAllAnimations()
                v.alpha = 1
            }
            photos.reset()
            render()
            scroll.contentOffset = CGPoint(x: 0, y: -scroll.adjustedContentInset.top)
        }
        begin()
    }

    /// Turns the page into another place's, where it stands (from one pin to the next). What was
    /// there fades away as a picture while the new place's words and photos fade in under it; what
    /// the two have in common (the bar, and the buttons that haven't moved) simply stays.
    func show(_ next: Place, finding: Task<Place?, Never>? = nil, title: String? = nil) {
        loadViewIfNeeded()
        turn += 1
        detailsPending = false
        self.finding?.cancel()
        // The picture is the render server's own: a transition on the layer, from what's on screen to
        // the new page with everything new still hidden. (A snapshot view asks the server for the
        // picture and holds the main thread until it has answered: 10 ms on a phone, in the frame of
        // the tap, while the pin waits to lift.)
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.1
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        scroll.layer.add(fade, forKey: "swap")
        var before: [ObjectIdentifier: CGRect] = [:]
        for b in actions.arrangedSubviews { before[ObjectIdentifier(b)] = b.convert(b.bounds, to: view) }
        place = finding == nil ? DetailsCache.shared.full(next) : next
        self.finding = finding
        lookup = finding == nil ? .none : .pending
        tappedName = finding == nil ? title : next.name
        UIView.performWithoutAnimation {
            photos.reset()
            render()
            scroll.contentOffset = CGPoint(x: 0, y: -scroll.adjustedContentInset.top)
            view.layoutIfNeeded()
        }
        var fresh: [UIView] = [name, meta, status, photos, details]
        for b in actions.arrangedSubviews {
            let now = b.convert(b.bounds, to: view)
            let same = before[ObjectIdentifier(b)].map { abs($0.minX - now.minX) < 1 && abs($0.minY - now.minY) < 1 && abs($0.width - now.width) < 1 } ?? false
            if !same { fresh.append(b) }
        }
        fresh.forEach { $0.alpha = 0 }
        UIView.animate(withDuration: 0.18, delay: 0.09, options: [.curveEaseOut, .allowUserInteraction]) { fresh.forEach { $0.alpha = 1 } }
        begin()
    }

    /// The lookup ended: everything new fades in under the name, which stays where it is. (Nothing
    /// that was already showing moves, and the page is laid out before any of it shows.)
    private func reveal() {
        // "Looking it up…" fades away rather than blinking off: a copy of the line, left where it was.
        let note = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary, lines: 0)
        note.attributedText = status.attributedText
        let at = status.frame
        UIView.performWithoutAnimation {
            render()
            view.layoutIfNeeded()
        }
        if let parent = status.superview {
            note.frame = at
            parent.addSubview(note)
            UIView.animate(withDuration: 0.12, delay: 0, options: .curveEaseIn) { note.alpha = 0 } completion: { _ in note.removeFromSuperview() }
        }
        let fresh: [UIView] = [meta, status, actions, photos, details]
        fresh.forEach { $0.alpha = 0 }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            fresh.forEach { $0.alpha = 1 }
        }
    }

    /// Waits until the map has finished gliding to the place and its pin has grown, for half a second
    /// at most. Putting what arrived into the page takes a frame and a half of the main thread (25 ms
    /// on a phone), and the map and the pins are drawn on that thread: in the middle of a glide that's
    /// a stutter, a moment later it isn't seen. (The page sliding in and the sheet rising aren't waited
    /// for: those are played by the system, off the main thread.)
    private func stillness() async {
        let began = CACurrentMediaTime()
        while let map = sheet?.mapController, map.isMoving, CACurrentMediaTime() - began < 0.5 {
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        debugMark("held \(Int((CACurrentMediaTime() - began) * 1000)) ms")
    }

    /// Details add what a search leaves out (reviews, hours, phone…).
    /// The menu and booking links, from the place's website: looked for once, and kept with its details.
    private func findLinks() {
        guard place.linksChecked != true, let site = place.website, !PlacesAPI.isDemo else { return }
        let turn = self.turn, id = place.id
        Task { [weak self] in
            guard let found = await SiteLinks.find(site), let self, self.turn == turn, self.place.id == id else { return }
            var p = self.place
            p.menuURL = found.menu; p.reserveURL = found.reserve; p.linksChecked = true
            DetailsCache.shared.store(p)
            await self.stillness()
            guard self.turn == turn, self.place.id == id else { return }
            self.place = p
            self.render(fading: true)
        }
    }

    private func loadDetails() {
        // One of Apple's places that Google doesn't have: there's nothing more to ask Google for.
        guard !place.id.hasPrefix("apple:") else { return findLinks() }
        // Fetched before, and not long ago: it's all showing already.
        guard !DetailsCache.shared.isFresh(place.id) else { return findLinks() }
        let turn = self.turn
        // What's missing gets its shapes until it comes (or turns out not to exist).
        detailsPending = true
        render()
        /// The wait is over, with nothing new to show: the shapes go.
        func settle() {
            guard self.turn == turn, detailsPending else { return }
            detailsPending = false
            render(fading: true)
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let full = try await PlacesAPI.details(self.place)
                DetailsCache.shared.store(full)
                guard self.turn == turn else { return }
                await self.stillness()
                guard self.turn == turn else { return }
                guard full != self.place else { return settle() }
                self.detailsPending = false
                self.place = full
                debugMark("details in: \(full.photos.count) photos")
                Favorites.shared.refresh(full)
                self.render(fading: true)
                self.findLinks()
            } catch {
                // The search already gave the essentials; details are a bonus.
                settle()
            }
        }
    }

    private func inset(_ v: UIView) -> UIView {
        let wrap = UIView()
        wrap.addSubview(v)
        v.pinEdges(to: wrap, insets: UIEdgeInsets(top: 0, left: Theme.Space.gutter, bottom: 0, right: Theme.Space.gutter))
        return wrap
    }

    /// `fading`: the page is showing and more has come for the same place (its details, or the star
    /// was tapped): what's new fades in, and what's there already is left as it is.
    /// Apple's own card for the place, over the page.
    func showAppleCard() {
        let place = self.place
        Task { [weak self] in
            guard let item = await ApplePlaces.item(for: place), let self, self.place.id == place.id else {
                if let v = self?.view { Toast.show("Apple Maps has no more on this place", symbol: "exclamationmark.circle.fill", in: v) }
                return
            }
            // The whole record, by Apple's id for the place: a search's item is a thinner one.
            var whole = item
            if let id = item.identifier, let full = try? await MKMapItemRequest(mapItemIdentifier: id).mapItem { whole = full }
            debugMark("apple card: id \(item.identifier?.rawValue ?? "none")")
            let card = MKMapItemDetailViewController(mapItem: whole)
            card.modalPresentationStyle = .pageSheet
            card.sheetPresentationController?.detents = [.medium(), .large()]
            card.sheetPresentationController?.prefersGrabberVisible = true
            self.present(card, animated: true)
        }
    }

    private var bookingURL: URL? { place.reserveURL ?? (place.reservable == true ? place.googleMapsURL : nil) }
    private var callURL: URL? { place.phone.flatMap { URL(string: "tel:\($0.filter { $0.isNumber || $0 == "+" })") } }

    private func render(fading: Bool = false) {
        name.text = tappedName ?? place.name
        bar.title = name.text
        // A place to eat or drink whose price hasn't come: a bar holds the place of it.
        let kinds = ([place.primaryType ?? ""] + (place.types ?? [])).joined(separator: " ")
        let priced = ["restaurant", "bar", "cafe", "coffee", "bakery", "food", "pub"].contains { kinds.contains($0) }
        let line = PlaceCell.metaLine(place, pending: detailsPending, priced: priced)
        if fading, lookup == .none, let old = meta.attributedText, old.length > 0, !old.isEqual(to: line) {
            UIView.transition(with: meta, duration: 0.22, options: [.transitionCrossDissolve, .allowUserInteraction]) { self.meta.attributedText = line }
        } else {
            meta.attributedText = line
        }
        let words = PlaceCell.statusLine(place, walk: sheet?.mapController?.walkText(to: place))
        // A subway station: the trains that stop there come first.
        let isStation = place.primaryType == "subway_station" || (place.types ?? []).contains("subway_station")
        let trains = isStation ? Subway.trains(at: place.coordinate) : []
        if trains.isEmpty {
            status.attributedText = words
        } else {
            let all = NSMutableAttributedString(), font = Theme.Font.secondary, size: CGFloat = 16
            for (i, t) in trains.enumerated() {
                let mark = NSTextAttachment()
                mark.image = Subway.sign(t.name, color: t.color, size: size)
                mark.bounds = CGRect(x: 0, y: (font.capHeight - size) / 2, width: size, height: size)
                if i > 0 { all.append(NSAttributedString(string: "\u{200A}", attributes: [.font: font, .kern: 1.5])) }
                all.append(NSAttributedString(attachment: mark))
            }
            if words.length > 0 { all.append(NSAttributedString(string: " · ", attributes: [.font: font, .foregroundColor: Theme.Color.textTertiary])) }
            all.append(words)
            status.attributedText = all
        }
        photos.photos = place.photos
        // On their way: the strip keeps its room, with shapes in it.
        let photosPending = detailsPending && place.photos.isEmpty && lookup == .none
        photos.isHidden = place.photos.isEmpty && !photosPending
        // (After it's unhidden: a hidden view's shapes wouldn't start breathing.)
        photos.pending = photosPending

        if lookup != .none {
            actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
            // Only a name so far (the buttons' row stays empty, so nothing moves when they come), or
            // for good: then directions, which need only the spot on the map.
            func note(_ text: String) -> NSAttributedString {
                NSAttributedString(string: text, attributes: [.font: Theme.Font.secondary, .foregroundColor: Theme.Color.textTertiary])
            }
            // Being looked up: the shapes of what's to come, with the two lines keeping their room.
            // Not found: only then the words.
            meta.attributedText = lookup == .pending ? note(" ") : nil
            status.attributedText = note(lookup == .pending ? " " : "No details for this place on Google Maps")
            if lookup == .missing {
                let b = directionsButton()
                (b as? DirectionsButton)?.show(symbol: "arrow.triangle.turn.up.right.diamond.fill", text: "Directions", animated: false) {}
                actions.addArrangedSubview(b)
            }
            clearDetails()
            if lookup == .pending { skeleton.show(animated: view.window != nil) } else { skeleton.hide(animated: true) }
            return
        }
        skeleton.hide(animated: view.window != nil)
        // The buttons: each is made once and kept (by what it does), so one that's showing never
        // blinks when the rest of the page is filled in.
        var wanted: [(id: String, make: () -> UIButton)] = [("directions", { [unowned self] in self.directionsButton() })]
        wanted.append(("save", { [unowned self] in
            Self.roundButton("Save", symbol: "star") { [weak self] in
                guard let self else { return }
                _ = Favorites.shared.toggle(self.place)
                self.render(fading: true)
            }
        }))
        // Sharing: always there, right after saving.
        wanted.append(("share", { [unowned self] in
            let b = Self.roundButton("Share", symbol: "square.and.arrow.up") { [weak self] in self?.share() }
            // The arrow's box sits low in its symbol: set up a little, it looks centered.
            b.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 6, trailing: 0)
            return b
        }))
        // Booking: the place's own booking page if its site has one; else, for a place Google says
        // takes reservations, its page on Google Maps, which has the button.
        // (Each of these is one button whatever it opens: where it goes is looked up when it's
        // tapped. Made anew for a new link, Reserve blinked when the booking page was found.)
        if bookingURL != nil {
            wanted.append(("reserve", { [unowned self] in
                Self.roundButton("Reserve", symbol: "calendar") { [weak self] in if let u = self?.bookingURL { UIApplication.shared.open(u) } }
            }))
        }
        if place.menuURL != nil {
            wanted.append(("menu", { [unowned self] in
                Self.roundButton("Menu", symbol: "menucard") { [weak self] in if let u = self?.place.menuURL { UIApplication.shared.open(u) } }
            }))
        }
        // One of Apple's places: its hours and photos are only to be had in Apple's own card.
        if ApplePlaces.isApple(place), lookup == .none {
            wanted.append(("applecard", { [unowned self] in
                Self.roundButton("Hours & more", symbol: "clock") { [weak self] in self?.showAppleCard() }
            }))
        }
        if callURL != nil {
            wanted.append(("call", { [unowned self] in
                Self.roundButton("Call", symbol: "phone") { [weak self] in if let u = self?.callURL { UIApplication.shared.open(u) } }
            }))
        }
        if place.website != nil {
            wanted.append(("website", { [unowned self] in
                Self.roundButton("Website", symbol: "safari") { [weak self] in if let u = self?.place.website { UIApplication.shared.open(u) } }
            }))
        }
        var have: [String: UIView] = [:]
        // Where each button stood, to slide it from there if a new one comes in before it.
        var stood: [ObjectIdentifier: CGFloat] = [:]
        for v in actions.arrangedSubviews {
            have[v.accessibilityIdentifier ?? ""] = v
            stood[ObjectIdentifier(v)] = v.frame.minX
        }
        var added: [UIView] = []
        if actions.arrangedSubviews.map({ $0.accessibilityIdentifier ?? "" }) != wanted.map(\.id) {
            actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for w in wanted {
                let b = have[w.id] ?? {
                    let b = w.make()
                    b.accessibilityIdentifier = w.id
                    // Each pill is as wide as its label, never stretched to share the row.
                    b.configuration?.titleLineBreakMode = .byClipping
                    b.titleLabel?.numberOfLines = 1
                    b.setContentHuggingPriority(.required, for: .horizontal)
                    b.setContentCompressionResistancePriority(.required, for: .horizontal)
                    added.append(b)
                    return b
                }()
                actions.addArrangedSubview(b)
            }
        }
        if let star = actions.arrangedSubviews.first(where: { $0.accessibilityIdentifier == "save" }) as? UIButton {
            let saved = Favorites.shared.contains(place)
            if (star.accessibilityValue == "Saved") != saved {
                let change = {
                    star.accessibilityValue = saved ? "Saved" : nil
                    star.configuration?.image = Theme.symbol(saved ? "star.fill" : "star", size: 15, weight: .semibold)
                    let tint = saved ? Theme.Color.star : Theme.Color.textPrimary
                    star.configuration?.imageColorTransformer = UIConfigurationColorTransformer { _ in tint }
                }
                if fading, !added.contains(star) {
                    // The star fills in place.
                    UIView.transition(with: star, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction], animations: change)
                } else {
                    change()
                }
            }
        }
        if fading, !added.isEmpty {
            // The buttons that were there slide over to make room, and the new ones grow into it.
            UIView.performWithoutAnimation {
                actions.superview?.layoutIfNeeded()
                for v in actions.arrangedSubviews {
                    if let x = stood[ObjectIdentifier(v)] {
                        v.transform = CGAffineTransform(translationX: x - v.frame.minX, y: 0)
                    } else {
                        v.alpha = 0
                        v.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
                    }
                }
            }
            UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.actions.arrangedSubviews.forEach { $0.transform = .identity }
            }
            UIView.animate(withDuration: 0.2, delay: 0.06, options: [.curveEaseOut, .allowUserInteraction]) { added.forEach { $0.alpha = 1 } }
        }

        updateDirections()
        fillDetails(animated: fading)
    }

    /// The details' blocks, by what each one shows. Filling the page in again keeps a block that's
    /// still wanted exactly as it is, and makes only what's new.
    private var blocks: [(key: String, view: UIView)] = []
    /// Pictures of blocks on their way out.
    private var ghosts: [UIView] = []
    /// A block that has to move further than this fades out where it was and in where it goes,
    /// rather than sliding past everything in between.
    private static let slideLimit: CGFloat = 160

    private func clearDetails() {
        ghosts.forEach { $0.removeFromSuperview() }
        ghosts = []
        blocks.forEach { $0.view.removeFromSuperview() }
        blocks = []
    }

    /// `animated`: more has come for the place that's showing. The blocks that stay slide to where
    /// they now belong, and the new ones fade in once those are out of the way. (Dissolving the
    /// whole section from one layout to the next showed both at once: the hours printed over the
    /// summary that had come in above them.)
    private func fillDetails(animated: Bool = false) {
        #if DEBUG
        // For screenshots of what's below the fold: DMAPS_SCROLL=<points>.
        if let y = ProcessInfo.processInfo.environment["DMAPS_SCROLL"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.scroll.contentOffset.y = y }
        }
        #endif
        var wanted: [(key: String, make: () -> UIView)] = []
        // What's said of the place, in one box: the description, then Google's AI on the place
        // (when there's no description written by a person) and on its reviews.
        let say = [place.summary, place.summary == nil ? place.aiSummary : nil, place.reviewSummary].compactMap { $0 }
        if !say.isEmpty {
            wanted.append(("say:" + say.joined(separator: "|"), {
                let s = UIStackView()
                s.axis = .vertical
                s.spacing = Theme.Space.s
                for t in say {
                    let l = UILabel.make(Theme.Font.body, Theme.Color.textPrimary, lines: 0)
                    l.text = t
                    s.addArrangedSubview(l)
                }
                return Self.card(s)
            }))
        }
        // One table for all the hours there are: being open first, then the kitchen, happy hour…
        var kinds: [(name: String, lines: [String])] = []
        if let hours = place.weekdayHours, !hours.isEmpty { kinds.append(("Open", hours)) }
        for other in place.otherHours ?? [] { kinds.append((other.kind, other.lines)) }
        if kinds.isEmpty, detailsPending {
            // On their way: a table's worth of room, so little moves when they come.
            wanted.append(("hours:pending", { [unowned self] in self.section("Hours", PlaceSkeleton.hours()) }))
        }
        if !kinds.isEmpty {
            let special = place.weekdayHours?.isEmpty == false ? place.specialDays ?? [] : []
            let key = "hours:" + kinds.map { $0.name + $0.lines.joined(separator: "\n") }.joined(separator: "|") + special.joined()
            wanted.append((key, { [unowned self] in self.section("Hours", self.hoursView(kinds, special: special)) }))
        }
        if let address = place.address {
            wanted.append(("address:" + address, { [unowned self] in self.section("Address", self.addressView(address)) }))
        }
        if !place.reviews.isEmpty {
            wanted.append(("reviews:\(Array(place.reviews.prefix(5)).hashValue)", { [unowned self] in self.section("Reviews", self.reviewsView()) }))
        }

        let old = blocks
        // Only what can be seen is worth moving: with the sheet half way up the details are below
        // the bottom of the screen, and are simply put in.
        let window = view.window
        func onScreen(_ r: CGRect) -> Bool { window.map { details.convert(r, to: nil).intersects($0.bounds) } ?? false }
        let moving = animated && !old.isEmpty && onScreen(details.bounds)
        if !moving {
            ghosts.forEach { $0.removeFromSuperview() }
            ghosts = []
        }
        guard old.map(\.key) != wanted.map(\.key) else {
            if !moving { old.forEach { $0.view.layer.removeAllAnimations(); $0.view.transform = .identity; $0.view.alpha = 1 } }
            return
        }
        let keep = Set(wanted.map(\.key))
        var was: [ObjectIdentifier: CGRect] = [:]
        var leaving: [UIView] = []
        var have: [String: UIView] = [:]
        for b in old {
            have[b.key] = b.view
            if moving { was[ObjectIdentifier(b.view)] = b.view.frame }
        }
        UIView.performWithoutAnimation {
            for b in old {
                details.removeArrangedSubview(b.view)
                guard !keep.contains(b.key) else { continue }
                if moving, let at = was[ObjectIdentifier(b.view)] {
                    // On its way out: the block itself stays where it stood, out of the stack's hands,
                    // and fades away there. (No snapshot views here: each asks the render server for a
                    // picture and holds the main thread until it comes, 10 ms on a phone.)
                    b.view.translatesAutoresizingMaskIntoConstraints = true
                    b.view.frame = at
                    leaving.append(b.view)
                } else {
                    b.view.removeFromSuperview()
                }
            }
            blocks = wanted.map { ($0.key, have[$0.key] ?? $0.make()) }
            for b in blocks {
                b.view.layer.removeAllAnimations()
                b.view.transform = .identity
                b.view.alpha = 1
                details.addArrangedSubview(b.view)
            }
            if moving { view.layoutIfNeeded() }
        }
        guard moving else { return }

        var sliding: [UIView] = [], fresh: [UIView] = []
        // A picture that's fading out where its block used to be goes along with the block above
        // it, so that one doesn't slide over it.
        var drifting: [(UIView, CGFloat)] = []
        var carried: CGFloat = 0
        for b in blocks {
            guard let from = was[ObjectIdentifier(b.view)] else { fresh.append(b.view); continue }
            let dy = from.minY - b.view.frame.minY
            guard abs(dy) > 0.5 else { carried = 0; continue }
            if abs(dy) <= Self.slideLimit {
                b.view.transform = CGAffineTransform(translationX: 0, y: dy)
                sliding.append(b.view)
                carried = -dy
            } else {
                if onScreen(from) {
                    let shot = Self.picture(of: b.view)
                    shot.frame = from
                    leaving.append(shot)
                    drifting.append((shot, carried))
                }
                fresh.append(b.view)
            }
        }
        for shot in leaving {
            shot.isUserInteractionEnabled = false
            details.addSubview(shot)
            ghosts.append(shot)
        }
        UIView.animate(withDuration: 0.12, delay: 0, options: .curveEaseIn) { leaving.forEach { $0.alpha = 0 } } completion: { [weak self] _ in
            leaving.forEach { $0.removeFromSuperview() }
            self?.ghosts.removeAll { g in leaving.contains { $0 === g } }
        }
        UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            sliding.forEach { $0.transform = .identity }
            drifting.forEach { $0.0.transform = CGAffineTransform(translationX: 0, y: $0.1) }
        }
        fresh.forEach { $0.alpha = 0 }
        UIView.animate(withDuration: 0.22, delay: sliding.isEmpty ? 0.04 : 0.13, options: [.curveEaseOut, .allowUserInteraction]) {
            fresh.forEach { $0.alpha = 1 }
        }
    }

    /// A picture of a block as it looks now, drawn here from its layers.
    private static func picture(of v: UIView) -> UIView {
        let renderer = UIGraphicsImageRenderer(bounds: v.bounds, format: UIGraphicsImageRendererFormat(for: v.traitCollection))
        return UIImageView(image: renderer.image { v.layer.render(in: $0.cgContext) })
    }

    // MARK: Actions

    /// The way there last chosen, and how long it takes: a tap goes straight to those directions,
    /// and a long press offers the other ways (the one picked is then the one remembered).
    private func directionsButton() -> UIButton {
        let b = DirectionsButton { [weak self] in
            guard let self else { return }
            self.go(Travel.chosen)
        }
        b.accessibilityLabel = "Directions"
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(directionsHeld(_:)))
        hold.minimumPressDuration = 0.3
        b.addGestureRecognizer(hold)
        return b
    }

    @objc private func directionsHeld(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let b = g.view else { return }
        Haptics.select()
        ChromeMenu.present(directionsMenu(), from: b)
    }

    /// A way of getting there, as the directions button offers them.
    enum Travel: String, CaseIterable {
        case walk, transit, drive, google

        static var chosen: Travel {
            get { UserDefaults.standard.string(forKey: "travel").flatMap(Travel.init(rawValue:)) ?? .walk }
            set { UserDefaults.standard.set(newValue.rawValue, forKey: "travel") }
        }
        var symbol: String {
            switch self {
            case .walk: return "figure.walk"
            case .transit, .google: return "tram.fill"
            case .drive: return "car.fill"
            }
        }
        var kind: MKDirectionsTransportType {
            switch self {
            case .walk: return .walking
            case .transit, .google: return .transit
            case .drive: return .automobile
            }
        }
        var appleMode: String {
            switch self {
            case .walk: return MKLaunchOptionsDirectionsModeWalking
            case .transit, .google: return MKLaunchOptionsDirectionsModeTransit
            case .drive: return MKLaunchOptionsDirectionsModeDriving
            }
        }
    }

    private func go(_ how: Travel) {
        if how == .google, let url = URL(string: "comgooglemaps://"), UIApplication.shared.canOpenURL(url) {
            let q = place.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if let u = URL(string: "comgooglemaps://?daddr=\(q)&center=\(place.latitude),\(place.longitude)&directionsmode=transit") {
                UIApplication.shared.open(u)
                return
            }
        }
        if how == .google, let web = place.googleMapsURL { UIApplication.shared.open(web); return }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: place.coordinate))
        item.name = tappedName ?? place.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: how.appleMode])
    }

    /// How long each way takes to each place asked about so far (seconds; Apple's own figure, by
    /// its routes, the same as its Maps shows).
    private static var times: [String: TimeInterval] = [:]
    private var timing: Task<Void, Never>?

    /// The ways whose time couldn't be had (no route, or no knowing where we are): the button then
    /// just says "Directions".
    private static var untimed: Set<String> = []
    private var travelKey: String { "\(place.id)|\(Travel.chosen.kind.rawValue)" }

    /// The button shows the chosen way's symbol at once, with a bar where its time will be until
    /// Apple has worked that out.
    private func updateDirections() {
        let how = Travel.chosen, key = travelKey
        let known = Self.times[key] != nil || Self.untimed.contains(key) || PlacesAPI.isDemo
        if let b = actions.arrangedSubviews.first(where: { $0.accessibilityIdentifier == "directions" }) as? DirectionsButton {
            let text = Self.times[key].map(Self.timeText) ?? (known ? "Directions" : nil)
            b.show(symbol: how.symbol, text: text, animated: b.window != nil) { [weak self] in self?.actions.superview?.layoutIfNeeded() }
        }
        guard !known, timingKey != key else { return }
        timing?.cancel()
        timingKey = key
        let to = place.coordinate
        timing = Task { [weak self] in
            let ask = MKDirections.Request()
            ask.source = MKMapItem.forCurrentLocation()
            ask.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
            ask.transportType = how.kind
            #if DEBUG
            // DMAPS_ETA=<seconds>: that time, without asking Apple (which stops answering a simulator
            // that has asked a lot).
            let fake = ProcessInfo.processInfo.environment["DMAPS_ETA"].flatMap(Double.init)
            let eta = fake != nil ? fake : await Self.travelTime(ask)
            #else
            let eta = await Self.travelTime(ask)
            #endif
            #if DEBUG
            // DMAPS_SLOW=<seconds>: the time comes late, to watch the bar that waits for it.
            if let w = ProcessInfo.processInfo.environment["DMAPS_SLOW"].flatMap(Double.init) { try? await Task.sleep(for: .seconds(w)) }
            #endif
            guard !Task.isCancelled else { return }
            if let eta { Self.times[key] = eta } else {
                Self.untimed.insert(key)
                DispatchQueue.main.asyncAfter(deadline: .now() + 45) { Self.untimed.remove(key) }
            }
            guard let self, self.timingKey == key else { return }
            self.timingKey = nil
            if self.travelKey == key { self.updateDirections() }
        }
    }
    private var timingKey: String?

    /// Apple's time for a trip, or nil if it has none, or hasn't answered in five seconds. (It
    /// sometimes never answers at all, with too many asked in a minute for one, and cancelling the
    /// request doesn't end the wait either: so the wait is ended here.) Asked again another time.
    private static func travelTime(_ ask: MKDirections.Request) async -> TimeInterval? {
        await withCheckedContinuation { (done: CheckedContinuation<TimeInterval?, Never>) in
            let directions = MKDirections(request: ask)
            let answered = LockedBox(false)
            func finish(_ t: TimeInterval?) {
                var first = false
                answered.change { if !$0 { $0 = true; first = true } }
                if first { done.resume(returning: t) }
            }
            directions.calculateETA { response, error in
                if let error { debugMark("eta failed: \(error.localizedDescription)") }
                finish(response?.expectedTravelTime)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                if !answered.value { debugMark("eta: no answer"); directions.cancel() }
                finish(nil)
            }
        }
    }

    private static func timeText(_ seconds: TimeInterval) -> String {
        let m = max(1, Int((seconds / 60).rounded()))
        return m < 60 ? "\(m)m" : m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m"
    }

    private func directionsMenu() -> [MenuSection] {
        func pick(_ how: Travel) {
            Travel.chosen = how
            updateDirections()
            go(how)
        }
        var google: [MenuEntry] = []
        if let url = URL(string: "comgooglemaps://"), UIApplication.shared.canOpenURL(url) {
            google.append(MenuEntry(title: "Google Maps", subtitle: "Transit", symbol: "arrow.up.forward.app") { pick(.google) })
        } else if place.googleMapsURL != nil {
            google.append(MenuEntry(title: "Google Maps", subtitle: "In Safari", symbol: "arrow.up.forward.app") { pick(.google) })
        }
        return [
            MenuSection([
                MenuEntry(title: "Subway", subtitle: "Apple Maps", symbol: "tram") { pick(.transit) },
                MenuEntry(title: "Walk", subtitle: "Apple Maps", symbol: "figure.walk") { pick(.walk) },
                MenuEntry(title: "Drive", subtitle: "Apple Maps", symbol: "car") { pick(.drive) },
            ]),
            MenuSection(google),
        ]
    }

    /// The place's link on Google Maps: by Google's id for it, which opens the place itself (in the
    /// app, for someone who has it); one of Apple's places goes by its name at its spot.
    private var shareURL: URL? {
        var c = URLComponents(string: "https://www.google.com/maps/search/")
        var q = [URLQueryItem(name: "api", value: "1")]
        if ApplePlaces.isApple(place) {
            q.append(URLQueryItem(name: "query", value: "\(place.name) \(place.latitude),\(place.longitude)"))
        } else {
            q.append(URLQueryItem(name: "query", value: place.name))
            q.append(URLQueryItem(name: "query_place_id", value: place.id))
        }
        c?.queryItems = q
        return c?.url ?? place.googleMapsURL
    }

    private func share() {
        guard let url = shareURL else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let from = actions.arrangedSubviews.first(where: { $0.accessibilityIdentifier == "share" }) {
            sheet.popoverPresentationController?.sourceView = from
        }
        present(sheet, animated: true)
    }

    /// A quiet round button for the other actions: just the symbol, on the faint fill. (`name` is
    /// what it's called, for VoiceOver and the tests.)
    static func roundButton(_ name: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        var c = UIButton.Configuration.filled()
        c.image = Theme.symbol(symbol, size: 16, weight: .semibold)
        c.baseBackgroundColor = Theme.Color.panel
        c.background.strokeColor = Theme.Color.panelBorder
        c.background.strokeWidth = 1 / UIScreen.main.scale
        c.baseForegroundColor = Theme.Color.textPrimary
        c.cornerStyle = .capsule
        c.contentInsets = .zero
        let b = UIButton(configuration: c, primaryAction: UIAction { _ in Haptics.tap(); action() })
        b.accessibilityLabel = name
        b.heightAnchor.constraint(equalToConstant: Theme.Size.control).isActive = true
        b.widthAnchor.constraint(equalToConstant: Theme.Size.control).isActive = true
        return b
    }

    /// A box on the faint fill, like the hours' table, with what's in it set in from its edges.
    static func card(_ content: UIView) -> UIView {
        let v = PanelView()
        content.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(content)
        let pad = Theme.Space.m
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: v.topAnchor, constant: pad),
            content.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -pad),
            content.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: pad),
            content.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -pad),
        ])
        return v
    }

    // MARK: Sections

    private func section(_ title: String, _ body: UIView) -> UIView {
        let header = UILabel.make(Theme.Font.secondaryStrong, Theme.Color.textTertiary)
        header.text = title.uppercased()
        // Set in a little: it sits over boxes with rounded corners, and flush left it looked off.
        let nudge = UIStackView(arrangedSubviews: [header])
        nudge.isLayoutMarginsRelativeArrangement = true
        nudge.layoutMargins = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        let s = BleedStack(arrangedSubviews: [nudge, body])
        s.axis = .vertical
        s.spacing = Theme.Space.s
        return s
    }

    /// The week's hours as a table, today in bold. `kinds`: what the hours are for ("Open",
    /// "Kitchen", "Happy hour"…), each with Google's lines ("Monday: 7:00 AM – 7:00 PM"); with more
    /// than one, a row of choices above the table picks which is shown.
    /// `special`: dates in the coming week ("2026-12-25") whose opening hours aren't the usual ones; those days say so.
    private func hoursView(_ kinds: [(name: String, lines: [String])], special: [String] = []) -> UIView {
        // Each row is the next day with that name, counting from today.
        var marked: Set<Int> = []
        if !special.isEmpty {
            let cal = Calendar.current, f = DateFormatter()
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            for ahead in 0..<7 {
                guard let d = cal.date(byAdding: .day, value: ahead, to: Date()), special.contains(f.string(from: d)) else { continue }
                marked.insert((cal.component(.weekday, from: d) + 5) % 7)
            }
        }
        let v = HoursView(kinds: kinds.map { HoursView.Kind(name: $0.name, lines: $0.lines) }, marked: marked)
        v.relayout = { [weak self] in self?.view.layoutIfNeeded() }
        return v
    }

    private func addressView(_ address: String) -> UIView {
        var c = UIButton.Configuration.plain()
        c.title = address
        c.contentInsets = .zero
        c.titleAlignment = .leading
        c.baseForegroundColor = Theme.Color.textPrimary
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var a = $0; a.font = Theme.Font.body; return a }
        c.titleLineBreakMode = .byWordWrapping
        c.image = Theme.symbol("doc.on.doc", size: 15, weight: .medium)
        c.imagePlacement = .trailing
        c.imagePadding = Theme.Space.m
        c.imageColorTransformer = UIConfigurationColorTransformer { _ in Theme.Color.textTertiary }
        let pad = Theme.Space.m
        c.contentInsets = NSDirectionalEdgeInsets(top: pad, leading: pad, bottom: pad, trailing: pad)
        c.background.backgroundColor = Theme.Color.panel
        c.background.strokeColor = Theme.Color.panelBorder
        c.background.strokeWidth = 1 / UIScreen.main.scale
        c.background.cornerRadius = Theme.Radius.m
        let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
            UIPasteboard.general.string = address
            Haptics.tap()
            if let v = self?.view { Toast.show("Address copied", symbol: "doc.on.doc.fill", in: v) }
        })
        b.contentHorizontalAlignment = .fill
        b.accessibilityLabel = "Copy address"
        return b
    }

    private func reviewsView() -> UIView {
        let s = UIStackView()
        s.axis = .vertical
        s.spacing = Theme.Space.s
        for r in place.reviews.prefix(5) {
            let head = NSMutableAttributedString(attributedString: Theme.stars(r.rating, empty: max(0, 5 - r.rating), font: Theme.Font.secondary, color: Theme.Color.star))
            head.append(NSAttributedString(string: "  \(r.author) · \(r.when)",
                                           attributes: [.foregroundColor: Theme.Color.textTertiary, .font: Theme.Font.secondary]))
            let top = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary)
            top.attributedText = head
            let body = UILabel.make(Theme.Font.body, Theme.Color.textPrimary, lines: 5)
            // Blank lines taken out: the fifth line of five could be one, which left a gap in the box.
            body.text = r.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            let tap = UITapGestureRecognizer(target: self, action: #selector(expand(_:)))
            body.isUserInteractionEnabled = true
            body.addGestureRecognizer(tap)
            let one = UIStackView(arrangedSubviews: [top, body])
            one.axis = .vertical
            one.spacing = Theme.Space.xs
            s.addArrangedSubview(Self.card(one))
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
}

/// The directions button: the way of going's symbol and how long it takes.
///
/// Its width is worked out here and set outright: the same margin left of the symbol and right of
/// the time, whatever they are. Until the time is known a bar stands in its place, about as wide
/// as a time, so the button changes little or not at all when the time comes; what change there is
/// is one animation, with the fade from bar to time.
/// The symbol and the words are views of its own, not the button configuration's (changing a
/// configuration's title drew its image out of place for a few frames), and the words are never
/// held to a width, so they can't be cut short.
final class DirectionsButton: UIButton {
    private static let margin: CGFloat = 18, gap: CGFloat = 7, barWidth: CGFloat = 30
    /// About what it comes to with a short time: the room kept for it before it's made.
    static let width: CGFloat = 88
    private let icon = UIImageView()
    private let words = UILabel.make(Theme.Font.bodyStrong, .white)
    private let bar = UIView()
    private let fill = UIView()
    private var symbol = ""
    private var text: String?
    private var waiting = false
    private lazy var wide = widthAnchor.constraint(equalToConstant: Self.width)
    private lazy var iconWide = icon.widthAnchor.constraint(equalToConstant: 16)

    convenience init(action: @escaping () -> Void) {
        var c = UIButton.Configuration.filled()
        c.baseBackgroundColor = Theme.Color.accent
        c.cornerStyle = .capsule
        self.init(configuration: c, primaryAction: UIAction { _ in Haptics.tap(); action() })
        translatesAutoresizingMaskIntoConstraints = false
        icon.tintColor = .white
        icon.contentMode = .center
        words.lineBreakMode = .byClipping
        // The bar's own alpha is for coming and going; what breathes is the fill inside it.
        fill.backgroundColor = UIColor(white: 1, alpha: 0.45)
        fill.layer.cornerRadius = 4
        fill.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bar.addSubview(fill)
        bar.alpha = 0
        for v in [icon, bar] {
            v.isUserInteractionEnabled = false
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        // The words are placed by hand (see layoutSubviews), outside any animation.
        words.isUserInteractionEnabled = false
        addSubview(words)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Theme.Size.control),
            wide,
            iconWide,
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.margin),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Self.gap),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.widthAnchor.constraint(equalToConstant: Self.barWidth),
            bar.heightAnchor.constraint(equalToConstant: 11),
        ])
    }

    /// The words sit in one spot, at their own size, and are put there without animation: when the
    /// button's width was animated they came sliding in with it. All they ever do is fade.
    override func layoutSubviews() {
        super.layoutSubviews()
        placeWords()
    }

    private func placeWords() {
        UIView.performWithoutAnimation {
            let size = words.intrinsicContentSize
            let x = Self.margin + iconWide.constant + Self.gap
            words.frame = CGRect(x: x, y: ((bounds.height - size.height) / 2).rounded(), width: ceil(size.width), height: size.height)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // (An animation doesn't outlive being off screen.)
        if window != nil, waiting { PlaceSkeleton.breathe(fill.layer) }
    }

    /// The width for what's showing: margin, symbol, gap, the time (or the bar), margin.
    private func fit() {
        let inside = text.map { ceil(($0 as NSString).size(withAttributes: [.font: words.font as Any]).width) } ?? Self.barWidth
        wide.constant = Self.margin + iconWide.constant + Self.gap + inside + Self.margin
    }

    /// `text` nil: not known yet. `layout`: lays out whatever the button stands in, inside the
    /// animation, when its width changes.
    func show(symbol: String, text: String?, animated: Bool, layout: @escaping () -> Void = {}) {
        let first = self.symbol.isEmpty
        var changed = false
        if symbol != self.symbol {
            self.symbol = symbol
            let image = Theme.symbol(symbol, size: 15, weight: .semibold)
            icon.image = image
            iconWide.constant = ceil(image?.size.width ?? 16)
            changed = true
        }
        let textChanged = first || text != self.text || (text == nil) != waiting
        guard changed || textChanged else { return }
        self.text = text
        let was = wide.constant
        fit()
        let resized = abs(wide.constant - was) > 0.5
        func settle() {
            guard resized else { return }
            if animated, !first {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState], animations: layout)
            } else {
                UIView.performWithoutAnimation(layout)
            }
        }
        guard textChanged else { return settle() }
        // From wherever a fade in progress has got to.
        func hold(_ v: UIView) {
            if let now = v.layer.presentation()?.opacity { v.alpha = CGFloat(now) }
            v.layer.removeAllAnimations()
        }
        hold(words); hold(bar)
        guard let text else {
            waiting = true
            words.alpha = 0
            words.text = nil
            PlaceSkeleton.breathe(fill.layer)
            settle()
            // The bar comes up gently, after a beat: a time that's in within a moment (most are)
            // takes its place before the bar has shown at all.
            UIView.animate(withDuration: 0.3, delay: 0.2, options: [.curveEaseOut, .allowUserInteraction]) { self.bar.alpha = 1 }
            return
        }
        let wasWaiting = waiting
        waiting = false
        words.text = text
        placeWords()
        settle()
        guard animated, wasWaiting, !first else {
            words.alpha = 1
            bar.alpha = 0
            fill.layer.removeAnimation(forKey: "breathe")
            return
        }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.bar.alpha = 0
            self.words.alpha = 1
        } completion: { _ in
            if !self.waiting { self.fill.layer.removeAnimation(forKey: "breathe") }
        }
    }
}
