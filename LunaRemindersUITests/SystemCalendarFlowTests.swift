import XCTest

final class SystemCalendarFlowTests: XCTestCase {
    func testCalendarNavigationAndSheets() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-calendar.style", "System", "-calendar.density", "2", "-calendar.dayStyle", "0"]
        app.launch()
        let tab = app.tabBars.buttons["home-calendar"]
        XCTAssertTrue(tab.waitForExistence(timeout: 12))
        tab.tap()
        let today = app.buttons["calendar-today-cell"]
        XCTAssertTrue(today.waitForExistence(timeout: 8))
        let back = app.buttons["calendar-back"]
        back.tap()
        let current = Date.now.formatted(.dateTime.month(.wide).year())
        let month = app.buttons[current]
        XCTAssertTrue(month.waitForExistence(timeout: 4))
        month.tap()
        XCTAssertTrue(today.waitForExistence(timeout: 4))
        today.tap()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.54))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.54))
        start.press(forDuration: 0.06, thenDragTo: end)
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: .now))
        let nextTitle = tomorrow.formatted(.dateTime.weekday(.wide)) + " – " +
            tomorrow.formatted(.dateTime.month(.abbreviated).day().year())
        XCTAssertTrue(app.staticTexts[nextTitle].waitForExistence(timeout: 5))
        app.buttons["calendar-today"].tap()
        let mode = app.buttons["calendar-view"]
        mode.tap()
        app.buttons["Multi Day"].tap()
        XCTAssertTrue(app.staticTexts[Date.now.formatted(.dateTime.weekday(.abbreviated)) + " – " +
                                      Date.now.formatted(.dateTime.month(.abbreviated).day())].waitForExistence(timeout: 4))
        mode.tap()
        app.buttons["List"].tap()
        app.buttons["Search"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.typeText("Unmatched" + UUID().uuidString.prefix(6))
        XCTAssertTrue(app.staticTexts["No Results"].waitForExistence(timeout: 4))
        app.buttons["Close Search"].tap()
        app.buttons["Calendars"].tap()
        XCTAssertTrue(app.staticTexts["Scheduled Reminders"].waitForExistence(timeout: 4))
        app.buttons["calendar-sheet-close"].tap()
        app.buttons["Inbox"].tap()
        XCTAssertTrue(app.segmentedControls.buttons["Replied"].waitForExistence(timeout: 4))
        app.segmentedControls.buttons["Replied"].tap()
        app.buttons["calendar-sheet-close"].tap()
        app.buttons["Close Calendar"].tap()
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
    }
}
