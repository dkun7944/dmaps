import UIKit

/// A stack whose touches also count a gutter's width past its sides, for a child that reaches out
/// to the screen's edges (the hours' picker).
final class BleedStack: UIStackView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -Theme.Space.gutter, dy: 0).contains(point)
    }
}

/// The week's hours as a table, today in bold. With more than one kind of hours ("Open",
/// "Kitchen", "Happy hour"…) a row of choices above the table picks which is shown.
///
/// The text lines up with the rest of the page's; the table's ground and the picked choice's
/// reach `pad` further out on each side. The picker scrolls out to the screen's edges.
final class HoursView: UIView {
    struct Kind { var name: String; var lines: [String] }

    /// Called inside an animation when the table's height may have changed, to move what's under it.
    var relayout: () -> Void = {}

    private static let pad = Theme.Space.m
    private static let ground = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.05) : UIColor(white: 0, alpha: 0.035) }
    private static let picked = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.07) }

    private let kinds: [Kind]
    private let marked: Set<Int>
    private var shown = 0
    private var held: [NSLayoutConstraint] = []
    private var times: [UILabel] = []
    private var notes: [UILabel] = []
    private var chips: [UIButton] = []
    private let scroll = UIScrollView()
    private let pill = Capsule()

    /// `marked`: the rows (Monday is 0) whose opening hours this week aren't the usual ones.
    init(kinds: [Kind], marked: Set<Int>) {
        self.kinds = kinds
        self.marked = marked
        super.init(frame: .zero)
        let pad = Self.pad

        let card = UIView()
        card.backgroundColor = Self.ground
        card.layer.cornerRadius = Theme.Radius.m
        card.layer.cornerCurve = .continuous
        let table = UIStackView()
        table.axis = .vertical
        // Google lists Monday first; Calendar's weekday is 1 = Sunday.
        let today = (Calendar.current.component(.weekday, from: Date()) + 5) % 7
        for i in 0..<7 {
            let isToday = i == today
            let ink = isToday ? Theme.Color.textPrimary : Theme.Color.textSecondary
            let day = UILabel.make(isToday ? Theme.Font.secondaryStrong : Theme.Font.secondary, ink)
            day.text = Self.parts(kinds[0].lines, i).day
            let note = UILabel.make(Theme.Font.secondary, Theme.Color.textTertiary)
            note.text = "Holiday hours"
            note.isHidden = !marked.contains(i)
            let left = UIStackView(arrangedSubviews: [day, note])
            left.axis = .vertical
            left.spacing = Theme.Space.xxs
            left.setContentHuggingPriority(.required, for: .horizontal)
            left.setContentCompressionResistancePriority(.required, for: .horizontal)
            let time = UILabel.make(isToday ? Theme.Font.secondaryDigitsStrong : Theme.Font.secondaryDigits, ink, lines: 0)
            time.textAlignment = .right
            // Drawn at its own size while the row grows or shrinks, not stretched.
            time.contentMode = .topRight
            time.text = Self.parts(kinds[0].lines, i).time
            let row = UIStackView(arrangedSubviews: [left, time])
            row.alignment = .top
            row.spacing = Theme.Space.m
            row.isLayoutMarginsRelativeArrangement = true
            row.layoutMargins = UIEdgeInsets(top: Theme.Space.s + 2, left: 0, bottom: Theme.Space.s + 2, right: 0)
            if i > 0 {
                let line = UIView()
                line.backgroundColor = Theme.Color.separator
                line.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale).isActive = true
                table.addArrangedSubview(line)
            }
            table.addArrangedSubview(row)
            times.append(time)
            notes.append(note)
        }
        addSubview(card)
        addSubview(table)
        card.translatesAutoresizingMaskIntoConstraints = false
        table.translatesAutoresizingMaskIntoConstraints = false
        var top = topAnchor

        if kinds.count > 1 {
            pill.backgroundColor = Self.picked
            let row = UIStackView()
            for (i, kind) in kinds.enumerated() {
                var c = UIButton.Configuration.plain()
                c.title = kind.name
                c.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: pad, bottom: 7, trailing: pad)
                c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var a = $0; a.font = Theme.Font.secondaryStrong; return a }
                // No dimming of its own when pressed: the pill moving is the answer.
                c.background.backgroundColor = .clear
                let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in self?.pick(i) })
                b.configurationUpdateHandler = { [weak self] b in
                    b.configuration?.baseForegroundColor = i == self?.shown ? Theme.Color.textPrimary : Theme.Color.textSecondary
                    b.accessibilityTraits = i == self?.shown ? [.button, .selected] : .button
                }
                b.setContentHuggingPriority(.required, for: .horizontal)
                b.setContentCompressionResistancePriority(.required, for: .horizontal)
                chips.append(b)
                row.addArrangedSubview(b)
            }
            scroll.showsHorizontalScrollIndicator = false
            scroll.clipsToBounds = false
            // The first choice's text starts where the page's text does.
            let side = Theme.Space.gutter - pad
            scroll.contentInset = UIEdgeInsets(top: 0, left: side, bottom: 0, right: side)
            scroll.addSubview(pill)
            scroll.addSubview(row)
            pill.translatesAutoresizingMaskIntoConstraints = false
            addSubview(scroll)
            scroll.translatesAutoresizingMaskIntoConstraints = false
            row.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: topAnchor),
                scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -Theme.Space.gutter),
                scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: Theme.Space.gutter),
                row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            ])
            hold(0)
            top = scroll.bottomAnchor
        }
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: top, constant: kinds.count > 1 ? Theme.Space.s : 0),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bottomAnchor),
            card.topAnchor.constraint(equalTo: table.topAnchor),
            card.bottomAnchor.constraint(equalTo: table.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: table.leadingAnchor, constant: -pad),
            card.trailingAnchor.constraint(equalTo: table.trailingAnchor, constant: pad),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    #if DEBUG
    /// For recordings of the switch: DMAPS_HOURS_PICK=<seconds> picks the second kind after that long, and the first again 1.5 s later.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, chips.count > 1, let wait = ProcessInfo.processInfo.environment["DMAPS_HOURS_PICK"].flatMap(Double.init) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.pick(1) }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait + 1.5) { [weak self] in self?.pick(0) }
    }
    #endif

    private static func parts(_ lines: [String], _ i: Int) -> (day: String, time: String) {
        guard i < lines.count else { return ("", "") }
        let p = lines[i].split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        return (p.first ?? "", p.count > 1 ? p[1].replacingOccurrences(of: ", ", with: "\n") : "")
    }

    /// Puts the pill behind a choice.
    private func hold(_ i: Int) {
        NSLayoutConstraint.deactivate(held)
        held = [pill.leadingAnchor.constraint(equalTo: chips[i].leadingAnchor), pill.trailingAnchor.constraint(equalTo: chips[i].trailingAnchor),
                pill.topAnchor.constraint(equalTo: chips[i].topAnchor), pill.bottomAnchor.constraint(equalTo: chips[i].bottomAnchor)]
        NSLayoutConstraint.activate(held)
    }

    /// The pill slides to the choice; the times dissolve into the new ones while the rows, and the
    /// page under them, ease to their new heights.
    private func pick(_ i: Int) {
        guard i != shown else { return }
        shown = i
        Haptics.tap()
        chips.forEach { $0.setNeedsUpdateConfiguration() }
        // The old times go out, then the new ones come in as the rows take their new heights.
        // (Dissolving one into the other showed both at once, side by side, as the widths changed.)
        let turn = i
        UIView.animate(withDuration: 0.09, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.times.forEach { $0.alpha = 0 }
            for (row, note) in self.notes.enumerated() where self.marked.contains(row) { note.alpha = 0 }
        } completion: { _ in
            guard self.shown == turn else { return }
            for (row, label) in self.times.enumerated() { label.text = Self.parts(self.kinds[turn].lines, row).time }
            // Holiday hours are about being open, not the kitchen's.
            for (row, note) in self.notes.enumerated() where self.marked.contains(row) { note.isHidden = turn != 0 }
            UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) { self.relayout() }
            UIView.animate(withDuration: 0.2, delay: 0.04, options: [.curveEaseOut, .allowUserInteraction]) {
                self.times.forEach { $0.alpha = 1 }
                self.notes.forEach { $0.alpha = 1 }
            }
        }
        let to = chips[i].convert(chips[i].bounds, to: scroll)
        hold(i)
        UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.scroll.layoutIfNeeded()
            // Brought into view, with room to see there's a choice past it.
            let inset = self.scroll.contentInset
            let width = self.scroll.bounds.width
            let most = max(-inset.left, self.scroll.contentSize.width + inset.right - width)
            var x = self.scroll.contentOffset.x
            x = min(x, to.minX - Theme.Space.gutter - 24)
            x = max(x, to.maxX + Theme.Space.gutter + 24 - width)
            self.scroll.contentOffset.x = min(max(x, -inset.left), most)
        }
    }
}

/// A view with fully round ends, whatever its height.
private final class Capsule: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}
