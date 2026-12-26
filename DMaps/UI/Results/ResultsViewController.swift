import UIKit

/// The list in the sheet: search results or saved places, styled like DMail's mailbox rows.
final class ResultsViewController: UIViewController, SheetPage, UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching {
    enum State {
        case loading(String)
        case places(title: String, [Place])
        case failed(String)
        case saved(String?)   // a Google Maps list, or all saved places
    }

    weak var sheet: SheetController?
    private let table = UITableView(frame: .zero, style: .plain)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let message = UILabel.make(Theme.Font.secondary, Theme.Color.textSecondary, lines: 0)
    private var bar: TopBar!
    private var sheetBar: SheetBar!
    private var openness: CGFloat = 1
    private var places: [Place] = []
    private var state = State.loading("")

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.prefetchDataSource = self
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.accessibilityIdentifier = SheetController.scrollID
        table.register(PlaceCell.self, forCellReuseIdentifier: PlaceCell.id)
        view.addSubview(table)
        table.pinEdges(to: view)

        message.textAlignment = .center
        for v in [spinner, message] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Theme.Space.xxl),
            message.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Theme.Space.xxxl),
            message.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Theme.Space.xxxl),
            message.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Theme.Space.xl),
        ])

        sheetBar = SheetBar(in: self)
        bar = sheetBar.bar
        bar.set(left: [], right: [.button("xmark", "Close") { [weak self] in self?.sheet?.close() }])
        NotificationCenter.default.addObserver(forName: Favorites.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if case .saved = self.state { self.render() } else { self.table.reloadData() }
            }
        }
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        table.releaseSelection(alongside: transitionCoordinator)
    }

    func setOpenness(_ p: CGFloat, side: CGFloat) {
        openness = p
        guard isViewLoaded else { return }
        sheetBar.set(p, side: side)
        table.alpha = p
    }

    func show(_ s: State) {
        state = s
        if isViewLoaded { render() }
    }

    private func render() {
        spinner.stopAnimating()
        message.isHidden = true
        switch state {
        case .loading(let q):
            bar.title = q.capitalizedFirst
            places = []
            spinner.startAnimating()
        case .places(let title, let list):
            bar.title = list.isEmpty ? title.capitalizedFirst : "\(title.capitalizedFirst) · \(list.count)"
            places = list
        case .failed(let err):
            bar.title = "Couldn't search"
            places = []
            showMessage(err)
        case .saved(let list):
            places = Favorites.shared.places.filter { list == nil || ($0.lists ?? []).contains(list!) }
            bar.title = "\(list ?? "Saved") · \(places.count)"
            if places.isEmpty { showMessage("Places you save show up here, and as pins on the map.") }
        }
        table.reloadData()
        if !places.isEmpty { table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false) }
    }

    private func showMessage(_ text: String) {
        message.text = text
        message.isHidden = false
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { places.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: PlaceCell.id, for: indexPath) as! PlaceCell
        let p = places[indexPath.row]
        cell.configure(p, walk: sheet?.mapController?.walkText(to: p))
        return cell
    }

    /// Rows about to scroll into view: their photos are read ahead, to be there when the row is.
    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        PlaceCell.warm(indexPaths.compactMap { places.indices.contains($0.row) ? places[$0.row] : nil })
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        // The row stays lit while its page comes over it, and lets go when the list is back.
        sheet?.mapController?.open(places[indexPath.row], centered: true)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let p = places[indexPath.row]
        let saved = Favorites.shared.contains(p)
        let a = UIContextualAction(style: .normal, title: saved ? "Remove" : "Save") { _, _, done in
            Haptics.tap()
            Favorites.shared.toggle(p)
            done(true)
        }
        a.image = Theme.symbol(saved ? "star.slash" : "star", size: 17, weight: .semibold)
        a.backgroundColor = saved ? Theme.Color.textTertiary : Theme.Color.star
        return UISwipeActionsConfiguration(actions: [a])
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - Row

/// Name on top (body), then rating · price · category, then open status · walking time; under that,
/// a strip of the place's photos that scrolls sideways. Used for search results, saved lists and the
/// saved places that match while typing.
final class PlaceCell: UITableViewCell, UIScrollViewDelegate {
    static let id = "PlaceCell"
    private let name = UILabel.make(Theme.Font.body, Theme.Color.textPrimary)
    private let meta = UILabel.make(Theme.Font.secondary, Theme.Color.textSecondary)
    private let status = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary)
    private let strip = UIScrollView()
    private let photos = UIStackView()
    private var stripHeight: NSLayoutConstraint!
    private var photoTasks: [Task<Void, Never>] = []

    static let photoSize = CGSize(width: 148, height: 112)
    static let maxPhotos = 6
    /// How many of a row's photos are fetched with the row: the ones in view and the next. The rest
    /// are fetched when the strip is scrolled to them (each photo fetched is one Google charges for).
    static let firstPhotos = 4

    /// Gets the photos rows will show first into memory ahead of the rows themselves.
    static func warm(_ places: [Place]) {
        PhotoCache.shared.warm(places.flatMap { $0.photos.prefix(firstPhotos) }, width: photoSize.width)
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        clearListBackground(highlight: Theme.Color.wash)

        let text = UIStackView(arrangedSubviews: [name, meta, status])
        text.axis = .vertical
        text.spacing = Theme.Space.xxs
        text.setCustomSpacing(Theme.Space.xs, after: name)

        strip.showsHorizontalScrollIndicator = false
        strip.alwaysBounceHorizontal = true
        strip.clipsToBounds = false
        strip.delegate = self
        // A tap on the photos is a tap on the row (the strip would otherwise swallow it).
        strip.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(stripTapped)))
        photos.axis = .horizontal
        photos.spacing = Theme.Space.xs
        photos.translatesAutoresizingMaskIntoConstraints = false
        strip.addSubview(photos)

        let stack = UIStackView(arrangedSubviews: [text, strip])
        stack.axis = .vertical
        stack.spacing = Theme.Space.s
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        contentView.clipsToBounds = true
        stripHeight = strip.heightAnchor.constraint(equalToConstant: Self.photoSize.height)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Theme.Space.gutter),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Theme.Space.gutter),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Space.s),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Theme.Space.s),
            stripHeight,
            photos.leadingAnchor.constraint(equalTo: strip.contentLayoutGuide.leadingAnchor),
            photos.trailingAnchor.constraint(equalTo: strip.contentLayoutGuide.trailingAnchor),
            photos.topAnchor.constraint(equalTo: strip.contentLayoutGuide.topAnchor),
            photos.bottomAnchor.constraint(equalTo: strip.contentLayoutGuide.bottomAnchor),
            photos.heightAnchor.constraint(equalTo: strip.frameLayoutGuide.heightAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func stripTapped() {
        var v: UIView? = superview
        while let cur = v, !(cur is UITableView) { v = cur.superview }
        guard let table = v as? UITableView, let path = table.indexPath(for: self) else { return }
        table.selectRow(at: path, animated: false, scrollPosition: .none)
        table.delegate?.tableView?(table, didSelectRowAt: path)
    }

    /// The place this row shows: configuring it again with the same place leaves the photos as they are.
    private var shownID: String?
    private var tiles: [UIImageView] = []
    private var list: [Place.Photo] = []
    /// Tiles before this one have been asked for.
    private var asked = 0

    /// Asks for the photos up to the one after the last in view.
    private func loadPhotos() {
        let width = strip.bounds.width > 0 ? strip.bounds.width : 360
        let step = Self.photoSize.width + photos.spacing
        let upTo = min(list.count, max(Self.firstPhotos, Int(((strip.contentOffset.x + width) / step).rounded(.up)) + 1))
        while asked < upTo {
            // In memory: shown in this frame. Otherwise it fades in when it arrives, never pops.
            if let t = tiles[asked].showPhoto(list[asked], width: Self.photoSize.width) { photoTasks.append(t) }
            asked += 1
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { loadPhotos() }

    func configure(_ p: Place, walk: String?) {
        name.text = p.name
        meta.attributedText = Self.metaLine(p)
        status.attributedText = Self.statusLine(p, walk: walk)
        let list = Array(p.photos.prefix(Self.maxPhotos))
        strip.isHidden = list.isEmpty
        stripHeight.constant = list.isEmpty ? 0 : Self.photoSize.height
        guard shownID != p.id else { return }
        shownID = p.id
        photoTasks.forEach { $0.cancel() }
        photoTasks = []
        self.list = list
        asked = 0
        strip.contentOffset = .zero
        // Tiles are kept and reused (made once per row, hidden when unneeded), not rebuilt per place.
        while tiles.count < list.count {
            let v = UIImageView()
            v.contentMode = .scaleAspectFill
            v.clipsToBounds = true
            v.layer.cornerRadius = Theme.Radius.s
            v.layer.cornerCurve = .continuous
            v.backgroundColor = Theme.Color.wash
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalToConstant: Self.photoSize.width).isActive = true
            photos.addArrangedSubview(v)
            tiles.append(v)
        }
        for (i, v) in tiles.enumerated() {
            v.isHidden = i >= list.count
            // Ones further along the strip show at once if they're in memory, and are otherwise left
            // until the strip is scrolled to them.
            v.image = i < list.count ? PhotoCache.shared.cached(list[i], width: Self.photoSize.width) : nil
        }
        loadPhotos()
    }

    /// "★ 4.6 (1.2k) · $$ · Coffee shop", with the star in amber.
    /// `pending`: the place's details are on their way; small bars hold the place of what's missing
    /// (`priced`: a price among them, for a place to eat or drink).
    static func metaLine(_ p: Place, pending: Bool = false, priced: Bool = false) -> NSAttributedString {
        let s = NSMutableAttributedString()
        let base: [NSAttributedString.Key: Any] = [.font: Theme.Font.secondary, .foregroundColor: Theme.Color.textSecondary]
        if p.ratingText == nil, pending { s.append(PlaceSkeleton.word(width: 72)) }
        if let r = p.ratingText {
            s.append(Theme.stars(1, font: Theme.Font.secondary, color: Theme.Color.star))
            s.append(NSAttributedString(string: " ", attributes: base))
            s.append(NSAttributedString(string: r, attributes: base))
        }
        if p.priceText == nil, pending, priced {
            if s.length > 0 { s.append(NSAttributedString(string: " · ", attributes: base)) }
            s.append(PlaceSkeleton.word(width: 44))
        }
        for part in [p.priceText, p.category].compactMap({ $0 }) {
            if s.length > 0 { s.append(NSAttributedString(string: " · ", attributes: base)) }
            s.append(NSAttributedString(string: part, attributes: base))
        }
        if p.category == nil, pending {
            if s.length > 0 { s.append(NSAttributedString(string: " · ", attributes: base)) }
            s.append(PlaceSkeleton.word(width: 96))
        }
        return s
    }

    /// "Open · Closes 7 PM · 4 min walk": just the Open/Closed word is colored.
    static func statusLine(_ p: Place, walk: String?) -> NSAttributedString {
        let s = NSMutableAttributedString()
        let base: [NSAttributedString.Key: Any] = [.font: Theme.Font.secondary, .foregroundColor: Theme.Color.textTertiary]
        if p.closedForGood == true {
            s.append(NSAttributedString(string: "Closed permanently", attributes: [.font: Theme.Font.secondaryStrong,
                                                                                    .foregroundColor: Theme.Color.textTertiary]))
        } else if let h = p.hoursText, let open = p.status?.open {
            let head = open ? "Open" : "Closed"
            s.append(NSAttributedString(string: head, attributes: [.font: Theme.Font.secondaryStrong,
                                                                     .foregroundColor: open ? Theme.Color.success : Theme.Color.destructive]))
            s.append(NSAttributedString(string: String(h.dropFirst(head.count)), attributes: base))
        }
        if let walk {
            if s.length > 0 { s.append(NSAttributedString(string: " · ", attributes: base)) }
            s.append(NSAttributedString(string: walk, attributes: base))
        }
        return s
    }
}
