import XCTest

/// Walks through the app with real touches, for screen recordings and profiling: search, results, a
/// place, back, pins, the sheet's stops, the Saved toggle, panning over Apple's places. Not pass/fail.
/// Each step is marked in the app's hitch log (DMAPS_HUD=1) through the pasteboard-free route of a
/// launch-time flag only; steps are read off the recording by the HUD clock.
final class FlowUITests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ env: [String: String] = [:]) {
        app = XCUIApplication()
        app.launchEnvironment["DMAPS_HUD"] = "1"
        app.launchEnvironment["DMAPS_SCREEN"] = "map"
        for (k, v) in env { app.launchEnvironment[k] = v }
        for (k, v) in ProcessInfo.processInfo.environment where k.hasPrefix("DMAPS_") { app.launchEnvironment[k] = v }
        if ProcessInfo.processInfo.environment["DMAPS_ATTACH"] == "1" { app.activate() } else { app.launch() }
        sleep(4)
    }

    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }
    private func pause(_ s: Double) { usleep(UInt32(s * 1_000_000)) }

    /// Search → results → place → back → another place → close.
    func testSearchFlow() {
        launch(["DMAPS_SAVED": "1"])
        // The bar is tapped by its place on screen: a tap aimed at the text field element is held back
        // a third of a second by the test runner (a finger isn't).
        let bar = at(0.5, 0.955)
        bar.tap(); pause(1.2)
        app.typeText("coffee"); pause(2.5)
        app.typeText("\n"); pause(2.0)
        let cells = app.tables.cells
        // Both rows by their names (at the middle stop the second row's photos are below the screen).
        cells.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12)).tap(); pause(2.0)
        app.buttons["Back"].firstMatch.tap(); pause(1.5)
        cells.element(boundBy: 1).coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1)).tap(); pause(2.0)
        // Sheet up to full and back down by dragging its top.
        at(0.5, 0.62).press(forDuration: 0.05, thenDragTo: at(0.5, 0.12), withVelocity: XCUIGestureVelocity(900), thenHoldForDuration: 0)
        pause(1.2)
        at(0.5, 0.12).press(forDuration: 0.05, thenDragTo: at(0.5, 0.5), withVelocity: XCUIGestureVelocity(900), thenHoldForDuration: 0)
        pause(1.2)
        app.buttons["Close"].firstMatch.tap(); pause(2.0)
        // The X closed the search too: the bar is empty again and the results' pins are gone.
        XCTAssertEqual(app.textFields.firstMatch.value as? String, app.textFields.firstMatch.placeholderValue)
        // Search again from the bar, a different word, then clear with the X.
        bar.tap(); pause(1.0)
        app.typeText("pizza"); pause(2.5)
        app.typeText("\n"); pause(2.0)
        app.buttons["Cancel"].firstMatch.tap(); pause(2.0)
    }

    /// Impatient fingers: fast flicks every way, one on top of the other, and fast pinches out and in.
    /// (The app counts names that flash: "flicker" in the hitch log.)
    func testAggressive() {
        launch(["DMAPS_SAVED": "0"])
        pause(3)
        let mid = app.otherElements["map middle"].firstMatch
        func flick(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat)) {
            at(a.0, a.1).press(forDuration: 0.02, thenDragTo: at(b.0, b.1), withVelocity: XCUIGestureVelocity(4000), thenHoldForDuration: 0)
        }
        for _ in 0..<2 {
            flick((0.5, 0.7), (0.5, 0.2)); flick((0.5, 0.7), (0.5, 0.2)); flick((0.7, 0.4), (0.2, 0.5)); flick((0.3, 0.3), (0.6, 0.7))
            mid.pinch(withScale: 0.45, velocity: -4)
            flick((0.6, 0.3), (0.3, 0.7)); flick((0.3, 0.6), (0.7, 0.3))
            mid.pinch(withScale: 2.4, velocity: 6)
            flick((0.5, 0.3), (0.5, 0.7)); flick((0.2, 0.5), (0.7, 0.4))
            mid.pinch(withScale: 0.5, velocity: -5); mid.pinch(withScale: 2, velocity: 5)
            mid.pinch(withScale: 0.4, velocity: -4); flick((0.5, 0.3), (0.5, 0.7)); mid.pinch(withScale: 2.5, velocity: 6)
            pause(1.5)
        }
    }

    /// Not a test of ours: gets Apple's Maps app in the simulator past its first-run screens (no
    /// location, no notifications), so its transit map can be opened and looked at for reference.
    func testAppleMapsReady() {
        let maps = XCUIApplication(bundleIdentifier: "com.apple.Maps"), board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        maps.launch()
        for _ in 0..<6 {
            pause(1.5)
            for name in ["Don\u{2019}t Allow", "Don't Allow", "Not Now", "Continue", "Close", "OK"] {
                for app in [board, maps] where app.buttons[name].firstMatch.exists && app.buttons[name].firstMatch.isHittable {
                    app.buttons[name].firstMatch.tap(); pause(0.8)
                }
            }
        }
    }

    /// Two fingers turn the map; the location button's compass turns with it, and taps on it bring
    /// the map back to where the user is and then north-up.
    func testTurn() {
        launch(["DMAPS_SAVED": "0"])
        let map = app.maps.firstMatch.exists ? app.maps.firstMatch : app.windows.firstMatch
        map.rotate(0.9, withVelocity: 1.2); pause(1.5)
        XCTAssertEqual(app.buttons["My location"].value as? String, "Turned")
        // Pan and pinch while turned, then a pin.
        at(0.5, 0.45).press(forDuration: 0.05, thenDragTo: at(0.3, 0.6), withVelocity: XCUIGestureVelocity(700), thenHoldForDuration: 0); pause(1.2)
        map.pinch(withScale: 1.4, velocity: 1.5); pause(1.5)
        let pins = app.buttons.matching(identifier: "pin"), frame = app.windows.firstMatch.frame
        let open = (0..<min(pins.count, 60)).map { pins.element(boundBy: $0) }.first {
            let f = $0.frame
            return f.midY > frame.height * 0.14 && f.midY < frame.height * 0.42 && f.midX > 40 && f.midX < frame.width - 90
        }
        guard let open else { XCTFail("no pin in the open"); return }
        open.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap(); pause(2.0)
        XCTAssertEqual(app.buttons["My location"].value as? String, "Turned")
        app.buttons["Close"].firstMatch.tap(); pause(1.2)
        map.rotate(-0.5, withVelocity: -1.2); pause(1.2)
        app.buttons["My location"].tap(); pause(1.5)
        app.buttons["My location"].tap(); pause(1.5)
        XCTAssertEqual(app.buttons["My location"].value as? String, "North up")
    }

    /// Back and forth in a search: the list scrolled, a row, back, a pin on the map, another pin,
    /// back to the list, the list pulled up and down, a row from further down.
    func testBrowse() {
        launch(["DMAPS_SAVED": "0"])
        at(0.5, 0.955).tap(); pause(1.2)
        app.typeText("ramen\n"); pause(3.0)
        // (The results can take a moment longer: Apple's places among them are looked up on Google first.)
        _ = app.tables.cells.firstMatch.waitForExistence(timeout: 6); pause(0.5)
        // The list, flicked up (the sheet goes to full first), then on down the list, and back.
        at(0.5, 0.75).press(forDuration: 0.05, thenDragTo: at(0.5, 0.35), withVelocity: XCUIGestureVelocity(1400), thenHoldForDuration: 0)
        pause(1.5)
        for _ in 0..<2 {
            at(0.5, 0.7).press(forDuration: 0.05, thenDragTo: at(0.5, 0.25), withVelocity: XCUIGestureVelocity(1800), thenHoldForDuration: 0)
            pause(1.2)
        }
        let scrolled = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); scrolled.lifetime = .keepAlways; scrolled.name = "s1-scrolled"; add(scrolled)
        at(0.5, 0.3).press(forDuration: 0.05, thenDragTo: at(0.5, 0.75), withVelocity: XCUIGestureVelocity(2400), thenHoldForDuration: 0)
        pause(1.5)
        // A row that's on screen (the table also holds rows it has made ahead, off screen), then back.
        let screen = app.windows.firstMatch.frame
        let cells = app.tables.cells
        let rows = (0..<min(cells.count, 12)).map { cells.element(boundBy: $0) }
            .filter { $0.frame.minY > screen.height * 0.2 && $0.frame.minY < screen.height * 0.6 }
            .sorted { $0.frame.minY < $1.frame.minY }
        guard let row = rows.first else { XCTFail("no row on screen"); return }
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12)).tap(); pause(2.2)
        let opened = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); opened.lifetime = .keepAlways; add(opened)
        app.buttons["Back"].firstMatch.tap(); pause(1.6)
        // The sheet down to half, then pins on the map: one, another.
        // (Only if it's at full: back from a place opened from the list leaves it at half, and the
        // same drag would then be on the map, carrying the pins off the screen.)
        let field = app.textFields.firstMatch
        if field.exists, field.frame.minY < app.windows.firstMatch.frame.height * 0.3 {
            at(0.5, 0.09).press(forDuration: 0.05, thenDragTo: at(0.5, 0.5), withVelocity: XCUIGestureVelocity(1000), thenHoldForDuration: 0)
            pause(1.5)
        }
        let half = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); half.lifetime = .keepAlways; half.name = "s2-half"; add(half)
        let frame = app.windows.firstMatch.frame
        let pins = app.buttons.matching(identifier: "pin")
        let open = (0..<min(pins.count, 40)).map { pins.element(boundBy: $0) }.filter {
            let f = $0.frame
            return f.midY > frame.height * 0.12 && f.midY < frame.height * 0.42 && f.midX > 40 && f.midX < frame.width - 90
        }
        for name in open.prefix(2).map(\.label) {
            app.buttons.matching(NSPredicate(format: "identifier == 'pin' AND label == %@", name)).firstMatch.tap()
            pause(2.4)
        }
        // (A list is under the place here, so it has a back button.)
        let pinned = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); pinned.lifetime = .keepAlways; pinned.name = "s3-pin"; add(pinned)
        app.buttons["Back"].firstMatch.tap(); pause(1.6)
        // A bare spot on the map: nothing opens, the list stays.
        let taken = (0..<min(pins.count, 60)).map { pins.element(boundBy: $0).frame }
        let spots = stride(from: 0.14, through: 0.4, by: 0.04).flatMap { y in stride(from: 0.1, through: 0.7, by: 0.1).map { x in (x, y) } }
        if let free = spots.first(where: { s in
            let p = CGPoint(x: frame.width * s.0, y: frame.height * s.1)
            return !taken.contains { $0.insetBy(dx: -70, dy: -34).contains(p) }
        }) {
            at(free.0, free.1).tap(); pause(1.2)
        }
        app.buttons["Cancel"].firstMatch.tap(); pause(2.0)
    }

    /// The sheet and the list in it under one finger: a slow drag up from inside the list raises the
    /// sheet and then scrolls the list; a long pull down brings the list to its start and then the
    /// sheet down with it; then flicks.
    func testSheetDrags() {
        launch(["DMAPS_SAVED": "0"])
        at(0.5, 0.955).tap(); pause(1.2)
        app.typeText("ramen\n"); pause(3.0)
        at(0.5, 0.82).press(forDuration: 0.05, thenDragTo: at(0.5, 0.3), withVelocity: XCUIGestureVelocity(450), thenHoldForDuration: 0.4)
        pause(1.5)
        at(0.5, 0.7).press(forDuration: 0.05, thenDragTo: at(0.5, 0.45), withVelocity: XCUIGestureVelocity(450), thenHoldForDuration: 0.4)
        pause(1.2)
        at(0.5, 0.22).press(forDuration: 0.05, thenDragTo: at(0.5, 0.85), withVelocity: XCUIGestureVelocity(450), thenHoldForDuration: 0.4)
        pause(1.8)
        // Flicks from inside the list: up to full, down to half, down again to the bar.
        at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: at(0.5, 0.5), withVelocity: XCUIGestureVelocity(1600), thenHoldForDuration: 0)
        pause(1.5)
        at(0.5, 0.4).press(forDuration: 0.05, thenDragTo: at(0.5, 0.7), withVelocity: XCUIGestureVelocity(1600), thenHoldForDuration: 0)
        pause(1.5)
        at(0.5, 0.7).press(forDuration: 0.05, thenDragTo: at(0.5, 0.95), withVelocity: XCUIGestureVelocity(1600), thenHoldForDuration: 0)
        pause(2.0)
    }

    /// The sheet's stops: no half way without a search; a swipe down on the full sheet closes the
    /// search; a place picked from the results at full height opens at half.
    func testSheetStops() {
        launch(["DMAPS_SAVED": "0"])
        let h = app.windows.firstMatch.frame.height
        let field = app.textFields.firstMatch
        // Pulled up part of the way and let go: half only with the keyboard (a search begun).
        at(0.5, 0.955).press(forDuration: 0.05, thenDragTo: at(0.5, 0.55), withVelocity: XCUIGestureVelocity(300), thenHoldForDuration: 0.5)
        pause(1.5)
        XCTAssert(field.frame.midY > h * 0.85 || app.keyboards.count > 0, "left open with no search: field at \(field.frame.midY / h)")
        // Pulled all the way: full, and typing.
        if field.frame.midY > h * 0.2 {
            let y = field.frame.midY / h
            at(0.5, y).press(forDuration: 0.05, thenDragTo: at(0.5, 0.1), withVelocity: XCUIGestureVelocity(600), thenHoldForDuration: 0.3)
            pause(1.5)
        }
        XCTAssert(field.frame.midY < h * 0.2, "not full")
        XCTAssert(app.keyboards.count > 0, "no keyboard at full")
        // Swiped down: back to the bar, search closed.
        at(0.5, 0.2).press(forDuration: 0.05, thenDragTo: at(0.5, 0.5), withVelocity: XCUIGestureVelocity(900), thenHoldForDuration: 0)
        pause(1.8)
        XCTAssert(field.frame.midY > h * 0.85, "swipe down didn't close: field at \(field.frame.midY / h)")
        XCTAssertEqual(app.keyboards.count, 0)
        // A tap on the bar: half, with the bar clear of the keyboard.
        at(0.5, 0.955).tap(); pause(1.5)
        XCTAssert(app.keyboards.count > 0, "no keyboard after a tap")
        XCTAssert(field.frame.midY > h * 0.3, "tap went to full: \(field.frame.midY / h)")
        XCTAssert(field.frame.maxY < app.keyboards.firstMatch.frame.minY - 20, "keyboard over the bar: field \(field.frame.maxY), keyboard \(app.keyboards.firstMatch.frame.minY)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.lifetime = .keepAlways; add(shot)
        app.buttons["Cancel"].firstMatch.tap(); pause(1.2)
        // A search: results at half. Up to full, pick one: the place opens at half.
        at(0.5, 0.955).tap(); pause(1.2)
        app.typeText("ramen\n"); pause(3.0)
        XCTAssert(abs(field.frame.midY / h - 0.5) < 0.15, "results not at half: \(field.frame.midY / h)")
        at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: at(0.5, 0.3), withVelocity: XCUIGestureVelocity(1200), thenHoldForDuration: 0)
        pause(1.5)
        XCTAssert(field.frame.midY < h * 0.2, "results not at full")
        at(0.4, 0.22).tap(); pause(2.0)
        let directions = app.buttons["Directions"].firstMatch
        XCTAssert(directions.exists, "no place page")
        XCTAssert(directions.frame.midY > h * 0.45, "place not at half: \(directions.frame.midY / h)")
    }

    /// Taps the pin named in DMAPS_TAP (for looking at one place's page as a tap opens it).
    func testTapNamed() {
        guard let name = ProcessInfo.processInfo.environment["DMAPS_TAP"] else { return }
        launch(["DMAPS_SAVED": "0"])
        pause(4)
        // With DMAPS_QUERY: that search first, and the row with the name is tapped, not a pin.
        if let q = ProcessInfo.processInfo.environment["DMAPS_QUERY"] {
            at(0.5, 0.955).tap(); pause(1.2)
            app.typeText(q + "\n"); pause(4)
            at(0.5, 0.75).press(forDuration: 0.05, thenDragTo: at(0.5, 0.2), withVelocity: XCUIGestureVelocity(1200), thenHoldForDuration: 0)
            pause(1.5)
            let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            for _ in 0..<8 where !row.isHittable { app.swipeUp(velocity: 600); pause(0.8) }
            XCTAssert(row.exists && row.isHittable, "no row named \(name)")
            row.tap()
            pause(6)
            // Found on Google: the page isn't the Apple-only one (which offers Apple's own card).
            XCTAssertFalse(app.buttons["Hours & more"].exists, "opened as an Apple-only place")
            pause(3)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.lifetime = .keepAlways; add(shot)
            return
        }
        let pin = app.buttons.matching(NSPredicate(format: "identifier == 'pin' AND label BEGINSWITH %@", name)).firstMatch
        // The map is moved first (which shrinks the search bar to its small size), as a place is
        // usually tapped after looking around.
        at(0.5, 0.4).press(forDuration: 0.05, thenDragTo: at(0.5, 0.43), withVelocity: XCUIGestureVelocity(300), thenHoldForDuration: 0)
        pause(0.3)
        XCTAssert(pin.waitForExistence(timeout: 8), "no pin named \(name)")
        pin.tap()
        pause(2.5)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.lifetime = .keepAlways; add(shot)
        // The name in the bar has its room: it isn't squeezed into a sliver.
        let title = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", name)).allElementsBoundByIndex
            .filter { $0.frame.minY > app.frame.height * 0.5 }.first
        XCTAssertNotNil(title, "no title")
        if let title { XCTAssertGreaterThan(title.frame.width, 100, "title squeezed: \(title.frame)") }
        pause(1)
    }

    /// How long the search bar takes to react to a tap: at the bottom of the screen, and half way up.
    func testBarLatency() {
        launch(["DMAPS_SAVED": "1"])
        at(0.5, 0.955).tap(); pause(1.5)
        app.typeText("coffee\n"); pause(2.5)
        at(0.4, 0.62).tap(); pause(1.5)
        app.buttons["Cancel"].firstMatch.tap(); pause(1.5)
        at(0.5, 0.955).tap(); pause(1.5)
        app.buttons["Cancel"].firstMatch.tap(); pause(1.0)
    }

    /// Pins: tap one, another, the map, then with Apple's places.
    func testPins() {
        launch(["DMAPS_SAVED": "1"])
        let pins = app.buttons.matching(identifier: "pin")
        let n = pins.count
        guard n > 3 else { XCTFail("no pins"); return }
        // Pins well inside the top half (clear of the buttons and the sheet).
        let frame = app.windows.firstMatch.frame
        let ok = (0..<min(n, 60)).map { pins.element(boundBy: $0) }.filter {
            let f = $0.frame
            return f.midY > frame.height * 0.14 && f.midY < frame.height * 0.42 && f.midX > 40 && f.midX < frame.width - 90
        }
        guard ok.count >= 3 else { XCTFail("too few pins in the open"); return }
        let names = ok.prefix(3).map(\.label)
        for name in names {
            app.buttons.matching(NSPredicate(format: "identifier == 'pin' AND label == %@", name)).firstMatch.tap()
            pause(2.2)
        }
        // Tapped on the map, with no list under it: nothing to go back to, only the X.
        XCTAssertFalse(app.buttons["Back"].exists, "a place tapped on the map shows a back button")
        app.buttons["Close"].firstMatch.tap(); pause(1.5)
        // Apple's places.
        app.buttons["Saved places"].tap(); pause(3.0)
        let apple = app.buttons.matching(identifier: "pin")
        let ok2 = (0..<min(apple.count, 60)).map { apple.element(boundBy: $0) }.filter {
            let f = $0.frame
            return f.midY > frame.height * 0.14 && f.midY < frame.height * 0.42 && f.midX > 40 && f.midX < frame.width - 90
        }
        for name in ok2.prefix(2).map(\.label) {
            app.buttons.matching(NSPredicate(format: "identifier == 'pin' AND label == %@", name)).firstMatch.tap()
            pause(3.0)
        }
        // One by the buttons at the right edge: its name has to keep out from under them.
        let edge = (0..<min(apple.count, 60)).map { apple.element(boundBy: $0) }.first {
            let f = $0.frame
            return f.midX > frame.width - 120 && f.midX < frame.width - 20 && f.midY > frame.height * 0.08 && f.midY < frame.height * 0.3
        }
        if let edge {
            app.buttons.matching(NSPredicate(format: "identifier == 'pin' AND label == %@", edge.label)).firstMatch.tap()
            pause(3.0)
        }
        app.buttons["Close"].firstMatch.tap(); pause(1.5)
    }

    /// Apple's places while moving around: flicks away and back, a long drag, a pinch in.
    /// (Zooming out is watched with DMAPS_SCREEN=zoom instead: a pinch that starts at the screen's
    /// corners puts one finger on the search bar's strip, and the map never gets it.)
    func testPanApple() {
        launch(["DMAPS_SAVED": "0"])
        pause(4)
        for _ in 0..<2 {
            for (a, b) in [((0.5, 0.6), (0.5, 0.25)), ((0.5, 0.6), (0.5, 0.25)), ((0.5, 0.25), (0.5, 0.6)), ((0.5, 0.25), (0.5, 0.6)),
                           ((0.75, 0.4), (0.25, 0.4)), ((0.25, 0.4), (0.75, 0.4))] {
                at(a.0, a.1).press(forDuration: 0.05, thenDragTo: at(b.0, b.1), withVelocity: XCUIGestureVelocity(1000), thenHoldForDuration: 0)
                pause(2.0)
            }
        }
        // One long slow drag with the finger down the whole time.
        at(0.5, 0.65).press(forDuration: 0.05, thenDragTo: at(0.5, 0.2), withVelocity: XCUIGestureVelocity(120), thenHoldForDuration: 1.5)
        pause(2)
        app.windows.firstMatch.pinch(withScale: 2, velocity: 1)
        pause(3)
    }
}
