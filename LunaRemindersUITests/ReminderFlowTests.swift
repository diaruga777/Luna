import XCTest

final class ReminderFlowTests: XCTestCase {
    func testListSectionsAndBatchCompletion() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let listName = "Weekend " + UUID().uuidString.prefix(5)
        let task = "Pick up film"
        app.launch()

        let all = app.buttons["reminder-view-tray"]
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        all.tap()
        let lists = app.buttons["reminder-lists"]
        XCTAssertTrue(lists.waitForExistence(timeout: 10))
        lists.tap()
        app.buttons["New List"].tap()
        let name = app.textFields["list-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(listName)
        app.buttons["save-list"].tap()

        let heading = app.staticTexts["reminder-heading"]
        XCTAssertTrue(heading.wait(for: \.label, toEqual: listName, timeout: 5))
        app.buttons["reminder-options"].tap()
        app.buttons["Sections"].tap()
        app.buttons["New Section"].tap()
        let sectionAlert = app.alerts["New Section"]
        sectionAlert.textFields.firstMatch.typeText("Errands")
        sectionAlert.buttons["Save"].tap()
        app.buttons["new-reminder"].tap()
        app.buttons["inline-reminder-details"].tap()
        let text = app.textFields["reminder-text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText(task)
        let date = app.switches["reminder-date"]
        let time = app.switches["reminder-time"]
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        for _ in 0..<3 where !time.isHittable { app.swipeUp() }
        time.tap()
        XCTAssertEqual(date.value as? String, "1")
        date.tap()
        XCTAssertEqual(time.value as? String, "0")
        let section = app.buttons["reminder-section"]
        for _ in 0..<4 where !section.isHittable { app.swipeUp() }
        section.tap()
        app.buttons["Errands"].tap()
        app.buttons["save-reminder"].tap()

        let row = app.staticTexts[task]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Errands"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Luna reminder workspace"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        row.tap()
        let quickTitle = app.textFields["inline-reminder-title"]
        XCTAssertTrue(quickTitle.waitForExistence(timeout: 5))
        quickTitle.typeText(" and prints")
        app.buttons["inline-reminder-save"].tap()
        XCTAssertTrue(app.staticTexts[task + " and prints"].waitForExistence(timeout: 5))
        app.buttons["new-reminder"].tap()
        XCTAssertTrue(quickTitle.waitForExistence(timeout: 5))
        quickTitle.typeText("Buy picnic supplies")
        app.buttons["inline-reminder-save"].tap()

        app.buttons["new-reminder"].tap()
        XCTAssertTrue(quickTitle.waitForExistence(timeout: 5))
        quickTitle.typeText("Water plants")
        app.buttons["inline-reminder-save"].tap()
        let complete = app.buttons["Mark Complete, Water plants"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        complete.tap()
        XCTAssertTrue(app.staticTexts["Water plants"].waitForNonExistence(timeout: 5))

        app.buttons["reminder-options"].tap()
        app.buttons["Select Reminders"].tap()
        app.staticTexts[task + " and prints"].tap()
        app.staticTexts["Buy picnic supplies"].tap()
        app.buttons["reminder-batch-actions"].tap()
        app.buttons["Complete"].tap()
        XCTAssertTrue(app.staticTexts["All caught up"].waitForExistence(timeout: 5))

        app.buttons["reminder-options"].tap()
        app.buttons["Delete List"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(heading.wait(for: \.label, toEqual: "All Reminders", timeout: 5))
    }

    func testCompletionNotificationSwitchPersistsAcrossLaunches() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Wallpaper"].tap()

        let automations = app.buttons["Automations"]
        XCTAssertTrue(automations.waitForExistence(timeout: 10))
        automations.tap()
        let toggle = app.switches["automation.completion-notifications"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if toggle.value as? String == "1" { toggle.tap() }
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.tap()
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")

        app.terminate()
        app.launch()
        app.tabBars.buttons["Wallpaper"].tap()
        automations.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.tap()
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
    }

    func testWallpaperEditorPersistsAppearance() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Wallpaper"].tap()

        let preview = app.images["Reminder wallpaper preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        let tabs = app.segmentedControls["wallpaper-tabs"]
        XCTAssertGreaterThanOrEqual(preview.frame.minY, app.navigationBars["Reminder Wallpaper"].frame.maxY)
        XCTAssertLessThanOrEqual(preview.frame.maxY, tabs.frame.minY)
        XCTAssertFalse(app.buttons["new-reminder"].exists)
        XCTAssertFalse(app.buttons["complete-reminder"].exists)
        XCTAssertTrue(app.buttons["wallpaper-list"].exists)
        XCTAssertTrue(app.buttons["wallpaper-order"].exists)

        tabs.buttons["Appearance"].tap()
        let bullet = app.buttons["wallpaper-bullet"]
        for _ in 0..<4 where !bullet.isHittable { app.swipeUp() }
        let nextBullet = bullet.label == "Diamond" ? "Dot" : "Diamond"
        bullet.tap()
        app.buttons[nextBullet].tap()
        XCTAssertEqual(bullet.label, nextBullet)

        tabs.buttons["Background"].tap()
        let background = app.buttons["wallpaper-background"]
        let nextBackground = background.label == "Solid" ? "Gradient" : "Solid"
        background.tap()
        app.buttons[nextBackground].tap()
        XCTAssertTrue(app.buttons[nextBackground == "Solid" ? "Background Color" : "Start Color"].exists)

        app.terminate()
        app.launch()
        app.tabBars.buttons["Wallpaper"].tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        tabs.buttons["Appearance"].tap()
        XCTAssertEqual(bullet.label, nextBullet)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Wallpaper editor"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testShortcutsPublishesWallpaperActionsAndRunsText() throws {
        continueAfterFailure = false
        let reminders = XCUIApplication()
        reminders.launch()
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        let intro = shortcuts.buttons["Continue"]
        if intro.exists, intro.isHittable { intro.tap() }
        let library = shortcuts.buttons["Library"]
        if library.exists, library.isHittable { library.tap() }
        let allShortcuts = shortcuts.buttons["All Shortcuts"]
        if #unavailable(iOS 27), allShortcuts.exists, allShortcuts.isHittable { allShortcuts.tap() }

        let wallpaper = shortcuts.otherElements["Reminder Wallpaper"].firstMatch
        if !wallpaper.exists {
            let appHeading = shortcuts.staticTexts["Luna Reminders"].firstMatch
            for _ in 0..<8 where !appHeading.isHittable { shortcuts.swipeUp() }
            XCTAssertTrue(appHeading.isHittable)
            appHeading.tap()
        }
        XCTAssertTrue(wallpaper.waitForExistence(timeout: 5))
        let image = shortcuts.otherElements["Image Wallpaper"].firstMatch
        for _ in 0..<3 where !image.exists { shortcuts.swipeUp() }
        XCTAssertTrue(image.exists)
        let text = shortcuts.otherElements["Text Wallpaper"].firstMatch
        for _ in 0..<3 where !text.isHittable { shortcuts.swipeDown() }
        XCTAssertTrue(text.isHittable)
        XCTAssertTrue(shortcuts.otherElements["Create Reminder"].firstMatch.exists)
        if shortcuts.alerts.buttons["OK"].exists { shortcuts.alerts.buttons["OK"].tap() }

        text.tap()
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.ShortcutsUI")
        let input = prompt.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 12))
        input.tap()
        input.typeText("Luna test note")
        let done = prompt.buttons.matching(NSPredicate(format: "label == %@", "Done")).firstMatch
        XCTAssertTrue(done.exists)
        done.tap()
        XCTAssertTrue(input.waitForNonExistence(timeout: 6))
        XCTAssertFalse(shortcuts.alerts.firstMatch.exists)
    }
}
