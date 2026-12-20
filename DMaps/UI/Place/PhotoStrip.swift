import UIKit

/// A horizontal row of photos, edge to edge, first one larger. Tap one to open it full screen.
final class PhotoStrip: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    var onTap: ((Int) -> Void)?
    var photos: [Place.Photo] = [] { didSet { if photos != oldValue { collection.reloadData() } } }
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
            image.backgroundColor = Theme.Color.surface
            image.layer.cornerRadius = Theme.Radius.m
            image.layer.cornerCurve = .continuous
            contentView.addSubview(image)
            image.pinEdges(to: contentView)
            widthConstraint.isActive = true
        }

        required init?(coder: NSCoder) { fatalError() }

        func load(_ p: Place.Photo) {
            task?.cancel()
            image.image = nil
            task = Task { [weak self] in
                let img = await PhotoCache.shared.image(p, width: 300)
                guard !Task.isCancelled else { return }
                self?.image.image = img
            }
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
            Task { [weak iv] in iv?.image = await PhotoCache.shared.image(p, width: 440) }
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
