import XCTest

final class SystemCalendarFlowTests: XCTestCase {
    func testMonthDensityAndTimelineGestures() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-calendar.style", "System", "-calendar.density", "2", "-calendar.dayStyle", "0"]
        app.launchWallpaper("calendar")
        let tab = app.tabBars.buttons["home-calendar"]
        XCTAssertTrue(tab.waitForExistence(timeout: 12))
        tab.tap()
        let today = app.buttons["calendar-today-cell"]
        XCTAssertTrue(today.waitForExistence(timeout: 8))
        let mode = app.buttons["calendar-view"]
        let detailed = today.frame.height
        mode.tap()
        app.buttons["Compact"].tap()
        let compact = today.frame.height
        XCTAssertLessThan(compact, detailed)
        mode.tap()
        app.buttons["Stacked"].tap()
        XCTAssertGreaterThan(today.frame.height, compact)
        XCTAssertLessThan(today.frame.height, detailed)
        mode.tap()
        app.buttons["List"].tap()
        XCTAssertTrue(app.staticTexts[Date.now.formatted(.dateTime.weekday(.wide)) + " – " +
                                      Date.now.formatted(.dateTime.month(.abbreviated).day())].waitForExistence(timeout: 5))
        mode.tap()
        app.buttons["Details"].tap()
        app.tables.firstMatch.pinch(withScale: 1.45, velocity: 1.2)
        XCTAssertGreaterThan(today.frame.height, detailed)
        app.buttons["calendar-today"].tap()
        today.tap()
        let timeline = app.scrollViews["calendar-hours"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 6))
        let before = timeline.value as? String
        timeline.pinch(withScale: 1.35, velocity: 1.2)
        XCTAssertNotEqual(before, timeline.value as? String)
        timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.46)).press(forDuration: 0.65)
        XCTAssertTrue(app.navigationBars["New Event"].waitForExistence(timeout: 8))
    }

    func testCalendarNavigationAndSheets() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-calendar.style", "System", "-calendar.density", "2", "-calendar.dayStyle", "0"]
        app.launchWallpaper("calendar")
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
        app.tabBars.buttons["home-wallpaper"].tap()
        tab.tap()
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
    }
}
