import XCTest

final class CardioSenseUITests: XCTestCase {
    private func launch(_ args: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        return app
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    func testConsentGatesTheApp() {
        let app = launch(["-consented", "NO"])
        XCTAssertTrue(app.switches["consentToggle"].waitForExistence(timeout: 180))
        XCTAssertFalse(app.buttons["consentContinue"].isEnabled)
        XCTAssertFalse(app.buttons["tab-overview"].exists)
        attach(app, "consent")
    }

    func testNavigationAcrossAllTabs() {
        let app = launch(["-consented", "YES", "-scenario", "stable"])
        for (tab, title) in [("overview", "Overview"), ("live", "Live Sensors"), ("trends", "Cardiovascular Trends"),
                             ("lab", "AI Research Lab"), ("reports", "Reports"), ("settings", "Settings")] {
            app.buttons["tab-\(tab)"].tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 180), "missing \(title)")
            XCTAssertTrue(app.staticTexts["disclaimer"].exists, "disclaimer missing on \(title)")
        }
    }

    func testSimulatedSessionCompletes() {
        let app = launch(["-consented", "YES", "-scenario", "stable", "-tab", "live"])
        let button = app.buttons["sessionButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 180))
        button.tap()
        // 60 s of data replayed at the configured speed.
        XCTAssertTrue(app.staticTexts["sessionDone"].waitForExistence(timeout: 180))
        attach(app, "session-complete")
    }

    func testMissingDataScenarioAbstains() {
        let app = launch(["-consented", "YES", "-scenario", "missing", "-tab", "overview"])
        XCTAssertTrue(app.staticTexts["No result"].waitForExistence(timeout: 180))
        attach(app, "abstention")
    }

    func testReportGeneration() {
        let app = launch(["-consented", "YES", "-scenario", "high", "-tab", "reports"])
        let generate = app.buttons["generateReport"]
        XCTAssertTrue(generate.waitForExistence(timeout: 180))
        generate.tap()
        XCTAssertTrue(app.staticTexts["Generated 3 files."].waitForExistence(timeout: 180))
        attach(app, "report")
    }
}
