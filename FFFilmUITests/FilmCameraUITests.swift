#if DEBUG && os(iOS) && targetEnvironment(simulator)
import CoreImage
import UIKit
import XCTest

/// The fixture replaces the sensor, system album and, when requested, Files handoff.
@MainActor
final class FilmCameraUITests: XCTestCase {
    private func launch(denied: Bool = false, save: String? = nil, arguments: [String] = [],
                        language: String = "en", opening url: URL? = nil, lut: String? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Override the language only for this process, without deleting the
        // simulator user's saved app language.
        app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "en" ? "en_US" : "zh_CN",
                                "-fffilm.app-language", language]
        app.launchArguments += arguments
        app.launchEnvironment["FFFILM_CAMERA_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["FFFILM_CAMERA_LUT"] = lut
        if denied { app.launchEnvironment["FFFILM_CAMERA_DENIED"] = "1" }
        app.launchEnvironment["FFFILM_CAMERA_SAVE"] = save
        if let url { app.open(url) } else { app.launch() }
        return app
    }

    private func button(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        // Only a control backed by this test's isolated sensor and album
        // can be tapped, including after a relaunch or a denied permission.
        let matches = app.buttons.matching(identifier: name)
        let item: XCUIElement
        if name.hasPrefix("camera-home-") || name == "camera-shutter" {
            let fixture = "camera-fixture-" + (app.launchEnvironment["FFFILM_CAMERA_FIXTURE"] ?? "missing")
            item = matches.matching(NSPredicate(format: "value BEGINSWITH %@", fixture)).firstMatch
        } else {
            item = matches.firstMatch
        }
        XCTAssertTrue(item.waitForExistence(timeout: 8), name)
        return item
    }

    private func ready(_ app: XCUIApplication, asRoot: Bool = false) {
        let shutter = button("camera-shutter", app)
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: shutter)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 12), .completed, app.debugDescription)
        XCTAssertFalse(app.staticTexts["camera-error"].exists)
        if asRoot {
            // A cover leaves a hidden tab bar in the hierarchy. A cold external open must
            // go straight to the finder without mounting a tool underneath it.
            XCTAssertFalse(app.tabBars.firstMatch.exists)
        } else {
            XCTAssertFalse(app.tabBars.firstMatch.isHittable)
        }
    }

    private func element(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: name).firstMatch
    }

    private func wait(_ item: XCUIElement, _ format: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, "\(format): \(item.label)")
    }

    /// The accessibility frame includes the label. The 60 pt track is at
    /// its trailing edge on both a phone and a wider iPad sheet.
    private func switchCenter(_ toggle: XCUIElement) -> XCUICoordinate {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -30, dy: 0))
    }

    private func turnOn(_ toggle: XCUIElement) {
        switchCenter(toggle).tap()
        wait(toggle, "value == '1'")
    }

    /// Drags a limit by its 18 thirds of a stop. The thumb is 28 pt wide.
    private func slide(_ slider: XCUIElement, from: CGFloat, to: CGFloat) {
        func point(_ third: CGFloat) -> XCUICoordinate {
            slider.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                .withOffset(CGVector(dx: 14 + (slider.frame.width - 28) * (third - 1) / 17, dy: 0))
        }
        point(from).press(forDuration: 0.1, thenDragTo: point(to), withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    /// Rows further down the settings only exist once they are scrolled near.
    private func reveal(_ item: XCUIElement, _ app: XCUIApplication) {
        for _ in 0..<5 where !item.exists || !item.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(item.exists && item.isHittable)
    }

    /// Film, aspect, exposure, lock, film edges and settings share the folded tray.
    private func control(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        if !app.buttons[name].firstMatch.exists {
            let back = app.buttons["camera-tray-back"].firstMatch
            if back.exists { back.tap() } else { button("camera-controls", app).tap() }
        }
        return button(name, app)
    }

    /// The capture format is a camera setting, remembered for every lens.
    /// Leaves the settings open on the chosen row.
    private func chooseFormat(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        control("camera-settings", app).tap()
        let row = button(name, app)
        row.tap()
        wait(row, "selected == true")
        return row
    }

    /// From any page or the grid back to the plain finder.
    private func closeTray(_ app: XCUIApplication) {
        let grabber = app.buttons["camera-tray-close"].firstMatch
        if grabber.exists { grabber.tap() } else { button("camera-controls", app).tap() }
        _ = button("camera-flip", app)
    }

    private func record(_ name: String, _ app: XCUIApplication) {
        // App-only snapshots can clip the landscape window to the previous
        // portrait bounds immediately after rotating the simulator.
        let capture = XCTAttachment(screenshot: XCUIDevice.shared.orientation.isLandscape
                                   ? XCUIScreen.main.screenshot() : app.screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }

    private func meanColor(_ image: CIImage, context: CIContext) -> [UInt8] {
        let average = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
        var mean = [UInt8](repeating: 0, count: 4)
        context.render(average, toBitmap: &mean, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return mean
    }

    func testCameraLinkReusesFinderAndReturnsToTheOriginalTool() throws {
        let link = try XCTUnwrap(URL(string: "fffilm://camera"))
        let app = launch(arguments: ["-fffilm.camera.home", "tools"], opening: link)
        ready(app, asRoot: true)
        record("Camera deep link at launch", app)
        button("camera-back", app).tap()

        // Unlike a browsing sheet, the sensor editor must keep its uncommitted draft.
        let edit = app.buttons["capture-sensor-fps-edit"].firstMatch
        reveal(edit, app)
        edit.tap()
        let fps = app.textFields["capture-sensor-fps-input"].firstMatch
        XCTAssertTrue(fps.waitForExistence(timeout: 4))
        fps.tap()
        fps.typeText("37.5")
        XCUIDevice.shared.system.open(link)
        wait(fps, "hittable == true AND value == '37.5'")
        app.buttons["Cancel"].firstMatch.tap()
        ready(app)
        button("camera-back", app).tap()
        let shutter = app.tabBars.buttons["Shutter"].firstMatch
        XCTAssertTrue(shutter.waitForExistence(timeout: 5))
        shutter.tap()

        // An external open must dismiss a browsing sheet and preserve the mounted tab.
        button("tools-album", app).tap()
        _ = button("camera-sheet-done", app)
        XCUIDevice.shared.system.open(link)
        ready(app)
        let mode = button("camera-mode", app)
        mode.tap()
        wait(mode, "value == 'Pro'")
        control("camera-settings", app).tap()
        let done = button("camera-sheet-done", app)
        XCUIDevice.shared.system.open(link)
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        ready(app)
        XCTAssertFalse(app.buttons["camera-tray-close"].exists)
        wait(mode, "value == 'Pro'")
        XCTAssertEqual(app.buttons.matching(identifier: "camera-shutter").count, 1)
        button("camera-back", app).tap()
        XCTAssertTrue(shutter.waitForExistence(timeout: 5) && shutter.isSelected)

        // A rig editor owns an unsaved note. The launch waits for an explicit decision.
        button("shutter-rig-configure", app).tap()
        let draft = element("shutter-rig-camera", app)
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        draft.tap()
        draft.typeText("Route test")
        XCUIDevice.shared.system.open(link)
        XCTAssertTrue((draft.value as? String)?.contains("Route test") == true)
        app.buttons["Cancel"].firstMatch.tap()
        ready(app)
        button("camera-back", app).tap()
        XCTAssertTrue(shutter.waitForExistence(timeout: 5) && shutter.isSelected)
    }

    func testCameraLinkLeavesFirstLaunchChoiceAndRespectsSceneSelection() throws {
        let link = try XCTUnwrap(URL(string: "fffilm://camera"))
        let app = launch(opening: link)
        ready(app, asRoot: true)
        app.terminate()
        app.launch()
        button("camera-home-camera", app).tap()
        ready(app)
        app.terminate()
        app.open(link)
        ready(app, asRoot: true)
        let mode = button("camera-mode", app)
        mode.tap()
        wait(mode, "value == 'Pro'")

        let configuration = try XCTUnwrap(URL(string: "fffilm://configuration?camera=alexa35&mode=open-gate&resolution=a35-open&codec=arriraw&project=24&sensor=24&sensorOverdrive=false&media=1tb&hours=1"))
        XCUIDevice.shared.system.open(configuration)
        let apply = app.alerts.buttons.matching(NSPredicate(format: "identifier == 'handoff-apply' OR label == 'Apply'")).firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 8), app.debugDescription)
        if UIDevice.current.userInterfaceIdiom == .pad {
            // Configuration opens a second tools scene. A camera link must prefer the existing Pro finder.
            apply.tap()
            XCTAssertTrue(element("plan-capacity-output", app).waitForExistence(timeout: 6))
        }
        XCUIDevice.shared.system.open(link)
        ready(app)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "camera-shutter").count, 1)
        if UIDevice.current.userInterfaceIdiom == .pad { wait(mode, "value == 'Pro'") }
        record("Camera after configuration handoff", app)
    }

    func testFirstLaunchCaptureSettingsAndReturnToPreviousTool() {
        let app = launch()
        record("First launch", app)
        button("camera-home-camera", app).tap()
        ready(app)
        // A 3:2 frame spans the phone, and nothing in the tray moves it.
        let finder = element("camera-viewfinder", app)
        let size = finder.frame.size
        if app.frame.width < 500 {
            XCTAssertEqual(size.width, app.frame.width, accuracy: 1)
            XCTAssertEqual(size.height, app.frame.width * 1.5, accuracy: 1)
        }
        // A narrow EV scale is docked to the side of the screen.
        let histogram = element("camera-histogram", app)
        XCTAssertTrue(histogram.waitForExistence(timeout: 8))
        XCTAssertEqual(histogram.label, "Exposure histogram")
        let ev = "−?[0-9]+[.][0-9]"
        wait(histogram, "value MATCHES 'Middle grey at EV \(ev)[0-9], highlights [+]3 EV, shadows −6 EV, grey offset [+]\(ev)[0-9] EV, scene from EV \(ev) to EV \(ev)'")
        XCTAssertEqual(histogram.frame.width, 54, accuracy: 5)
        XCTAssertEqual(histogram.frame.height, 252, accuracy: 14)
        XCTAssertLessThan(histogram.frame.maxX, finder.frame.midX)
        if app.frame.width < 500 {
            XCTAssertTrue(finder.frame.contains(histogram.frame))
            XCTAssertEqual(histogram.frame.minX, app.frame.minX, accuracy: 0.5)
        }
        XCTAssertFalse(histogram.frame.intersects(element("camera-lenses", app).frame))
        let smartReading = histogram.value as? String ?? ""
        record("Film camera", app)
        button("camera-controls", app).tap()
        _ = button("camera-tray-close", app)
        record("Camera controls", app)
        control("camera-exposure", app).tap()
        XCTAssertTrue(button("camera-metering-smart", app).isSelected)
        wait(element("camera-film-meter", app), "label BEGINSWITH 'Film correction +'")
        button("camera-metering-spot", app).tap()
        wait(finder, "value CONTAINS 'Spot'")
        wait(histogram, "value BEGINSWITH 'Middle grey' AND value != '\(smartReading)'")
        XCTAssertTrue(button("camera-metering-spot", app).isSelected)
        app.sliders["camera-slider-bias"].adjust(toNormalizedSliderPosition: 0.7)
        XCTAssertTrue(app.staticTexts["camera-bias"].waitForExistence(timeout: 4))
        XCTAssertEqual(finder.frame.size, size)
        record("Exposure over the finder", app)
        button("camera-metering-average", app).tap()
        wait(finder, "value CONTAINS 'Average'")
        XCTAssertTrue(app.staticTexts["camera-bias"].exists)
        control("camera-settings", app).tap()
        let correction = app.switches["camera-auto-correct-scan"].firstMatch
        XCTAssertTrue(correction.waitForExistence(timeout: 4))
        XCTAssertEqual(correction.value as? String, "0")
        // The camera's own settings only. The app's are in the Settings tab.
        XCTAssertTrue(app.navigationBars["Camera settings"].exists)
        XCTAssertFalse(element("app-language-picker", app).exists)
        let plain = app.switches["camera-save-plain"].firstMatch
        let original = app.switches["camera-save-original"].firstMatch
        XCTAssertTrue(plain.waitForExistence(timeout: 4))
        XCTAssertEqual(plain.value as? String, "0")
        XCTAssertEqual(original.value as? String, "0")
        reveal(correction, app)
        turnOn(correction)
        turnOn(plain)
        turnOn(original)
        record("Switches", app)
        let thumb = switchCenter(original)
        // A scroll starting on the switch must preserve the choice. Hold at
        // the end so the sheet stops moving before the next gesture.
        let startY = original.frame.midY
        thumb.press(forDuration: 0.1, thenDragTo: thumb.withOffset(CGVector(dx: -4, dy: 98)),
                    withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertEqual(original.value as? String, "1")
        if app.frame.width < 500 { XCTAssertGreaterThan(original.frame.midY, startY + 10) }
        record("Original preserved during scroll", app)
        let right = switchCenter(original).withOffset(CGVector(dx: 20, dy: 0))
        let left = switchCenter(original).withOffset(CGVector(dx: -20, dy: 0))
        right.press(forDuration: 0.12, thenDragTo: left, withVelocity: .slow, thenHoldForDuration: 0.1)
        wait(original, "value == '0'")
        left.press(forDuration: 0.12, thenDragTo: right, withVelocity: .slow, thenHoldForDuration: 0.1)
        wait(original, "value == '1'")
        // One choice covers both whether the finder shows the edges and where.
        let sides = button("camera-edges-leftRight", app)
        // The capture formats lie above. Bring the edges out from under the title bar.
        let title = app.navigationBars.firstMatch
        for _ in 0..<3 where !sides.isHittable || sides.frame.minY < title.frame.maxY { app.swipeDown() }
        XCTAssertTrue(button("camera-edges-off", app).isSelected)
        sides.tap()
        wait(sides, "selected == true")
        button("camera-sheet-done", app).tap()
        let edgeSwitch = app.buttons["camera-edge-switch"].firstMatch
        wait(edgeSwitch, "value == 'Left & right'")
        edgeSwitch.tap()
        wait(edgeSwitch, "value == 'Top & bottom'")
        record("Top and bottom film edges", app)
        let edges = button("camera-edges", app)
        edges.tap()
        XCTAssertTrue(edgeSwitch.waitForNonExistence(timeout: 4))
        edges.tap()
        wait(edgeSwitch, "value == 'Top & bottom'")
        closeTray(app)
        ready(app)
        button("camera-edge-switch", app).tap()
        wait(edgeSwitch, "value == 'Left & right'")
        // Film edges give the picture another shape. The dials don't move it either.
        let framed = finder.frame
        XCTAssertNotEqual(framed.size, size)
        let mode = button("camera-mode", app)
        XCTAssertEqual(mode.value as? String, "Auto")
        mode.tap()
        wait(button("camera-dial-iso", app), "label CONTAINS 'Gain'")
        wait(mode, "value == 'Pro'")
        XCTAssertFalse(app.buttons["camera-dial-temperature"].exists)
        XCTAssertFalse(app.buttons["camera-dial-tint"].exists)
        wait(element("camera-film-specification", app), "label CONTAINS 'ISO 200' AND label CONTAINS '5500 K'")
        XCTAssertTrue(element("camera-scan-active", app).exists)
        record("Phone gain and fixed film ISO", app)
        button("camera-dial-lens", app).tap()
        XCTAssertTrue(button("camera-lens-wide@1.0", app).isSelected)
        button("camera-dial-focus", app).tap()
        button("camera-focus-mode", app).tap()
        wait(button("camera-dial-focus", app), "label CONTAINS 'MF'")
        button("camera-focus-mode", app).tap()
        wait(button("camera-dial-focus", app), "label CONTAINS 'AF'")
        let filter = button("camera-dial-filter", app)
        XCTAssertTrue(filter.label.contains("None"))
        filter.tap()
        let glass = element("camera-ruler-filter", app)
        XCTAssertTrue(glass.waitForExistence(timeout: 4))
        glass.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 64, dy: 0)).tap()
        wait(filter, "label CONTAINS '80A'")
        wait(element("camera-filter-detail", app), "label CONTAINS '−2 EV'")
        record("Pro filter with scan correction", app)
        let nd = button("camera-dial-nd", app)
        nd.tap()
        let density = element("camera-ruler-nd", app)
        XCTAssertTrue(density.waitForExistence(timeout: 4))
        density.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 64, dy: 0)).tap()
        wait(nd, "label CONTAINS 'ND2'")
        wait(element("camera-nd-detail", app), "label CONTAINS '−1 EV'")
        XCTAssertTrue(filter.label.contains("80A"))
        record("Stacked ND and colour filter", app)
        let brighter = histogram.value as? String ?? ""
        button("camera-dial-shutter", app).tap()
        // The fixture sensor stops at half a second. The setting stays as chosen.
        let shutter = element("camera-ruler-shutter", app)
        XCTAssertTrue(shutter.waitForExistence(timeout: 4))
        for _ in 0..<3 where !button("camera-dial-shutter", app).label.contains("1 s") {
            shutter.swipeLeft(velocity: .fast)
        }
        wait(button("camera-dial-shutter", app), "label CONTAINS '1 s'")
        wait(element("camera-applied", app), "label CONTAINS '0.5 s'")
        XCTAssertFalse(button("camera-dial-shutter", app).label.contains("0.5 s"))
        XCTAssertEqual(finder.frame, framed)
        // Middle grey follows the exposure, and nothing covers the scale.
        wait(histogram, "value BEGINSWITH 'Middle grey' AND value != '\(brighter)'")
        for control in [shutter, nd, edgeSwitch] { XCTAssertFalse(histogram.frame.intersects(control.frame)) }
        record("Framed manual camera", app)
        // Folding the dials or the tray, macro and other lenses all stay in Pro.
        mode.tap()
        XCTAssertTrue(nd.waitForNonExistence(timeout: 4))
        wait(mode, "value == 'Pro'")
        mode.tap()
        XCTAssertTrue(nd.waitForExistence(timeout: 4))
        button("camera-dials-fold", app).tap()
        XCTAssertTrue(nd.waitForNonExistence(timeout: 4))
        button("camera-controls", app).tap()
        closeTray(app)
        wait(mode, "value == 'Pro'")
        XCTAssertFalse(nd.exists)
        let macro = button("camera-macro", app)
        XCTAssertFalse(macro.isSelected)
        macro.tap()
        ready(app)
        wait(macro, "selected == true")
        wait(mode, "value == 'Pro'")
        XCTAssertTrue(histogram.waitForExistence(timeout: 8))
        record("Macro in Pro with folded dials", app)
        macro.tap()
        ready(app)
        wait(macro, "selected == false")
        for lens in ["camera-lens-ultra@1.0", "camera-lens-wide@1.0"] {
            button(lens, app).tap()
            ready(app)
            wait(button(lens, app), "selected == true")
            wait(mode, "value == 'Pro'")
        }
        // The Pro tile brings the dials back with their settings.
        control("camera-exposure", app).tap()
        XCTAssertTrue(nd.waitForExistence(timeout: 4))
        wait(nd, "label CONTAINS 'ND2'")
        wait(filter, "label CONTAINS '80A'")
        XCTAssertTrue(button("camera-dial-shutter", app).isSelected)
        button("camera-auto", app).tap()
        wait(mode, "value == 'Auto'")
        XCTAssertFalse(app.buttons["camera-dial-filter"].exists)
        XCTAssertFalse(nd.exists)
        XCTAssertFalse(element("camera-scan-active", app).exists)
        button("camera-shutter", app).tap()
        button("camera-back", app).tap()
        XCTAssertTrue(app.tabBars.buttons["Calculate"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.tabBars.buttons["Calculate"].isSelected)
        app.tabBars.buttons["Shutter"].tap()
        app.tabBars.buttons["Shoot"].tap()
        ready(app)
        XCTAssertTrue(app.staticTexts["camera-counter"].label.contains("frame 2 of 36"))
        control("camera-settings", app).tap()
        XCTAssertTrue(plain.waitForExistence(timeout: 5))
        XCTAssertEqual(plain.value as? String, "1")
        XCTAssertEqual(original.value as? String, "1")
        XCTAssertEqual(correction.value as? String, "1")
        // The limits move the marks in the finder, and the switch removes the scale.
        let highlights = app.sliders["camera-histogram-highlights"].firstMatch
        let shadows = app.sliders["camera-histogram-shadows"].firstMatch
        let shown = app.switches["camera-show-histogram"].firstMatch
        reveal(shadows, app)
        XCTAssertEqual(highlights.value as? String, "+3 EV")
        XCTAssertEqual(shadows.value as? String, "−6 EV")
        slide(highlights, from: 9, to: 14)
        wait(highlights, "value BEGINSWITH '+' AND value != '+3 EV'")
        slide(shadows, from: 18, to: 6)
        wait(shadows, "value BEGINSWITH '−' AND value != '−6 EV'")
        let limits = "highlights \(highlights.value as? String ?? "?"), shadows \(shadows.value as? String ?? "?")"
        record("Histogram settings", app)
        switchCenter(shown).tap()
        wait(shown, "value == '0'")
        // Limits that show nowhere are out of the way.
        XCTAssertTrue(highlights.waitForNonExistence(timeout: 4))
        button("camera-sheet-done", app).tap()
        closeTray(app)
        ready(app)
        XCTAssertFalse(histogram.exists)
        control("camera-settings", app).tap()
        reveal(shown, app)
        turnOn(shown)
        button("camera-sheet-done", app).tap()
        closeTray(app)
        wait(histogram, "value CONTAINS '\(limits)'")
        record("Adjusted histogram limits", app)
        button("camera-back", app).tap()
        XCTAssertTrue(app.tabBars.buttons["Shutter"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Shutter"].isSelected)
        app.terminate()
        app.launch()
        ready(app)
        XCTAssertTrue(app.staticTexts["camera-counter"].label.contains("frame 2 of 36"))
        wait(histogram, "value CONTAINS '\(limits)'")
    }

    func testTintCanBeAdjustedInAutoAndPro() {
        let app = launch(arguments: ["-fffilm.camera.aspect", "4:3", "-fffilm.camera.stock", "cine800t",
                                     "-fffilm.camera.framePreview", "YES", "-fffilm.camera.edgePosition", "topBottom"],
                         language: "zh-Hans")
        button("camera-home-camera", app).tap()
        ready(app)
        XCTAssertEqual(control("camera-exposure", app).label, "曝光与测光")
        record("Auto metering in the six-dot menu", app)
        control("camera-tint", app).tap()
        let slider = app.sliders["camera-slider-tint"]
        wait(slider, "value == '中性'")
        slider.adjust(toNormalizedSliderPosition: 0.8)
        wait(slider, "value BEGINSWITH '洋红'")
        record("Green to magenta tint", app)
        closeTray(app)
        button("camera-mode", app).tap()
        _ = button("camera-dial-iso", app)
        control("camera-tint", app).tap()
        wait(slider, "value BEGINSWITH '洋红'")
        slider.adjust(toNormalizedSliderPosition: 0.25)
        wait(slider, "value BEGINSWITH '绿'")
        button("camera-reset-tint", app).tap()
        wait(slider, "value == '中性'")
        let metering = control("camera-metering", app)
        XCTAssertEqual(metering.label, "测光模式")
        XCTAssertEqual(metering.value as? String, "智能测光")
        record("Pro metering in the six-dot menu", app)
        metering.tap()
        XCTAssertFalse(app.sliders["camera-slider-bias"].exists)
        let finder = element("camera-viewfinder", app)
        for mode in ["spot", "wide", "partial", "average", "smart"] {
            let option = button("camera-metering-" + mode, app)
            option.tap()
            wait(finder, "value CONTAINS '\(option.label)'")
            XCTAssertTrue(option.isSelected)
            if mode == "partial" {
                wait(element("camera-manual-meter", app), "label CONTAINS 'EV'")
                record("Pro partial metering", app)
            }
        }
        let av = button("camera-program-Av", app)
        av.tap()
        wait(av, "selected == true")
        XCTAssertTrue(app.sliders["camera-slider-bias"].waitForExistence(timeout: 4))
        record("Av aperture priority", app)
        button("camera-program-Tv", app).tap()
        closeTray(app)
        XCTAssertFalse(button("camera-dial-aperture", app).isEnabled)
        XCTAssertTrue(button("camera-dial-shutter", app).isSelected)
        control("camera-metering", app).tap()
        button("camera-program-M", app).tap()
        closeTray(app)
        XCTAssertTrue(button("camera-dial-iso", app).isEnabled)
    }

    func testNamedFilterImportsAndAppearsInTheFilmMenu() throws {
        let app = launch(arguments: ["-fffilm.camera.framePreview", "YES", "-fffilm.camera.edgePosition", "topBottom"],
                         lut: "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n")
        button("camera-home-camera", app).tap()
        ready(app)
        control("camera-settings", app).tap()
        let luts = element("camera-lut-settings", app)
        reveal(luts, app)
        luts.tap()
        XCTAssertTrue(button("camera-lut-none", app).isSelected)
        button("camera-lut-import", app).tap()
        let name = app.textFields["camera-lut-name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        let save = button("camera-lut-save", app)
        XCTAssertFalse(save.isEnabled)
        element("camera-lut-input", app).tap()
        button("Apple Log (BT.2020)", app).tap()
        XCTAssertFalse(save.isEnabled)
        element("camera-lut-output", app).tap()
        button("Rec.709", app).tap()
        XCTAssertFalse(save.isEnabled)
        name.tap()
        let entered = "Blue Hour"
        name.typeText(entered)
        wait(save, "enabled == true")
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "fffilm://camera")))
        wait(name, "hittable == true AND value == 'Blue Hour'")
        record("LUT colour spaces and display name", app)
        save.tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        // Saving the draft now releases the pending open and closes Settings.
        ready(app)
        control("camera-settings", app).tap()
        reveal(luts, app)
        luts.tap()
        XCTAssertFalse(button("camera-lut-none", app).isSelected)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                       entered, "Apple Log (BT.2020) → Rec.709")).firstMatch.exists)
        record("3D LUT library", app)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        button("camera-sheet-done", app).tap()
        let loaded = element("camera-film-name", app)
        wait(loaded, "label CONTAINS 'Blue Hour'")
        closeTray(app)
        ready(app)
        record("Independent LUT and neutral edges", app)
        let counter = element("camera-counter", app)
        button("camera-shutter", app).tap()
        wait(counter, "label CONTAINS 'frame 2 of 36'")
        control("camera-film", app).tap()
        let choice = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'camera-film-lut-'")).firstMatch
        wait(choice, "selected == true")
        button("camera-film-cine800t", app).tap()
        wait(loaded, "label CONTAINS '800T'")
        wait(counter, "label CONTAINS 'frame 1 of 36'")
        XCTAssertFalse(choice.isSelected)
        choice.tap()
        wait(loaded, "label CONTAINS 'Blue Hour'")
        wait(counter, "label CONTAINS 'frame 2 of 36'")
        record("Film and LUT choices", app)
        button("camera-catalogue", app).tap()
        let entry = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'camera-stock-lut-'")).firstMatch
        reveal(entry, app)
        XCTAssertTrue(entry.isSelected && entry.label.contains(entered))
        record("Independent LUT in the catalogue", app)
    }

    func testFilmSwitchAspectRAWAndFrontLens() {
        let app = launch()
        button("camera-home-tools", app).tap()
        XCTAssertTrue(app.tabBars.buttons["Shoot"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Shoot"].tap()
        ready(app)
        let histogram = element("camera-histogram", app)
        wait(histogram, "value BEGINSWITH 'Middle grey'")
        let goldReading = histogram.value as? String ?? ""
        control("camera-film", app).tap()
        _ = button("camera-tray-back", app)
        button("camera-film-ultramax400", app).tap()
        wait(element("camera-film-name", app), "label CONTAINS 'ULTRAMAX'")
        record("Film page", app)
        button("camera-catalogue", app).tap()
        let stock = button("camera-stock-xtra400", app)
        if !stock.isHittable { app.swipeUp() }
        record("Shared film catalogue", app)
        stock.tap()
        let film = element("camera-film-name", app)
        wait(film, "label CONTAINS 'X-TRA'")
        // The page follows the catalogue, and its neighbours load with one tap.
        button("camera-film-provia100f", app).tap()
        wait(film, "label CONTAINS 'PROVIA'")
        wait(histogram, "value CONTAINS 'grey offset' AND value != '\(goldReading)'")
        record("PROVIA middle grey", app)
        element("camera-film-previews", app).swipeRight(velocity: .slow)
        wait(film, "NOT label CONTAINS 'PROVIA'")
        record("Film after swipe", app)
        closeTray(app)
        // Films are chosen in the tray only.
        XCTAssertFalse(app.buttons["camera-film-provia100f"].exists)
        ready(app)
        let format = element("camera-format", app)
        XCTAssertTrue(format.waitForExistence(timeout: 4))
        XCTAssertTrue(format.label.contains("SIM Apple ProRAW DNG") && format.label.contains("up to 1920×1440"), format.label)
        // The header opens the same page as the aspect tile in the tray.
        button("camera-aspect-shortcut", app).tap()
        let finder = element("camera-viewfinder", app)
        button("camera-aspect-65:24", app).tap()
        wait(finder, "value CONTAINS '65:24'")
        let panorama = finder.frame
        XCTAssertEqual(min(panorama.width, panorama.height), max(panorama.width, panorama.height) * 24 / 65, accuracy: 1)
        button("camera-aspect-1:1", app).tap()
        wait(finder, "value CONTAINS '1:1'")
        XCTAssertEqual(finder.frame.height, finder.frame.width, accuracy: 1)
        record("Aspect choices", app)
        wait(control("camera-aspect", app), "value == '1:1'")
        closeTray(app)
        let photo = chooseFormat("camera-photo-mode", app)
        wait(photo, "label CONTAINS 'P3' AND label CONTAINS 'up to 1920×1440'")
        record("Capture formats", app)
        button("camera-sheet-done", app).tap()
        closeTray(app)
        ready(app)
        // A processed photo needs no mark in the header.
        XCTAssertTrue(format.waitForNonExistence(timeout: 4))
        _ = chooseFormat("camera-bayerRAW-mode", app)
        button("camera-sheet-done", app).tap()
        closeTray(app)
        ready(app)
        wait(format, "label CONTAINS 'Bayer RAW DNG'")
        button("camera-shutter", app).tap()
        ready(app)
        finder.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.4)).press(forDuration: 0.9)
        wait(finder, "value CONTAINS 'Focus and exposure locked'")
        record("Lock under the finger", app)
        button("camera-flip", app).tap()
        // Before waiting for the lens: the message leaves after a few seconds.
        wait(element("camera-notice", app), "label CONTAINS 'PHOTO'")
        ready(app)
        control("camera-lock", app).tap()
        closeTray(app)
        wait(finder, "value CONTAINS 'Exposure locked'")
        record("Exposure-only lock", app)
        // The front camera falls back to a photo. Bayer RAW stays chosen and
        // says which lenses have it.
        XCTAssertTrue(button("camera-lens-front@1.0", app).isSelected)
        XCTAssertFalse(format.exists)
        control("camera-settings", app).tap()
        let rawMode = button("camera-bayerRAW-mode", app)
        XCTAssertTrue(rawMode.isSelected)
        XCTAssertTrue(rawMode.label.contains("Main camera") && rawMode.label.contains("Ultra Wide"), rawMode.label)
        XCTAssertTrue(button("camera-photo-mode", app).label.contains("up to"))
        record("Why Bayer RAW is unavailable", app)
        // The notes on colour and formats are part of the same settings.
        let notes = button("camera-colour-info", app)
        reveal(notes, app)
        notes.tap()
        XCTAssertTrue(app.navigationBars["Colour & capture formats"].waitForExistence(timeout: 4))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        button("camera-sheet-done", app).tap()
        closeTray(app)
        ready(app)
        button("camera-flip", app).tap()
        ready(app)
        XCTAssertTrue(button("camera-lens-wide@1.0", app).isSelected)
        // Remembered across lenses, not reset on the way back.
        wait(format, "label CONTAINS 'Bayer RAW DNG'")
        button("camera-lens-ultra@1.0", app).tap()
        ready(app)
        XCTAssertTrue(button("camera-lens-ultra@1.0", app).isSelected)
        XCTAssertTrue(format.label.contains("Bayer RAW DNG"))
        // The crop belongs to the main camera, which opens at that zoom.
        button("camera-lens-wide@2.0", app).tap()
        ready(app)
        XCTAssertTrue(button("camera-lens-wide@2.0", app).isSelected)
        // Turning the dial past the main camera hands over to the ultra wide.
        let lens = button("camera-lens-wide@1.0", app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        lens.press(forDuration: 0.05, thenDragTo: lens.withOffset(CGVector(dx: 110, dy: 0)),
                   withVelocity: .slow, thenHoldForDuration: 0.1)
        record("Zoom dial", app)
        ready(app)
        XCTAssertTrue(button("camera-lens-ultra@1.0", app).isSelected)
        button("camera-lens-wide@1.0", app).tap()
        ready(app)
        XCTAssertTrue(format.label.contains("Bayer RAW DNG"))
        lens.press(forDuration: 0.05, thenDragTo: lens.withOffset(CGVector(dx: -30, dy: 0)),
                   withVelocity: .slow, thenHoldForDuration: 0.1)
        wait(button("camera-lens-wide@1.0", app), "label CONTAINS '1.4×'")
        // Holding shows the dial and keeps the zoom. The dial folds away on its
        // own, and a tap on the stop then returns to the lens.
        lens.press(forDuration: 1)
        Thread.sleep(forTimeInterval: 2.5)
        XCTAssertTrue(button("camera-lens-wide@1.0", app).label.contains("1.4×"))
        lens.tap()
        wait(button("camera-lens-wide@1.0", app), "label CONTAINS '1.0×'")
        button("camera-back", app).tap()
        XCTAssertTrue(app.tabBars.buttons["Calculate"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Calculate"].waitForExistence(timeout: 5))
    }

    func testUnsavedPhotosAreIdentifiedAndRecovered() {
        let app = launch(save: "unknown")
        button("camera-home-camera", app).tap()
        ready(app)
        button("camera-shutter", app).tap()
        ready(app)
        // The shutter becomes available before encoding finishes. Wait for
        // the simulated library to receive the durably marked submission.
        let submitted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value ENDSWITH '-submitted'"),
                                                  object: button("camera-shutter", app))
        XCTAssertEqual(XCTWaiter.wait(for: [submitted], timeout: 20), .completed, app.debugDescription)
        app.terminate()
        app.launchEnvironment["FFFILM_CAMERA_SAVE"] = "failed"
        app.launch()
        _ = button("camera-shutter", app)
        // Review a default-project exposure after another project has become active.
        button("camera-album", app).tap()
        button("camera-album-new-project", app).tap()
        let projectName = app.alerts.textFields.firstMatch
        projectName.tap()
        projectName.typeText("Night")
        button("camera-album-create", app).tap()
        wait(button("camera-album-switch-project", app), "value CONTAINS 'Night'")
        button("camera-sheet-done", app).tap()
        button("camera-review", app).tap()
        let shot = element("camera-review-shot", app)
        XCTAssertTrue(shot.waitForExistence(timeout: 5))
        XCTAssertTrue(shot.label.contains("GOLD 200") && shot.label.contains("frame 1 of 36"))
        XCTAssertTrue(shot.label.contains("Default Project"))
        XCTAssertFalse(app.buttons["camera-discard"].exists)
        XCTAssertFalse(app.buttons["camera-only-original"].exists)
        record("Which photo to look for", app)
        // Saving again is refused this time, and the photo stays identified.
        button("camera-resubmit", app).tap()
        XCTAssertTrue(app.buttons["camera-retry-save"].waitForExistence(timeout: 8))
        XCTAssertTrue(shot.label.contains("GOLD 200"))
        button("camera-review-done", app).tap()
        record("Photo still pending", app)
        app.terminate()
        app.launchEnvironment["FFFILM_CAMERA_SAVE"] = nil
        app.launch()
        ready(app)
        XCTAssertFalse(app.buttons["camera-review"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["camera-counter"].label.contains("frame 1 of 36"))
        button("camera-album", app).tap()
        button("camera-album-switch-project", app).tap()
        button("camera-album-project-row", app).tap()
        XCTAssertTrue(button("camera-album-photo", app).label.contains("frame 1 of 36"))
        button("camera-sheet-done", app).tap()
        wait(element("camera-counter", app), "label CONTAINS 'frame 2 of 36'")
    }

    func testFailedPrintCanSaveOnlyTheOriginalOrRemoveAfterConfirmation() {
        let app = launch(save: "rejectPrints")
        button("camera-home-camera", app).tap()
        ready(app)
        button("camera-shutter", app).tap()
        button("camera-review", app).tap()
        let original = button("camera-only-original", app)
        record("Failed photo recovery", app)
        button("camera-export-original", app).tap()
        let filename = app.textFields["DOCPicker.filenameTextField"].firstMatch
        // On a freshly booted simulator Files can show the folder before
        // its provider has populated the name of the proposed DNG.
        XCTAssertTrue(filename.waitForExistence(timeout: 20))
        XCTAssertTrue((filename.value as? String)?.hasPrefix("gold200-1-1") == true)
        record("Export staged DNG to Files", app)
        // The compact Files picker has only Back, More and Save in its bar.
        // Dismiss it without writing anything into the simulator's Files.
        let cancelExport = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
        if cancelExport.exists && cancelExport.isHittable { cancelExport.tap() }
        else { app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].firstMatch.swipeDown() }
        XCTAssertTrue(filename.waitForNonExistence(timeout: 5))
        XCTAssertTrue(original.waitForExistence(timeout: 4))
        original.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Default Project'")).firstMatch.exists)
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(original.waitForExistence(timeout: 4))
        original.tap()
        let confirm = app.alerts.buttons.matching(identifier: "camera-confirm-recovery").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        XCTAssertEqual(confirm.label, "Save only the original")
        confirm.tap()
        ready(app)
        XCTAssertTrue(app.staticTexts["camera-counter"].label.contains("frame 2 of 36"))
        button("camera-shutter", app).tap()
        button("camera-review", app).tap()
        let discard = button("camera-discard", app)
        if !discard.isHittable { app.swipeUp() }
        discard.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Default Project'")).firstMatch.exists)
        record("Confirm removal of one staged shot", app)
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(discard.waitForExistence(timeout: 4))
        discard.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        XCTAssertEqual(confirm.label, "Remove from queue")
        confirm.tap()
        ready(app)
        XCTAssertFalse(app.buttons["camera-review"].exists)
        XCTAssertTrue(app.staticTexts["camera-counter"].label.contains("frame 3 of 36"))
        // Only the explicitly saved original gets a review. The discarded
        // print was rendered too, but never reached Photos.
        button("camera-album", app).tap()
        let cells = app.buttons.matching(identifier: "camera-album-photo")
        XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(cells.count, 1)
        XCTAssertTrue(cells.firstMatch.label.contains("frame 1 of 36"))
    }

    func testSquareProKeepsTheApertureAndLensControlsReachableAfterRotation() {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch(arguments: ["-fffilm.camera.home", "camera", "-fffilm.camera.aspect", "1:1",
                                     "-fffilm.camera.stock", "cine50d", "-fffilm.camera.framePreview", "YES",
                                     "-fffilm.camera.edgePosition", "topBottom"], language: "zh-Hans")
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        func expectScene() {
            // The fixture has a large blue field. A stale black Metal layer
            // surrounded by warm film and fully functional controls does not.
            // The whole-screen mean is independent of screenshot orientation.
            let screen = XCUIScreen.main.screenshot()
            let attachment = XCTAttachment(screenshot: screen)
            attachment.name = XCUIDevice.shared.orientation.isLandscape ? "Landscape Pro" : "CineStill 50D square Pro"
            attachment.lifetime = .keepAlways
            add(attachment)
            guard let bitmap = screen.image.cgImage else { XCTFail("No screen pixels"); return }
            let image = CIImage(cgImage: bitmap, options: [.colorSpace: NSNull()])
            let mean = meanColor(image, context: context)
            XCTAssertGreaterThan(Int(mean[2]) - Int(mean[0]), 4, "Missing live finder, screen mean \(mean)")
        }
        ready(app)
        let finder = element("camera-viewfinder", app)
        wait(finder, "value CONTAINS 'CineStill 50D' AND value CONTAINS '1:1'")
        let frame = finder.frame
        let mode = button("camera-mode", app)
        let shutter = button("camera-shutter", app)
        mode.tap()
        let ruler = element("camera-ruler-iso", app)
        XCTAssertTrue(ruler.waitForExistence(timeout: 5))
        XCTAssertEqual(finder.frame, frame)
        // Phones tall enough to fit the whole strip keep the number on its
        // lower rail visible. Shorter screens must still show the picture.
        if app.frame.height >= 850 && app.frame.width < 500 {
            XCTAssertLessThanOrEqual(frame.maxY, ruler.frame.minY + 1)
        }
        // The lower rail occupies 4 mm of a square's 32 mm strip.
        XCTAssertLessThanOrEqual(frame.maxY - frame.height / 8, ruler.frame.minY + 1)
        XCTAssertFalse(button("camera-dial-shutter", app).frame.intersects(shutter.frame))
        expectScene()
        let portraitShutter = shutter.frame
        let phone = app.frame.width < 500
        XCUIDevice.shared.orientation = .landscapeLeft
        ready(app)
        let filter = button("camera-dial-filter", app)
        XCTAssertTrue(filter.isHittable)
        XCTAssertFalse(filter.frame.intersects(shutter.frame))
        XCTAssertFalse(ruler.frame.intersects(element("camera-histogram", app).frame))
        if phone {
            // As on the system camera, a phone keeps its layout and only the
            // symbols turn: nothing moves under the thumb.
            XCTAssertLessThan(app.frame.width, app.frame.height)
            XCTAssertEqual(shutter.frame, portraitShutter)
            // The square stands the other way round, so its rails have moved to the sides.
            wait(finder, "value CONTAINS '1:1'")
            XCTAssertLessThanOrEqual(finder.frame.maxY - finder.frame.height / 8, ruler.frame.minY + 1)
            // The histogram lies on the rail below the photo, which is the left one of the screen.
            let histogram = element("camera-histogram", app).frame
            XCTAssertEqual(histogram.minX, app.frame.minX, accuracy: 0.5)
            XCTAssertLessThanOrEqual(histogram.maxX, finder.frame.minX + finder.frame.width / 8 + 1)
            XCTAssertEqual(histogram.midY, finder.frame.midY, accuracy: 1)
            XCTAssertGreaterThan(histogram.height, 200)
        } else {
            if app.frame.height < 520 { XCTAssertGreaterThan(ruler.frame.height, ruler.frame.width) }
            if app.frame.height >= 520, ruler.frame.height > ruler.frame.width {
                XCTAssertLessThanOrEqual(finder.frame.maxX, ruler.frame.minX + 1)
            }
        }
        expectScene()
        button("camera-dial-lens", app).tap()
        XCTAssertTrue(button("camera-macro", app).isHittable)
        XCTAssertTrue(button("camera-lens-wide@1.0", app).isSelected)
        record("Landscape lens and macro", app)
        control("camera-metering", app).tap()
        button("camera-metering-spot", app).tap()
        wait(finder, "value CONTAINS '点测光'")
        record("Landscape metering", app)
        ready(app)
        XCTAssertFalse(shutter.frame.intersects(element("camera-manual-meter", app).frame))
        shutter.tap()
        wait(element("camera-counter", app), "label CONTAINS '第 2 张，共 36 张'")
    }

    func testLargeTextKeepsProReadingsAndProjectsReachable() {
        let app = launch(arguments: ["-fffilm.camera.home", "camera", "-fffilm.camera.aspect", "1:1",
                                     "-fffilm.camera.stock", "cine50d", "-fffilm.camera.framePreview", "YES",
                                     "-fffilm.camera.edgePosition", "topBottom",
                                     "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"],
                         language: "zh-Hans")
        ready(app)
        let mode = button("camera-mode", app)
        let album = button("camera-album", app)
        XCTAssertTrue(mode.isHittable && album.isHittable)
        mode.tap()
        let iso = button("camera-dial-iso", app)
        record("Large text Pro controls", app)
        XCTAssertTrue(iso.isSelected, iso.debugDescription)
        XCTAssertTrue(iso.isHittable, app.debugDescription)
        let frame = element("camera-viewfinder", app).frame
        XCTAssertLessThanOrEqual(frame.maxY - frame.height / 8, element("camera-ruler-iso", app).frame.minY + 1)
        let nd = button("camera-dial-nd", app)
        if !nd.isHittable { element("camera-dial-strip", app).swipeLeft() }
        XCTAssertTrue(nd.isHittable)
        nd.tap()
        XCTAssertTrue(element("camera-ruler-nd", app).waitForExistence(timeout: 4))
        XCTAssertFalse(nd.frame.intersects(button("camera-shutter", app).frame))
        album.tap()
        XCTAssertTrue(button("camera-album-new-project", app).isHittable)
        XCTAssertTrue(button("camera-album-switch-project", app).isHittable)
        record("Large text album", app)
        button("camera-sheet-done", app).tap()
        XCTAssertTrue(button("camera-dial-nd", app).isSelected)
    }

    func testAlbumSwitchesProjectsFiltersFilmsAndPagesThroughCompletedPhotos() throws {
        let app = launch(arguments: ["-fffilm.camera.aspect", "1:1", "-fffilm.camera.framePreview", "YES",
                                     "-fffilm.camera.edgePosition", "topBottom"], language: "zh-Hans")
        button("camera-home-camera", app).tap()
        ready(app)
        let counter = element("camera-counter", app)
        let album = button("camera-album", app)
        let shutter = button("camera-shutter", app)
        XCTAssertFalse(album.frame.intersects(shutter.frame))
        XCTAssertEqual(shutter.frame.midX, app.frame.midX, accuracy: 2)
        album.tap()
        XCTAssertTrue(element("camera-album-empty", app).waitForExistence(timeout: 6))
        record("Album before the first exposure", app)
        button("camera-sheet-done", app).tap()

        shutter.tap()
        ready(app)
        wait(counter, "label CONTAINS '第 2 张，共 36 张'")
        control("camera-film", app).tap()
        button("camera-film-ultramax400", app).tap()
        wait(element("camera-film-name", app), "label CONTAINS 'ULTRAMAX'")
        closeTray(app)
        ready(app)
        shutter.tap()
        ready(app)
        wait(counter, "label CONTAINS '第 2 张，共 36 张'")
        album.tap()
        let cells = app.buttons.matching(identifier: "camera-album-photo")
        let gold = button("camera-album-filter-gold200", app)
        XCTAssertEqual(cells.count, 2)
        XCTAssertTrue(cells.element(boundBy: 0).label.contains("ULTRAMAX"))
        record("Album by capture date", app)
        gold.tap()
        wait(gold, "selected == true")
        XCTAssertEqual(cells.count, 1)
        XCTAssertTrue(cells.firstMatch.label.contains("GOLD 200"))
        record("Filtered album", app)
        button("camera-album-filter-all", app).tap()
        cells.element(boundBy: 0).tap()
        let viewer = element("camera-album-viewer", app)
        wait(viewer, "label CONTAINS 'ULTRAMAX'")
        let remove = button("camera-album-remove", app)
        // Zooming fills the dark margins with the fixture's blue field. A very short
        // simulated pinch on iPad can block paging without appreciably enlarging the image.
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        func blueLevel() throws -> Int {
            let bitmap = try XCTUnwrap(viewer.screenshot().image.cgImage)
            let image = CIImage(cgImage: bitmap, options: [.colorSpace: NSNull()])
            return Int(meanColor(image, context: context)[2])
        }
        let fittedBlue = try blueLevel()
        viewer.pinch(withScale: 6, velocity: 4)
        record("Pinched album photo", app)
        XCTAssertGreaterThan(try blueLevel(), fittedBlue + 15)
        // The same swipe pans a magnified photo and pages through fitted ones.
        viewer.swipeLeft()
        XCTAssertTrue(viewer.label.contains("ULTRAMAX"))
        viewer.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 4))
        record("Panned photo with controls hidden", app)
        viewer.doubleTap()
        XCTAssertFalse(remove.exists)
        viewer.swipeLeft()
        wait(viewer, "label CONTAINS 'GOLD 200'")
        viewer.doubleTap()
        viewer.swipeRight()
        XCTAssertTrue(viewer.label.contains("GOLD 200"))
        viewer.pinch(withScale: 0.25, velocity: -2)
        viewer.swipeRight()
        wait(viewer, "label CONTAINS 'ULTRAMAX'")
        viewer.tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 4))
        // Explicit navigation still works while zoomed and the next photo starts at fit.
        viewer.doubleTap()
        button("camera-album-next", app).tap()
        wait(viewer, "label CONTAINS 'GOLD 200'")
        record("Full photo with film and frame number", app)
        viewer.swipeRight()
        wait(viewer, "label CONTAINS 'ULTRAMAX'")
        app.navigationBars.buttons.firstMatch.tap()

        gold.tap()
        button("camera-album-new-project", app).tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        name.tap()
        name.typeText("Night")
        button("camera-album-create", app).tap()
        XCTAssertTrue(element("camera-album-empty", app).waitForExistence(timeout: 6))
        record("New active project", app)
        button("camera-sheet-done", app).tap()
        wait(counter, "label CONTAINS '第 1 张，共 36 张'")
        button("camera-back", app).tap()
        button("tools-album", app).tap()
        button("camera-album-switch-project", app).tap()
        let projects = app.buttons.matching(identifier: "camera-album-project-row")
        XCTAssertTrue(projects.element(boundBy: 1).waitForExistence(timeout: 4))
        XCTAssertTrue(projects.element(boundBy: 1).isSelected)
        XCTAssertTrue(projects.element(boundBy: 1).label.contains("Night"))
        record("Project picker", app)
        // Deleting lies behind a swipe, so no tap in the list can start it.
        let night = projects.matching(NSPredicate(format: "label CONTAINS 'Night'")).firstMatch
        XCTAssertFalse(app.buttons["camera-album-delete-project"].exists)
        func deleteNight() -> XCUIElement {
            night.swipeLeft()
            let action = app.buttons.matching(NSPredicate(format: "identifier == 'camera-album-delete-project' OR label CONTAINS 'Night'"))
                .matching(NSPredicate(format: "label CONTAINS '删除'")).firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 4), app.debugDescription)
            return action
        }
        deleteNight().tap()
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Night'")).firstMatch.exists)
        app.alerts.buttons["取消"].tap()
        XCTAssertTrue(projects.element(boundBy: 1).isSelected)
        projects.element(boundBy: 0).tap()
        wait(button("camera-album-filter-all", app), "selected == true")
        XCTAssertEqual(cells.count, 2)
        // Open the older photo directly. Removing only that review leaves
        // the other exposure and the project's next frame number intact.
        cells.element(boundBy: 1).tap()
        wait(viewer, "label CONTAINS 'GOLD 200'")
        button("camera-album-remove", app).tap()
        record("Remove local review", app)
        button("camera-album-confirm-remove", app).tap()
        wait(viewer, "label CONTAINS 'ULTRAMAX'")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertEqual(cells.count, 1)
        button("camera-album-switch-project", app).tap()
        deleteNight().tap()
        record("Delete named project", app)
        button("camera-album-confirm-delete-project", app).tap()
        XCTAssertTrue(night.waitForNonExistence(timeout: 4))
        XCTAssertEqual(projects.count, 1)
        projects.firstMatch.tap()
        XCTAssertEqual(cells.count, 1)
        button("camera-sheet-done", app).tap()
        app.tabBars.buttons["拍摄"].tap()
        ready(app)
        wait(counter, "label CONTAINS '第 2 张，共 36 张'")
    }

    func testCameraDeniedStillAllowsReturnToTools() {
        let app = launch(denied: true)
        button("camera-home-camera", app).tap()
        XCTAssertTrue(app.buttons["camera-open-settings"].waitForExistence(timeout: 6))
        XCTAssertFalse(button("camera-shutter", app).isEnabled)
        record("Permission recovery", app)
        button("camera-album", app).tap()
        XCTAssertTrue(element("camera-album-empty", app).waitForExistence(timeout: 5))
        button("camera-sheet-done", app).tap()
        button("camera-back", app).tap()
        XCTAssertTrue(app.tabBars.buttons["Calculate"].waitForExistence(timeout: 5))
    }
}
#endif
