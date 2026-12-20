import XCTest

/// Drives the map with real touch events (drags, flicks, a pinch) while the app records frame timing
/// (DMAPS_SYNCLOG=1). Not a pass/fail test: it exists to produce Documents/sync.log for analysis.
final class SyncUITests: XCTestCase {
    func testDragMap() {
        let app = XCUIApplication()
        app.launchEnvironment["DMAPS_SYNCLOG"] = "1"
        app.launchEnvironment["DMAPS_SCREEN"] = "map"
        // Any DMAPS_* setting given to the test run (TEST_RUNNER_DMAPS_X=… xcodebuild test) goes to the app.
        for (k, v) in ProcessInfo.processInfo.environment where k.hasPrefix("DMAPS_") { app.launchEnvironment[k] = v }
        app.launch()
        sleep(5)
        let w = app.windows.firstMatch
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { w.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        // Slow steady drags, held at the end (no fling).
        for i in 0..<4 {
            let from = i % 2 == 0 ? at(0.25, 0.4) : at(0.75, 0.4)
            let to = i % 2 == 0 ? at(0.75, 0.4) : at(0.25, 0.4)
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: XCUIGestureVelocity(300), thenHoldForDuration: 0.3)
        }
        // Faster drags, released moving (the map coasts).
        for i in 0..<4 {
            let from = i % 2 == 0 ? at(0.3, 0.35) : at(0.7, 0.45)
            let to = i % 2 == 0 ? at(0.7, 0.45) : at(0.3, 0.35)
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: XCUIGestureVelocity(1200), thenHoldForDuration: 0)
            usleep(900_000)
        }
        // Zoom.
        w.pinch(withScale: 1.6, velocity: 1.2)
        sleep(1)
        w.pinch(withScale: 0.6, velocity: -1.2)
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(2)
    }
}
