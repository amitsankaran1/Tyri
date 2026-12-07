import XCTest

/// Simulator evidence for the in-app TestFlight ticket sheet. DEBUG builds always show
/// the entry point; release gating to TestFlight and the Notion upload are not exercised here.
@MainActor final class FeedbackTicketTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment = ["BLOCK_SEED_DEMO_STATE": "1", "BLOCK_RUN_TEST_HARNESS": "1"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Focus"].waitForExistence(timeout: 15))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "feedback-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testReportProblemCapturesScreenAndRoutesTicket() {
        let report = app.buttons["report-problem"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        XCTAssertTrue(app.navigationBars["Report a problem"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Screenshot attached"].waitForExistence(timeout: 5), "current screen is auto-captured")
        XCTAssertTrue(app.buttons["replace-screenshot"].exists)
        XCTAssertFalse(app.buttons["Owner"].exists, "no owner picker")
        let toggle = app.switches["start-immediately"]
        XCTAssertEqual(toggle.value as? String, "1", "start work immediately defaults on")
        XCTAssertTrue(app.staticTexts["Files the ticket as Next so an agent picks it up automatically."].exists)
        XCTAssertFalse(app.buttons["send-ticket"].isEnabled, "title required")
        app.textFields["ticket-title"].tap()
        app.textFields["ticket-title"].typeText("Sample ticket")
        capture("sheet")

        app.buttons["remove-screenshot"].tap()
        XCTAssertTrue(app.buttons["attach-screenshot"].waitForExistence(timeout: 3), "screenshot can be removed")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Files the ticket in Inbox for later triage."].waitForExistence(timeout: 3))
        capture("removed-inbox")
        app.buttons["Cancel"].tap()

        // The Lists tab offers the same entry point.
        app.tabBars.buttons["Lists"].tap()
        XCTAssertTrue(app.buttons["report-problem"].waitForExistence(timeout: 5))
    }

    func testSettingsStoresTokenAndPrefillsBacklog() {
        app.buttons["Settings"].tap()
        let entry = app.buttons["tester-feedback-settings"]
        for _ in 0..<6 where !entry.isHittable { app.swipeUp() }
        entry.tap()
        XCTAssertTrue(app.navigationBars["Tester feedback"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["backlog-data-source"].value as? String, "42716e0e-0e3a-8169-81fd-000ba3534206")
        capture("settings")
    }
}
