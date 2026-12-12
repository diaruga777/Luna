import XCTest

final class CalendarStyleFlowTests: XCTestCase {
    func testEventSurvivesSwitchingStyles() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-calendar.colorfulMode", "Month"]
        app.launchWallpaper("calendar")
        let tab = app.tabBars.buttons["home-calendar"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()

        func choose(_ name: String, from settings: String) {
            let button = app.buttons[settings]
            XCTAssertTrue(button.waitForExistence(timeout: 6))
            button.tap()
            app.buttons["Calendar Style"].tap()
            app.buttons[name].tap()
        }

        if !app.buttons["Menu"].waitForExistence(timeout: 3) {
            choose("Colorful", from: "Calendars")
        }
        let add = app.buttons["Add"]
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        add.tap()
        app.buttons["Event"].tap()
        let field = app.textFields["Add title"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let title = "Calendar QA " + UUID().uuidString.prefix(8)
        field.tap()
        field.typeText(title)
        app.navigationBars.buttons["Save"].tap()

        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 6))
        choose("System", from: "Calendar Settings")
        let today = app.buttons["calendar-today-cell"]
        XCTAssertTrue(today.waitForExistence(timeout: 6))
        XCTAssertTrue((today.value as? String)?.contains(title) == true)
        app.buttons["Search"].tap()
        app.searchFields.firstMatch.typeText(title)
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5))
        app.buttons["Close Search"].tap()

        choose("Colorful", from: "Calendars")
        XCTAssertTrue(card.waitForExistence(timeout: 6))
        card.tap()
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5))
        app.buttons["More"].tap()
        app.buttons["Delete"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 6))
        choose("System", from: "Calendar Settings")
        XCTAssertTrue(today.waitForExistence(timeout: 6))
        XCTAssertFalse((today.value as? String)?.contains(title) == true)
        #else
        throw XCTSkip("This flow writes to the isolated simulator calendar.")
        #endif
    }
}
