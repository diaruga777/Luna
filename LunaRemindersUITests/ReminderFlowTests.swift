import XCTest

final class ReminderFlowTests: XCTestCase {
    func testCreateListEditReminderAndPreviewWallpaper() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        let listName = "Weekend " + UUID().uuidString.prefix(5)
        let originalTitle = "Pick up film"
        let editedTitle = "Pick up developed film"
        app.launch()

        let lists = app.buttons["reminder-lists"]
        XCTAssertTrue(lists.waitForExistence(timeout: 10))
        lists.tap()
        app.buttons["New List"].tap()
        let name = app.textFields["list-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(String(listName))
        app.buttons["save-list"].tap()

        let heading = app.staticTexts["reminder-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, listName)

        app.buttons["new-reminder"].tap()
        let text = app.textFields["reminder-text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText(originalTitle)
        let timed = app.segmentedControls["reminder-schedule"].buttons["Date & Time"]
        for _ in 0..<4 where !timed.isHittable { app.swipeUp() }
        timed.tap()
        let earlyAlert = app.buttons["reminder-early-alert"]
        for _ in 0..<4 where !earlyAlert.isHittable { app.swipeUp() }
        earlyAlert.tap()
        app.buttons["15 minutes before"].tap()
        XCTAssertEqual(earlyAlert.value as? String, "15 minutes before")

        let repeatButton = app.buttons["reminder-repeat"]
        repeatButton.tap()
        app.buttons["Custom Repeat…"].tap()
        let done = app.buttons["save-reminder-repeat"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        app.switches["repeat-weekday-3"].tap()
        app.switches["repeat-weekday-5"].tap()
        let afterCount = app.segmentedControls["reminder-repeat-limit"].buttons["After Count"]
        for _ in 0..<4 where !afterCount.isHittable { app.swipeUp() }
        afterCount.tap()
        let count = app.textFields["reminder-repeat-count"]
        count.tap()
        count.typeText("1")
        done.tap()
        XCTAssertEqual(repeatButton.label, "Repeat: Custom")
        app.buttons["save-reminder"].tap()

        let row = app.staticTexts[originalTitle]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertEqual(earlyAlert.value as? String, "15 minutes before")
        XCTAssertEqual(repeatButton.label, "Repeat: Custom")
        text.tap()
        text.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: originalTitle.count) + editedTitle)
        app.buttons["save-reminder"].tap()
        XCTAssertTrue(app.staticTexts[editedTitle].waitForExistence(timeout: 5))

        let options = app.buttons["reminder-options"]
        options.tap()
        app.buttons["Make Wallpaper"].tap()
        let preview = app.images["Reminder wallpaper preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        app.buttons["wallpaper-list"].tap()
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", listName)).firstMatch.tap()
        let selectedList = app.buttons["wallpaper-list"]
        XCTAssertTrue(selectedList.label.hasPrefix(listName))
        let tabs = app.segmentedControls["wallpaper-tabs"]
        XCTAssertGreaterThanOrEqual(preview.frame.minY, app.navigationBars["Reminder Wallpaper"].frame.maxY)
        XCTAssertLessThanOrEqual(preview.frame.maxY, tabs.frame.minY)
        tabs.buttons["Appearance"].tap()
        let font = app.buttons["wallpaper-font"]
        let nextFont = font.label == "Rounded" ? "Monospaced" : "Rounded"
        font.tap()
        app.buttons[nextFont].tap()
        XCTAssertEqual(font.label, nextFont)
        tabs.buttons["Background"].tap()
        let background = app.buttons["wallpaper-background"]
        let nextBackground = background.label == "Solid" ? "Gradient" : "Solid"
        background.tap()
        app.buttons[nextBackground].tap()
        XCTAssertTrue(app.buttons[nextBackground == "Solid" ? "Background Color" : "Start Color"].exists)
        tabs.buttons["Reminders"].tap()
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Reminder wallpaper preview"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.navigationBars["Reminder Wallpaper"].buttons["Done"].tap()
        options.tap()
        app.buttons["Make Wallpaper"].tap()
        XCTAssertTrue(selectedList.waitForExistence(timeout: 6))
        XCTAssertTrue(selectedList.label.hasPrefix(listName))
        app.buttons["wallpaper-list"].tap()
        app.buttons["Default List"].tap()
        app.navigationBars["Reminder Wallpaper"].buttons["Done"].tap()

        let marker = app.buttons.matching(identifier: "complete-reminder").firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
        marker.tap()
        XCTAssertTrue(app.staticTexts["All caught up"].waitForExistence(timeout: 5))

        options.tap()
        app.buttons["Delete List"].tap()
        app.alerts.buttons["Delete"].tap()
        let allReminders = NSPredicate(format: "label == %@", "All Reminders")
        expectation(for: allReminders, evaluatedWith: heading)
        waitForExpectations(timeout: 5)
        #else
        throw XCTSkip("Run the UI flow on an isolated simulator.")
        #endif
    }

    func testDropPinForReminderAndReopenAlert() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        let title = "Luna map QA " + UUID().uuidString.prefix(5)
        let addReminder = app.buttons["new-reminder"]
        XCTAssertTrue(addReminder.waitForExistence(timeout: 8))
        addReminder.tap()
        let text = app.textFields["reminder-text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText(String(title))

        let alarm = app.switches["reminder-location"]
        for _ in 0..<4 where !alarm.isHittable { app.swipeUp() }
        XCTAssertTrue(alarm.isHittable)
        alarm.tap()
        let place = app.buttons["reminder-place"]
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        place.tap()
        let useLocation = app.buttons["use-reminder-location"]
        let dropPin = app.buttons["drop-reminder-pin"]
        XCTAssertTrue(dropPin.waitForExistence(timeout: 5))
        XCTAssertFalse(useLocation.isEnabled)
        dropPin.tap()
        XCTAssertTrue(useLocation.isEnabled)
        useLocation.tap()

        app.buttons["save-reminder"].tap()
        let row = app.staticTexts[String(title)]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        for _ in 0..<4 where !place.isHittable { app.swipeUp() }
        XCTAssertEqual(alarm.value as? String, "1")
        XCTAssertEqual(place.label, "Dropped Pin")
        place.tap()
        XCTAssertTrue(dropPin.waitForExistence(timeout: 5))
        XCTAssertTrue(useLocation.isEnabled)

        app.navigationBars["Location"].buttons["Edit Reminder"].tap()
        app.navigationBars["Edit Reminder"].buttons["Cancel"].tap()
        row.swipeLeft()
        app.buttons["Delete"].tap()
        #else
        throw XCTSkip("Run the location picker flow on an isolated simulator.")
        #endif
    }

    func testAppShortcutsCreatesReminderAndRunsWallpaper() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let reminders = XCUIApplication()
        reminders.launch()
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        let library = shortcuts.buttons["Library"]
        if library.exists, library.isHittable { library.tap() }
        let allShortcuts = shortcuts.buttons["All Shortcuts"]
        if allShortcuts.exists, allShortcuts.isHittable { allShortcuts.tap() }

        let create = shortcuts.otherElements["Create Reminder"].firstMatch
        let wallpaper = shortcuts.otherElements["Reminder Wallpaper"].firstMatch
        if !create.exists {
            let appHeading = shortcuts.staticTexts["Luna Reminders"].firstMatch
            for _ in 0..<8 where !appHeading.isHittable {
                shortcuts.swipeUp()
            }
            XCTAssertTrue(appHeading.isHittable)
            appHeading.tap()
        }
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertTrue(wallpaper.exists)
        if shortcuts.alerts.buttons["OK"].exists { shortcuts.alerts.buttons["OK"].tap() }
        wallpaper.tap()
        XCTAssertFalse(shortcuts.alerts.firstMatch.exists)
        create.tap()
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.ShortcutsUI")
        let input = prompt.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        let title = "Luna shortcut QA " + UUID().uuidString.prefix(5)
        input.tap()
        input.typeText(String(title))
        // The software keyboard also exposes a button with the identifier "Done".
        let done = prompt.buttons.matching(NSPredicate(format: "label == %@", "Done")).firstMatch
        XCTAssertTrue(done.exists)
        done.tap()
        XCTAssertTrue(input.waitForNonExistence(timeout: 5))

        reminders.activate()
        let saved = reminders.staticTexts[String(title)]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.swipeLeft()
        reminders.buttons["Delete"].tap()
        #else
        throw XCTSkip("Run the Shortcuts flow on an isolated simulator.")
        #endif
    }
}
