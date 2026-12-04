import XCTest

final class ReminderFlowTests: XCTestCase {
    func testCompletionNotificationSwitchPersistsAcrossLaunches() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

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
        automations.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.tap()
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
    }

    func testWallpaperEditorIsHomeAndPersistsAppearance() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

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
        let library = shortcuts.buttons["Library"]
        if library.exists, library.isHittable { library.tap() }
        let allShortcuts = shortcuts.buttons["All Shortcuts"]
        if allShortcuts.exists, allShortcuts.isHittable { allShortcuts.tap() }

        let wallpaper = shortcuts.otherElements["Reminder Wallpaper"].firstMatch
        if !wallpaper.exists {
            let appHeading = shortcuts.staticTexts["Luna Reminders"].firstMatch
            for _ in 0..<8 where !appHeading.isHittable { shortcuts.swipeUp() }
            XCTAssertTrue(appHeading.isHittable)
            appHeading.tap()
        }
        XCTAssertTrue(wallpaper.waitForExistence(timeout: 5))
        let text = shortcuts.otherElements["Text Wallpaper"].firstMatch
        XCTAssertTrue(text.exists)
        XCTAssertTrue(shortcuts.otherElements["Image Wallpaper"].firstMatch.exists)
        XCTAssertFalse(shortcuts.otherElements["Create Reminder"].firstMatch.exists)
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
