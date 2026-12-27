import UIKit

/// The sheet's first screen, like Apple Maps: collapsed it's just the search bar at the bottom of the
/// screen; pulled up it shows saved lists, recent searches and everyday searches. While typing, it
/// lists matching saved places and searches.
final class HomeViewController: UIViewController, SheetPage, UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching, UITextFieldDelegate {
    weak var sheet: SheetController?

    /// Collapsed, the sheet itself is the search bar: the field sits on the frost with a small margin.
    /// Opened, the field gets its own soft fill and drops a little to clear the grabber.
    static let pad: CGFloat = 14
    static let collapsedPad: CGFloat = 4
    /// Open, the field sits the same distance from the sheet's left, right and top edges (clearing the
    /// grabber); collapsed it's `collapsedPad` all round. Between, it follows the sheet.
    static let openPad: CGFloat = 14
    private var openness: CGFloat = 0
    /// How far in from this screen's sides the collapsed bar's ends are. (The screen keeps the open
    /// sheet's width; collapsed, the sheet is a narrower window onto the middle of it.)
    private var side: CGFloat = 0
    private var closeShown = false
    /// The same height as the buttons over the map.
    static let fieldHeight: CGFloat = Theme.Size.control
    static var collapsedHeight: CGFloat { collapsedPad * 2 + fieldHeight }
    private lazy var fieldTop = fieldBox.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.collapsedPad)
    /// The panel style, as on the place page's buttons and boxes: a shade off the sheet, in a hairline.
    private let fieldFill = Theme.Color.panel

    let field = SearchField()
    private let fieldBox = UIView()
    /// Open, the bar and the X are frosted like the buttons on a place's page, so the list that
    /// scrolls up behind them blurs away instead of showing through.
    private let fieldFrost = Chrome.blur()
    private let cancelFrost = Chrome.blur()
    /// Covers the bar while nothing is being typed: a tap anywhere on it starts typing at once. (Left
    /// to itself, the text field takes a third of a second to react to the tap that gives it focus.)
    private let opener = UIControl()
    /// While typing: a round X beside the field, in place of a Cancel button.
    private let cancel = UIButton(configuration: .plain())
    private lazy var fieldLeading = fieldBox.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Self.collapsedPad)
    private lazy var fieldTrailing = fieldBox.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Self.collapsedPad)
    private lazy var cancelTrailing = cancel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Self.collapsedPad)
    private static let closeGap: CGFloat = 8
    private let table = UITableView(frame: .zero, style: .plain)

    private struct Row {
        var title: String
        var detail: String? = nil
        var symbol: String? = nil
        var emoji: String? = nil
        /// A place: drawn as the full place row (as in results), not a plain line.
        var place: Place? = nil
        var action: () -> Void
    }

    /// A search's results, shown here under the search bar (which keeps the query).
    enum SearchState {
        case loading(String)
        case places(String, [Place])
        case failed(String)
    }
    private(set) var searchState: SearchState?
    var hasSearch: Bool { searchState != nil }
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var sections: [(String?, [Row])] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        // Search bar: a soft filled capsule, as in Apple Maps.
        fieldBox.backgroundColor = .clear
        fieldBox.layer.cornerRadius = Self.fieldHeight / 2
        fieldBox.layer.cornerCurve = .continuous
        fieldBox.layer.borderWidth = 1 / UIScreen.main.scale
        fieldBox.layer.borderColor = UIColor.clear.cgColor
        fieldBox.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(fieldBox)
        for (frost, box) in [(fieldFrost, fieldBox), (cancelFrost, cancel as UIView)] {
            frost.isUserInteractionEnabled = false
            frost.clipsToBounds = true
            frost.layer.cornerRadius = Self.fieldHeight / 2
            frost.layer.cornerCurve = .continuous
            frost.translatesAutoresizingMaskIntoConstraints = false
            box.insertSubview(frost, at: 0)
            frost.pinEdges(to: box)
        }
        fieldFrost.isHidden = true

        field.font = Theme.Font.body
        // No built-in rounded background: the sheet (collapsed) or fieldBox (open) is the bar.
        field.borderStyle = .none
        field.background = UIImage()
        field.backgroundColor = .clear
        field.textColor = Theme.Color.textPrimary
        field.attributedPlaceholder = NSAttributedString(string: "Search", attributes: [
            .font: Theme.Font.body, .foregroundColor: Theme.Color.textTertiary,
        ])
        let glass = UIImageView(image: Theme.symbol("magnifyingglass", size: 17, weight: .medium))
        glass.tintColor = Theme.Color.textSecondary
        glass.contentMode = .center
        glass.frame = CGRect(x: 0, y: 0, width: 36, height: Self.fieldHeight)
        field.leftView = glass
        field.leftViewMode = .always
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.delegate = self
        field.addAction(UIAction { [weak self] _ in self?.typed() }, for: .editingChanged)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.centered = true
        fieldBox.addSubview(field)
        opener.isAccessibilityElement = false
        opener.addAction(UIAction { [weak self] _ in self?.beginTyping() }, for: .touchUpInside)
        fieldBox.addSubview(opener)
        opener.pinEdges(to: fieldBox)

        var c = UIButton.Configuration.plain()
        c.image = Theme.symbol("xmark", size: 16, weight: .semibold)
        c.baseForegroundColor = UIColor { $0.userInterfaceStyle == .dark ? .white : UIColor(white: 0.25, alpha: 1) }
        c.background.backgroundColor = .clear
        c.background.strokeColor = Theme.Color.panelBorder
        c.background.strokeWidth = 1 / UIScreen.main.scale
        c.background.cornerRadius = Self.fieldHeight / 2
        c.contentInsets = .zero
        cancel.configuration = c
        cancel.accessibilityLabel = "Cancel"
        cancel.alpha = 0
        cancel.addAction(UIAction { [weak self] _ in self?.cancelTyping() }, for: .touchUpInside)
        cancel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cancel)

        table.dataSource = self
        table.delegate = self
        table.prefetchDataSource = self
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.keyboardDismissMode = .onDrag
        table.sectionHeaderTopPadding = 0
        table.accessibilityIdentifier = SheetController.scrollID
        table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        table.register(PlaceCell.self, forCellReuseIdentifier: PlaceCell.id)
        table.estimatedRowHeight = 200
        spinner.hidesWhenStopped = true
        table.backgroundView = {
            let v = UIView()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(spinner)
            NSLayoutConstraint.activate([
                spinner.centerXAnchor.constraint(equalTo: v.centerXAnchor),
                spinner.topAnchor.constraint(equalTo: v.topAnchor, constant: Theme.Space.xl),
            ])
            return v
        }()
        table.translatesAutoresizingMaskIntoConstraints = false
        // Under the search bar: the list runs up behind it, through a blur that deepens toward the
        // top (as on a place's page), rather than being cut off at a line below the bar.
        view.insertSubview(table, at: 0)
        veil.alpha = 0
        view.insertSubview(veil, aboveSubview: table)
        underBar = table.observe(\.contentOffset) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateVeil() }
        }
        let tableBottom = table.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        tableBottom.priority = .defaultHigh

        NSLayoutConstraint.activate([
            fieldTop,
            fieldLeading,
            fieldTrailing,
            fieldBox.heightAnchor.constraint(equalToConstant: Self.fieldHeight),
            field.leadingAnchor.constraint(equalTo: fieldBox.leadingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: fieldBox.trailingAnchor, constant: -10),
            field.topAnchor.constraint(equalTo: fieldBox.topAnchor),
            field.bottomAnchor.constraint(equalTo: fieldBox.bottomAnchor),
            cancelTrailing,
            cancel.centerYAnchor.constraint(equalTo: fieldBox.centerYAnchor),
            cancel.widthAnchor.constraint(equalToConstant: Self.fieldHeight),
            cancel.heightAnchor.constraint(equalToConstant: Self.fieldHeight),
            table.topAnchor.constraint(equalTo: view.topAnchor),
            veil.topAnchor.constraint(equalTo: view.topAnchor),
            veil.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            veil.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            veil.bottomAnchor.constraint(equalTo: fieldBox.bottomAnchor, constant: Theme.Space.l),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableBottom,
        ])
        // The list ends at the keyboard, not at the home-indicator inset: collapsed, the sheet is only the
        // search bar, and asking for that inset as well overflowed it, so iOS stretched the pill off the
        // bottom of the screen. Below required, so a short sheet can never be forced taller.
        view.keyboardLayoutGuide.usesBottomSafeArea = false

        NotificationCenter.default.addObserver(forName: Favorites.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        rebuild()
        setOpenness(openness, side: side)
    }

    /// 0 collapsed … 1 open: the field's fill fades in and it moves down to clear the grabber, and the
    /// list under it shows. `side`: how far in from this screen's sides the sheet's edges are just now.
    func setOpenness(_ p: CGFloat, side: CGFloat) {
        openness = p
        self.side = side
        guard isViewLoaded else { return }
        // (The hairline comes and goes with the fill, as the sheet opens from the bar.)
        let edge = Theme.Color.panelBorder.resolvedColor(with: traitCollection)
        fieldBox.layer.borderColor = p <= 0.01 ? UIColor.clear.cgColor : edge.withAlphaComponent(edge.cgColor.alpha * p).cgColor
        // Fully open, the frost is the bar. On the way there a plain fill stands in for it (a blur
        // can't be faded), and nothing is under the bar to blur yet.
        let open = p >= 0.99
        fieldFrost.isHidden = !open
        fieldBox.backgroundColor = open || p <= 0.01 ? .clear : fieldFill.resolvedColor(with: traitCollection).withAlphaComponent(
            fieldFill.resolvedColor(with: traitCollection).cgColor.alpha * p)
        table.alpha = p
        applyInsets()
    }

    /// Equal space left, right and top for the sheet's openness; the X (while typing) takes its place
    /// at the right edge and the field ends a gap before it.
    private func applyInsets() {
        let edge = Self.collapsedPad + (Self.openPad - Self.collapsedPad) * openness
        fieldTop.constant = edge
        fieldLeading.constant = side + edge
        cancelTrailing.constant = -(side + edge)
        fieldTrailing.constant = -(side + edge + (closeShown ? Self.fieldHeight + Self.closeGap : 0))
        // The list starts below the bar, and scrolls up behind it.
        // (On whole pixels, as a list's position always is.)
        let scale = max(view.window?.screen.scale ?? UIScreen.main.scale, 1)
        let top = ((edge + Self.fieldHeight + Theme.Space.s) * scale).rounded() / scale
        if abs(table.contentInset.top - top) > 0.01 {
            let atTop = table.contentOffset.y <= -table.adjustedContentInset.top + 0.5
            table.contentInset.top = top
            table.verticalScrollIndicatorInsets.top = top
            if atTop { table.contentOffset.y = -table.adjustedContentInset.top }
        }
        updateVeil()
    }

    private let veil = ProgressiveBlurBackdrop(radius: 12, washed: 0.8)
    private var underBar: NSKeyValueObservation?
    /// The blur behind the bar: only once something has scrolled under it, and only with the sheet open.
    private func updateVeil() {
        let past = table.contentOffset.y + table.adjustedContentInset.top
        veil.alpha = max(0, min(1, past / 16)) * max(0, min(1, openness))
    }

    // MARK: Typing

    /// The bar was tapped: the sheet goes up in this very frame, and the keyboard follows. (Bringing
    /// the keyboard up can hold the main thread for a moment, so the sheet is sent on its way first.)
    private func beginTyping() {
        debugMark("bar tapped")
        opener.isHidden = true
        sheet?.typing = true
        sheet?.setDetent(.medium)
        setCancelShown(true)
        CATransaction.flush()
        field.becomeFirstResponder()
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        debugMark("field did begin")
        opener.isHidden = true
        sheet?.typing = true
        if sheet?.detent == .peek { sheet?.setDetent(.medium) }
        setCancelShown(true)
        rebuild()
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        opener.isHidden = false
        sheet?.typing = false
        // (After whatever ended it has run: a search being sent, the X, a place opening.)
        DispatchQueue.main.async { [weak self] in
            self?.sheet?.typingEnded()
            self?.settleList()
        }
        // And again once the keyboard has gone and the list has its full height.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.settleList() }
        // With results up, the X stays: it clears the search.
        setCancelShown(hasSearch)
        rebuild()
    }

    /// The list back at its top if it was left short of it: with the keyboard up the list has next
    /// to no height, and when the keyboard went its first row was left lower than it belongs until
    /// the list was next touched.
    private func settleList() {
        guard !table.isTracking, !table.isDecelerating else { return }
        view.layoutIfNeeded()
        let top = -table.adjustedContentInset.top
        if table.contentOffset.y < top - 0.5 || table.contentOffset.y < top + 40 {
            table.setContentOffset(CGPoint(x: 0, y: top), animated: false)
        }
    }

    func showSearch(_ s: SearchState) {
        debugMark({ switch s { case .loading(let q): return "loading \(q)"; case .places(let q, let l): return "results \(q) \(l.count)"; case .failed: return "failed" } }())
        let before = shownIDs
        switch s {
        case .loading(let q):
            searchedQuery = q
            if !field.isFirstResponder { field.text = q }
            // Results already up stay until the new ones land (no blank-and-refill while typing).
            if case .places? = searchState { return }
        default: break
        }
        searchState = s
        guard isViewLoaded else { return }
        if !field.isFirstResponder { setCancelShown(true) }
        // The same places as already shown: nothing to redo (no reload, so nothing flickers).
        if case .places(_, let list) = s, list.map(\.id) == before, !before.isEmpty { return }
        // A list arriving (or one list giving way to another) fades in; it doesn't pop.
        var fade = false
        if case .places = s, view.window != nil { fade = true }
        UIView.transition(with: table, duration: fade ? 0.18 : 0, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            // Only the dissolve: the rows are where they'll be from the first frame.
            UIView.performWithoutAnimation {
                self.rebuild()
                self.table.setContentOffset(CGPoint(x: 0, y: -self.table.adjustedContentInset.top), animated: false)
                self.table.layoutIfNeeded()
            }
        }
    }

    private var shownIDs: [String] {
        if case .places(_, let list)? = searchState { return list.map(\.id) }
        return []
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let q = (textField.text ?? "").trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return false }
        liveTask?.cancel()
        // Results for exactly this already showing (or on the way): keep them, just drop the keyboard.
        if q == searchedQuery {
            field.resignFirstResponder()
            sheet?.mapController?.commitSearch(q)
        } else {
            search(q)
        }
        return true
    }

    /// What's in the search field, trimmed.
    var typedQuery: String { isViewLoaded ? (field.text ?? "").trimmingCharacters(in: .whitespaces) : "" }

    #if DEBUG
    /// Something's typed in the field: there are results here to come back to.
    var searching: Bool { isViewLoaded && !(field.text ?? "").trimmingCharacters(in: .whitespaces).isEmpty }

    func debugType(_ text: String) { field.text = text; typed() }
    func debugReturn() { _ = textFieldShouldReturn(field) }
    func debugClear() { cancelTyping() }
    #endif

    // MARK: Live search

    /// Typing searches as you go (after a short pause), so what shows while typing is the result list
    /// itself, and the search key just commits it.
    private var liveTask: Task<Void, Never>?
    private var searchedQuery: String?
    private static let livePause: Duration = .milliseconds(350)

    private func typed() {
        liveTask?.cancel()
        let q = (field.text ?? "").trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            searchedQuery = nil
            searchState = nil
            rebuild(fading: true)
            sheet?.mapController?.clearSearch()
            return
        }
        guard q != searchedQuery else { return }
        liveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.livePause)
            guard let self, !Task.isCancelled else { return }
            self.searchedQuery = q
            self.sheet?.mapController?.search(q, live: true)
        }
    }

    /// The search is being typed, or nothing's been searched: the sheet is then either the bar or
    /// full height, never half way (half is for looking at results with the map).
    var entering: Bool { !hasSearch || field.isFirstResponder }

    /// The full sheet was swiped down while typing: the search closes, as the X does.
    func closeSearch(velocity: CGFloat) { cancelTyping(velocity: velocity) }

    /// The sheet was pulled up to full from the bar: the same as a tap on the bar.
    func focus() {
        opener.isHidden = true
        sheet?.typing = true
        setCancelShown(true)
        field.becomeFirstResponder()
    }

    /// The X: clears what's typed and any results, and the sheet drops back to the bar.
    private func cancelTyping(velocity: CGFloat = 0) {
        field.text = nil
        searchState = nil
        searchedQuery = nil
        liveTask?.cancel()
        // The rows fade away as the sheet starts down; they don't blink off before it has moved.
        rebuild(fading: true)
        field.resignFirstResponder()
        setCancelShown(false)
        sheet?.onReturnHome?()
        sheet?.drop(velocity: velocity)
    }

    /// A place opened from the results was closed with its X: the search goes with it.
    func endSearch() {
        guard hasSearch else { return }
        field.text = nil
        searchState = nil
        searchedQuery = nil
        liveTask?.cancel()
        rebuild(fading: false)
        setCancelShown(false)
        sheet?.onReturnHome?()
    }

    /// Focus: Cancel comes in and the glass and placeholder slide from the middle to the left, together.
    private func setCancelShown(_ shown: Bool) {
        closeShown = shown
        applyInsets()
        field.centered = !shown && (field.text ?? "").isEmpty
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.cancel.alpha = shown ? 1 : 0
            self.view.layoutIfNeeded()
            self.field.layoutIfNeeded()
        }
    }

    /// The search key (or a suggestion): search right away, keep the query in the bar, drop the keyboard.
    private func search(_ q: String) {
        field.text = q
        searchedQuery = q
        field.resignFirstResponder()
        sheet?.mapController?.search(q)
    }

    // MARK: Rows

    /// The list changing while it's on screen: one dissolves into the other (or into nothing).
    private func rebuild(fading: Bool) {
        guard fading, isViewLoaded, view.window != nil else { return rebuild() }
        UIView.transition(with: table, duration: 0.16, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            UIView.performWithoutAnimation {
                self.rebuild()
                self.table.layoutIfNeeded()
            }
        }
    }

    private func rebuild() {
        guard isViewLoaded else { return }
        let typed = (field.text ?? "").trimmingCharacters(in: .whitespaces)
        spinner.stopAnimating()
        // Typing or not, the list is the search's results: the preview and the results are one list.
        sections = typed.isEmpty || searchState == nil ? homeSections() : resultSections()
        table.reloadData()
    }

    /// Nothing typed: an empty sheet. (Saved places are one tap away with the star on the map.)
    private func homeSections() -> [(String?, [Row])] { [] }

    private func resultSections() -> [(String?, [Row])] {
        switch searchState {
        case .loading?:
            spinner.startAnimating()
            return []
        case .places(_, let list)?:
            return [(nil, list.map { p in Row(title: p.name, place: p) { [weak self] in self?.sheet?.mapController?.open(p, centered: true) } })]
        case .failed(let err)?:
            return [(nil, [Row(title: err, symbol: "exclamationmark.triangle") {}])]
        case nil:
            return []
        }
    }

    // MARK: Table

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].1.count }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard let title = sections[section].0 else { return UIView() }
        let label = UILabel.make(Theme.Font.secondaryStrong, Theme.Color.textSecondary)
        label.text = title
        let v = UIView()
        label.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: Theme.Space.l + 2),
            label.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -6),
        ])
        return v
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        sections[section].0 == nil ? 4 : 38
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat { 6 }
    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? { UIView() }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].1[indexPath.row]
        if let p = row.place {
            let cell = tableView.dequeueReusableCell(withIdentifier: PlaceCell.id, for: indexPath) as! PlaceCell
            cell.configure(p, walk: sheet?.mapController?.walkText(to: p))
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var c = UIListContentConfiguration.valueCell()
        c.text = row.title
        c.textProperties.font = Theme.Font.body
        c.textProperties.color = Theme.Color.textPrimary
        c.textProperties.numberOfLines = 1
        c.secondaryText = row.detail
        c.secondaryTextProperties.font = Theme.Font.secondary
        c.secondaryTextProperties.color = Theme.Color.textTertiary
        if let e = row.emoji {
            c.image = Self.image(emoji: e)
        } else if let s = row.symbol {
            c.image = Theme.symbol(s, size: 15, weight: .medium)
            c.imageProperties.tintColor = Theme.Color.textSecondary
        }
        c.imageProperties.reservedLayoutSize = CGSize(width: 28, height: 28)
        c.imageToTextPadding = 12
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 11, leading: Theme.Space.l + 2, bottom: 11, trailing: Theme.Space.l + 2)
        cell.contentConfiguration = c
        // Fully see-through rows on the frost. (The grouped style painted its own white section
        // backgrounds whatever the cells said, so the table is plain.)
        cell.clearListBackground(highlight: Theme.Color.textPrimary.withAlphaComponent(0.06))
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let row = sections[indexPath.section].1[indexPath.row]
        // A row that opens a page stays lit while the page comes over it, and lets go when the list
        // is back (so the tap shows, and coming back shows which row it was). Any other row lets go
        // at once.
        if row.place == nil { tableView.deselectRow(at: indexPath, animated: true) }
        Haptics.select()
        row.action()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        table.releaseSelection(alongside: transitionCoordinator)
    }

    /// Rows about to scroll into view: their photos are read ahead, to be there when the row is.
    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        PlaceCell.warm(indexPaths.compactMap { path in
            sections.indices.contains(path.section) && sections[path.section].1.indices.contains(path.row) ? sections[path.section].1[path.row].place : nil
        })
    }

    /// An emoji drawn into an image (with the font that also works in the simulator).
    private static var emojiImages: [String: UIImage] = [:]
    private static func image(emoji: String) -> UIImage {
        if let i = emojiImages[emoji] { return i }
        let font = EmojiFont.of(size: 17)
        let size = CGSize(width: 24, height: 24)
        let img = UIGraphicsImageRenderer(size: size).image { _ in
            let s = NSAttributedString(string: emoji, attributes: [.font: font])
            let b = s.size()
            let o = EmojiFont.inkOffset(emoji, size: 17)
            s.draw(at: CGPoint(x: (size.width - b.width) / 2 - o.x, y: (size.height - b.height) / 2 - o.y))
        }
        emojiImages[emoji] = img
        return img
    }
}
