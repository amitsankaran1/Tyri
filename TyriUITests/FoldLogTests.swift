import XCTest

/// TSK-173 Duo fold log experiment: hidden on devices without a hinge, opt-in on iPhone Duo.
@MainActor
final class FoldLogTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchEnvironment["BLOCK_SEED_DEMO_STATE"] = "1"
        app.launch()
    }

    private func capture(_ name: String) {
        for (index, screen) in XCUIScreen.screens.enumerated() {
            let attachment = XCTAttachment(screenshot: screen.screenshot())
            attachment.name = "\(name)-screen-\(index)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func element(_ query: XCUIElementQuery, _ id: String) -> XCUIElement {
        let matches = query.matching(identifier: id)
        return matches.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? matches.firstMatch
    }

    func testFoldLogIsOptInAndHiddenWithoutHinge() throws {
        let settings = element(app.buttons, "Settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let version = app.staticTexts["Version"].firstMatch
        for _ in 0..<4 where !version.isHittable { app.swipeUp() }

        let toggle = element(app.switches, "fold-log-toggle")
        guard toggle.waitForExistence(timeout: 3) else {
            // No hinge reported (not an iPhone Duo): the experiment must not appear.
            XCTAssertFalse(app.buttons["fold-log-link"].exists)
            capture("fold-log-hidden-no-hinge")
            return
        }

        // Off until Amit turns it on. An earlier interrupted run may have left it on in this simulator.
        if toggle.value as? String == "1" { toggle.switches.firstMatch.tap() }
        XCTAssertEqual(toggle.value as? String, "0")
        capture("fold-log-settings-off")
        toggle.switches.firstMatch.tap()
        XCTAssertEqual(toggle.value as? String, "1")

        element(app.buttons, "fold-log-link").tap()
        XCTAssertTrue(app.navigationBars["Fold log"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Folds seen in Tyri"].waitForExistence(timeout: 5))
        capture("fold-log-review")
        // Samples sit below the summary; Form only loads rows near the viewport.
        let enabledSample = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'logEnabled'")).firstMatch
        for _ in 0..<6 where !enabledSample.exists { app.swipeUp() }
        XCTAssertTrue(enabledSample.exists, "enabling records a sample")
        capture("fold-log-samples")

        // Leave the device as found: logging off.
        let toggleAgain = element(app.switches, "fold-log-review-toggle")
        for _ in 0..<6 where !toggleAgain.isHittable { app.swipeDown() }
        XCTAssertTrue(toggleAgain.waitForExistence(timeout: 5))
        toggleAgain.switches.firstMatch.tap()
        XCTAssertEqual(toggleAgain.value as? String, "0")
    }
}
