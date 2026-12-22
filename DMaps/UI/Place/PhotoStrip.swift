import UIKit

/// A horizontal row of photos, edge to edge, first one larger. Tap one to open it full screen.
final class PhotoStrip: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    var onTap: ((Int) -> Void)?
    /// Setting a fuller list for the same place (details arriving after the search result) keeps the
    /// photos already showing and only adds the rest: Google names photos differently per request, so
    /// swapping the list would reload every tile and blank the ones already on screen.
    var photos: [Place.Photo] {
        get { shown }
        set {
            guard newValue != shown else { return }
            if !shown.isEmpty, newValue.count > shown.count {
                let start = shown.count
                shown += newValue.dropFirst(start)
                collection.insertItems(at: (start..<shown.count).map { IndexPath(item: $0, section: 0) })
            } else if shown.isEmpty || newValue.count < shown.count {
                shown = newValue
                collection.reloadData()
            }
        }
    }
    private var shown: [Place.Photo] = []
    /// A new place: start over.
    func reset() { shown = []; collection.reloadData() }

    /// The photos are on their way: shapes hold their place until they come.
    var pending = false { didSet { layoutGhost(animated: window != nil) } }
    private let ghost = UIView()

    private func layoutGhost(animated: Bool) {
        let on = pending && shown.isEmpty
        if on, ghost.subviews.isEmpty {
            ghost.isUserInteractionEnabled = false
            for _ in 0..<2 {
                let v = UIView()
                v.backgroundColor = Theme.Color.wash
                v.layer.cornerRadius = Theme.Radius.m
                v.layer.cornerCurve = .continuous
                ghost.addSubview(v)
            }
            addSubview(ghost)
            ghost.alpha = 0
        }
        guard !ghost.subviews.isEmpty else { return }
        if on { PlaceSkeleton.breathe(ghost.layer) }
        UIView.animate(withDuration: animated ? 0.2 : 0, delay: 0, options: [.beginFromCurrentState]) { self.ghost.alpha = on ? 1 : 0 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard ghost.subviews.count == 2 else { return }
        ghost.frame = bounds
        let g = Theme.Space.gutter, first: CGFloat = 266
        ghost.subviews[0].frame = CGRect(x: g, y: 0, width: first, height: Self.height)
        ghost.subviews[1].frame = CGRect(x: g + first + Theme.Space.s, y: 0, width: max(0, bounds.width - g - first - Theme.Space.s) + Theme.Radius.m, height: Self.height)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, pending, shown.isEmpty { PlaceSkeleton.breathe(ghost.layer) }
    }
    static let height: CGFloat = 200

    private lazy var collection: UICollectionView = {
        let layout = UICollectionViewCompositionalLayout { [weak self] _, _ in
            let size = NSCollectionLayoutSize(widthDimension: .estimated(150), heightDimension: .absolute(Self.height))
            let item = NSCollectionLayoutItem(layoutSize: size)
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = Theme.Space.s
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Theme.Space.gutter, bottom: 0, trailing: Theme.Space.gutter)
            section.orthogonalScrollingBehavior = .continuous
            _ = self
            return section
        }
        let c = UICollectionView(frame: .zero, collectionViewLayout: layout)
        c.backgroundColor = .clear
        c.dataSource = self
        c.delegate = self
        c.register(Cell.self, forCellWithReuseIdentifier: "c")
        return c
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(collection)
        collection.pinEdges(to: self)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { photos.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "c", for: indexPath) as! Cell
        let p = photos[indexPath.item]
        // Keep each photo's shape (within reason) so the row reads like a contact sheet.
        let ratio = p.width > 0 && p.height > 0 ? CGFloat(p.width) / CGFloat(p.height) : 4 / 3
        cell.width = Self.height * min(max(ratio, 0.66), 1.6) * (indexPath.item == 0 ? 1.15 : 1)
        cell.load(p)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) { onTap?(indexPath.item) }

    private final class Cell: UICollectionViewCell {
        let image = UIImageView()
        var task: Task<Void, Never>?
        var width: CGFloat = 150 { didSet { widthConstraint.constant = width } }
        private lazy var widthConstraint = contentView.widthAnchor.constraint(equalToConstant: width)

        override init(frame: CGRect) {
            super.init(frame: frame)
            image.contentMode = .scaleAspectFill
            image.clipsToBounds = true
            image.backgroundColor = Theme.Color.wash
            image.layer.cornerRadius = Theme.Radius.m
            image.layer.cornerCurve = .continuous
            contentView.addSubview(image)
            image.pinEdges(to: contentView)
            widthConstraint.isActive = true
        }

        required init?(coder: NSCoder) { fatalError() }

        func load(_ p: Place.Photo) {
            task?.cancel()
            task = image.showPhoto(p, width: 300)
        }
    }
}

/// Full-screen photos, swipe between them, swipe down or tap × to close.
final class PhotoViewer: UIViewController, UIScrollViewDelegate {
    private let photos: [Place.Photo]
    private let start: Int
    private let pager = UIScrollView()
    private let counter = UILabel.make(Theme.Font.secondaryStrong, .white)

    init(photos: [Place.Photo], start: Int) {
        self.photos = photos
        self.start = start
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        pager.isPagingEnabled = true
        pager.showsHorizontalScrollIndicator = false
        pager.delegate = self
        view.addSubview(pager)
        pager.pinEdges(to: view)
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        pager.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: pager.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: pager.contentLayoutGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: pager.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: pager.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo: pager.frameLayoutGuide.heightAnchor),
        ])
        for p in photos {
            let iv = UIImageView()
            iv.contentMode = .scaleAspectFit
            row.addArrangedSubview(iv)   // in the hierarchy first, or the width constraint can't attach
            iv.widthAnchor.constraint(equalTo: pager.frameLayoutGuide.widthAnchor).isActive = true
            iv.showPhoto(p, width: 440)
        }

        let close = ChromeCapsule()
        close.overrideUserInterfaceStyle = .dark
        close.addButton(symbol: "xmark", label: "Close") { [weak self] in self?.dismiss(animated: true) }
        for v in [close, counter] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            close.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Theme.Space.gutter),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Theme.Space.s),
            counter.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            counter.centerYAnchor.constraint(equalTo: close.centerYAnchor),
        ])
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(close(_:)))
        swipe.direction = .down
        view.addGestureRecognizer(swipe)
        updateCounter(start)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if pager.contentOffset.x == 0, start > 0 {
            pager.contentOffset.x = CGFloat(start) * pager.bounds.width
        }
    }

    override var prefersStatusBarHidden: Bool { true }

    @objc private func close(_ g: UIGestureRecognizer) { dismiss(animated: true) }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateCounter(Int((scrollView.contentOffset.x / max(scrollView.bounds.width, 1)).rounded()))
    }

    private func updateCounter(_ i: Int) { counter.text = "\(min(i, photos.count - 1) + 1) of \(photos.count)" }
}
