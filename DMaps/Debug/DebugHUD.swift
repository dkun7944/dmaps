#if DEBUG
import UIKit

/// DMAPS_HUD=1: a running clock and a dot at each touch, drawn over everything, so every frame of a
/// screen recording says when it is and where the finger was. The clock is milliseconds since launch
/// and changes on every screen refresh the main thread kept up with; a refresh it missed shows as a
/// jump, and is written to Documents/hitches.log with how long the main thread was away.
@MainActor
final class DebugHUD {
    static let enabled = ProcessInfo.processInfo.environment["DMAPS_HUD"] == "1"
    static let shared = DebugHUD()

    private var window: UIWindow?
    private let label = UILabel()
    private let note = UILabel()
    private var link: CADisplayLink?
    private var dots: [ObjectIdentifier: UIView] = [:]
    /// What the clock counts from (the main thread's sampler keeps the same time: see MainSampler).
    let start = CACurrentMediaTime()
    private var last: CFTimeInterval = 0
    private var log: FileHandle?

    func install(in scene: UIWindowScene) {
        guard Self.enabled, window == nil else { return }
        let w = PassThroughWindow(windowScene: scene)
        w.windowLevel = .alert + 100
        w.isUserInteractionEnabled = false
        w.backgroundColor = .clear
        w.rootViewController = UIViewController()
        w.rootViewController?.view.backgroundColor = .clear
        w.isHidden = false
        window = w
        for (l, y) in [(label, 58.0), (note, 74.0)] {
            l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            l.textColor = .yellow
            l.backgroundColor = UIColor.black.withAlphaComponent(0.75)
            l.frame = CGRect(x: 4, y: y, width: l === label ? 62 : 150, height: 15)
            l.textAlignment = l === label ? .right : .left
            w.addSubview(l)
        }
        note.isHidden = true
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("hitches.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        log = try? FileHandle(forWritingTo: url)
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        let frame = l.targetTimestamp - l.timestamp
        if last > 0, now - last > frame * 1.5 {
            let missed = Int(((now - last) / frame).rounded()) - 1
            write(String(format: "%.0f hitch %.0fms (%d refreshes missed)", (last - start) * 1000, (now - last) * 1000, missed))
        }
        last = now
        label.text = String(format: "%.0f", (now - start) * 1000)
    }

    /// A line in the hitch log (and on screen for a moment), to mark what the run was doing.
    func mark(_ text: String) {
        guard Self.enabled else { return }
        write(String(format: "%.0f %@", (CACurrentMediaTime() - start) * 1000, text))
        note.text = " " + text
        note.isHidden = false
    }

    private func write(_ line: String) {
        log?.write((line + "\n").data(using: .utf8)!)
    }

    /// From the app's window: every touch gets a ring while it's down, and for a moment after.
    func touches(_ event: UIEvent, in source: UIWindow) {
        guard let window, let all = event.allTouches else { return }
        for t in all {
            let id = ObjectIdentifier(t)
            let p = t.location(in: nil)
            switch t.phase {
            case .began:
                let d = UIView(frame: CGRect(x: 0, y: 0, width: 34, height: 34))
                d.layer.cornerRadius = 17
                d.layer.borderWidth = 2.5
                d.layer.borderColor = UIColor.systemRed.cgColor
                d.backgroundColor = UIColor.systemRed.withAlphaComponent(0.25)
                d.center = p
                window.addSubview(d)
                dots[id] = d
                write(String(format: "%.0f touch down %.0f,%.0f", (CACurrentMediaTime() - start) * 1000, p.x, p.y))
            case .moved, .stationary:
                dots[id]?.center = p
            case .ended, .cancelled:
                guard let d = dots.removeValue(forKey: id) else { continue }
                d.center = p
                d.backgroundColor = .clear
                write(String(format: "%.0f touch up %.0f,%.0f", (CACurrentMediaTime() - start) * 1000, p.x, p.y))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { d.removeFromSuperview() }
            default: break
            }
        }
    }

    private final class PassThroughWindow: UIWindow {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    }
}

/// The app's window in debug builds: tells the HUD about touches.
final class DebugWindow: UIWindow {
    override func sendEvent(_ event: UIEvent) {
        if DebugHUD.enabled, event.type == .touches { DebugHUD.shared.touches(event, in: self) }
        super.sendEvent(event)
    }
}
#endif
