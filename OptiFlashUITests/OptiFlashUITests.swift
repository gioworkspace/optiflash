import XCTest

/// Simulator smoke tests: every screen opens, the dial and selectors respond,
/// and optical sessions stay blocked when the hardware is missing (the
/// simulator has no torch or camera). No optical results are simulated.
final class OptiFlashUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-lastDialMode", "1", "-OFScreenshotTab", "operate"]
        app.launch()
        XCTAssertTrue(element("Mode selector").waitForExistence(timeout: 20), "app did not reach the Operate screen")
    }

    private func element(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func element(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func runTestButton() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'RUN TEST'")).firstMatch
    }

    func testEveryTabOpensAndReturns() {
        for (tab, title) in [("Archive", "ARCHIVE"), ("Logs", "LOGS"), ("Settings", "SETTINGS")] {
            app.buttons[tab].tap()
            XCTAssertTrue(element(title).waitForExistence(timeout: 5), "\(title) screen did not appear")
        }
        app.buttons["Operate"].tap()
        XCTAssertTrue(element("Mode selector").waitForExistence(timeout: 5))
    }

    func testRapidTabSwitchingDoesNotCrash() {
        let tabs = ["Archive", "Logs", "Settings", "Operate"]
        for index in 0..<24 {
            app.buttons[tabs[index % tabs.count]].tap()
        }
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(element("Mode selector").waitForExistence(timeout: 5))
    }

    func testDialMovesBetweenAllThreePositions() {
        let dial = element("Mode selector")
        XCTAssertEqual(dial.value as? String, "Test")
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        XCTAssertTrue(waitForValue(dial, "Transmit"), "dial did not move to TX")
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        XCTAssertTrue(waitForValue(dial, "Receive"), "dial did not move to RX")
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(waitForValue(dial, "Test"), "dial did not return to TEST")
    }

    func testTransmitTestIsBlockedWithoutTorch() {
        element("TX TEST").tap()
        let run = runTestButton()
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        XCTAssertFalse(run.isEnabled, "RUN TEST must be disabled when the device has no torch")
        XCTAssertTrue(element(containing: "no rear torch").exists, "missing explanation for the blocked transmit")
    }

    func testReceiveTestIsBlockedWithoutCamera() {
        element("RX TEST").tap()
        let run = runTestButton()
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        XCTAssertFalse(run.isEnabled, "RUN TEST must be disabled without a camera")
    }

    func testTextTransmitShowsEstimateButStaysBlockedWithoutTorch() {
        let dial = element("Mode selector")
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        XCTAssertTrue(waitForValue(dial, "Transmit"))
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Hello by light")
        XCTAssertTrue(element(containing: "s of flashing").waitForExistence(timeout: 5), "no transfer time estimate")
        let transmit = app.buttons.matching(NSPredicate(format: "label CONTAINS 'TRANSMIT'")).firstMatch
        XCTAssertTrue(transmit.exists)
        XCTAssertFalse(transmit.isEnabled, "TRANSMIT must stay disabled without a torch")
        XCTAssertTrue(element(containing: "Torch hardware is unavailable").exists)
    }

    func testImageTransmitPanelOpens() {
        let dial = element("Mode selector")
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        XCTAssertTrue(waitForValue(dial, "Transmit"))
        element("IMAGE").tap()
        XCTAssertTrue(element(containing: "CHOOSE PHOTO").waitForExistence(timeout: 5))
    }

    func testReceiveIsBlockedWithoutCamera() {
        let dial = element("Mode selector")
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        XCTAssertTrue(waitForValue(dial, "Receive"))
        let start = app.buttons.matching(NSPredicate(format: "label CONTAINS 'START RECEIVING'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertFalse(start.isEnabled)
    }

    func testSettingsHapticToggleResponds() {
        app.buttons["Settings"].tap()
        let toggle = app.switches.firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let before = toggle.value as? String
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertNotEqual(toggle.value as? String, before)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }

    private func waitForValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
