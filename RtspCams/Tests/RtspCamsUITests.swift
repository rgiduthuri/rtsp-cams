// Copyright (c) 2026 Radhakrishna Giduthuri
// SPDX-License-Identifier: MIT

import XCTest
import Network

final class RtspCamsUITests: XCTestCase {
    private let app = XCUIApplication()
    private var navigator: XCUIElement { app.descendants(matching: .any)["RtspCams.navigator"] }
    
    private struct Viewport {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
    }

    private enum IsolationError: Error, CustomStringConvertible {
        case notIsolated
        var description: String { "The app is not in isolated test mode (Release build?): stopped before touching real data. Set the scheme's Test action to Debug." }
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchEnvironment["RTSPCAMS_TEST_KEYCHAIN"] = UUID().uuidString
        app.launch()
        let settings = app.buttons["RtspCams.openSettings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        // Stop before touching anything unless the app uses the test namespace:
        // a Release build ignores it and would act on the user's real data.
        guard settings.value as? String == "isolated" else {
            app.terminate()
            throw IsolationError.notIsolated
        }
        XCTAssertFalse(app.buttons["Test Grid"].exists)
        XCTAssertFalse(app.buttons["Test Video"].exists)
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
    }

    private func viewport() -> Viewport? {
        guard let value = navigator.value as? String else { return nil }
        let values = value.split { !$0.isNumber }.compactMap { Double($0) }.map { $0 / 100 }
        guard values.count == 4 else { return nil }
        return Viewport(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    /// Fraction of a 32:9 test source visible across at Fill, from the window's shape.
    private func fillWidth(landscape: Bool) -> Double {
        let size = app.windows.firstMatch.frame.size
        let long = Double(max(size.width, size.height)), short = Double(min(size.width, size.height))
        return min(1, (landscape ? long / short : short / long) / (32.0 / 9.0))
    }

    @discardableResult private func waitForViewport(_ description: String, _ matches: @escaping (Viewport) -> Bool) -> Bool {
        let condition = NSPredicate { [weak self] _, _ in
            guard let state = self?.viewport() else { return false }
            return matches(state)
        }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: condition, object: nil)], timeout: 8)
        XCTAssertEqual(result, .completed, "\(description); last viewport \(navigator.value as? String ?? "none")")
        return result == .completed
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    // Opens a bundled test source at launch (Debug builds only).
    private func openDiagnostic(_ name: String) {
        app.terminate()
        app.launchEnvironment["RTSPCAMS_OPEN_CAMERA"] = name
        app.launch()
        app.launchEnvironment["RTSPCAMS_OPEN_CAMERA"] = nil
        XCTAssertTrue(navigator.waitForExistence(timeout: 10))
    }

    func testPanZoomTiltAndNavigator() {
        openDiagnostic("Test Grid")
        waitForViewport("Initial centered Fill") { abs($0.x - 0.5) < 0.03 && $0.width < 0.2 && $0.height > 0.98 }
        app.buttons["Fit"].tap()
        waitForViewport("Fit shows the whole panorama") { $0.width > 0.98 && $0.height > 0.98 }
        app.buttons["Fill"].tap()
        waitForViewport("Fill restores full-height crop") { $0.width < 0.2 && $0.height > 0.98 }
        navigator.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        waitForViewport("Navigator jumps right") { $0.x > 0.8 }
        app.buttons["Reset"].tap()
        waitForViewport("Reset centers Fill") { abs($0.x - 0.5) < 0.03 && $0.height > 0.98 }
        point(0.8, 0.4).press(forDuration: 0.1, thenDragTo: point(0.2, 0.4))
        waitForViewport("Pan right") { $0.x > 0.53 }
        point(0.2, 0.4).press(forDuration: 0.1, thenDragTo: point(0.8, 0.4))
        waitForViewport("Pan left") { $0.x < 0.55 }
        app.buttons["Reset"].tap()
        point(0.5, 0.5).doubleTap()
        waitForViewport("Double tap gives 2x Fill") { abs($0.height - 0.5) < 0.07 && abs($0.x - 0.5) < 0.04 }
        point(0.5, 0.25).press(forDuration: 0.1, thenDragTo: point(0.5, 0.65))
        waitForViewport("Vertical tilt") { $0.y < 0.45 }
        guard let before = viewport() else { XCTFail("Missing viewport"); return }
        let from = navigator.coordinate(withNormalizedOffset: CGVector(dx: CGFloat(before.x), dy: CGFloat(before.y)))
        let to = navigator.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.8))
        from.press(forDuration: 0.1, thenDragTo: to)
        waitForViewport("Drag viewport indicator") { $0.x > 0.8 && $0.y > 0.65 }
        navigator.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.0)).tap()
        waitForViewport("Clamped top-left edge") { abs($0.x - $0.width/2) < 0.03 && abs($0.y - $0.height/2) < 0.03 }
        navigator.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.99)).tap()
        waitForViewport("Clamped bottom-right edge") { abs($0.x + $0.width/2 - 1) < 0.03 && abs($0.y + $0.height/2 - 1) < 0.03 }
        point(0.5, 0.5).doubleTap()
        waitForViewport("Second double tap restores Fill") { $0.height > 0.98 }
    }

    private func prepareFill(_ orientation: UIDeviceOrientation) {
        // Reset in the current orientation, then rotate at Fill. Wait for
        // the new viewport geometry before issuing another gesture.
        let reset = app.buttons["Reset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        reset.tap()
        let centered = NSPredicate { [weak self] _, _ in
            guard let v = self?.viewport() else { return false }
            return v.height > 0.98 && abs(v.x - 0.5) < 0.03
        }
        if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: centered, object: nil)], timeout: 3) != .completed {
            // A tap just after the animated zoom can be consumed by UIKit.
            reset.tap()
        }
        waitForViewport("Reset before rotating") { $0.height > 0.98 && abs($0.x - 0.5) < 0.03 }
        XCUIDevice.shared.orientation = orientation
        // Read the window each time: on a device it reports in-between sizes
        // while the rotation animates.
        waitForViewport("Centered Fill in requested orientation") { [self] in
            let portraitMax = fillWidth(landscape: false) * 1.15, landscapeMin = fillWidth(landscape: true) * 0.85
            let size = app.windows.firstMatch.frame.size
            let settled = orientation == .portrait ? size.height > size.width : size.width > size.height
            return settled && abs($0.x - 0.5) < 0.03 && $0.height > 0.98 &&
                (orientation == .portrait ? $0.width < portraitMax : $0.width > landscapeMin)
        }
    }

    func testOffCenterDoubleTapAnchor() {
        openDiagnostic("Test Grid")
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            prepareFill(orientation)
            let u: CGFloat = 0.70
            let v: CGFloat = 0.40
            guard let before = viewport() else { XCTFail("Missing viewport"); return }
            point(u, v).doubleTap()
            waitForViewport("Off-center double-tap preserves the source pixel under the tap") { after in
                let expectedX = before.x + (Double(u) - 0.5) * (before.width - after.width)
                let expectedY = before.y + (Double(v) - 0.5) * (before.height - after.height)
                return abs(after.height - 0.5) < 0.05 &&
                    abs(after.x - expectedX) < 0.025 && abs(after.y - expectedY) < 0.025
            }
        }
    }

    func testMaximumZoomAndLandscapeFit() {
        openDiagnostic("Test Grid")
        for orientation in [UIDeviceOrientation.portrait, .landscapeRight] {
            prepareFill(orientation)
            for _ in 0..<4 {
                app.pinch(withScale: 2, velocity: 1)
            }
            waitForViewport("Pinch stops at 4x Fill") { abs($0.height - 0.25) < 0.025 }
            app.buttons["Fit"].tap()
            waitForViewport("Fit from maximum zoom shows whole panorama") { $0.width > 0.98 && $0.height > 0.98 }
        }
    }

    func testPinchAndRotation() {
        openDiagnostic("Test Grid")
        app.pinch(withScale: 2, velocity: 1)
        waitForViewport("Pinch zooms in near center") { $0.height < 0.85 && abs($0.x - 0.5) < 0.08 }
        guard let before = viewport() else { XCTFail("Missing viewport"); return }
        XCUIDevice.shared.orientation = .landscapeLeft
        waitForViewport("Landscaped, same normalized focus and zoom") {
            $0.width > before.width * 2 && abs($0.x - before.x) < 0.07 && abs($0.y - before.y) < 0.07 &&
            abs($0.height - before.height) < 0.1
        }
        XCUIDevice.shared.orientation = .portrait
        waitForViewport("Returns to portrait") { abs($0.width - before.width) < 0.04 && abs($0.x - before.x) < 0.07 }
        app.buttons["Reset"].tap()
        point(0.5, 0.4).tap()
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["Fit"])], timeout: 5) == .completed)
        point(0.5, 0.4).tap()
        XCTAssertTrue(app.buttons["Fit"].waitForExistence(timeout: 5))
    }

    func testMovingVideoPTZ() {
        openDiagnostic("Test Video")
        let status = app.staticTexts["RtspCams.playback"]
        let ready = NSPredicate(format: "label CONTAINS %@", "3840 × 1080")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: status)], timeout: 25), .completed)
        func counters() -> (session: Int, frames: Int)? {
            guard let value = status.value as? String else { return nil }
            let numbers = value.split { !$0.isNumber }.compactMap { Int($0) }
            guard numbers.count == 2 else { return nil }
            return (numbers[0], numbers[1])
        }
        func advancing(after baseline: Int, session: Int) {
            let condition = NSPredicate { _, _ in
                guard let current = counters() else { return false }
                return current.session == session && current.frames > baseline + 5
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: condition, object: nil)], timeout: 12), .completed, "Video must continue displaying frames in the same session")
        }
        guard let initial = counters() else { XCTFail("Missing playback counters"); return }
        advancing(after: initial.frames, session: initial.session)
        point(0.8, 0.4).press(forDuration: 0.1, thenDragTo: point(0.2, 0.4))
        waitForViewport("Video pan") { $0.x > 0.53 }
        point(0.5, 0.45).doubleTap()
        waitForViewport("Video zoom") { abs($0.height - 0.5) < 0.07 }
        XCUIDevice.shared.orientation = .landscapeLeft
        let zoomedWidth = fillWidth(landscape: true) / 2 * 0.8
        waitForViewport("Video landscape zoom") { $0.width > zoomedWidth && abs($0.height - 0.5) < 0.1 }
        advancing(after: initial.frames, session: initial.session)
        app.buttons["RtspCams.closeViewer"].tap()
        waitForNavigation()
    }

    // Settings is pushed from the gear button on the Cameras screen.
    private func openSettings() {
        let settings = app.navigationBars["Settings"]
        if settings.exists { return }
        let gear = app.buttons["RtspCams.openSettings"]
        let ready = NSPredicate { _, _ in gear.exists && gear.isHittable }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 10), .completed)
        gear.tap()
        if !settings.waitForExistence(timeout: 5) {
            // Recover if the test host lost foreground focus during a
            // launch or dismissal transition (observed on the simulator).
            if app.state != .runningForeground { app.activate() }
            if gear.exists && gear.isHittable { gear.tap() }
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings did not open")
    }

    /// The camera editor's form (scroll it rather than the window, which can hit the keyboard).
    private var form: XCUIElement { app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.windows.firstMatch }

    /// Dismisses the keyboard without coordinates (the iPhone Duo reports it off-screen).
    private func dismissKeyboard() {
        if app.keyboards.count > 0 { app.typeText("\n"); sleep(1) }
    }

    /// Short screens (iPhone Duo) push the editor's Save above the screen while the keyboard is up.
    private func tapSave() {
        let save = app.buttons["Save"]
        if app.keyboards.count > 0 {
            app.typeText("\n") // dismiss without coordinates (the Duo reports the keyboard off-screen)
        }
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: save)], timeout: 5)
        save.tap()
    }

    private func showCameras() {
        let settings = app.navigationBars["Settings"]
        // Some layouts (iPhone Duo) report the back button outside the navigation bar.
        if settings.exists { (settings.buttons.firstMatch.exists ? settings.buttons.firstMatch : app.buttons["BackButton"]).tap() }
        XCTAssertTrue(app.buttons["RtspCams.openSettings"].waitForExistence(timeout: 5))
    }

    // Home or Settings is showing again (e.g. after closing the viewer).
    private func waitForNavigation() {
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
    }

    private func goBack() {
        let back = app.navigationBars.buttons.firstMatch
        if back.waitForExistence(timeout: 5) { back.tap(); return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
    }

    // Rows near the end of Settings: scroll them into view.
    private func reveal(_ element: XCUIElement) -> Bool {
        for _ in 0..<4 where !(element.exists && element.isHittable) { app.swipeUp() }
        return element.exists
    }

    private func addCamera(_ name: String, path: String, port: UInt16 = 1, captureAudio: Bool = false,
                           from button: String = "RtspCams.addCamera") {
        app.buttons[button].tap()
        let field = app.textFields["RtspCams.cameraName"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(name)
        let address = app.textFields["RtspCams.cameraAddress"]
        address.tap()
        address.typeText("rtsp://127.0.0.1:\(port)/" + path)
        XCTAssertEqual(address.value as? String, "rtsp://127.0.0.1:\(port)/" + path)
        let audio = app.switches["RtspCams.captureAudio"]
        XCTAssertTrue(audio.exists)
        XCTAssertEqual(audio.value as? String, "0") // off by default
        if captureAudio {
            // The switch may be below the keyboard; tap the actual trailing
            // switch rather than the center of the Form row.
            dismissKeyboard()
            for _ in 0..<2 where !audio.isHittable { form.swipeUp() }
            audio.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.50)).tap()
            if audio.value as? String != "1" { audio.switches.firstMatch.tap() }
            XCTAssertEqual(audio.value as? String, "1")
        }
        let save = app.buttons["Save"]
        save.tap()
        // The list button also exists beneath the editor: wait for the editor to close.
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: save)], timeout: 5), .completed)
        XCTAssertTrue(app.buttons[button].waitForExistence(timeout: 5))
    }

    func testNamedCameraLifecycle() {
        showCameras()
        XCTAssertTrue(app.buttons["RtspCams.addFirstCamera"].waitForExistence(timeout: 5))
        // Without a camera, the bundled sample video plays (used by App Review).
        app.buttons["RtspCams.trySample"].tap()
        let sample = app.staticTexts["RtspCams.playback"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", " × "), object: sample)], timeout: 20), .completed, "Sample video plays")
        app.buttons["RtspCams.closeViewer"].tap()
        XCTAssertTrue(app.buttons["RtspCams.addFirstCamera"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["RtspCams.responsibleUse"].exists || app.otherElements["RtspCams.responsibleUse"].exists, "Responsible Use note on the home screen")
        openSettings()
        // About › Acknowledgements: the bundled third-party notices and LGPL text one level down.
        let acknowledgements = app.buttons["RtspCams.acknowledgements"]
        XCTAssertTrue(reveal(acknowledgements))
        XCTAssertTrue(app.descendants(matching: .any)["RtspCams.privacyPolicy"].exists && app.descendants(matching: .any)["RtspCams.support"].exists, "About links to the privacy policy and support pages")
        acknowledgements.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "open-source libraries it contains")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["RtspCams.notices"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Third-Party Software Notices")).firstMatch.waitForExistence(timeout: 5))
        goBack()
        app.buttons["RtspCams.license"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "GNU LESSER GENERAL PUBLIC LICENSE")).firstMatch.waitForExistence(timeout: 5))
        goBack()
        goBack()
        XCTAssertFalse(app.buttons["Test Grid"].exists, "No developer rows in Settings")
        for _ in 0..<3 { app.swipeDown() }
        addCamera("Front", path: "front")
        for _ in 0..<3 { app.swipeDown() }
        addCamera("Back", path: "back", captureAudio: true)
        showCameras()
        XCTAssertTrue(app.buttons["RtspCams.open.Front"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["RtspCams.open.Back"].exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["RtspCams.open.Front"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["RtspCams.open.Back"].exists)
        openSettings()
        app.buttons["RtspCams.edit.Front"].tap()
        let name = app.textFields["RtspCams.cameraName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["RtspCams.captureAudio"].value as? String, "0")
        app.buttons["Cancel"].tap()
        app.buttons["RtspCams.edit.Back"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["RtspCams.captureAudio"].value as? String, "1")
        app.buttons["Cancel"].tap()
        app.buttons["RtspCams.edit.Front"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "Entry")
        tapSave()
        XCTAssertTrue(app.buttons["RtspCams.addCamera"].waitForExistence(timeout: 5))
        showCameras()
        XCTAssertTrue(app.buttons["RtspCams.open.Entry"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["RtspCams.open.Front"].exists)
        app.buttons["RtspCams.open.Entry"].tap()
        XCTAssertTrue(app.buttons["RtspCams.closeViewer"].waitForExistence(timeout: 5))
        app.buttons["RtspCams.closeViewer"].tap()
        waitForNavigation()
        openSettings()
        app.buttons["RtspCams.edit.Entry"].tap()
        let delete = app.buttons["Delete Camera"]
        for _ in 0..<3 where !delete.exists || !delete.isHittable { form.swipeUp() }
        delete.tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["RtspCams.addCamera"].waitForExistence(timeout: 5))
        showCameras()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["RtspCams.open.Back"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["RtspCams.open.Entry"].exists)
        openSettings()
        app.buttons["RtspCams.edit.Back"].tap()
        for _ in 0..<3 where !delete.exists || !delete.isHittable { form.swipeUp() }
        delete.tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["RtspCams.addCamera"].waitForExistence(timeout: 5))
        showCameras()
        XCTAssertTrue(app.buttons["RtspCams.addFirstCamera"].waitForExistence(timeout: 5))
    }

    func testCaptureToPhotos() {
        app.terminate()
        app.resetAuthorizationStatus(for: .photos)
        app.launch()
        openDiagnostic("Test Video")
        let playback = app.staticTexts["RtspCams.playback"]
        let ready = NSPredicate(format: "label CONTAINS %@", "3840 × 1080")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: playback)], timeout: 25), .completed)
        let speaker = app.buttons["RtspCams.liveAudio"]
        XCTAssertEqual(speaker.label, "Play Live Audio")
        speaker.tap()
        XCTAssertEqual(speaker.label, "Mute Live Audio")
        speaker.tap()
        XCTAssertEqual(speaker.label, "Play Live Audio")
        let photo = app.buttons["RtspCams.photo"]
        XCTAssertTrue(photo.isEnabled)
        photo.tap()
        // Add-only Photos permission for the simulator test fixture.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons.matching(NSPredicate(format: "(label BEGINSWITH[c] 'Allow' OR label BEGINSWITH[c] 'Add') AND NOT (label CONTAINS[c] 'Don’t')")).firstMatch
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        let capture = app.staticTexts["RtspCams.captureStatus"]
        let savedPhoto = NSPredicate(format: "label == %@", "Photo saved to Photos")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: savedPhoto, object: capture)], timeout: 20), .completed)
        // Reopen the test video for a fresh recording session.
        app.buttons["RtspCams.closeViewer"].tap()
        waitForNavigation()
        openDiagnostic("Test Video")
        let record = app.buttons["RtspCams.record"]
        let enabled = NSPredicate(format: "enabled == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: record)], timeout: 25), .completed)
        record.tap()
        XCTAssertTrue(capture.waitForExistence(timeout: 5), "Recording provided no feedback")
        let recording = NSPredicate(format: "label BEGINSWITH %@", "Recording 0:")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: recording, object: capture)], timeout: 8), .completed, "Recording start: \(capture.exists ? capture.label : "no capture status")")
        app.buttons["Fit"].tap()
        point(0.5, 0.45).doubleTap()
        // Save enough frames while changing the viewport.
        sleep(2)
        if record.label == "Stop Recording" { record.tap() }
        let savedVideo = NSPredicate(format: "label == %@", "Video saved to Photos")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: savedVideo, object: capture)], timeout: 25), .completed, "Recording export: \(capture.exists ? capture.label : "no capture status")")
        XCTAssertTrue(playback.exists)
    }

    private func grantPhotoAddPermissionIfPrompted() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons.matching(NSPredicate(format: "(label BEGINSWITH[c] 'Allow' OR label BEGINSWITH[c] 'Add') AND NOT (label CONTAINS[c] 'Don’t')")).firstMatch
        if allow.waitForExistence(timeout: 2) { allow.tap() }
    }

    func testSilentRecordingWithLiveAudio() {
        app.terminate()
        app.launchEnvironment["RTSPCAMS_TEST_SILENT_RECORDING"] = "1"
        app.launch()
        openDiagnostic("Test Video")
        let record = app.buttons["RtspCams.record"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: record)], timeout: 25), .completed)
        let speaker = app.buttons["RtspCams.liveAudio"]
        XCTAssertEqual(speaker.label, "Play Live Audio")
        speaker.tap()
        XCTAssertEqual(speaker.label, "Mute Live Audio")
        record.tap()
        grantPhotoAddPermissionIfPrompted()
        let status = app.staticTexts["RtspCams.captureStatus"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "Recording 0:"), object: status)], timeout: 10), .completed)
        XCTAssertFalse(speaker.isEnabled)
        sleep(5)
        record.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Video saved to Photos"), object: status)], timeout: 35), .completed, status.label)
        XCTAssertEqual(speaker.label, "Mute Live Audio")
        XCTAssertTrue(speaker.isEnabled)
    }

    func testBackgroundRecordingAndRetry() {
        app.terminate()
        app.launchEnvironment["RTSPCAMS_FAIL_FIRST_IMPORT"] = "1"
        app.launch()
        openDiagnostic("Test Video")
        let record = app.buttons["RtspCams.record"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: record)], timeout: 25), .completed)
        record.tap()
        grantPhotoAddPermissionIfPrompted()
        let capture = app.staticTexts["RtspCams.captureStatus"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "Recording 0:"), object: capture)], timeout: 10), .completed)
        sleep(3)
        // Background by switching to Settings (Home + activate can leave the iPhone Duo in the app switcher).
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        sleep(3)
        app.activate()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Retry in Settings"), object: capture)], timeout: 20), .completed)
        app.buttons["RtspCams.closeViewer"].tap()
        openSettings()
        let retry = app.buttons["Retry saving to Photos (1)"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        // Settings may still be scrolled down. On a device the
        // off-screen row can report as hittable and the tap lands near the
        // status bar (scroll to top) instead: scroll up first.
        app.swipeDown(); app.swipeDown()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: retry)], timeout: 5), .completed)
        retry.tap()
        let alert = app.alerts["Photos"]
        XCTAssertTrue(alert.waitForExistence(timeout: 25))
        XCTAssertTrue(alert.staticTexts["Saved 1 to Photos. 0 pending."].exists)
        alert.buttons["OK"].tap()
        XCTAssertFalse(retry.exists)
    }

    func test8KRecordingAndSafeRecovery() {
        openDiagnostic("8K Test Video")
        let stream = app.staticTexts["RtspCams.playback"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "7680 × 2160"), object: stream)], timeout: 40), .completed)
        let record = app.buttons["RtspCams.record"]
        XCTAssertTrue(record.isEnabled)
        record.tap()
        grantPhotoAddPermissionIfPrompted()
        let status = app.staticTexts["RtspCams.captureStatus"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "Recording 0:"), object: status)], timeout: 15), .completed)
        sleep(3) // start and stop each wait up to one keyframe interval; the clip is 24 s
        record.tap()
        let done = NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS %@", "video saved to Photos", "Retry in Settings")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: done, object: status)], timeout: 150), .completed)
        // Frames above the GPU texture limit use the large-frame view; native snapshots still work.
        let photo = app.buttons["RtspCams.photo"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: photo)], timeout: 20), .completed)
        let recordingResult = status.label
        photo.tap()
        let photoDone = NSPredicate(format: "label == %@ OR label CONTAINS %@", "Photo saved to Photos", "Retry in Settings")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: photoDone, object: status)], timeout: 40), .completed)
        XCTAssertEqual(status.label, "Photo saved to Photos")
        if recordingResult.contains("Retry in Settings") {
            app.buttons["RtspCams.closeViewer"].tap()
            openSettings()
            XCTAssertTrue(app.buttons["Retry saving to Photos (1)"].waitForExistence(timeout: 5))
            // Native resolution only: no reduced-resolution conversion is offered;
            // the original stays recoverable.
            XCTAssertFalse(app.buttons["Save compatible 4K copy"].exists)
            XCTAssertTrue(app.buttons["Export original captures to Files"].exists)
        }
    }

    func testAuthenticationChallenge() throws {
        let server = try AuthRTSPFixture()
        defer { server.stop() }
        openSettings()
        addCamera("Auth test", path: "auth", port: server.port)
        showCameras()
        let camera = app.buttons["RtspCams.open.Auth test"]
        XCTAssertTrue(camera.waitForExistence(timeout: 10))
        camera.tap()
        let alert = app.alerts["Camera Authentication"]
        XCTAssertTrue(alert.waitForExistence(timeout: 20))
        let user = alert.textFields.firstMatch
        user.tap()
        user.typeText("fixture-user")
        let password = alert.secureTextFields.firstMatch
        password.tap()
        password.typeText("fixture-password")
        alert.buttons["Connect"].tap()
        XCTAssertTrue(server.authenticated.wait(timeout: .now() + 15) == .success, "RTSP server never received the supplied test credentials")
        // Relaunch to end the session-only login and avoid racing dismissals.
        app.terminate()
        app.launch()
        openSettings()
        app.buttons["RtspCams.edit.Auth test"].tap()
        let savedUser = app.textFields["RtspCams.cameraUsername"]
        XCTAssertTrue(savedUser.waitForExistence(timeout: 10))
        savedUser.tap()
        savedUser.typeText("fixture-user")
        let savedPassword = app.secureTextFields["RtspCams.cameraPassword"]
        savedPassword.tap()
        savedPassword.typeText("fixture-password")
        tapSave()
        XCTAssertTrue(app.buttons["RtspCams.addCamera"].waitForExistence(timeout: 10))
        showCameras()
        app.terminate()
        app.launch()
        // Discard any extra responses from the first connection.
        while server.authenticated.wait(timeout: .now()) == .success {}
        XCTAssertTrue(camera.waitForExistence(timeout: 10))
        camera.tap()
        XCTAssertTrue(server.authenticated.wait(timeout: .now() + 15) == .success, "Saved Keychain credentials were not supplied after relaunch")
        XCTAssertFalse(alert.exists)
    }

    // Pasted credentials move to the masked fields; special-character passwords
    // and a token-bearing path reach the camera intact after relaunch; RTSPS
    // offers the certificate option.
    func testCredentialPrivacy() throws {
        let secret = "p@ss:w#rd%1/?"
        let stream = "synthToken9f3a?x=1"
        let server = try AuthRTSPFixture(password: secret, path: stream)
        defer { server.stop() }
        openSettings()
        app.buttons["RtspCams.addCamera"].tap()
        let name = app.textFields["RtspCams.cameraName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Saved")
        let address = app.textFields["RtspCams.cameraAddress"]
        address.tap()
        address.typeText("rtsp://fixture-user@127.0.0.1:\(server.port)/" + stream)
        XCTAssertEqual(address.value as? String, "rtsp://127.0.0.1:\(server.port)/" + stream)
        XCTAssertEqual(app.textFields["RtspCams.cameraUsername"].value as? String, "fixture-user")
        let password = app.secureTextFields["RtspCams.cameraPassword"]
        password.tap()
        password.typeText(secret)
        tapSave()
        XCTAssertTrue(app.buttons["RtspCams.edit.Saved"].waitForExistence(timeout: 10))

        app.buttons["RtspCams.addCamera"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("TLS")
        address.tap()
        address.typeText("rtsps://127.0.0.1:1/x")
        // RTSPS offers the self-signed certificate option (off by default).
        dismissKeyboard()
        let untrusted = app.switches["RtspCams.allowUntrusted"]
        for _ in 0..<3 where !untrusted.isHittable { form.swipeUp() }
        XCTAssertTrue(untrusted.exists, "RTSPS shows the certificate option")
        XCTAssertEqual(untrusted.value as? String, "0")
        // The iPhone Duo hides the sheet's Cancel/Save while the form is scrolled down.
        for _ in 0..<3 where !app.buttons["Cancel"].exists { form.swipeDown() }
        app.buttons["Cancel"].tap()

        // Settings shows the saved address and username; the password is masked until revealed.
        app.buttons["RtspCams.edit.Saved"].tap()
        let user = app.textFields["RtspCams.cameraUsername"]
        XCTAssertTrue(user.waitForExistence(timeout: 5))
        XCTAssertEqual(user.value as? String, "fixture-user")
        XCTAssertEqual(address.value as? String, "rtsp://127.0.0.1:\(server.port)/" + stream)
        XCTAssertTrue(password.exists)
        XCTAssertNotEqual(password.value as? String, secret)
        XCTAssertFalse(app.switches["Remove saved credentials"].exists)
        app.buttons["RtspCams.showPassword"].tap()
        XCTAssertEqual(app.textFields["RtspCams.cameraPassword"].value as? String, secret)
        app.buttons["RtspCams.showPassword"].tap()
        XCTAssertTrue(app.secureTextFields["RtspCams.cameraPassword"].exists)
        app.buttons["Cancel"].tap()

        // After relaunch, the saved path, query and credentials reach the camera.
        app.terminate()
        app.launch()
        while server.authenticated.wait(timeout: .now()) == .success {}
        let camera = app.buttons["RtspCams.open.Saved"]
        XCTAssertTrue(camera.waitForExistence(timeout: 10))
        camera.tap()
        XCTAssertTrue(server.authenticated.wait(timeout: .now() + 20) == .success, "Saved path, query or credentials did not reach the camera")
        XCTAssertFalse(app.alerts["Camera Authentication"].exists)
    }

    func testConnectionRetryAndCancel() {
        openSettings()
        addCamera("Offline", path: "test")
        showCameras()
        app.buttons["RtspCams.open.Offline"].tap()
        let status = app.staticTexts["RtspCams.playback"]
        // The retry delay counts down each second (3s, 2s, 1s) before the next attempt.
        let countdown = NSPredicate(format: "label BEGINSWITH %@", "Retry 1 in ")
        // The first retry waits 3 s, so this must be the first countdown, not a later one.
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: countdown, object: status)], timeout: 20), .completed, "Retry countdown")
        let retry = NSPredicate(format: "value CONTAINS %@", "Session 2,")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: retry, object: status)], timeout: 25), .completed, "Unreachable loopback retries")
        app.buttons["RtspCams.closeViewer"].tap()
        waitForNavigation()
        XCTAssertFalse(status.exists)
    }

}

// Minimal local RTSP challenge endpoint; never contacts a real camera.
// It verifies the actual Authorization header, then ends the session.
private final class AuthRTSPFixture {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "RTSPAuthFixture")
    let authenticated = DispatchSemaphore(value: 0)
    private var connections: [NWConnection] = []
    private(set) var port: UInt16 = 0

    private let password: String
    private let path: String?

    // path: when set, only requests for this stream path count as authenticated.
    init(password: String = "fixture-password", path: String? = nil) throws {
        self.password = password
        self.path = path
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            self.connections.append(conn)
            conn.start(queue: self.queue)
            self.receive(conn, Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else {
            listener.cancel(); throw NSError(domain: "AuthRTSPFixture", code: 1)
        }
        self.port = port
    }
    func stop() { listener.cancel(); queue.async { [self] in connections.forEach { $0.cancel() }; connections.removeAll() } }
    private func receive(_ connection: NWConnection, _ accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, ended, error in
            guard let self, error == nil, !ended, let data else { return }
            var all = accumulated; all.append(data)
            guard let message = String(data: all, encoding: .utf8), message.contains("\r\n\r\n") else {
                self.receive(connection, all); return
            }
            let lines = message.components(separatedBy: "\r\n")
            let cseq = lines.first { $0.lowercased().hasPrefix("cseq:") }?.dropFirst(5).trimmingCharacters(in: .whitespaces) ?? "1"
            let expected = Data("fixture-user:\(self.password)".utf8).base64EncodedString()
            let pathMatches = self.path.map { lines.first?.contains("/" + $0 + " ") ?? false } ?? true
            let valid = pathMatches && lines.contains { $0 == "Authorization: Basic " + expected || $0.lowercased().hasPrefix("authorization: basic ") && $0.hasSuffix(expected) }
            let reply: String
            if valid {
                self.authenticated.signal()
                reply = "RTSP/1.0 404 Not Found\r\nCSeq: \(cseq)\r\n\r\n"
            } else if message.hasPrefix("OPTIONS ") {
                reply = "RTSP/1.0 200 OK\r\nCSeq: \(cseq)\r\nPublic: OPTIONS, DESCRIBE, SETUP, PLAY\r\n\r\n"
            } else {
                reply = "RTSP/1.0 401 Unauthorized\r\nCSeq: \(cseq)\r\nWWW-Authenticate: Basic realm=\"Fixture\"\r\n\r\n"
            }
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { [weak self] _ in
                self?.receive(connection, Data())
            })
        }
    }
}
