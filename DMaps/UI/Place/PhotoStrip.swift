import UIKit

/// A horizontal row of photos, edge to edge, first one larger. Tap one to open it full screen.
final class PhotoStrip: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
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
                // Put in place, not slid in: they're past the ones showing.
                UIView.performWithoutAnimation {
                    collection.insertItems(at: (start..<shown.count).map { IndexPath(item: $0, section: 0) })
                }
            } else if shown.isEmpty || newValue.count < shown.count {
                // (Only if the shapes are really there: a strip that never waited has none.)
                let fromShapes = shown.isEmpty && !newValue.isEmpty && ghost.superview != nil && ghost.subviews.count == 2 && ghost.alpha > 0.01 && window != nil
                shown = newValue
                UIView.performWithoutAnimation {
                    collection.reloadData()
                    collection.layoutIfNeeded()
                }
                if fromShapes { arrive() } else { layoutGhost(animated: false) }
            }
        }
    }
    private var shown: [Place.Photo] = []
    /// A new place: start over.
    func reset() {
        shown = []
        arrival += 1
        if morphing { endMorph() }
        collection.layer.removeAllAnimations()
        collection.alpha = 1
        UIView.performWithoutAnimation {
            collection.reloadData()
            collection.contentOffset = .zero
        }
        setNeedsLayout()
    }

    /// The photos are on their way: shapes hold their place until they come.
    var pending = false { didSet { layoutGhost(animated: window != nil) } }
    private let ghost = UIView()

    private func layoutGhost(animated: Bool) {
        // While the shapes wait for the first pictures, they stay: `reveal` takes them away.
        guard !morphing else { return }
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
        guard ghost.subviews.count == 2, !morphing else { return }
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

    /// Every tile's size is known before it's laid out (from the photo's own shape). With sizes
    /// that were first guessed and then measured, each tile came in at the guess and jumped.
    private lazy var collection: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = Theme.Space.s
        layout.minimumInteritemSpacing = Theme.Space.s
        layout.estimatedItemSize = .zero
        layout.sectionInset = UIEdgeInsets(top: 0, left: Theme.Space.gutter, bottom: 0, right: Theme.Space.gutter)
        let c = UICollectionView(frame: .zero, collectionViewLayout: layout)
        c.showsHorizontalScrollIndicator = false
        c.alwaysBounceHorizontal = true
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
        cell.load(photos[indexPath.item])
        return cell
    }

    /// Each photo keeps its shape (within reason), so the row reads like a contact sheet; the first is larger.
    private func width(_ i: Int) -> CGFloat {
        let p = shown[i]
        let ratio = p.width > 0 && p.height > 0 ? CGFloat(p.width) / CGFloat(p.height) : 4 / 3
        return (Self.height * min(max(ratio, 0.66), 1.6) * (i == 0 ? 1.15 : 1)).rounded()
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        CGSize(width: width(indexPath.item), height: Self.height)
    }

    /// The photos have come where the shapes were: the shapes take the photos' sizes, and the photos
    /// come up in them.
    private func arrive() {
        debugMark("photos arrive: shapes to \(shown.count) photos")
        let g = Theme.Space.gutter
        var to: [CGRect] = []
        var x = g
        for i in 0..<min(2, shown.count) {
            to.append(CGRect(x: x, y: 0, width: width(i), height: Self.height))
            x += width(i) + Theme.Space.s
        }
        // Only one photo: the second shape closes up past the edge.
        if to.count == 1 { to.append(CGRect(x: bounds.width + Theme.Radius.m, y: 0, width: 0, height: Self.height)) }
        // The shapes stay as they are until the first pictures themselves are in (three seconds at
        // most), and then it all happens at once: the shapes take the photos' sizes as the photos
        // come up in them. (Done as soon as the list came, the shapes resized and stood empty, and
        // the pictures faded in a moment later: one after the other.)
        morphing = true
        collection.alpha = 0
        arrival += 1
        let turn = arrival
        let first = Array(shown.prefix(2))
        Task { [weak self] in
            await withTaskGroup(of: Bool.self) { group in
                for p in first { group.addTask { _ = await PhotoCache.shared.image(p, width: 300); return false } }
                group.addTask { try? await Task.sleep(for: .seconds(3)); return true }
                // Until the pictures are all in, or time's up.
                var got = 0
                for await timedOut in group {
                    if timedOut { break }
                    got += 1
                    if got == first.count { break }
                }
                group.cancelAll()
            }
            // A beat for the tiles to take their pictures from the cache.
            try? await Task.sleep(for: .milliseconds(30))
            guard let self, self.arrival == turn, !self.shown.isEmpty else { return }
            self.reveal(to)
        }
    }
    /// Counts arrivals, so one that's overtaken (a new place) is dropped.
    private var arrival = 0

    /// One element does all of it: each shape holds its picture (at the size the tile will be),
    /// and widens to that size as the picture comes up in it. The real tiles are kept out of sight
    /// until that's done and then take over, the same to the pixel. (With the tiles fading in over
    /// the shapes, two things of different widths showed through each other.)
    private func reveal(_ to: [CGRect]) {
        debugMark("photos reveal: \(shown.prefix(2).filter { PhotoCache.shared.cached($0, width: 300) != nil }.count) pictures in")
        // From wherever the breathing had it, up to full.
        let now = ghost.layer.presentation()?.opacity ?? 1
        ghost.layer.removeAnimation(forKey: "breathe")
        let up = CABasicAnimation(keyPath: "opacity")
        up.fromValue = now
        up.toValue = 1
        up.duration = 0.15
        ghost.layer.add(up, forKey: "up")

        let turn = arrival
        var pictures: [UIImageView] = []
        for (i, shape) in ghost.subviews.enumerated() where i < shown.count {
            shape.clipsToBounds = true
            let v = UIImageView(image: PhotoCache.shared.cached(shown[i], width: 300))
            v.contentMode = .scaleAspectFill
            v.clipsToBounds = true
            v.frame = CGRect(origin: .zero, size: to[i].size)
            v.alpha = 0
            shape.addSubview(v)
            pictures.append(v)
        }
        // The tiles the shapes stand for stay out of sight; any others showing come up with them.
        collection.alpha = 1
        collection.layoutIfNeeded()
        let cells = collection.indexPathsForVisibleItems.compactMap { i in collection.cellForItem(at: i).map { (i.item, $0) } }
        for (_, c) in cells { c.contentView.alpha = 0 }

        UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0, options: [.beginFromCurrentState]) {
            for (v, r) in zip(self.ghost.subviews, to) { v.frame = r }
            for v in pictures { v.alpha = 1 }
            for (i, c) in cells where i >= 2 { c.contentView.alpha = 1 }
        } completion: { _ in
            // Always, unless a newer place has taken the strip over since (see `reset`).
            guard self.morphing, self.arrival == turn else { return }
            self.endMorph()
        }
    }

    /// The tiles take over from the shapes.
    private func endMorph() {
        morphing = false
        for c in collection.visibleCells { c.contentView.alpha = 1 }
        for shape in ghost.subviews {
            shape.layer.removeAllAnimations()
            shape.subviews.forEach { $0.removeFromSuperview() }
        }
        ghost.layer.removeAllAnimations()
        ghost.alpha = 0
        setNeedsLayout()
    }
    private var morphing = false

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) { onTap?(indexPath.item) }

    private final class Cell: UICollectionViewCell {
        let image = UIImageView()
        var task: Task<Void, Never>?

        override init(frame: CGRect) {
            super.init(frame: frame)
            image.contentMode = .scaleAspectFill
            image.clipsToBounds = true
            image.backgroundColor = Theme.Color.wash
            image.layer.cornerRadius = Theme.Radius.m
            image.layer.cornerCurve = .continuous
            contentView.addSubview(image)
            image.pinEdges(to: contentView)
        }

        required init?(coder: NSCoder) { fatalError() }

        func load(_ p: Place.Photo) {
            task?.cancel()
            contentView.alpha = 1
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
