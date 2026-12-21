import MapKit
import UIKit

/// One place: photos first (they show the vibe), then the facts you act on, then hours and reviews.
final class PlaceViewController: UIViewController, SheetPage {
    private(set) var place: Place
    private weak var sheet: SheetController?
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private var bar: TopBar!
    private var sheetBar: SheetBar!
    private var openness: CGFloat = 1
    private let photos = PhotoStrip()
    private let name = UILabel.make(Theme.Font.title, Theme.Color.textPrimary, lines: 0)
    private let meta = UILabel.make(Theme.Font.secondary, Theme.Color.textSecondary, lines: 0)
    private let status = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary, lines: 0)
    private let actions = UIStackView()
    private let details = UIStackView()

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

        sheetBar = SheetBar(in: self)
        bar = sheetBar.bar
        // The name is the bar's title, not a heading in the page.
        name.isHidden = true
        bar.titleLabel.numberOfLines = 2
        bar.titleLabel.lineBreakMode = .byTruncatingTail
        let back: [TopBar.Item] = navigationController?.viewControllers.first === self ? []
            : [.button("chevron.left", "Back") { [weak self] in self?.navigationController?.popViewController(animated: true) }]
        bar.set(left: back, right: [.button("xmark", "Close") { [weak self] in self?.sheet?.close() }])

        // (A page made ahead of time gets the buttons every place has, and asks for nothing.)
        render()
        if !blank { begin() }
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
        // Fetched before, and not long ago: it's all showing already.
        guard !DetailsCache.shared.isFresh(place.id) else { return findLinks() }
        let turn = self.turn
        Task { [weak self] in
            guard let self else { return }
            do {
                let full = try await PlacesAPI.details(self.place)
                DetailsCache.shared.store(full)
                guard self.turn == turn else { return }
                await self.stillness()
                guard self.turn == turn, full != self.place else { return }
                self.place = full
                Favorites.shared.refresh(full)
                self.render(fading: true)
                self.findLinks()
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

    /// `fading`: the page is showing and more has come for the same place (its details, or the star
    /// was tapped): what's new fades in, and what's there already is left as it is.
    private func render(fading: Bool = false) {
        name.text = tappedName ?? place.name
        bar.title = name.text
        meta.attributedText = PlaceCell.metaLine(place)
        status.attributedText = PlaceCell.statusLine(place, walk: sheet?.mapController?.walkText(to: place))
        photos.photos = place.photos
        photos.isHidden = place.photos.isEmpty

        if lookup != .none {
            actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
            // Only a name so far (the buttons' row stays empty, so nothing moves when they come), or
            // for good: then directions, which need only the spot on the map.
            func note(_ text: String) -> NSAttributedString {
                NSAttributedString(string: text, attributes: [.font: Theme.Font.secondary, .foregroundColor: Theme.Color.textTertiary])
            }
            meta.attributedText = nil
            status.attributedText = note(lookup == .pending ? "Looking it up…" : "No details for this place on Google Maps")
            if lookup == .missing { actions.addArrangedSubview(directionsButton()) }
            clearDetails()
            return
        }
        // The buttons: each is made once and kept (by what it does), so one that's showing never
        // blinks when the rest of the page is filled in.
        var wanted: [(id: String, make: () -> UIButton)] = [("directions", { [unowned self] in self.directionsButton() })]
        wanted.append(("save", { [unowned self] in
            Self.secondaryPill("Save", symbol: "star") { [weak self] in
                guard let self else { return }
                let now = Favorites.shared.toggle(self.place)
                Toast.show(now ? "Saved" : "Removed from Saved", symbol: now ? "star.fill" : "star.slash.fill", in: self.view)
                self.render(fading: true)
            }
        }))
        // Booking: the place's own booking page if its site has one; else, for a place Google says
        // takes reservations, its page on Google Maps, which has the button.
        if let book = place.reserveURL ?? (place.reservable == true ? place.googleMapsURL : nil) {
            wanted.append(("reserve:\(book)", { Self.secondaryPill("Reserve", symbol: "calendar") { UIApplication.shared.open(book) } }))
        }
        if let menu = place.menuURL {
            wanted.append(("menu:\(menu)", { Self.secondaryPill("Menu", symbol: "menucard") { UIApplication.shared.open(menu) } }))
        }
        if let phone = place.phone, let url = URL(string: "tel:\(phone.filter { $0.isNumber || $0 == "+" })") {
            wanted.append(("call:\(url)", { Self.secondaryPill("Call", symbol: "phone") { UIApplication.shared.open(url) } }))
        }
        if let site = place.website {
            wanted.append(("website:\(site)", { Self.secondaryPill("Website", symbol: "safari") { UIApplication.shared.open(site) } }))
        }
        var have: [String: UIView] = [:]
        for v in actions.arrangedSubviews { have[v.accessibilityIdentifier ?? ""] = v }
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
            if (star.configuration?.title == "Saved") != saved {
                let change = {
                    star.configuration?.title = saved ? "Saved" : "Save"
                    star.configuration?.image = Theme.symbol(saved ? "star.fill" : "star", size: 15, weight: .semibold)
                    let tint = saved ? Theme.Color.labelPalette[2] : Theme.Color.textPrimary
                    star.configuration?.imageColorTransformer = UIConfigurationColorTransformer { _ in tint }
                }
                if fading, !added.contains(star) {
                    // The star fills in place; the buttons after it slide over as the word gets longer.
                    UIView.transition(with: star, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction], animations: change)
                    UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                                   options: [.allowUserInteraction]) { self.actions.superview?.layoutIfNeeded() }
                } else {
                    change()
                }
            }
        }
        if fading, !added.isEmpty {
            UIView.performWithoutAnimation { actions.superview?.layoutIfNeeded() }
            added.forEach { $0.alpha = 0 }
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { added.forEach { $0.alpha = 1 } }
        }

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
        if let summary = place.summary {
            wanted.append(("summary:" + summary, {
                let l = UILabel.make(Theme.Font.body, Theme.Color.textPrimary, lines: 0)
                l.text = summary
                return l
            }))
        }
        // Google's AI on the place (when there's no summary written by a person) and on its reviews,
        // with the line Google asks for under them.
        let ai = [place.summary == nil ? place.aiSummary : nil, place.reviewSummary].compactMap { $0 }
        if !ai.isEmpty {
            let credit = place.aiCredit ?? "Summarized by Google's AI"
            wanted.append(("ai:" + ai.joined(separator: "|"), { [unowned self] in
                let s = UIStackView()
                s.axis = .vertical
                s.spacing = Theme.Space.s
                for t in ai {
                    let l = UILabel.make(Theme.Font.body, Theme.Color.textPrimary, lines: 0)
                    l.text = t
                    s.addArrangedSubview(l)
                }
                let c = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary, lines: 0)
                c.text = credit
                s.addArrangedSubview(c)
                return self.section("What people say", s)
            }))
        }
        // One table for all the hours there are: being open first, then the kitchen, happy hour…
        var kinds: [(name: String, lines: [String])] = []
        if let hours = place.weekdayHours, !hours.isEmpty { kinds.append(("Open", hours)) }
        for other in place.otherHours ?? [] { kinds.append((other.kind, other.lines)) }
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
        let credit = footerText
        wanted.append(("footer:" + credit, { [unowned self] in self.footer(credit) }))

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
        item.name = tappedName ?? place.name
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
        let table = UIStackView()
        table.axis = .vertical
        table.backgroundColor = Theme.Color.surface
        table.layer.cornerRadius = Theme.Radius.m
        table.layer.cornerCurve = .continuous
        table.clipsToBounds = true
        // Google lists Monday first; Calendar's weekday is 1 = Sunday.
        let today = (Calendar.current.component(.weekday, from: Date()) + 5) % 7
        func fill(_ kind: Int) {
            table.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for (i, line) in kinds[kind].lines.enumerated() {
                let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let isToday = i == today
                let ink = isToday ? Theme.Color.textPrimary : Theme.Color.textSecondary
                let day = UILabel.make(isToday ? Theme.Font.secondaryStrong : Theme.Font.secondary, ink)
                day.text = parts.first
                let left = UIStackView(arrangedSubviews: [day])
                left.axis = .vertical
                left.spacing = Theme.Space.xxs
                if kind == 0, marked.contains(i) {
                    let note = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary)
                    note.text = "Holiday hours"
                    left.addArrangedSubview(note)
                }
                let time = UILabel.make(isToday ? Theme.Font.secondaryDigitsStrong : Theme.Font.secondaryDigits, ink, lines: 0)
                time.text = parts.count > 1 ? parts[1].replacingOccurrences(of: ", ", with: "\n") : ""
                time.textAlignment = .right
                left.setContentHuggingPriority(.required, for: .horizontal)
                left.setContentCompressionResistancePriority(.required, for: .horizontal)
                let row = UIStackView(arrangedSubviews: [left, time])
                row.alignment = .top
                row.spacing = Theme.Space.m
                row.isLayoutMarginsRelativeArrangement = true
                row.layoutMargins = UIEdgeInsets(top: Theme.Space.s + 1, left: Theme.Space.m, bottom: Theme.Space.s + 1, right: Theme.Space.m)
                if i > 0 {
                    let line = UIView()
                    line.backgroundColor = Theme.Color.separator
                    line.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale).isActive = true
                    table.addArrangedSubview(line)
                }
                table.addArrangedSubview(row)
            }
        }
        fill(0)
        guard kinds.count > 1 else { return table }

        let picker = UIStackView()
        picker.spacing = Theme.Space.xs
        var chips: [UIButton] = []
        func mark(_ on: Int) {
            for (i, b) in chips.enumerated() {
                b.configuration?.baseBackgroundColor = i == on ? Theme.Color.selection : .clear
                b.configuration?.baseForegroundColor = i == on ? Theme.Color.textPrimary : Theme.Color.textSecondary
                b.accessibilityTraits = i == on ? [.button, .selected] : .button
            }
        }
        for (i, kind) in kinds.enumerated() {
            var c = UIButton.Configuration.filled()
            c.title = kind.name
            c.cornerStyle = .capsule
            c.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: Theme.Space.m, bottom: 6, trailing: Theme.Space.m)
            c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var a = $0; a.font = Theme.Font.secondaryStrong; return a }
            let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in
                mark(i)
                UIView.performWithoutAnimation { fill(i) }
                // The table may have grown or shrunk: what's under it moves with it.
                UIView.animate(withDuration: Theme.Motion.quick) { self?.view.layoutIfNeeded() }
            })
            chips.append(b)
            picker.addArrangedSubview(b)
        }
        mark(0)
        // Scrolls sideways if there are more kinds than fit.
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.addSubview(picker)
        picker.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            picker.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            picker.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            picker.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            picker.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        let s = UIStackView(arrangedSubviews: [scroll, table])
        s.axis = .vertical
        s.spacing = Theme.Space.s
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
    private var footerText: String {
        var text = PlacesAPI.isDemo ? "Sample data" : "Place data and photos from Google"
        if let author = place.photos.first?.author { text += " · Photo: \(author)" }
        return text
    }

    private func footer(_ text: String) -> UIView {
        let l = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary, lines: 0)
        l.text = text
        return l
    }
}
