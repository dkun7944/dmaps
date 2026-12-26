import MapKit
import SwiftUI

/// The map's color treatment. MKMapView has no color controls, but SwiftUI's color effects
/// (hueRotation, colorMultiply, saturation, contrast) apply to a UIKit view wrapped in a
/// UIViewRepresentable, so the map is hosted through SwiftUI just for them. Only the map tiles
/// are affected: pins and chrome sit above, in UIKit.
@MainActor
final class MapTint: ObservableObject {
    /// Saved places on: the whole map warms slightly toward yellow.
    @Published var warm = false

    /// The dark map's own treatment (see `MapEffectsView`), adjustable from the map-colors panel and kept.
    struct Setting {
        let key: String, name: String, range: ClosedRange<Double>, normal: Double
        var value: Double { (UserDefaults.standard.object(forKey: key) as? Double) ?? normal }
    }
    static let saturationSetting = Setting(key: "map.saturation", name: "Saturation", range: 0...1.5, normal: 0.45)
    static let contrastSetting = Setting(key: "map.contrast", name: "Contrast", range: 0.6...2, normal: 1.2)
    static let brightnessSetting = Setting(key: "map.brightness", name: "Brightness", range: -0.3...0.3, normal: -0.02)
    @Published var saturation = saturationSetting.value { didSet { UserDefaults.standard.set(saturation, forKey: Self.saturationSetting.key) } }
    @Published var contrast = contrastSetting.value { didSet { UserDefaults.standard.set(contrast, forKey: Self.contrastSetting.key) } }
    @Published var brightness = brightnessSetting.value { didSet { UserDefaults.standard.set(brightness, forKey: Self.brightnessSetting.key) } }

    func setWarm(_ on: Bool, animated: Bool) {
        guard on != warm else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.6)) { warm = on }
        } else {
            warm = on
        }
    }
}

struct MapEffectsView: View {
    let map: MKMapView
    @ObservedObject var tint: MapTint
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        MapHost(map: map)
            // Hue rotation alone can't color grays and whites, so a faint yellow multiply carries the
            // tint; on the light map a few degrees of rotation pull its own colors the same way. (On the
            // dark map rotation turns the navy teal rather than warm, so not there.)
            .hueRotation(.degrees(tint.warm && !dark ? -3 : 0))
            .colorMultiply(!tint.warm ? .white
                           : dark ? Color(red: 1, green: 0.93, blue: 0.64)
                           : Color(red: 1, green: 0.985, blue: 0.92))
            // A dark map can't be multiplied toward yellow (taking blue out of navy leaves olive), so
            // golden light is screened on top as well.
            .overlay(Color(red: 1, green: 0.78, blue: 0.25)
                .opacity(tint.warm && dark ? 0.06 : 0)
                .blendMode(.screen)
                .allowsHitTesting(false))
            // The dark map as Apple draws it is navy and purple. Most of that is taken out, toward
            // dark gray: not all of it, so parks, water and blocks still tell apart.
            .saturation(dark ? tint.saturation : 1)
            // And a little more contrast, a little darker: streets and blocks stand apart more, on a
            // map nearer black.
            .contrast(dark ? tint.contrast : 1)
            .brightness(dark ? tint.brightness : 0)
            .ignoresSafeArea()
    }
}

private struct MapHost: UIViewRepresentable {
    let map: MKMapView
    func makeUIView(context: Context) -> MKMapView { map }
    func updateUIView(_ view: MKMapView, context: Context) {}
}

/// Sliders for the dark map's saturation, contrast and brightness, each with its number, over the map.
@MainActor
final class MapTuner: UIView {
    private let tint: MapTint
    private var rows: [(MapTint.Setting, UISlider, UILabel, ReferenceWritableKeyPath<MapTint, Double>)] = []
    var onClose: (() -> Void)?

    init(tint: MapTint) {
        self.tint = tint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let frost = Chrome.blur()
        frost.clipsToBounds = true
        frost.layer.cornerRadius = Theme.Radius.l
        frost.layer.cornerCurve = .continuous
        frost.layer.borderWidth = 1 / UIScreen.main.scale
        frost.layer.borderColor = Chrome.border.resolvedColor(with: traitCollection).cgColor
        addSubview(frost)
        frost.pinEdges(to: self)

        let title = UILabel()
        title.text = "Map colors"
        title.font = Theme.Font.bodyStrong
        title.textColor = Theme.Color.textPrimary
        let reset = UIButton(type: .system)
        reset.setTitle("Reset", for: .normal)
        reset.titleLabel?.font = Theme.Font.secondaryStrong
        reset.addAction(UIAction { [weak self] _ in self?.reset() }, for: .touchUpInside)
        let done = UIButton(type: .system)
        done.setTitle("Done", for: .normal)
        done.titleLabel?.font = Theme.Font.secondaryStrong
        done.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        let head = UIStackView(arrangedSubviews: [title, UIView(), reset, done])
        head.spacing = Theme.Space.l
        head.alignment = .center

        let stack = UIStackView(arrangedSubviews: [head])
        stack.axis = .vertical
        stack.spacing = Theme.Space.s
        for (setting, path) in [(MapTint.saturationSetting, \MapTint.saturation),
                                (MapTint.contrastSetting, \MapTint.contrast),
                                (MapTint.brightnessSetting, \MapTint.brightness)] {
            let name = UILabel()
            name.text = setting.name
            name.font = Theme.Font.secondary
            name.textColor = Theme.Color.textSecondary
            let number = UILabel()
            number.font = Theme.Font.secondaryDigitsStrong
            number.textColor = Theme.Color.textPrimary
            number.textAlignment = .right
            let slider = UISlider()
            slider.minimumValue = Float(setting.range.lowerBound)
            slider.maximumValue = Float(setting.range.upperBound)
            slider.accessibilityLabel = setting.name
            slider.addAction(UIAction { [weak self] _ in self?.moved(slider) }, for: .valueChanged)
            let row = UIStackView(arrangedSubviews: [name, slider, number])
            row.spacing = Theme.Space.m
            row.alignment = .center
            name.widthAnchor.constraint(equalToConstant: 78).isActive = true
            number.widthAnchor.constraint(equalToConstant: 44).isActive = true
            stack.addArrangedSubview(row)
            rows.append((setting, slider, number, path))
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stack.pinEdges(to: self, insets: UIEdgeInsets(top: Theme.Space.m, left: Theme.Space.l, bottom: Theme.Space.m, right: Theme.Space.l))
        show()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func show() {
        for (_, slider, number, path) in rows {
            slider.value = Float(tint[keyPath: path])
            number.text = String(format: "%.2f", tint[keyPath: path])
        }
    }

    private func moved(_ slider: UISlider) {
        guard let row = rows.first(where: { $0.1 === slider }) else { return }
        // To two places: the number shown is the number in use.
        let v = (Double(slider.value) * 100).rounded() / 100
        tint[keyPath: row.3] = v
        row.2.text = String(format: "%.2f", v)
    }

    private func reset() {
        for (setting, _, _, path) in rows { tint[keyPath: path] = setting.normal }
        show()
    }
}
