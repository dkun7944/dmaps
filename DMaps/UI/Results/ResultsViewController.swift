import UIKit

/// The list in the sheet: search results or saved places, styled like DMail's mailbox rows.
final class ResultsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    enum State {
        case loading(String)
        case places(title: String, [Place])
        case failed(String)
        case favorites
    }

    weak var sheet: SheetController?
    private let table = UITableView(frame: .zero, style: .plain)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let message = UILabel.make(Theme.Font.secondary, Theme.Color.textSecondary, lines: 0)
    private var bar: TopBar!
    private var places: [Place] = []
    private var state = State.loading("")

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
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

        bar = installTopBar(progressiveBlur: false)
        bar.backdrop?.isHidden = true   // the sheet's frost is the backdrop
        bar.set(left: [], right: [.button("xmark", "Close") { [weak self] in self?.sheet?.close() }])
        NotificationCenter.default.addObserver(forName: Favorites.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if case .favorites = self.state { self.show(.favorites) } else { self.table.reloadData() }
            }
        }
        render()
    }

    func show(_ s: State) {
        state = s
        if isViewLoaded { render() }
        if navigationController?.topViewController !== self, case .loading = s {
            navigationController?.popToRootViewController(animated: true)
        }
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
            if list.isEmpty { showMessage("Nothing here. Zoom out or move the map, then search this area.") }
        case .failed(let err):
            bar.title = "Couldn't search"
            places = []
            showMessage(err)
        case .favorites:
            bar.title = "Saved"
            places = Favorites.shared.places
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
        cell.configure(p, walk: sheet?.mapController?.walkText(to: p), last: indexPath.row == places.count - 1)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        sheet?.mapController?.open(places[indexPath.row])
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
        a.backgroundColor = saved ? Theme.Color.textTertiary : Theme.Color.labelPalette[2]
        return UISwipeActionsConfiguration(actions: [a])
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - Row

/// Name on top (body), then rating · price · category, then open status · walking time, with the
/// first photo as a rounded thumbnail on the right.
final class PlaceCell: UITableViewCell {
    static let id = "PlaceCell"
    private let name = UILabel.make(Theme.Font.body, Theme.Color.textPrimary)
    private let meta = UILabel.make(Theme.Font.secondary, Theme.Color.textSecondary)
    private let status = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary)
    private let thumb = UIImageView()
    private let separator = UIView()
    private var photoTask: Task<Void, Never>?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        let bg = UIView()
        bg.backgroundColor = Theme.Color.selection
        selectedBackgroundView = bg

        thumb.contentMode = .scaleAspectFill
        thumb.clipsToBounds = true
        thumb.layer.cornerRadius = Theme.Radius.s
        thumb.layer.cornerCurve = .continuous
        thumb.backgroundColor = Theme.Color.surface
        separator.backgroundColor = Theme.Color.separator

        let text = UIStackView(arrangedSubviews: [name, meta, status])
        text.axis = .vertical
        text.spacing = Theme.Space.xxs
        text.setCustomSpacing(Theme.Space.xs, after: name)
        for v in [text, thumb, separator] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Theme.Space.gutter),
            text.trailingAnchor.constraint(equalTo: thumb.leadingAnchor, constant: -Theme.Space.m),
            text.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Space.m + 2),
            text.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -Theme.Space.m - 2),
            thumb.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Theme.Space.gutter),
            thumb.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            thumb.widthAnchor.constraint(equalToConstant: 60),
            thumb.heightAnchor.constraint(equalToConstant: 60),
            thumb.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: Theme.Space.m),
            thumb.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -Theme.Space.m),
            separator.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Theme.Space.gutter),
            separator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ p: Place, walk: String?, last: Bool) {
        name.text = p.name
        meta.attributedText = Self.metaLine(p)
        status.attributedText = Self.statusLine(p, walk: walk)
        separator.isHidden = last
        thumb.image = nil
        photoTask?.cancel()
        if let photo = p.photos.first {
            photoTask = Task { [weak self] in
                let img = await PhotoCache.shared.image(photo, width: 60)
                guard !Task.isCancelled else { return }
                self?.thumb.image = img
            }
        }
    }

    /// "★ 4.6 (1.2k) · $$ · Coffee shop", with the star in amber.
    static func metaLine(_ p: Place) -> NSAttributedString {
        let s = NSMutableAttributedString()
        let base: [NSAttributedString.Key: Any] = [.font: Theme.Font.secondary, .foregroundColor: Theme.Color.textSecondary]
        if let r = p.ratingText {
            s.append(NSAttributedString(string: "★ ", attributes: [.font: Theme.Font.secondary, .foregroundColor: Theme.Color.labelPalette[2]]))
            s.append(NSAttributedString(string: r, attributes: base))
        }
        for part in [p.priceText, p.category].compactMap({ $0 }) {
            if s.length > 0 { s.append(NSAttributedString(string: " · ", attributes: base)) }
            s.append(NSAttributedString(string: part, attributes: base))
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
