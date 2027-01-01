import XCTest

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

final class FFFilmUITests: XCTestCase {
    // Mirrors the app's 900pt usable-width threshold plus two 12pt page gutters.
    private let splitWindowWidth: CGFloat = 924

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // Existing tool tests explicitly select their entry point. Registration
    // arguments do not overwrite the persistent first-launch choice.
    @MainActor private func toolsApplication() -> XCUIApplication {
        let app = XCUIApplication()
        #if os(iOS)
        app.launchArguments += ["-fffilm.camera.home", "tools"]
        #endif
        return app
    }

    @MainActor
    func testCalculatorLaunchesWithCoreControls() throws {
        let app = toolsApplication()
        app.launch()
        // Identifiers only: the simulator language may differ from English.
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "app-title").firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["more-action"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "summary-add").firstMatch.exists)
        let result = app.descendants(matching: .any).matching(identifier: "rate-results").firstMatch
        let controls = app.descendants(matching: .any).matching(identifier: "capture-controls").firstMatch
        XCTAssertTrue(result.exists)
        XCTAssertTrue(controls.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "record-time-output").firstMatch.exists)

        #if os(iOS)
        let windowWidth = app.windows.firstMatch.frame.width
        let portrait = app.windows.firstMatch.frame.height > windowWidth
        if windowWidth < 600, portrait {
            // Portrait phones pin the answer in the thumb zone above the tab bar, wherever the page scrolls.
            let tabBar = app.tabBars.firstMatch.frame
            XCTAssertLessThanOrEqual(result.frame.maxY, tabBar.minY + 1)
            XCTAssertGreaterThan(result.frame.minY, app.windows.firstMatch.frame.midY)
            // Scroll from the gutter so the gesture moves the page rather than a dial or wheel.
            for _ in 0 ..< 2 {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2)))
            }
            XCTAssertTrue(app.buttons["summary-add"].firstMatch.isHittable)
            XCTAssertLessThanOrEqual(result.frame.maxY, tabBar.minY + 1)
            let meter = XCTAttachment(screenshot: app.screenshot())
            meter.name = "Recording meter above the tab bar"
            meter.lifetime = .keepAlways
            add(meter)
        } else if windowWidth < splitWindowWidth, portrait {
            // Narrow iPad windows keep the live result first.
            XCTAssertLessThan(result.frame.minY, controls.frame.minY)
        } else if windowWidth >= splitWindowWidth {
            // Wide iPad windows show parameters beside the live result.
            XCTAssertLessThan(controls.frame.maxX, result.frame.minX)
        }
        // One detent on the frame-rate dial changes the menu readout and the live answer.
        let dial = app.descendants(matching: .any).matching(identifier: "capture-sensor-fps-dial").firstMatch
        reveal(dial, in: app)
        let answer = app.descendants(matching: .any).matching(identifier: "plan-capacity-output").firstMatch
        let rateBefore = dial.value as? String
        let answerBefore = answer.label
        var step = 1
        stepDial(dial, by: step)
        if dial.value as? String == rateBefore { step = -1; stepDial(dial, by: step) }
        XCTAssertNotEqual(dial.value as? String, rateBefore)
        XCTAssertNotEqual(answer.label, answerBefore)
        // Camera formats persist per camera; restore the rate so later workflows see the default.
        stepDial(dial, by: -step)
        XCTAssertEqual(dial.value as? String, rateBefore)
        // The dial saves camera memory when it settles, so a relaunch shows the restored rate.
        Thread.sleep(forTimeInterval: 0.5)
        app.terminate()
        app.launch()
        let relaunched = app.descendants(matching: .any).matching(identifier: "capture-sensor-fps-dial").firstMatch
        XCTAssertTrue(relaunched.waitForExistence(timeout: 5))
        XCTAssertEqual(relaunched.value as? String, rateBefore)
        #endif
    }

    @MainActor
    func testRecordingTasksSeparateInputsAndPreserveDuration() throws {
        let app = toolsApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["FFFILM_UI_RESET_LANGUAGE"] = "1"
        app.launch()
        let picker = app.segmentedControls["recording-task-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let capacity = picker.buttons["Storage needed"]
        let runtime = picker.buttons["Recording time"]
        #if os(iOS)
        let duration = durationWheel(in: app)
        #else
        let duration = app.textFields["capture-duration"].firstMatch
        #endif
        let preset = app.buttons["duration-quick-4"].firstMatch
        reveal(preset, in: app)
        preset.tap()
        #if os(iOS)
        assertDuration(4, 0, 0, in: app)
        #else
        XCTAssertEqual(duration.value as? String, "4")
        #endif
        reveal(picker, in: app)
        let capacityScreenshot = XCTAttachment(screenshot: app.screenshot())
        capacityScreenshot.name = "Storage needed"
        capacityScreenshot.lifetime = .keepAlways
        add(capacityScreenshot)
        runtime.tap()
        XCTAssertFalse(duration.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "plan-capacity-output").firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "card-runtime-output").firstMatch.exists)
        let media = app.descendants(matching: .any).matching(identifier: "capture-media").firstMatch
        reveal(media, in: app)
        media.tap()
        app.buttons["1 TB"].firstMatch.tap()
        reveal(picker, in: app)
        let runtimeScreenshot = XCTAttachment(screenshot: app.screenshot())
        runtimeScreenshot.name = "Recording time"
        runtimeScreenshot.lifetime = .keepAlways
        add(runtimeScreenshot)
        capacity.tap()
        XCTAssertTrue(media.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "plan-capacity-output").firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "card-runtime-output").firstMatch.exists)
        // The planned duration must survive hiding its field and returning to capacity planning;
        // on macOS that includes an invalid draft.
        #if os(iOS)
        assertDuration(4, 0, 0, in: app)
        setDuration(5, 1, 1, in: app)
        #else
        XCTAssertEqual(duration.value as? String, "4")
        enterText("30", into: duration, in: app)
        finishDurationEditing(app)
        #endif
        reveal(picker, in: app)
        runtime.tap()
        capacity.tap()
        #if os(iOS)
        assertDuration(5, 1, 1, in: app)
        #else
        XCTAssertEqual(duration.value as? String, "30")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "duration-error").firstMatch.exists)
        #endif
        let copy = app.buttons["copy-action"].firstMatch
        reveal(copy, in: app)
        #if os(macOS)
        XCTAssertFalse(copy.isEnabled)
        enterText("4", into: duration, in: app)
        finishDurationEditing(app)
        #endif
        let restLabel = copy.label
        copy.tap()
        XCTAssertNotEqual(copy.label, restLabel)
    }

    #if os(iOS)
    /// Native tab buttons can expose their localized label instead of the Tab
    /// identifier on older SDKs; both selectors remain scoped to the tab bar.
    @MainActor
    private func tabButton(_ destination: String, in app: XCUIApplication) -> XCUIElement {
        let labels: [String]
        switch destination {
        case "rate": labels = ["Calculate", "计算"]
        case "shutter": labels = ["Shutter", "快门"]
        default: labels = ["Settings", "设置"]
        }
        return app.tabBars.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label IN %@", "tab-\(destination)", labels
        )).firstMatch
    }

    @MainActor
    private func selectTab(_ destination: String, in app: XCUIApplication) {
        let button = tabButton(destination, in: app)
        XCTAssertTrue(button.waitForExistence(timeout: 3), app.debugDescription)
        button.tap()
    }

    @MainActor
    func testAppLanguageSwitchesImmediatelyAndPersists() throws {
        let app = toolsApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["FFFILM_UI_RESET_LANGUAGE"] = "1"
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Film Simulation"].waitForExistence(timeout: 5))
        // Clear only this test's preference when finished so system-language tests stay isolated.
        defer {
            app.terminate()
            app.launchEnvironment["FFFILM_UI_RESET_LANGUAGE"] = "1"
            app.launch()
            app.terminate()
        }
        let preset = app.buttons["duration-quick-4"].firstMatch
        reveal(preset, in: app)
        preset.tap()
        selectTab("shutter", in: app)
        enter("60", field: "sensorFps", in: app)
        finishEditing(app)
        selectTab("settings", in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        choose("简体中文", picker: "app-language-picker", in: app)
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.tabBars.buttons["计算"].exists)
        XCTAssertTrue(app.tabBars.buttons["胶片模拟"].exists)
        let unit = app.descendants(matching: .any).matching(identifier: "storage-unit-picker").firstMatch
        XCTAssertTrue((unit.label + " " + (unit.value as? String ?? "")).contains("进制"))
        let chinese = XCTAttachment(screenshot: app.screenshot())
        chinese.name = "Settings - Simplified Chinese"
        chinese.lifetime = .keepAlways
        add(chinese)
        selectTab("shutter", in: app)
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "60")
        selectTab("rate", in: app)
        assertDuration(4, 0, 0, in: app)
        setDuration(5, 1, 1, in: app)
        // Wheel column names and the pinned result follow the app language; the wheel keeps its position.
        XCTAssertTrue(durationWheel(in: app).label.contains("小时"))
        XCTAssertTrue(app.staticTexts["拍摄容量"].exists)
        selectTab("settings", in: app)
        choose("English", picker: "app-language-picker", in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        selectTab("rate", in: app)
        assertDuration(5, 1, 1, in: app)
        XCTAssertTrue(durationWheel(in: app).label.contains("Hours"))
        XCTAssertTrue(app.staticTexts["Storage needed"].exists)
        selectTab("settings", in: app)
        let english = XCTAttachment(screenshot: app.screenshot())
        english.name = "Settings - English"
        english.lifetime = .keepAlways
        add(english)

        // Relaunch under the opposite system language to prove the explicit choice wins.
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "FFFILM_UI_RESET_LANGUAGE")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-fffilm.camera.home", "tools"]
        app.launch()
        selectTab("settings", in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        choose("简体中文", picker: "app-language-picker", in: app)
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-fffilm.camera.home", "tools"]
        app.launch()
        selectTab("settings", in: app)
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testBottomTabsKeepSettingsAndCalculatorStateIndependent() throws {
        let app = toolsApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["FFFILM_UI_RESET_LANGUAGE"] = "1"
        app.launch()
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 5))
        // The middle action opens the camera over the four persistent tools.
        XCTAssertEqual(tabBar.buttons.count, 5)
        XCTAssertTrue(tabBar.buttons["Shoot"].exists)
        XCTAssertFalse(app.segmentedControls["calculator-view-picker"].exists)
        XCTAssertFalse(app.buttons["settings-action"].exists)
        for destination in ["rate", "shutter", "settings"] {
            let button = tabButton(destination, in: app)
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThan(button.frame.midY, app.windows.firstMatch.frame.maxY * 0.75)
        }
        // Keep every tab's actual native chrome available for visual review.
        let calculateScreenshot = XCTAttachment(screenshot: app.screenshot())
        calculateScreenshot.name = "Bottom navigation - Calculate"
        calculateScreenshot.lifetime = .keepAlways
        add(calculateScreenshot)

        let quick12 = app.buttons["duration-quick-12"].firstMatch
        reveal(quick12, in: app)
        quick12.tap()
        assertDuration(12, 0, 0, in: app)
        selectTab("shutter", in: app)
        enter("60", field: "sensorFps", in: app)
        finishEditing(app)
        let shutterScreenshot = XCTAttachment(screenshot: app.screenshot())
        shutterScreenshot.name = "Bottom navigation - Shutter at 60 FPS"
        shutterScreenshot.lifetime = .keepAlways
        add(shutterScreenshot)

        selectTab("settings", in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        let settingsScreenshot = XCTAttachment(screenshot: app.screenshot())
        settingsScreenshot.name = "Bottom navigation - Settings navigation bar"
        settingsScreenshot.lifetime = .keepAlways
        add(settingsScreenshot)
        XCTAssertFalse(app.buttons["settings-done"].exists)
        // Photo settings are only offered in the camera.
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "camera-edges-picker").firstMatch.exists)
        let picker = app.descendants(matching: .any).matching(identifier: "storage-unit-picker").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        let selectedUnit = (picker.value as? String ?? "") + " " + picker.label
        XCTAssertTrue(selectedUnit.contains("GB") || selectedUnit.contains("GiB"), selectedUnit)
        let wasBinary = selectedUnit.contains("GiB")
        let decimal = "Decimal · 1 GB = 1000 MB"
        let binary = "Binary · 1 GiB = 1024 MiB"
        // Restore the app-wide preference so later tests keep their original units.
        defer {
            selectTab("settings", in: app)
            choose(wasBinary ? binary : decimal, picker: "storage-unit-picker", in: app)
        }
        choose(wasBinary ? decimal : binary, picker: "storage-unit-picker", in: app)

        selectTab("rate", in: app)
        XCTAssertFalse(app.navigationBars["Settings"].exists)
        assertDuration(12, 0, 0, in: app)
        // The result displays the abbreviated hourly unit after the preference changes.
        let expectedUnit = wasBinary ? "GB/h" : "GiB/h"
        let result = app.descendants(matching: .any).matching(identifier: "rate-results").firstMatch
        XCTAssertTrue(result.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", expectedUnit)).firstMatch.waitForExistence(timeout: 3))
        // 00:00:00 is a valid plan (nothing recorded yet) and survives tab switches.
        setDuration(0, 0, 0, in: app)
        selectTab("settings", in: app)
        selectTab("rate", in: app)
        assertDuration(0, 0, 0, in: app)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "record-time-output").firstMatch.label, "00:00:00")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "duration-error").firstMatch.exists)
        selectTab("shutter", in: app)
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "60")

        // A tab switch must also retain invalid editor text instead of rebuilding
        // the field from its last committed numeric value.
        enter("", field: "sensorFps", in: app)
        finishEditing(app)
        selectTab("settings", in: app)
        selectTab("shutter", in: app)
        let field = app.textFields["shutter-sensorFps"]
        let draft = field.value as? String ?? ""
        XCTAssertTrue(draft.isEmpty || draft == field.placeholderValue)
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "shutter-error-sensorFps").firstMatch.exists)
    }

    @MainActor
    func testLargeTextKeepsRecordingResultAndActionsOnScreen() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let app = toolsApplication()
        app.launchEnvironment["FFFILM_UI_RESET_LANGUAGE"] = "1"
        app.launchEnvironment["FFFILM_UI_RESET_CAMERA_MEMORY"] = "1"
        app.launchEnvironment["FFFILM_UI_RESET_SUMMARY"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-fffilm.storage-unit", "decimal",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let answer = app.descendants(matching: .any).matching(identifier: "plan-capacity-output").firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(answer.frame))
        XCTAssertTrue(answer.label.contains("16.07 TB") || (answer.value as? String)?.contains("16.07 TB") == true)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Accessible recording estimate"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let addButton = app.buttons["summary-add"].firstMatch
        reveal(addButton, in: app)
        XCTAssertGreaterThanOrEqual(addButton.frame.minX, window.minX)
        XCTAssertLessThanOrEqual(addButton.frame.maxX, window.maxX)
        XCTAssertLessThanOrEqual(addButton.frame.maxY, app.tabBars.firstMatch.frame.minY + 1)
        let visible = XCTAttachment(screenshot: app.screenshot())
        visible.name = "Accessible recording actions above the tab bar"
        visible.lifetime = .keepAlways
        add(visible)
        addButton.tap()
        let total = app.descendants(matching: .any).matching(identifier: "summary-total").firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 3))
    }

    @MainActor
    func testIPadWorkbenchAndCatalogKeepVisibleContext() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = toolsApplication()
        app.launchEnvironment["FFFILM_UI_RESET_SHUTTER"] = "1"
        app.launch()
        for _ in 0..<30 where app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height {
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertLessThan(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height)

        let rateControls = app.descendants(matching: .any).matching(identifier: "capture-controls").firstMatch
        let rateResult = app.descendants(matching: .any).matching(identifier: "rate-results").firstMatch
        XCTAssertTrue(rateControls.waitForExistence(timeout: 5))
        if app.windows.firstMatch.frame.width >= splitWindowWidth {
            XCTAssertLessThan(rateControls.frame.maxX, rateResult.frame.minX)
        } else {
            XCTAssertLessThan(rateResult.frame.minY, rateControls.frame.minY)
        }

        selectTab("shutter", in: app)
        let shutterControls = app.descendants(matching: .any).matching(identifier: "shutter-controls").firstMatch
        let shutterResult = app.descendants(matching: .any).matching(identifier: "shutter-results").firstMatch
        XCTAssertTrue(shutterControls.waitForExistence(timeout: 3))
        // The shutter layout needs 760pt plus two 12pt page gutters.
        if app.windows.firstMatch.frame.width >= 784 {
            XCTAssertLessThan(shutterControls.frame.maxX, shutterResult.frame.minX)
            XCTAssertTrue(app.buttons["shutter-save-setup"].firstMatch.isHittable)
            XCTAssertTrue(app.buttons["shutter-copy-action"].firstMatch.isHittable)
        }
        selectTab("rate", in: app)
        XCUIDevice.shared.orientation = .landscapeLeft
        // Rotation is asynchronous in XCTest; wait for the app window's
        // geometry before checking the responsive two-column placement.
        for _ in 0..<30 where app.windows.firstMatch.frame.width <= app.windows.firstMatch.frame.height {
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height)
        XCTAssertLessThan(rateControls.frame.maxX, rateResult.frame.minX)

        selectTab("shutter", in: app)
        XCTAssertTrue(shutterControls.waitForExistence(timeout: 3))
        if app.windows.firstMatch.frame.width >= splitWindowWidth {
            XCTAssertLessThan(shutterControls.frame.maxX, shutterResult.frame.minX)
        }

        selectTab("settings", in: app)
        let storagePicker = app.descendants(matching: .any).matching(identifier: "storage-unit-picker").firstMatch
        XCTAssertTrue(storagePicker.waitForExistence(timeout: 3))
        XCTAssertLessThanOrEqual(storagePicker.frame.width, 680)
        selectTab("rate", in: app)

        app.buttons["camera-library"].firstMatch.tap()
        let camera = app.descendants(matching: .any).matching(identifier: "catalog-camera-alexa35").firstMatch
        XCTAssertTrue(camera.waitForExistence(timeout: 5))
        camera.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "camera-detail").firstMatch.waitForExistence(timeout: 3))
        if app.windows.firstMatch.frame.width >= splitWindowWidth {
            XCTAssertTrue(camera.isHittable)
        }
    }

    @MainActor
    func testWidePhoneLandscapeKeepsShutterControlsFirst() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = toolsApplication()
        app.launch()
        for _ in 0..<30 where app.windows.firstMatch.frame.width <= app.windows.firstMatch.frame.height {
            Thread.sleep(forTimeInterval: 0.2)
        }
        // Only wide phones exercise the former regular-width stack order.
        guard app.windows.firstMatch.frame.width >= splitWindowWidth else { return }

        selectTab("shutter", in: app)
        let controls = app.descendants(matching: .any).matching(identifier: "shutter-controls").firstMatch
        let result = app.descendants(matching: .any).matching(identifier: "shutter-results").firstMatch
        XCTAssertTrue(controls.waitForExistence(timeout: 3))
        XCTAssertTrue(result.exists)
        XCTAssertLessThan(controls.frame.minY, result.frame.minY)
    }
    #endif

    @MainActor
    func testDurationInputValidationResetAndUndo() throws {
        let app = toolsApplication()
        // Number formatting is locale-dependent; pin the language for value checks.
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let recorded = app.descendants(matching: .any).matching(identifier: "record-time-output").firstMatch
        #if os(iOS)
        XCTAssertTrue(durationWheel(in: app).waitForExistence(timeout: 5))
        assertDuration(8, 0, 0, in: app)

        // Every wheel column commits whole seconds to the live plan.
        setDuration(9, 1, 2, in: app)
        XCTAssertEqual(recorded.label, "09:01:02")

        // A full day has no minutes or seconds left: those columns return to 0, so the wheel
        // can never show a total beyond 24 hours and needs no error state.
        let quick12 = app.buttons["duration-quick-12"].firstMatch
        reveal(quick12, in: app)
        quick12.tap()
        setDuration(24, 0, 0, in: app)
        assertDuration(24, 0, 0, in: app)
        XCTAssertEqual(recorded.label, "24:00:00")
        // Leaving 24 hours restores the full minute and second columns.
        setDuration(23, 1, 1, in: app)
        XCTAssertEqual(recorded.label, "23:01:01")
        // 00:00:00 is a valid plan: nothing recorded yet.
        let quick1 = app.buttons["duration-quick-1"].firstMatch
        reveal(quick1, in: app)
        quick1.tap()
        setDuration(0, 0, 0, in: app)
        XCTAssertEqual(recorded.label, "00:00:00")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "duration-error").firstMatch.exists)
        #else
        let field = app.textFields["capture-duration"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String ?? "", "8")

        // Decimal typing must survive intermediate states ("2" alone is valid).
        enterText("2.5", into: field, in: app)
        finishDurationEditing(app)
        XCTAssertEqual(field.value as? String ?? "", "2.5")
        enterText("00:28:01", into: field, in: app)
        finishDurationEditing(app)
        XCTAssertEqual(field.value as? String, "00:28:01")
        XCTAssertTrue(app.toolbars.buttons["summary-add"].firstMatch.isEnabled)

        // Out-of-range input keeps the last valid plan and surfaces an inline error.
        enterText("30", into: field, in: app)
        finishDurationEditing(app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "duration-error").firstMatch.waitForExistence(timeout: 2))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "duration-pending").firstMatch.exists)
        XCTAssertEqual(field.value as? String ?? "", "30")
        #endif
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "rate-results").firstMatch.exists)

        // Quick presets share the store path and clear the error.
        let quick = app.buttons["duration-quick-4"].firstMatch
        reveal(quick, in: app)
        quick.tap()
        #if os(iOS)
        assertDuration(4, 0, 0, in: app)
        #else
        XCTAssertEqual(field.value as? String ?? "", "4")
        #endif
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "duration-error").firstMatch.exists)
        #if os(macOS)
        app.typeKey("r", modifierFlags: [.command, .shift])
        #else
        openMore(in: app)
        app.buttons["reset-action"].firstMatch.tap()
        #endif
        let undo = app.buttons["reset-undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        #if os(iOS)
        assertDuration(8, 0, 0, in: app)
        undo.tap()
        assertDuration(4, 0, 0, in: app)
        #else
        XCTAssertEqual(field.value as? String, "8")
        undo.tap()
        XCTAssertEqual(field.value as? String, "4")
        #endif
        XCTAssertFalse(undo.exists)
    }

    #if os(iOS)
    @MainActor
    func testRecordingCardLimitAndBackupDrafts() throws {
        let app = toolsApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-fffilm.storage-unit", "decimal"]
        app.launchEnvironment["FFFILM_UI_RESET_LANGUAGE"] = "1"
        app.launchEnvironment["FFFILM_UI_RESET_CAMERA_MEMORY"] = "1"
        app.launchEnvironment["FFFILM_UI_RESET_SUMMARY"] = "1"
        app.launch()
        func control(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        let duration = control("duration-quick-1")
        XCTAssertTrue(control("recording-task-picker").waitForExistence(timeout: 5))
        reveal(duration, in: app); duration.tap()
        let plan = control("plan-backup")
        reveal(plan, in: app); plan.tap()
        let proxy = app.textFields["plan-proxy"]
        let free = app.textFields["plan-free"]
        let addButton = app.buttons["summary-add"].firstMatch
        enterText("241", into: proxy, in: app)
        enterText("2499", into: free, in: app)
        dismissKeyboardFocus(in: app)
        let warning = control("plan-insufficient")
        XCTAssertTrue(warning.waitForExistence(timeout: 3))
        XCTAssertTrue(warning.label.contains("1 GB"), warning.label)
        reveal(warning, in: app)
        let backup = XCTAttachment(screenshot: app.screenshot())
        backup.name = "Backup budget short by 1 GB"
        backup.lifetime = .keepAlways; add(backup)
        enterText("2500", into: free, in: app)
        XCTAssertFalse(warning.exists)
        enterText("12.3.4", into: proxy, in: app)
        XCTAssertTrue(control("plan-invalid-space").waitForExistence(timeout: 3))
        XCTAssertFalse(addButton.isEnabled)
        XCTAssertFalse(app.buttons["copy-action"].firstMatch.isEnabled)
        enterText("241", into: proxy, in: app)
        dismissKeyboardFocus(in: app)
        XCTAssertTrue(addButton.isEnabled)

        choose("Recording time", picker: "recording-task-picker", in: app)
        let runtime = control("card-runtime-output")
        XCTAssertTrue(runtime.label.contains("00:56:00"))
        let edit = app.buttons["capture-sensor-fps-edit"].firstMatch
        reveal(edit, in: app)
        edit.tap()
        let input = app.textFields["capture-sensor-fps-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        input.tap()
        input.typeText("37.5")
        app.buttons["capture-sensor-fps-apply"].firstMatch.tap()
        XCTAssertTrue(input.waitForNonExistence(timeout: 4))
        XCTAssertEqual(control("capture-sensor-fps-dial").value as? String, "37.5")
        XCTAssertTrue(runtime.label.contains("00:35:50"), runtime.label)
        choose("75", picker: "capture-sensor-fps", in: app)
        XCTAssertTrue(runtime.label.contains("00:17:55"))
        choose("1 TB", picker: "capture-media", in: app)
        let confirm = app.buttons["capture-confirm-fps"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        XCTAssertTrue(confirm.label.contains("75") && confirm.label.contains("35"))
        XCTAssertTrue(runtime.label.contains("00:19:12"))
        XCTAssertFalse(app.buttons["copy-action"].firstMatch.isEnabled)
        reveal(confirm, in: app)
        let review = XCTAttachment(screenshot: app.screenshot())
        review.name = "Card limit from 75 to 35 fps"
        review.lifetime = .keepAlways; add(review)
        confirm.tap()
        choose("2 TB", picker: "capture-media", in: app)
        XCTAssertTrue(runtime.label.contains("00:38:24"))
        XCTAssertTrue(addButton.isEnabled && !confirm.exists)
    }

    /// XCTest sheet hit-testing is unreliable on the available macOS host, so
    /// the summary sheet flow runs on iOS only (AGENT.md, camera catalog).
    @MainActor
    func testSummaryAddsDuplicatesTotalsAndClears() throws {
        let app = toolsApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-fffilm.storage-unit", "decimal"]
        app.launchEnvironment["FFFILM_UI_RESET_SUMMARY"] = "1"
        app.launchEnvironment["FFFILM_UI_RESET_CAMERA_MEMORY"] = "1"
        app.launchEnvironment["FFFILM_UI_RESET_LANGUAGE"] = "1"
        app.launch()
        let addButton = app.buttons["summary-add"].firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 5))
        let open = app.buttons["summary-open"].firstMatch

        let proRes = app.buttons["PRORES"].firstMatch
        reveal(proRes, in: app)
        proRes.tap()
        reveal(addButton, in: app)
        // The same setup counts twice: two cameras recording one format both need storage.
        addButton.tap()
        addButton.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 2))
        XCTAssertTrue(open.isEnabled)
        reveal(open, in: app)
        open.tap()

        let entries = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'summary-entry-'"))
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 3))
        // A List only materializes visible rows. Check the actual count and
        // amount for two 8-hour ProRes 422 setups (421.2 GB each).
        let count = app.staticTexts["summary-sheet-count"].firstMatch
        let total = app.descendants(matching: .any).matching(identifier: "summary-sheet-total").firstMatch
        XCTAssertEqual(count.label, "2 setups")
        XCTAssertTrue(total.label.contains("842 GB") || (total.value as? String) == "842 GB")
        XCTAssertTrue(entries.firstMatch.staticTexts["Project FPS"].exists)
        XCTAssertFalse(entries.firstMatch.staticTexts["Sensor FPS"].exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "summary-sheet-total").firstMatch.exists)
        let sheet = XCTAttachment(screenshot: app.screenshot())
        sheet.name = "Recording summary sheet"
        sheet.lifetime = .keepAlways
        add(sheet)

        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'summary-remove-'")).firstMatch.tap()
        XCTAssertTrue(count.wait(for: \.label, toEqual: "1 setup", timeout: 3))
        XCTAssertTrue(total.label.contains("421 GB") || (total.value as? String) == "421 GB")
        XCTAssertEqual(entries.count, 1)

        // Editing a clock time must recalculate the full row, not just its
        // leading hour. 90 minutes of this ProRes setup take 78.975 GB.
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'summary-edit-'")).firstMatch.tap()
        let duration = app.textFields["summary-duration"]
        XCTAssertTrue(duration.waitForExistence(timeout: 3))
        let apply = app.buttons["summary-edit-apply"]
        let clear = app.buttons["summary-clear-duration"]
        clear.tap()
        duration.typeText("1:60:00")
        XCTAssertFalse(apply.isEnabled)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "summary-duration-error").firstMatch.exists)
        clear.tap()
        duration.typeText("1:30:00")
        XCTAssertTrue(apply.isEnabled)
        let edited = XCTAttachment(screenshot: app.screenshot())
        edited.name = "Edit recording time in the shooting-day summary"
        edited.lifetime = .keepAlways
        add(edited)
        apply.tap()
        XCTAssertTrue(duration.waitForNonExistence(timeout: 3))
        XCTAssertTrue(total.label.contains("79 GB") || (total.value as? String) == "79 GB")

        // Clearing every entry is destructive, so it asks once before emptying the list.
        app.buttons["summary-clear"].firstMatch.tap()
        let confirm = app.buttons["Clear summary"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 2))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Summary is empty"].waitForExistence(timeout: 3))
        app.buttons["summary-done"].firstMatch.tap()
        // Even an empty day must keep the day manager and archived handoffs reachable.
        reveal(open, in: app)
        open.tap()
        XCTAssertTrue(app.staticTexts["Summary is empty"].waitForExistence(timeout: 3))
        app.buttons["summary-done"].firstMatch.tap()
    }
    #endif

    @MainActor
    private func shutterApp() -> XCUIApplication {
        let app = toolsApplication()
        // Each workflow starts clean; the relaunch test explicitly removes this opt-in.
        app.launchEnvironment["FFFILM_UI_RESET_SHUTTER"] = "1"
        // FPS import copies RATE's cadence; start from the default camera format.
        app.launchEnvironment["FFFILM_UI_RESET_CAMERA_MEMORY"] = "1"
        app.launchEnvironment["FFFILM_UI_RESET_LANGUAGE"] = "1"
        // Stable English labels make these interaction tests independent of the host test-plan locale.
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        #if os(macOS)
        app.typeKey("2", modifierFlags: .command)
        #else
        selectTab("shutter", in: app)
        #endif
        if !app.textFields["shutter-sensorFps"].waitForExistence(timeout: 3) {
            XCTFail("Missing camera FPS field: \(app.debugDescription)")
        }
        return app
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        let window = app.windows.firstMatch.frame
        for _ in 0 ..< 10 {
            if element.isHittable, !coveredByBottomControls(element, in: app) { break }
            guard element.exists else { break }
            // Short drags avoid the momentum oscillation full swipes cause around partially
            // clipped fields. They run in the page gutter: a drag that starts on a dial or the
            // duration wheel turns that control instead of scrolling the page.
            let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.52))
            let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.72))
            if element.frame.midY < window.midY {
                upper.press(forDuration: 0.05, thenDragTo: lower)
            } else {
                lower.press(forDuration: 0.05, thenDragTo: upper)
            }
        }
        XCTAssertTrue(element.isHittable, "never became hittable: \(element)")
        XCTAssertFalse(coveredByBottomControls(element, in: app), "still under the result meter or tabs: \(element)")
    }

    /// XCTest can report a control as hittable when it sits behind the
    /// floating tabs or a pinned readout. An inline result scrolls under
    /// the tabs too, particularly with accessibility text sizes.
    @MainActor
    private func coveredByBottomControls(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        #if os(iOS)
        let tabs = app.tabBars.firstMatch
        if tabs.exists, tabs.frame.intersects(element.frame) { return true }
        let meter = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN %@", ["rate-results", "shutter-live-result"])
        ).firstMatch
        guard meter.exists, !meter.frame.contains(element.frame) else { return false }
        return element.frame.intersects(meter.frame)
        #else
        return false
        #endif
    }

    @MainActor
    private func enter(_ text: String, field name: String, in app: XCUIApplication) {
        enterText(text, into: app.textFields["shutter-\(name)"], in: app)
    }

    @MainActor
    private func enterText(_ text: String, into field: XCUIElement, in app: XCUIApplication) {
        dismissKeyboardFocus(in: app)
        reveal(field, in: app)
        #if os(macOS)
        app.activate()
        field.click()
        #else
        field.tap()
        #endif
        // Keyboard insets and the app's focus-centering task must settle before selecting text.
        Thread.sleep(forTimeInterval: 0.6)
        if field.identifier == "shutter-shutterDenominator" || field.identifier == "shutter-display-rates" {
            // A text-selection gesture can replace only one token of a fraction or list.
            let clear = app.buttons[field.identifier == "shutter-display-rates" ? "shutter-clear-displays" : "shutter-clear-time"]
            if clear.isEnabled { clear.tap() }
            XCTAssertFalse(clear.isEnabled)
            if !text.isEmpty { field.typeText(text) }
            XCTAssertEqual(field.value as? String ?? "", text.isEmpty ? field.placeholderValue ?? "" : text)
            return
        }
        #if os(macOS)
        // AppKit routes typing through the window's shared field editor.
        app.typeKey("a", modifierFlags: .command)
        app.typeText(text)
        #else
        replaceFieldText(text, field: field, app: app)
        if text.isEmpty {
            let value = field.value as? String ?? ""
            XCTAssertTrue(value.isEmpty || value == field.placeholderValue)
        } else {
            XCTAssertEqual(field.value as? String ?? "", text)
        }
        #endif
    }

    /// The active field may offer an inline or keyboard action. End editing
    /// before revealing the next row of the form.
    @MainActor
    private func dismissKeyboardFocus(in app: XCUIApplication) {
        #if os(iOS)
        for identifier in ["shutter-done", "plan-done", "DONE"] where app.buttons[identifier].exists {
            app.buttons[identifier].tap()
            Thread.sleep(forTimeInterval: 0.3)
            return
        }
        #endif
    }

    /// Replaces the whole field content on iOS. The automation host keeps a
    /// hardware keyboard attached, so the software keyboard never shows, the
    /// long-press edit menu never appears, and delete-key events are dropped
    /// for some fields (verified against screen recordings). A two-finger tap
    /// selects the whole single-paragraph content; typing then replaces the
    /// selection outright. Verified per-key deletes and the edit menu remain
    /// as fallbacks.
    @MainActor
    private func replaceFieldText(_ text: String, field: XCUIElement, app: XCUIApplication) {
        func settled() -> Bool {
            let value = field.value as? String ?? ""
            return text.isEmpty ? (value.isEmpty || value == field.placeholderValue) : value == text
        }
        for _ in 0 ..< 2 {
            if settled() { return }
            #if os(iOS)
            field.twoFingerTap()
            Thread.sleep(forTimeInterval: 0.3)
            #endif
            field.typeText(text.isEmpty ? XCUIKeyboardKey.delete.rawValue : text)
            Thread.sleep(forTimeInterval: 0.3)
            if settled() { return }
            deleteBackward(field)
            clearThroughMenu(field, app: app)
            if !text.isEmpty { field.typeText(text) }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    @MainActor
    private func clearThroughMenu(_ field: XCUIElement, app: XCUIApplication) {
        let value = field.value as? String ?? ""
        guard !value.isEmpty, value != field.placeholderValue else { return }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let selectAll = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Select All' OR label == '全选'"))
            .firstMatch
        if selectAll.waitForExistence(timeout: 2) {
            selectAll.tap()
            Thread.sleep(forTimeInterval: 0.2)
            field.typeText(XCUIKeyboardKey.delete.rawValue)
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    @MainActor
    private func deleteBackward(_ field: XCUIElement) {
        for _ in 0 ..< 24 {
            let value = field.value as? String ?? ""
            if value.isEmpty || value == field.placeholderValue { return }
            field.typeText(XCUIKeyboardKey.delete.rawValue)
            Thread.sleep(forTimeInterval: 0.1)
            if (field.value as? String ?? "") == value {
                // The key did not land; reposition the cursor and keep going.
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)).tap()
                Thread.sleep(forTimeInterval: 0.35)
            }
        }
    }

    @MainActor
    private func finishEditing(_ app: XCUIApplication) {
        #if os(iOS)
        dismissKeyboardFocus(in: app)
        #else
        app.typeKey(.tab, modifierFlags: [])
        #endif
    }

    #if os(macOS)
    @MainActor
    private func finishDurationEditing(_ app: XCUIApplication) {
        // The desktop duration draft commits when focus leaves the field.
        app.typeKey(.tab, modifierFlags: [])
    }
    #else
    @MainActor
    private func durationColumn(_ index: Int, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(identifier: ["duration-hours", "duration-minutes", "duration-seconds"][index]).firstMatch
    }

    @MainActor
    private func durationWheel(in app: XCUIApplication) -> XCUIElement {
        durationColumn(0, in: app)
    }

    /// Taps the row just below or above the band, as an operator would, until each column shows
    /// its target. Rows are 36pt at the default text size.
    @MainActor
    private func setDuration(_ hours: Int, _ minutes: Int, _ seconds: Int, in app: XCUIApplication) {
        reveal(durationWheel(in: app), in: app)
        for (index, target) in [hours, minutes, seconds].enumerated() {
            let column = durationColumn(index, in: app)
            for _ in 0 ..< 70 {
                guard let current = Int(column.value as? String ?? ""), current != target else { break }
                column.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    .withOffset(CGVector(dx: 0, dy: target > current ? 36 : -36))
                    .tap()
                // Let the column recentre on the new row before the next tap.
                Thread.sleep(forTimeInterval: 0.3)
            }
            XCTAssertEqual(column.value as? String, String(target))
        }
    }

    @MainActor
    private func assertDuration(_ hours: Int, _ minutes: Int, _ seconds: Int, in app: XCUIApplication,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(durationWheel(in: app).waitForExistence(timeout: 3), file: file, line: line)
        let values = (0 ..< 3).map { durationColumn($0, in: app).value as? String ?? "" }
        XCTAssertEqual(values, [hours, minutes, seconds].map(String.init), file: file, line: line)
    }

    /// Taps the tick `steps` stops away from the indicator; the dial selects it and recentres.
    /// iOS XCUIElement has no increment/decrement, and a tap is a real operator gesture.
    @MainActor
    private func stepDial(_ dial: XCUIElement, by steps: Int, spacing: CGFloat = 56) {
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: CGFloat(steps) * spacing, dy: 0))
            .tap()
        // Let the ruler finish recentring before the next tap targets a tick.
        Thread.sleep(forTimeInterval: 0.4)
    }

    /// Steps a dial toward an accessibility value, first upward, then downward.
    @MainActor
    private func setDial(_ dial: XCUIElement, to target: String) {
        for direction in [1, -1] {
            for _ in 0 ..< 40 {
                if dial.value as? String == target { return }
                let before = dial.value as? String
                stepDial(dial, by: direction)
                if dial.value as? String == before { break }
            }
        }
        XCTAssertEqual(dial.value as? String, target)
    }

    /// Every accessibility value a dial reaches, from its lowest stop to its highest.
    @MainActor
    private func dialValues(_ dial: XCUIElement) -> [String] {
        for _ in 0 ..< 40 {
            let before = dial.value as? String
            stepDial(dial, by: -1)
            if dial.value as? String == before { break }
        }
        var values = [dial.value as? String ?? ""]
        for _ in 0 ..< 40 {
            stepDial(dial, by: 1)
            let value = dial.value as? String ?? ""
            if value == values.last { break }
            values.append(value)
        }
        return values
    }
    #endif

    /// Chooses a shutter frame-rate preset: the dial on iOS, the quick chip on macOS.
    @MainActor
    private func chooseFrameRate(_ fps: Double, label: String, field: String, in app: XCUIApplication) {
        #if os(iOS)
        let dial = app.descendants(matching: .any).matching(identifier: "shutter-dial-\(field)").firstMatch
        reveal(dial, in: app)
        setDial(dial, to: label)
        #else
        let chip = app.buttons.matching(identifier: "shutter-quick-\(field)-\(fps)").firstMatch
        reveal(chip, in: app)
        chip.tap()
        #endif
    }

    @MainActor
    private func openMore(in app: XCUIApplication) {
        let more = app.buttons["more-action"].firstMatch
        if more.exists { reveal(more, in: app); more.tap() }
    }

    @MainActor
    private func choose(_ label: String, picker: String, in app: XCUIApplication) {
        finishEditing(app)
        let segmented = app.segmentedControls[picker]
        if segmented.exists {
            reveal(segmented, in: app)
            segmented.buttons[label].tap()
            return
        }
        let control = app.descendants(matching: .any).matching(identifier: picker).firstMatch
        reveal(control, in: app)
        #if os(iOS)
        // The settings show every choice at once instead of a menu.
        let option = control.buttons[label].firstMatch
        if option.exists {
            option.tap()
            return
        }
        #endif
        control.tap()
        #if os(macOS)
        // macOS exposes SwiftUI menu actions with a shared identifier; the visible
        // localized title is the stable selector for the menu item itself.
        let byIdentifier = app.menuItems[label].firstMatch
        let item = byIdentifier.exists
            ? byIdentifier
            : app.menuItems.matching(NSPredicate(format: "title == %@ OR label == %@", label, label)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 2), app.debugDescription)
        item.tap()
        #else
        app.buttons[label].firstMatch.tap()
        #endif
    }

    @MainActor
    func testDITRigSwitchSaveAndRestore() throws {
        let app = shutterApp()
        func rig(_ name: String) {
            let picker = app.segmentedControls["shutter-rig"]
            reveal(picker, in: app); picker.buttons[name].tap()
        }
        chooseFrameRate(50, label: "50 fps", field: "sensorFps", in: app)
        rig("B")
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "24")
        chooseFrameRate(60, label: "60 fps", field: "sensorFps", in: app)
        rig("A")
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "50")
        let configure = app.buttons["shutter-rig-configure"]
        reveal(configure, in: app); configure.tap()
        let camera = app.descendants(matching: .any).matching(identifier: "shutter-rig-camera").firstMatch
        XCTAssertTrue(camera.waitForExistence(timeout: 3))
        camera.tap(); camera.typeText("UI fixture camera A")
        app.buttons["shutter-rig-save"].tap()
        XCTAssertTrue(app.staticTexts["UI fixture camera A"].waitForExistence(timeout: 3))
        // An unfinished decimal must remain pending on its own rig after a round trip.
        enter("23.", field: "sensorFps", in: app)
        finishEditing(app)
        rig("B")
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "60")
        rig("A")
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "23.")
        XCTAssertFalse(app.staticTexts["shutter-time-primary"].exists)
        #if os(iOS)
        // Replacing a pending value restores the result and its actions.
        // The dial must remain above the tabs for the next tap.
        let recoveringDial = app.descendants(matching: .any).matching(identifier: "shutter-dial-sensorFps").firstMatch
        reveal(recoveringDial, in: app)
        let originalFrame = recoveringDial.frame
        let tabTop = app.tabBars.firstMatch.frame.minY
        let draftImage = XCTAttachment(screenshot: app.screenshot())
        draftImage.name = "Shutter dial before recovery"
        draftImage.lifetime = .keepAlways
        add(draftImage)
        stepDial(recoveringDial, by: 1)
        let restoredImage = XCTAttachment(screenshot: app.screenshot())
        restoredImage.name = "Shutter dial after recovery"
        restoredImage.lifetime = .keepAlways
        add(restoredImage)
        XCTAssertLessThanOrEqual(recoveringDial.frame.maxY, tabTop + 1,
                                 "Recovery moved the dial from \(originalFrame) to \(recoveringDial.frame)")
        XCTAssertTrue(recoveringDial.isHittable)
        #endif
        chooseFrameRate(50, label: "50 fps", field: "sensorFps", in: app)
        let save = app.buttons["shutter-save-setup"]
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            let recovered = XCTAttachment(screenshot: app.screenshot())
            recovered.name = "iPad recovered rig and save action"
            recovered.lifetime = .keepAlways
            add(recovered)
        }
        #endif
        reveal(save, in: app); save.tap()
        let name = app.textFields["shutter-record-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        name.tap(); name.typeText("DIT A setup")
        let check = app.switches["shutter-record-checked"]
        #if os(iOS)
        // Native Form toggles expose the whole labeled row; only the trailing switch toggles.
        check.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        #else
        check.tap()
        #endif
        let disabledSave = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"),
                                                    object: app.buttons["shutter-record-save"])
        XCTAssertEqual(XCTWaiter.wait(for: [disabledSave], timeout: 3), .completed)
        let notes = app.descendants(matching: .any).matching(identifier: "shutter-record-conditions").firstMatch
        notes.tap(); notes.typeText("Synthetic UI fixture; no physical lighting test")
        app.buttons["shutter-record-save"].tap()
        XCTAssertTrue(app.segmentedControls["shutter-rig"].waitForExistence(timeout: 3))
        rig("B")
        let library = app.buttons["shutter-library"]
        reveal(library, in: app); library.tap()
        let saved = app.staticTexts["DIT A setup"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 3))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "DIT saved setup and recent calculations"
        screenshot.lifetime = .keepAlways; add(screenshot)
        let info = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "shutter-record-info-")).firstMatch
        info.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Synthetic UI fixture")).firstMatch.waitForExistence(timeout: 3))
        let restore = app.buttons["shutter-detail-restore"]
        XCTAssertEqual(restore.label, "Restore to camera A")
        XCTAssertTrue(restore.isHittable)
        let detailImage = XCTAttachment(screenshot: app.screenshot())
        detailImage.name = "Restore from setup details with field notes"
        detailImage.lifetime = .keepAlways
        add(detailImage)
        restore.tap()
        XCTAssertTrue(app.segmentedControls["shutter-rig"].waitForExistence(timeout: 3))
        rig("B")
        reveal(library, in: app); library.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 3))
        // The primary row action also restores without visiting the details screen.
        saved.tap()
        XCTAssertTrue(app.segmentedControls["shutter-rig"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "50")
        XCTAssertTrue(app.segmentedControls["shutter-rig"].buttons["A"].isSelected)
        XCTAssertTrue(app.staticTexts["UI fixture camera A"].exists)
        rig("B")
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "60")
    }

    @MainActor
    func testDITShutterTimeInputQuickPresetsAndRelaunch() throws {
        let app = shutterApp()
        choose("Find angle", picker: "shutter-direction", in: app)
        for expression in ["1/50", "20 ms", "0.02 s"] {
            enter(expression, field: "shutterDenominator", in: app)
            finishEditing(app)
            XCTAssertEqual(app.staticTexts["shutter-angle-output"].label, "172.8°")
        }
        chooseFrameRate(24_000.0 / 1_001, label: "23.976 (24000/1001)", field: "sensorFps", in: app)
        XCTAssertEqual(app.staticTexts["shutter-angle-output"].label, "172.627373°")
        // Changing tasks keeps the unfinished editor owner and all unrelated settings alive.
        choose("Frame rate", picker: "shutter-mode", in: app)
        choose("Convert", picker: "shutter-mode", in: app)
        XCTAssertEqual(app.textFields["shutter-shutterDenominator"].value as? String, "0.02 s")
        let copy = app.buttons["shutter-copy-action"]
        reveal(copy, in: app); copy.tap()
        XCTAssertEqual(copy.label, "Copied")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "DIT shutter exact cadence and direct time input"
        screenshot.lifetime = .keepAlways; add(screenshot)
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "FFFILM_UI_RESET_SHUTTER")
        app.launch()
        #if os(macOS)
        app.typeKey("2", modifierFlags: .command)
        #else
        selectTab("shutter", in: app)
        #endif
        XCTAssertTrue(app.staticTexts["shutter-angle-output"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["shutter-angle-output"].label, "172.627373°")
        XCTAssertEqual(app.textFields["shutter-shutterDenominator"].value as? String, "1/50 s")
    }

    @MainActor
    func testShutterAcceptsCustomFrameRateInput() throws {
        let app = shutterApp()
        enter("23.976", field: "sensorFps", in: app)
        enter("172.8", field: "angle", in: app)
        finishEditing(app)
        // Conversion angle→time shows the time as the primary readout.
        XCTAssertTrue(app.staticTexts["shutter-time-primary"].label.contains("1/49.95 s"))
        let result = app.descendants(matching: .any).matching(identifier: "shutter-results").firstMatch
        let controls = app.descendants(matching: .any).matching(identifier: "shutter-controls").firstMatch
        #if os(iOS)
        if app.windows.firstMatch.frame.width < 600 { XCTAssertLessThan(result.frame.minY, controls.frame.minY) }
        #endif
        reveal(app.staticTexts["shutter-angle-output"], in: app)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Shutter decimal conversion"
        attachment.lifetime = .keepAlways
        add(attachment)

        // Preset selection replaces the decimal draft and retains the unrounded 100/3 cadence.
        #if os(iOS)
        let dial = app.descendants(matching: .any).matching(identifier: "shutter-dial-sensorFps").firstMatch
        reveal(dial, in: app)
        // A typed cadence parks the dial without being rewritten to a stop.
        XCTAssertEqual(dial.value as? String, "23.976 fps")
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "23.976")
        setDial(dial, to: "33.333 (100/3)")
        let presetAttachment = XCTAttachment(screenshot: app.screenshot())
        presetAttachment.name = "Camera FPS 100 over 3 on the dial"
        presetAttachment.lifetime = .keepAlways
        add(presetAttachment)
        #else
        let presets = app.buttons["shutter-presets-sensorFps"].firstMatch
        reveal(presets, in: app)
        presets.tap()
        let fractionalPreset = app.buttons["33.333 (100/3)"].firstMatch
        XCTAssertTrue(fractionalPreset.waitForExistence(timeout: 3))
        let presetAttachment = XCTAttachment(screenshot: app.screenshot())
        presetAttachment.name = "Camera FPS 100 over 3 preset"
        presetAttachment.lifetime = .keepAlways
        add(presetAttachment)
        fractionalPreset.tap()
        #endif
        enter("120", field: "angle", in: app)
        finishEditing(app)
        XCTAssertTrue(app.staticTexts["shutter-time-primary"].label.contains("1/100 s"))

        // The new capture preset must not leak into the delivery/project-rate presets.
        choose("Frame rate", picker: "shutter-mode", in: app)
        #if os(iOS)
        let projectDial = app.descendants(matching: .any).matching(identifier: "shutter-dial-projectFps").firstMatch
        reveal(projectDial, in: app)
        let projectStops = dialValues(projectDial)
        XCTAssertTrue(projectStops.contains("25 fps"), "\(projectStops)")
        XCTAssertFalse(projectStops.contains("33.333 (100/3)"))
        setDial(projectDial, to: "25 fps")
        #else
        let projectPresets = app.buttons["shutter-presets-projectFps"].firstMatch
        reveal(projectPresets, in: app)
        projectPresets.tap()
        XCTAssertTrue(app.buttons["25 fps"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["33.333 (100/3)"].firstMatch.exists)
        app.buttons["25 fps"].firstMatch.tap()
        #endif
    }

    @MainActor
    func testShutterInvalidInputRecoversAndResetClearsDraft() throws {
        let app = shutterApp()
        enter("", field: "sensorFps", in: app)
        finishEditing(app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "shutter-error-sensorFps").firstMatch.exists)
        XCTAssertFalse(app.staticTexts["shutter-angle-output"].exists)
        enter("60", field: "sensorFps", in: app)
        finishEditing(app)
        XCTAssertTrue(app.staticTexts["shutter-time-primary"].label.contains("1/120 s"))
        openMore(in: app)
        let reset = app.buttons["reset-action"].firstMatch
        reveal(reset, in: app)
        reset.tap()
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "24")
        XCTAssertTrue(app.staticTexts["shutter-time-primary"].label.contains("1/48 s"))
    }

    @MainActor
    func testShutterFlickerEmptyAndMatchingModes() throws {
        let app = shutterApp()
        choose("Flicker reference", picker: "shutter-mode", in: app)
        XCTAssertEqual(app.staticTexts["shutter-angle-output"].label, "172.8°")
        let candidate = app.buttons["shutter-candidate-1.0"]
        reveal(candidate, in: app)
        candidate.tap()
        XCTAssertEqual(app.staticTexts["shutter-angle-output"].label, "86.4°")
        XCTAssertEqual(app.textFields["shutter-preferredAngle"].value as? String, "86.4")
        enter("120", field: "sensorFps", in: app)
        finishEditing(app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "shutter-no-candidates").firstMatch.exists)
        choose("Frame rate", picker: "shutter-mode", in: app)
        enter("60", field: "sensorFps", in: app)
        finishEditing(app)
        XCTAssertEqual(app.staticTexts["shutter-angle-output"].label, "450°")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "shutter-over-limit").firstMatch.exists)
        let alternative = app.staticTexts["shutter-maximum-alternative"]
        XCTAssertTrue(alternative.label.contains("360°") && alternative.label.contains("1/60 s"))
        choose("Keep angle", picker: "shutter-match", in: app)
        XCTAssertEqual(app.staticTexts["shutter-angle-output"].label, "180°")
        XCTAssertTrue(app.staticTexts["shutter-time-output"].label.contains("1/120 s"))
        // Supporting readouts are hidden until the single details disclosure is expanded.
        XCTAssertFalse(app.staticTexts["shutter-playback-output"].exists)
        let details = app.staticTexts["Technical details"].firstMatch
        reveal(details, in: app)
        details.tap()
        XCTAssertTrue(app.staticTexts["shutter-playback-output"].label.contains("0.4×"))
        let check = app.switches["shutter-light-check"]
        reveal(check, in: app)
        check.tap()
        #if os(iOS)
        XCTAssertEqual(check.value as? String, "1")
        #endif
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "shutter-light-source").firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["shutter-angle-output"].label, "180°")
        reveal(app.staticTexts["shutter-angle-output"], in: app)
        // At 60 fps the 50 Hz mains model gives a 216° reference, separate from the 180° target.
        XCTAssertTrue(app.staticTexts["216° · 1/100 s"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Shutter matching with light check"
        attachment.lifetime = .keepAlways
        add(attachment)
        #if os(iOS)
        if app.windows.firstMatch.frame.width < 600 {
            // Scroll in the gutter, away from the frame-rate dials. The compact
            // readout must retain the matching target, not the flicker candidate.
            let jump = app.buttons["shutter-live-result"]
            for _ in 0..<3 where !jump.exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.75))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2)))
            }
            XCTAssertTrue(jump.waitForExistence(timeout: 3))
            XCTAssertTrue(jump.label.contains("180°") && jump.label.contains("1/120 s"), jump.label)
            let live = XCTAttachment(screenshot: app.screenshot())
            live.name = "Live shutter result beside controls"
            live.lifetime = .keepAlways
            add(live)
            jump.tap()
            XCTAssertTrue(jump.waitForNonExistence(timeout: 3))
            XCTAssertTrue(app.staticTexts["shutter-angle-output"].isHittable)
        }
        #endif
    }

    @MainActor
    func testDisplayRefreshHistoryRecordsOnlyCompletedEdits() throws {
        let app = shutterApp()
        choose("Flicker reference", picker: "shutter-mode", in: app)
        choose("Multiple displays", picker: "shutter-light-source", in: app)
        let library = app.buttons["shutter-library"]
        let records = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "shutter-record-info-"))
        reveal(library, in: app); library.tap()
        XCTAssertTrue(records.firstMatch.waitForExistence(timeout: 3))
        let initialCount = records.count
        app.buttons["Done"].firstMatch.tap()

        // Each valid prefix used to enter history before the operator submitted the list.
        enter("60, 1200", field: "display-rates", in: app)
        app.textFields["shutter-display-rates"].typeText("\n")
        // Leave an invalid draft before opening the library, so its own remember action
        // cannot hide a missing submit/blur record for the preceding completed edit.
        enter("60,", field: "display-rates", in: app)
        finishEditing(app)
        reveal(library, in: app); library.tap()
        XCTAssertTrue(records.firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(records.count, initialCount + 1, "Only the completed refresh-rate list should enter history")
        records.firstMatch.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "60, 1200")).firstMatch.waitForExistence(timeout: 3))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Completed display refresh-rate history record"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testMultipleDisplayShutterInputAndRecovery() throws {
        let app = shutterApp()
        // macOS selectable Text combines descendants; read both accessibility labels and values.
        func resultText() -> String {
            let result = app.descendants(matching: .any).matching(identifier: "shutter-results").firstMatch
            return result.descendants(matching: .staticText).allElementsBoundByIndex.map {
                $0.label + " " + ($0.value as? String ?? "")
            }.joined(separator: " ")
        }
        choose("Flicker reference", picker: "shutter-mode", in: app)
        choose("Multiple displays", picker: "shutter-light-source", in: app)
        XCTAssertTrue(resultText().contains("144°"), resultText())
        // A missing exact solution now produces a qualified compromise; invalid text still clears it.
        enter("50, 60", field: "display-rates", in: app)
        finishEditing(app)
        XCTAssertFalse(resultText().contains("144°"))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "shutter-compromise-notice").firstMatch.exists)
        XCTAssertTrue(resultText().contains("157.090909°"), resultText())
        enter("60,", field: "display-rates", in: app)
        finishEditing(app)
        XCTAssertFalse(resultText().contains("144°"))
        XCTAssertFalse(resultText().contains("157.090909°"))
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "shutter-compromise-notice").firstMatch.exists)
        enter("60, 120", field: "display-rates", in: app)
        finishEditing(app)
        XCTAssertTrue(resultText().contains("144°"), resultText())
        #if os(macOS)
        let details = app.disclosureTriangles.matching(NSPredicate(format: "label == %@", "Technical details")).firstMatch
        #else
        let details = app.staticTexts["Technical details"].firstMatch
        #endif
        reveal(details, in: app)
        #if os(macOS)
        // Use the native desktop mouse action for the disclosure control.
        details.click()
        #else
        details.tap()
        #endif
        let cycles = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@",
            "60 Hz × 1 cycles · 120 Hz × 2 cycles", "60 Hz × 1 cycles · 120 Hz × 2 cycles")).firstMatch
        XCTAssertTrue(cycles.waitForExistence(timeout: 5), resultText())
        // Let the native disclosure animation finish before recording visual evidence.
        Thread.sleep(forTimeInterval: 0.5)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Multiple display shutter candidates"
        attachment.lifetime = .keepAlways
        add(attachment)
        // Replacing the list passes through an invalid draft, which recreates collapsed details.
        enter("50, 60", field: "display-rates", in: app)
        finishEditing(app)
        reveal(details, in: app)
        #if os(macOS)
        details.click()
        #else
        details.tap()
        #endif
        // Wait on a single element. Repeatedly reading the whole expanded tree can
        // exhaust the wait before the first predicate evaluation completes.
        let compromiseOutput = app.descendants(matching: .any).matching(identifier: "shutter-compromise-output").firstMatch
        XCTAssertTrue(compromiseOutput.waitForExistence(timeout: 5), resultText())
        XCTAssertTrue(resultText().contains("Worst cycle deviation: 0.090909 cycles"), resultText())
        XCTAssertTrue(resultText().contains("50 Hz · 0.909091 cycles · nearest 1"), resultText())
        reveal(compromiseOutput, in: app)
        let compromiseImage = XCTAttachment(screenshot: app.screenshot())
        compromiseImage.name = "Multi-display compromise reference"
        compromiseImage.lifetime = .keepAlways
        add(compromiseImage)
        openMore(in: app)
        let reset = app.buttons["reset-action"].firstMatch
        reveal(reset, in: app)
        reset.tap()
        XCTAssertTrue(resultText().contains("180°"), resultText())
    }

    @MainActor
    func testShutterImportDoesNotCreatePersistentLink() throws {
        let app = shutterApp()
        enter("60", field: "sensorFps", in: app)
        finishEditing(app)
        let importButton = app.buttons["shutter-import"]
        reveal(importButton, in: app)
        // Import belongs to the camera FPS row and must remain a named, usable target.
        XCTAssertEqual(importButton.frame.midY, app.textFields["shutter-sensorFps"].frame.midY, accuracy: 2)
        XCTAssertEqual(importButton.label, "Import FPS from recording calculator")
        #if os(iOS)
        // Accessibility frame subtraction can return 43.99999999999994 for 44pt.
        XCTAssertGreaterThanOrEqual(importButton.frame.height + 1e-6, 44)
        #endif
        let placement = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        placement.name = "Shutter camera FPS inline import"
        placement.lifetime = .keepAlways
        add(placement)
        importButton.tap()
        app.buttons["shutter-import-capture"].firstMatch.tap()
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "24")
        let feedback = app.descendants(matching: .any).matching(identifier: "shutter-import-feedback").firstMatch
        // AppKit exposes static text through AXValue, UIKit through AXLabel.
        let importedText = feedback.label + " " + (feedback.value as? String ?? "")
        XCTAssertTrue(importedText.contains("Imported camera rate 24 fps"), importedText)
        XCTAssertFalse(importedText.localizedCaseInsensitiveContains("project"), importedText)
        enter("48", field: "sensorFps", in: app)
        finishEditing(app)
        XCTAssertFalse(feedback.exists)
        #if os(macOS)
        app.typeKey("1", modifierFlags: .command)
        #else
        selectTab("rate", in: app)
        #endif
        #if os(macOS)
        app.typeKey("2", modifierFlags: .command)
        #else
        selectTab("shutter", in: app)
        #endif
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "48")
        reveal(importButton, in: app)
        importButton.tap()
        app.buttons["shutter-import-capture"].firstMatch.tap()
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "24")
    }

    @MainActor
    private func activateCameraControl(_ element: XCUIElement) {
        // Desktop tests must synthesize a mouse click, while iPhone tests use a touch tap.
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    @MainActor
    func testCameraCatalogFavoritesAndDetails() throws {
        let app = toolsApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["FFFILM_UI_RESET_LANGUAGE"] = "1"
        app.launch()
        let library = app.buttons["camera-library"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        activateCameraControl(library)
        let favorites = app.descendants(matching: .any).matching(identifier: "camera-favorites").firstMatch
        XCTAssertTrue(favorites.waitForExistence(timeout: 3))
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        activateCameraControl(search)
        search.typeText("MAVO")
        // A specific match proves filtering finished before exercising the row actions.
        let camera = app.descendants(matching: .any).matching(identifier: "catalog-camera-mavo-edge-6k").firstMatch
        XCTAssertTrue(camera.waitForExistence(timeout: 3))
        let cameraID = camera.identifier.replacingOccurrences(of: "catalog-camera-", with: "")
        let favorite = app.buttons["favorite-toggle-\(cameraID)"]
        // Each standalone favorite button must name its camera for VoiceOver.
        XCTAssertTrue(favorite.label.contains("MAVO Edge 6K"))
        let wasFavorite = favorite.value as? String == "Favorite"
        if !wasFavorite { activateCameraControl(favorite) }
        XCTAssertEqual(favorite.value as? String, "Favorite")
        activateCameraControl(camera)
        // The iPad sidebar and detail both have a favorite button for the
        // selected camera. Operate explicitly on the detail after navigation.
        let detail = app.descendants(matching: .any).matching(identifier: "camera-detail").firstMatch
        let detailFavorite = detail.buttons["favorite-toggle-\(cameraID)"].firstMatch
        XCTAssertTrue(detailFavorite.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Sensor"].exists)
        let earlier = app.buttons["favorite-move-earlier"]
        XCTAssertTrue(earlier.exists)
        if !wasFavorite {
            activateCameraControl(earlier)
            activateCameraControl(app.buttons["favorite-move-later"])
            activateCameraControl(detailFavorite)
            XCTAssertEqual(detailFavorite.value as? String, "Not favorite")
            XCTAssertFalse(earlier.exists)
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Camera catalog detail"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    #if os(macOS)
    @MainActor
    func testMacWorkbenchToolbarAndKeyboardActions() throws {
        let app = XCUIApplication()
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        app.launchEnvironment["FFFILM_UI_CLIPBOARD"] = clipboard.name.rawValue
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-fffilm.app-language", "en"]
        app.launch()
        XCTAssertTrue(app.popUpButtons["more-action"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.toolbars.buttons["copy-action"].exists)
        // The titlebar is the only macOS workbench navigation; the old content header is gone.
        let switcher = app.toolbars.descendants(matching: .any).matching(identifier: "calculator-view-picker").firstMatch
        XCTAssertTrue(switcher.exists)
        XCTAssertTrue(switcher.radioButtons["Shutter"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Recording calculator"].exists)
        // A macOS application screenshot also includes the surrounding desktop.
        let rateScreenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        rateScreenshot.name = "Native macOS recording workbench"
        rateScreenshot.lifetime = .keepAlways
        add(rateScreenshot)

        // Commands target the active window; toolbar shortcuts preserve standard text-field Copy.
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.textFields["shutter-sensorFps"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.toolbars.buttons["copy-action"].exists)
        enter("60", field: "sensorFps", in: app)
        finishEditing(app)
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "60")
        app.typeKey("r", modifierFlags: [.command, .shift])
        XCTAssertEqual(app.textFields["shutter-sensorFps"].value as? String, "24")
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "rate-results").firstMatch.exists)
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "summary-total").firstMatch.exists)
        app.typeKey("c", modifierFlags: [.command, .shift])
        XCTAssertEqual(app.buttons["copy-action"].firstMatch.label, "Copied")
        XCTAssertTrue(clipboard.string(forType: .string)?.contains("08:00:00") == true)
        let duration = app.textFields["capture-duration"].firstMatch
        enterText("0.004", into: duration, in: app)
        finishDurationEditing(app)
        XCTAssertEqual(duration.value as? String, "0.004")
        let copiedDuration = app.descendants(matching: .any).matching(identifier: "record-time-output").firstMatch
        // The editor updates before focus loss commits the result. Wait for
        // the readout itself, then verify the actual handoff as well.
        let applied = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", "00:00:14.4", "00:00:14.4"
        ), object: copiedDuration)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 3), .completed, copiedDuration.debugDescription)
        app.typeKey("c", modifierFlags: [.command, .shift])
        XCTAssertTrue(clipboard.string(forType: .string)?.contains("00:00:14.4") == true)
        enterText("30", into: duration, in: app)
        finishDurationEditing(app)
        XCTAssertFalse(app.toolbars.buttons["summary-add"].firstMatch.isEnabled)
        XCTAssertFalse(app.toolbars.buttons["copy-action"].firstMatch.isEnabled)
    }
    #endif

}
