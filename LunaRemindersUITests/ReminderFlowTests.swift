import XCTest

final class ReminderFlowTests: XCTestCase {
    func testReminderAndListDragOrder() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchWallpaper("reminders")
        let suffix = UUID().uuidString.prefix(5)
        let first = "First " + suffix
        let second = "Second " + suffix
        func createList(_ title: String) {
            app.buttons["More"].tap()
            app.buttons["New List"].tap()
            let name = app.textFields["list-name"]
            name.tap()
            name.typeText(title)
            app.buttons["save-list"].tap()
            XCTAssertTrue(app.staticTexts["reminder-heading"].wait(for: \.label, toEqual: title, timeout: 5))
        }
        func back() { app.navigationBars.firstMatch.buttons.firstMatch.tap() }
        func swap(_ a: XCUIElement, _ b: XCUIElement) -> Bool {
            XCTAssertTrue(a.waitForExistence(timeout: 5))
            XCTAssertTrue(b.waitForExistence(timeout: 5))
            let (top, bottom) = a.frame.midY < b.frame.midY ? (a, b) : (b, a)
            let start = bottom.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = top.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            start.press(forDuration: 0.50, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.7)
            let swapped = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                bottom.frame.midY < top.frame.midY
            }, object: nil)
            wait(for: [swapped], timeout: 5)
            return bottom.label == a.label
        }
        createList(String(first))
        back()
        createList(String(second))
        back()
        let list = app.staticTexts[String(second)]
        let other = app.staticTexts[String(first)]
        func revealLists() {
            XCTAssertTrue(list.waitForExistence(timeout: 5))
            for _ in 0..<6 where !list.isHittable || !other.isHittable { app.tables.firstMatch.swipeUp() }
        }
        revealLists()
        let listFirst = swap(list, other)
        list.tap()
        app.buttons["new-reminder"].tap()
        let title = app.textFields["inline-reminder-title"]
        title.typeText("Alpha task\n")
        title.typeText("Beta task\n")
        app.buttons["cancel-new-reminder"].tap()
        let alpha = app.staticTexts["Alpha task"]
        let beta = app.staticTexts["Beta task"]
        let alphaFirst = swap(alpha, beta)

        app.terminate()
        app.launchWallpaper("reminders")
        revealLists()
        XCTAssertEqual(list.frame.midY < other.frame.midY, listFirst)
        list.tap()
        XCTAssertTrue(alpha.waitForExistence(timeout: 5))
        XCTAssertEqual(alpha.frame.midY < beta.frame.midY, alphaFirst)
    }

    func testListSectionsAndBatchCompletion() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let listName = "Weekend " + UUID().uuidString.prefix(5)
        let task = "Pick up film"
        app.launchWallpaper("reminders")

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
        XCTAssertLessThan(heading.frame.height, 80)
        let addReminder = app.buttons["new-reminder"]
        XCTAssertGreaterThan(addReminder.frame.midY, app.frame.midY)
        XCTAssertGreaterThan(addReminder.frame.midX, app.frame.midX)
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
        XCTAssertTrue(text.isHittable)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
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
        quickTitle.typeText(" and prints\n")
        XCTAssertTrue(app.staticTexts[task + " and prints"].waitForExistence(timeout: 5))
        app.buttons["new-reminder"].tap()
        let draft = app.tables.cells["inline-reminder-row"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertTrue(draft.textFields["inline-reminder-title"].exists)
        app.buttons["cancel-new-reminder"].tap()
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        app.buttons["new-reminder"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        quickTitle.typeText("Buy picnic supplies\n")
        XCTAssertTrue(app.staticTexts["Buy picnic supplies"].waitForExistence(timeout: 5))
        XCTAssertTrue(draft.exists)
        XCTAssertTrue((quickTitle.value as? String ?? "").isEmpty)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists)
        XCTAssertLessThanOrEqual(draft.frame.maxY, keyboard.frame.minY + 1)

        quickTitle.typeText("Water plants")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        let complete = app.buttons["Mark Complete, Water plants"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        XCTAssertLessThan(heading.frame.height, 80)
        complete.tap()
        let reopen = app.buttons["Mark Incomplete, Water plants"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 2))
        reopen.tap()
        XCTAssertTrue(complete.waitForExistence(timeout: 2))
        complete.tap()
        XCTAssertTrue(reopen.waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["Water plants"].waitForNonExistence(timeout: 6))

        app.buttons["reminder-options"].tap()
        app.buttons["Sort By"].tap()
        app.buttons["Title"].tap()
        app.buttons["new-reminder"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        let picnic = app.staticTexts["Buy picnic supplies"]
        XCTAssertLessThan(draft.frame.midY, picnic.frame.midY)
        quickTitle.typeText("Wash towels")
        XCTAssertGreaterThan(draft.frame.midY, picnic.frame.midY)
        quickTitle.typeText("\n")
        app.buttons["cancel-new-reminder"].tap()
        let towels = app.staticTexts["Wash towels"]
        XCTAssertTrue(towels.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(towels.frame.midY, picnic.frame.midY)

        app.buttons["reminder-options"].tap()
        app.buttons["Sort By"].tap()
        app.buttons["Due Soon, Then Newest"].tap()
        app.buttons["reminder-options"].tap()
        app.buttons["Select Reminders"].tap()
        app.staticTexts[task + " and prints"].tap()
        picnic.tap()
        towels.tap()
        app.buttons["reminder-batch-actions"].tap()
        app.buttons["Complete"].tap()
        XCTAssertTrue(app.staticTexts["All caught up"].waitForExistence(timeout: 5))

        app.buttons["reminder-options"].tap()
        app.buttons["Sort By"].tap()
        app.buttons["Title"].tap()
        addReminder.tap()
        for index in 0..<10 {
            quickTitle.typeText("Sample \(index)\n")
        }
        quickTitle.typeText("Zebra")
        XCTAssertLessThanOrEqual(draft.frame.maxY, keyboard.frame.minY + 1)
        XCTAssertTrue(draft.buttons["inline-reminder-capture"].isHittable)
        XCTAssertFalse(draft.buttons["inline-reminder-save"].exists)
        app.buttons["cancel-new-reminder"].tap()
        app.buttons["reminder-options"].tap()
        app.buttons["Sort By"].tap()
        app.buttons["Due Soon, Then Newest"].tap()

        app.buttons["reminder-options"].tap()
        app.buttons["Delete List"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(heading.wait(for: \.label, toEqual: "All Reminders", timeout: 5))
    }

    func testInlineControlsAndKeyboardDismissal() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let listName = "Inline " + UUID().uuidString.prefix(5)
        app.launchWallpaper("reminders")

        let more = app.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        app.buttons["New List"].tap()
        let name = app.textFields["list-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(listName)
        app.buttons["save-list"].tap()
        XCTAssertTrue(app.staticTexts["reminder-heading"].wait(for: \.label, toEqual: listName, timeout: 5))

        let blank = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.45))
        let draft = app.tables.cells["inline-reminder-row"]
        let title = draft.textFields["inline-reminder-title"]
        let keyboard = app.keyboards.firstMatch
        blank.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let scrollStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
        let scrollEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.28))
        scrollStart.press(forDuration: 0.03, thenDragTo: scrollEnd)
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))

        blank.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let task = "Bring a camera"
        title.typeText(task)
        draft.buttons["inline-reminder-time"].tap()
        app.buttons["Tomorrow"].tap()
        draft.buttons["inline-reminder-tags"].tap()
        app.buttons["New Tag"].tap()
        let tag = draft.textFields["inline-reminder-new-tag"]
        XCTAssertTrue(tag.waitForExistence(timeout: 5))
        tag.typeText("Weekend\n")
        draft.buttons["inline-reminder-flag"].tap()
        XCTAssertEqual(draft.buttons["inline-reminder-flag"].label, "Unflag")
        draft.buttons["inline-reminder-location"].tap()
        XCTAssertTrue(app.buttons["Current Location"].exists)
        app.buttons["Custom"].tap()
        XCTAssertTrue(app.textFields["reminder-text"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["reminder-date"].value as? String, "1")
        let addSubtask = app.buttons["Add Subtask"]
        let addPhoto = app.buttons["Add Photo"]
        for _ in 0..<5 where !addSubtask.isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["Add Tags"].exists)
        XCTAssertTrue(addPhoto.exists)
        addSubtask.tap()
        let step = app.alerts.textFields.firstMatch
        step.tap()
        step.typeText("Pack batteries")
        app.alerts.buttons["Add"].tap()
        let subtask = app.buttons["Pack batteries"]
        XCTAssertTrue(subtask.waitForExistence(timeout: 5))
        subtask.tap()
        XCTAssertTrue(subtask.isSelected)
        app.buttons["Remove Pack batteries"].tap()
        XCTAssertFalse(subtask.exists)
        app.navigationBars["New Reminder"].buttons["Cancel"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        title.typeText("\n")
        XCTAssertEqual(title.value as? String ?? "", "")
        XCTAssertEqual(draft.buttons["inline-reminder-flag"].label, "Flag")
        for control in ["tags", "time", "location"] {
            XCTAssertEqual(draft.buttons["inline-reminder-" + control].value as? String ?? "", "")
        }
        XCTAssertTrue(keyboard.exists)
        app.buttons["cancel-new-reminder"].tap()

        let row = app.staticTexts[task]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let cell = app.tables.cells.containing(.staticText, identifier: task).firstMatch
        let collapsedHeight = cell.frame.height
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, task)
        XCTAssertGreaterThan(draft.frame.height, collapsedHeight)
        title.typeText("\n")
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        XCTAssertTrue(cell.waitForExistence(timeout: 5))
        XCTAssertEqual(cell.frame.height, collapsedHeight, accuracy: 1)

        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.width * 0.75, dy: cell.frame.maxY + 25)).tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String ?? "", "")
        app.buttons["cancel-new-reminder"].tap()

        let heading = app.staticTexts["reminder-heading"]
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.midX, dy: heading.frame.maxY + 4)).tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String ?? "", "")
        app.buttons["cancel-new-reminder"].tap()

        row.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, task)
        XCTAssertLessThanOrEqual(draft.frame.maxY, keyboard.frame.minY + 1)
        XCTAssertEqual(draft.buttons["inline-reminder-flag"].label, "Unflag")
        XCTAssertEqual(draft.buttons["inline-reminder-tags"].value as? String, "Weekend")
        for tool in ["time", "tags", "flag"] {
            XCTAssertTrue(draft.buttons["inline-reminder-" + tool].isSelected)
        }
        XCTAssertNotNil(draft.buttons["inline-reminder-time"].value)
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: task.count))
        XCTAssertEqual(title.value as? String ?? "", "")
        scrollStart.press(forDuration: 0.03, thenDragTo: scrollEnd)
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["All caught up"].waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        let workspace = app.buttons["reminder-view-tray"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        workspace.tap()
        app.buttons["reminder-lists"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", String(listName))).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["reminder-heading"].wait(for: \.label, toEqual: listName, timeout: 5))
        XCTAssertTrue(app.staticTexts["All caught up"].waitForExistence(timeout: 5))
        XCTAssertFalse(row.exists)

        app.buttons["reminder-options"].tap()
        app.buttons["Delete List"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["reminder-heading"].wait(for: \.label, toEqual: "All Reminders", timeout: 5))
    }

    func testTappingReminderTitlesSwitchesTheInlineEditor() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let listName = "Focus " + UUID().uuidString.prefix(5)
        app.launchWallpaper("reminders")

        let more = app.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        app.buttons["New List"].tap()
        let name = app.textFields["list-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(listName)
        app.buttons["save-list"].tap()
        let heading = app.staticTexts["reminder-heading"]
        XCTAssertTrue(heading.wait(for: \.label, toEqual: String(listName), timeout: 5))

        let addReminder = app.buttons["new-reminder"]
        let cancelDraft = app.buttons["cancel-new-reminder"]
        let title = app.textFields["inline-reminder-title"]
        let keyboard = app.keyboards.firstMatch
        func waitForTitle(_ expected: String) -> Bool {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: title)
            return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
        }
        addReminder.tap()
        title.typeText("Alpha task\n")
        title.typeText("Beta task\n")
        cancelDraft.tap()

        let alpha = app.staticTexts["Alpha task"]
        let beta = app.staticTexts["Beta task"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 5))
        XCTAssertTrue(beta.waitForExistence(timeout: 5))
        let alphaIsFirst = alpha.frame.midY < beta.frame.midY
        let top = alphaIsFirst ? alpha : beta
        let other = alphaIsFirst ? beta : alpha
        let topTitle = top.label
        let otherTitle = other.label
        top.tap()
        XCTAssertTrue(waitForTitle(topTitle))
        title.typeText(" updated")
        other.tap()
        XCTAssertTrue(waitForTitle(otherTitle))
        let renamed = app.staticTexts[topTitle + " updated"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.exists)

        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: otherTitle.count))
        renamed.tap()
        XCTAssertTrue(waitForTitle(topTitle + " updated"))
        XCTAssertFalse(app.buttons["Mark Complete, " + otherTitle].exists)
        XCTAssertTrue(keyboard.exists)
        title.typeText("\n")

        addReminder.tap()
        renamed.tap()
        XCTAssertTrue(waitForTitle(topTitle + " updated"))
        XCTAssertFalse(cancelDraft.exists)
        XCTAssertLessThanOrEqual(app.tables.cells["inline-reminder-row"].frame.maxY, keyboard.frame.minY + 1)

        title.typeText("\n")
        XCTAssertEqual(app.tables.cells.matching(identifier: "reminder-row").count, 1)
        app.buttons["reminder-options"].tap()
        app.buttons["Delete List"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(heading.wait(for: \.label, toEqual: "All Reminders", timeout: 5))
    }

    func testCompletionSavesAnInlineTitleEditAndCanBeUndone() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let listName = "Completion " + UUID().uuidString.prefix(5)
        app.launchWallpaper("reminders")

        let more = app.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        app.buttons["New List"].tap()
        let name = app.textFields["list-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(listName)
        app.buttons["save-list"].tap()
        let heading = app.staticTexts["reminder-heading"]
        XCTAssertTrue(heading.wait(for: \.label, toEqual: String(listName), timeout: 5))

        let title = app.textFields["inline-reminder-title"]
        app.buttons["new-reminder"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.typeText("Buy tea\n")
        app.buttons["cancel-new-reminder"].tap()

        let reminder = app.staticTexts["Buy tea"]
        XCTAssertTrue(reminder.waitForExistence(timeout: 5))
        reminder.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.typeText(" today")

        let toggle = app.buttons["inline-reminder-completion"]
        XCTAssertTrue(toggle.isHittable)
        toggle.tap()
        let reopen = app.buttons["Mark Incomplete, Buy tea today"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 3))
        XCTAssertFalse(title.exists)
        reopen.tap()
        XCTAssertTrue(app.buttons["Mark Complete, Buy tea today"].waitForExistence(timeout: 3))

        app.buttons["reminder-options"].tap()
        app.buttons["Delete List"].tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(heading.wait(for: \.label, toEqual: "All Reminders", timeout: 5))
    }

    func testChangeNotificationSwitchPersistsAcrossLaunches() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchWallpaper("reminders")
        app.buttons["More"].tap()

        let automations = app.buttons["Automations"]
        XCTAssertTrue(automations.waitForExistence(timeout: 10))
        automations.tap()
        let toggle = app.switches["automation.change-notifications"]
        XCTAssertFalse(app.switches["automation.completion-notifications"].exists)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if toggle.value as? String == "1" { toggle.tap() }
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.tap()
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")

        app.terminate()
        app.launch()
        app.tabBars.buttons["home-settings"].tap()
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.tap()
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
    }

    func testReminderOverviewHidesTabsInsideLists() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchWallpaper("reminders")
        let wallpaper = app.tabBars.buttons["home-wallpaper"]
        let all = app.buttons["reminder-view-tray"]
        let flagged = app.buttons["reminder-view-flag"]
        XCTAssertTrue(flagged.waitForExistence(timeout: 10))
        XCTAssertEqual(all.frame.midY, flagged.frame.midY, accuracy: 1)
        XCTAssertLessThan(all.frame.midX, flagged.frame.midX)
        XCTAssertGreaterThan(wallpaper.frame.midY, all.frame.midY)
        flagged.tap()
        XCTAssertTrue(wallpaper.waitForNonExistence(timeout: 5))
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        XCTAssertTrue(wallpaper.waitForExistence(timeout: 5))
    }

    private func tapAutoUpdate(in app: XCUIApplication) {
        let tiles = app.buttons.matching(identifier: "wallpaper-shortcut-install")
        let auto = tiles.element(boundBy: tiles.count - 1)
        XCTAssertTrue(auto.label.contains("Auto-Update"))
        auto.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 2) { allow.tap() }
    }

    @available(iOS 27, *)
    func testAutoUpdateEnablesNotificationsBeforeImport() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchWallpaper("reminders")
        app.tabBars.buttons["home-settings"].tap()
        let toggle = app.switches["automation.change-notifications"]
        if toggle.value as? String == "1" { toggle.tap() }
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["wallpaper-shortcut-allow-notifications"].exists)
        tapAutoUpdate(in: app)
        XCTAssertTrue(app.buttons["wallpaper-automation-add"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.tap()
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    }

    @available(iOS 27, *)
    func testBundledAutomationGuide() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-wallpaper.showOnboarding", "YES"]
        app.launch()
        let add = app.buttons["wallpaper-automation-add"]
        for mode in ["reminders", "calendar", "wordOfDay"] {
            let tile = app.buttons["wallpaper-type-\(mode)"]
            XCTAssertTrue(tile.waitForExistence(timeout: 8))
            tile.tap()
            tapAutoUpdate(in: app)
            if mode == "wordOfDay" {
                XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 3))
                XCTAssertFalse(add.exists)
                app.alerts.buttons["Cancel"].tap()
            } else {
                XCTAssertTrue(add.waitForExistence(timeout: 4))
                XCTAssertTrue(add.wait(for: \.isEnabled, toEqual: true, timeout: 6))
                XCTAssertTrue(add.isHittable)
                app.buttons["Cancel"].tap()
                XCTAssertTrue(add.waitForNonExistence(timeout: 3))
            }
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    func testWallpaperShortcutCatalogShowsBundledFiles() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-wallpaper.showOnboarding", "YES"]
        app.launch()
        let tiles = app.buttons.matching(identifier: "wallpaper-shortcut-install")
        for (mode, count) in [("reminders", 2), ("calendar", 2), ("wordOfDay", 1), ("note", 2)] {
            let button = app.buttons["wallpaper-type-\(mode)"]
            XCTAssertTrue(button.waitForExistence(timeout: 6))
            button.tap()
            XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(tiles.count, count)
            for tile in tiles.allElementsBoundByIndex { XCTAssertTrue(tile.isEnabled) }
            if mode == "calendar" {
                tiles.firstMatch.tap()
                XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Is Closed'")).firstMatch.exists)
                app.alerts.buttons["Cancel"].tap()
            }
            if mode == "note" {
                XCTAssertFalse(app.buttons["wallpaper-shortcut-allow-notifications"].exists)
            } else {
                app.navigationBars.buttons.firstMatch.tap()
            }
        }
        app.buttons["wallpaper-continue"].tap()
        let settings = app.tabBars.buttons["home-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["home-note"].isSelected)
        XCTAssertFalse(app.tabBars.buttons["home-calendar"].exists)
        XCTAssertFalse(app.tabBars.buttons["home-reminders"].exists)
        XCTAssertEqual(app.tabBars.buttons.count, 3)
        settings.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(app.tabBars.buttons["home-wallpaper"].label, "Customize")
        XCTAssertTrue(app.buttons["wallpaper-type-note"].isSelected)
        XCTAssertEqual(tiles.count, 2)
        let first = tiles.element(boundBy: 0).frame
        let second = tiles.element(boundBy: 1).frame
        XCTAssertEqual(first.minY, second.minY, accuracy: 1)
        XCTAssertEqual(first.height, second.height, accuracy: 1)
        XCTAssertLessThan(first.maxX, second.minX)
        let toggle = app.switches["automation.change-notifications"]
        XCTAssertFalse(toggle.exists)
        app.buttons["wallpaper-type-wordOfDay"].tap()
        XCTAssertEqual(tiles.count, 1)
        XCTAssertTrue(tiles.firstMatch.label.contains("Word of the Day"))
        app.buttons["wallpaper-type-reminders"].tap()
        XCTAssertEqual(tiles.count, 2)
        XCTAssertTrue(toggle.exists)
        XCTAssertGreaterThan(toggle.frame.minY, tiles.firstMatch.frame.maxY)
        XCTAssertTrue(tiles.firstMatch.label.contains("New Reminder"))
        XCTAssertTrue(tiles.element(boundBy: 1).label.contains("Auto-Update Reminder"))
        app.buttons["wallpaper-type-calendar"].tap()
        XCTAssertTrue(app.tabBars.buttons["Calendar"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars.buttons["Note"].exists)
        XCTAssertTrue(tiles.firstMatch.label.contains("Refresh Calendar"))
        XCTAssertTrue(tiles.element(boundBy: 1).label.contains("Auto-Update Calendar"))
        XCTAssertTrue(app.navigationBars.buttons["About"].isHittable)
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["home-calendar"].waitForExistence(timeout: 8))
    }

    @available(iOS 27, *)
    func testAutoUpdateShortcutImport() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.terminate()
        app.launchArguments += ["-wallpaper.showOnboarding", "YES"]
        app.launch()
        app.buttons["wallpaper-type-reminders"].tap()
        tapAutoUpdate(in: app)
        let add = app.buttons["wallpaper-automation-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 4))
        XCTAssertTrue(add.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        add.tap()
        XCTAssertTrue(shortcuts.wait(for: .runningForeground, timeout: 10))
        let name = NSPredicate(format: "label BEGINSWITH %@", "Auto-Update Reminder Wallpaper")
        XCTAssertTrue(shortcuts.staticTexts.matching(name).firstMatch.waitForExistence(timeout: 10))
        shortcuts.buttons["Cancel"].tap()
    }

    func testAppCloseShortcutImport() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.terminate()
        app.launchArguments += ["-wallpaper.showOnboarding", "YES"]
        app.launch()
        app.buttons["wallpaper-type-calendar"].tap()
        app.buttons.matching(identifier: "wallpaper-shortcut-install").firstMatch.tap()
        app.alerts.buttons["Add Shortcut"].tap()
        XCTAssertTrue(shortcuts.wait(for: .runningForeground, timeout: 10))
        let name = NSPredicate(format: "label BEGINSWITH %@", "Refresh Calendar Wallpaper")
        XCTAssertTrue(shortcuts.staticTexts.matching(name).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(shortcuts.buttons["Set Up Shortcut"].waitForExistence(timeout: 5))
        shortcuts.buttons["Cancel"].tap()
    }

    func testWallpaperShortcutOpensDirectlyInShortcuts() {
        continueAfterFailure = false
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.terminate()

        let app = XCUIApplication()
        app.launchWallpaper("note")
        app.tabBars.buttons["home-settings"].tap()
        app.buttons.matching(identifier: "wallpaper-shortcut-install").firstMatch.tap()

        guard shortcuts.wait(for: .runningForeground, timeout: 10) else {
            let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            add(screen)
            return XCTFail("Shortcuts did not open after tapping Install.")
        }
        // iOS can add a numeric suffix when its import inbox already has a copy.
        let importedName = shortcuts.staticTexts.matching(
            NSPredicate(format: "label MATCHES %@", "New Note Wallpaper(-[0-9]+)?")
        ).firstMatch
        XCTAssertTrue(importedName.waitForExistence(timeout: 10))
        XCTAssertTrue(shortcuts.buttons["Set Up Shortcut"].waitForExistence(timeout: 10))
        shortcuts.buttons["Cancel"].tap()
    }

    func testDailyWallpaperEditorOffersSourcesAndAboutLinks() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchWallpaper("wordOfDay")
        app.cells["wallpaper-daily-facts"].tap()
        app.cells["wallpaper-daily-tags"].tap()
        let factTags = app.navigationBars["Fact Tags"]
        XCTAssertTrue(factTags.waitForExistence(timeout: 5))
        XCTAssertTrue(app.searchFields["Search Tags"].exists)
        factTags.buttons.firstMatch.tap()

        app.cells["wallpaper-daily-csv"].tap()
        XCTAssertTrue(app.cells["wallpaper-daily-import"].exists)
        app.cells["wallpaper-daily-wordOfDay"].tap()
        app.tabBars.buttons["home-settings"].tap()
        app.navigationBars.buttons["About"].tap()
        XCTAssertTrue(app.staticTexts["wotd.site"].exists)
        XCTAssertTrue(app.staticTexts["FactFacts.com"].exists)
    }

    func testDueTodayHighlightTogglesTheWallpaperColorControls() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchWallpaper("reminders")
        let wallpaper = app.tabBars.buttons["home-wallpaper"]
        XCTAssertTrue(wallpaper.waitForExistence(timeout: 10))
        wallpaper.tap()
        app.buttons["wallpaper-edit-content"].tap()

        XCTAssertFalse(app.segmentedControls["wallpaper-content-mode"].exists)
        let highlight = app.switches["wallpaper-highlight-due-today"]
        let lowerSheet = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.91))
        let upperSheet = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
        for _ in 0..<6 where !highlight.isHittable {
            lowerSheet.press(forDuration: 0.05, thenDragTo: upperSheet)
        }
        XCTAssertTrue(highlight.isHittable)

        let colorPicker = app.buttons["Due Today Color, Custom Color"]
        let wasOn = highlight.value as? String == "1"
        if !wasOn { highlight.tap() }
        XCTAssertTrue(colorPicker.waitForExistence(timeout: 5))
        highlight.tap()
        XCTAssertFalse(colorPicker.exists)
        highlight.tap()
        XCTAssertTrue(colorPicker.waitForExistence(timeout: 5))
        if !wasOn { highlight.tap() }
    }

    func testWallpaperEditorPersistsAppearance() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        func scrollContent(to element: XCUIElement) {
            let lowerSheet = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
            let upperSheet = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            for _ in 0..<5 where !element.isHittable {
                lowerSheet.press(forDuration: 0.05, thenDragTo: upperSheet)
            }
            XCTAssertTrue(element.isHittable)
        }
        app.launchWallpaper("reminders")
        let wallpaper = app.tabBars.buttons["home-wallpaper"]
        XCTAssertTrue(wallpaper.waitForExistence(timeout: 10))
        wallpaper.tap()

        let preview = app.images["Reminder wallpaper preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        let editContent = app.buttons["wallpaper-edit-content"]
        let editColors = app.buttons["wallpaper-edit-colors"]
        let editAppearance = app.buttons["wallpaper-edit-appearance"]
        let editBackground = app.buttons["wallpaper-edit-background"]
        let overview = XCTAttachment(screenshot: app.screenshot())
        overview.name = "Wallpaper preview"
        overview.lifetime = .keepAlways
        add(overview)
        for button in [editContent, editAppearance, editColors, editBackground] {
            let frame = button.frame
            XCTAssertTrue(preview.frame.contains(CGPoint(x: frame.midX, y: frame.midY)),
                          "\(button.identifier) frame \(frame) should be on preview \(preview.frame)")
        }
        XCTAssertFalse(app.buttons["new-reminder"].exists)
        XCTAssertLessThan(editContent.frame.height, editContent.frame.width)
        XCTAssertGreaterThan(editBackground.frame.height, editAppearance.frame.height)

        editContent.tap()
        XCTAssertFalse(app.segmentedControls["wallpaper-content-mode"].exists)
        let list = app.buttons["wallpaper-list"]
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        list.tap()
        app.buttons["Default List"].tap()
        XCTAssertEqual(list.value as? String, "Default List")
        XCTAssertTrue(app.buttons["wallpaper-order-0"].exists)
        let bullet = app.segmentedControls["wallpaper-bullet"]
        XCTAssertTrue(bullet.waitForExistence(timeout: 5))
        scrollContent(to: bullet)
        let nextBullet = bullet.buttons["Diamond"].isSelected ? "Dot" : "Diamond"
        bullet.buttons[nextBullet].tap()
        XCTAssertTrue(bullet.buttons[nextBullet].isSelected)
        let dueDate = app.switches["wallpaper-dueDate"]
        scrollContent(to: dueDate)
        if dueDate.value as? String == "0" { dueDate.tap() }
        let placement = app.segmentedControls["wallpaper-metadata-placement"]
        XCTAssertTrue(placement.waitForExistence(timeout: 5))
        scrollContent(to: placement)
        placement.buttons["On the Right"].tap()
        XCTAssertTrue(placement.buttons["On the Right"].isSelected)
        app.navigationBars["Content"].buttons["Done"].tap()

        XCTAssertTrue(editAppearance.waitForExistence(timeout: 5))
        editAppearance.tap()
        XCTAssertTrue(app.buttons["wallpaper-font-0"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.sliders["Text Size"].isHittable)
        let textPalette = app.buttons["Text Color, Custom Color"]
        let defaultPaletteY = textPalette.frame.minY
        let fonts = XCTAttachment(screenshot: app.screenshot())
        fonts.name = "Wallpaper font and size"
        fonts.lifetime = .keepAlways
        add(fonts)
        preview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        XCTAssertTrue(editColors.waitForExistence(timeout: 5))
        editColors.tap()
        XCTAssertTrue(textPalette.waitForExistence(timeout: 5))
        XCTAssertTrue(textPalette.isHittable)
        XCTAssertLessThan(textPalette.frame.minY, defaultPaletteY - 40)
        let appearance = XCTAttachment(screenshot: app.screenshot())
        appearance.name = "Wallpaper colors"
        appearance.lifetime = .keepAlways
        add(appearance)
        app.navigationBars["Appearance"].buttons["Done"].tap()

        XCTAssertTrue(editBackground.waitForExistence(timeout: 5))
        editBackground.tap()
        let background = app.segmentedControls["wallpaper-background"]
        XCTAssertTrue(background.waitForExistence(timeout: 5))
        let nextBackground = background.buttons["Solid"].isSelected ? "Gradient" : "Solid"
        background.buttons[nextBackground].tap()
        XCTAssertTrue(app.buttons[nextBackground == "Solid" ? "Background Color, Custom Color" : "Start Color, Custom Color"].exists)
        if nextBackground != "Gradient" { background.buttons["Gradient"].tap() }
        let beforePinch = preview.screenshot().pngRepresentation
        preview.pinch(withScale: 0.55, velocity: -1)
        XCTAssertNotEqual(preview.screenshot().pngRepresentation, beforePinch)
        XCTAssertTrue(app.navigationBars["Background"].exists)

        app.terminate()
        app.launch()
        XCTAssertTrue(wallpaper.waitForExistence(timeout: 10))
        wallpaper.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        editContent.tap()
        XCTAssertTrue(bullet.waitForExistence(timeout: 5))
        scrollContent(to: bullet)
        XCTAssertTrue(bullet.buttons[nextBullet].isSelected)
        XCTAssertTrue(dueDate.waitForExistence(timeout: 5))
        scrollContent(to: placement)
        XCTAssertTrue(placement.buttons["On the Right"].isSelected)
        app.navigationBars["Content"].buttons["Done"].tap()
        XCTAssertTrue(editContent.waitForExistence(timeout: 5))
    }

    func testNoteTabEditsTextAndDrawingInPreview() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchWallpaper("reminders")
        app.tabBars.buttons["home-settings"].tap()
        app.buttons["wallpaper-type-note"].tap()
        let wallpaper = app.tabBars.buttons["Customize"]
        let preview = app.images["Reminder wallpaper preview"]
        let editContent = app.buttons["wallpaper-edit-content"]
        let noteTab = app.tabBars.buttons["Note"]
        XCTAssertTrue(noteTab.waitForExistence(timeout: 5))
        noteTab.tap()
        let kinds = app.segmentedControls["wallpaper-note-kind"]
        kinds.buttons["Text"].tap()
        let note = app.textViews["wallpaper-note-text"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap()
        let newText = "Picnic \(UUID().uuidString.prefix(6))"
        note.typeText(newText)
        let editedText = try XCTUnwrap(note.value as? String)
        XCTAssertTrue(editedText.contains(newText))
        app.navigationBars.buttons["Done"].tap()
        wallpaper.tap()
        XCTAssertEqual(preview.value as? String, editedText)
        editContent.tap()
        XCTAssertTrue(app.buttons["Border Color, None"].exists)
        XCTAssertTrue(app.buttons["Fill Color, Custom Color"].exists)
        XCTAssertFalse(app.segmentedControls["wallpaper-content-mode"].exists)
        XCTAssertFalse(note.exists)
        app.navigationBars["Content"].buttons["Done"].tap()
        noteTab.tap()
        XCTAssertEqual(note.value as? String, editedText)
        kinds.buttons["Scribble"].tap()
        XCTAssertTrue(app.buttons["wallpaper-scribble-photo"].exists)
        let canvas = app.descendants(matching: .any)["wallpaper-scribble-canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        func scribble(from start: CGVector, to end: CGVector) {
            canvas.coordinate(withNormalizedOffset: start).press(forDuration: 0.05,
                thenDragTo: canvas.coordinate(withNormalizedOffset: end))
        }
        scribble(from: CGVector(dx: 0.2, dy: 0.25), to: CGVector(dx: 0.75, dy: 0.55))
        wallpaper.tap()
        XCTAssertEqual(preview.value as? String, "Scribble")
        editContent.tap()
        XCTAssertTrue(app.buttons["Border Color, Custom Color"].exists)
        XCTAssertTrue(app.buttons["Fill Color, None"].exists)
        let none = app.buttons["Scribble Color, None"]
        let mint = app.buttons["Scribble Color, Mint"]
        mint.tap()
        XCTAssertTrue(mint.isSelected)
        none.tap()
        XCTAssertTrue(none.isSelected)
        app.navigationBars["Content"].buttons["Done"].tap()
        let firstDrawing = preview.screenshot().pngRepresentation
        noteTab.tap()
        app.buttons["Ink Color, Peach"].tap()
        scribble(from: CGVector(dx: 0.7, dy: 0.2), to: CGVector(dx: 0.35, dy: 0.75))
        wallpaper.tap()
        XCTAssertEqual(preview.value as? String, "Scribble")
        XCTAssertNotEqual(preview.screenshot().pngRepresentation, firstDrawing)

        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Wallpaper editor"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testCalendarWallpaperLayoutPersistsInPreview() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchWallpaper("calendar")
        let wallpaper = app.tabBars.buttons["home-wallpaper"]
        XCTAssertTrue(wallpaper.waitForExistence(timeout: 10))
        wallpaper.tap()

        let preview = app.images["Reminder wallpaper preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        let edit = app.buttons["wallpaper-edit-content"]
        edit.tap()
        let layout = app.segmentedControls["wallpaper-calendar-layout"]
        XCTAssertTrue(layout.buttons["Day"].waitForExistence(timeout: 5))
        XCTAssertEqual(layout.buttons.count, 3)
        let weekStart = app.buttons["wallpaper-calendar-week-start"]
        let orientation = app.segmentedControls["wallpaper-calendar-orientation"]
        let timeIndicator = app.segmentedControls["wallpaper-calendar-time-indicator"]
        layout.buttons["Day"].tap()
        XCTAssertTrue(layout.buttons["Day"].isSelected)
        XCTAssertFalse(weekStart.exists)
        layout.buttons["Week"].tap()
        XCTAssertTrue(layout.buttons["Week"].isSelected)
        XCTAssertTrue(weekStart.exists)
        layout.buttons["3 Days"].tap()
        XCTAssertTrue(layout.buttons["3 Days"].isSelected)
        XCTAssertFalse(weekStart.exists)
        layout.buttons["Week"].tap()
        XCTAssertTrue(weekStart.exists)
        layout.buttons["Day"].tap()
        XCTAssertFalse(weekStart.exists)
        XCTAssertFalse(orientation.exists)
        XCTAssertFalse(timeIndicator.exists)
        let dayControls = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        dayControls.name = "Calendar controls after switching from Week to Day"
        dayControls.lifetime = .keepAlways
        add(dayControls)
        layout.buttons["3 Days"].tap()
        XCTAssertTrue(orientation.waitForExistence(timeout: 5))
        XCTAssertTrue(orientation.buttons["Bars"].exists)
        for _ in 0..<4 where !orientation.isHittable { app.swipeUp() }
        orientation.buttons["Stacks"].tap()
        XCTAssertTrue(orientation.buttons["Stacks"].isSelected)
        XCTAssertTrue(timeIndicator.waitForExistence(timeout: 5))
        for _ in 0..<4 where !timeIndicator.isHittable { app.swipeUp() }
        for choice in ["None", "Start to End", "Mini Clock"] {
            timeIndicator.buttons[choice].tap()
            XCTAssertTrue(timeIndicator.buttons[choice].isSelected)
        }
        let transparency = app.sliders["wallpaper-calendar-transparency"]
        XCTAssertTrue(transparency.waitForExistence(timeout: 5))
        for _ in 0..<4 where !transparency.isHittable { app.swipeUp() }
        let before = transparency.value as? String
        let percent = before.flatMap { Int($0.prefix(while: \.isNumber)) } ?? 0
        transparency.adjust(toNormalizedSliderPosition: percent > 50 ? 0.2 : 0.8)
        let savedTransparency = transparency.value as? String
        XCTAssertNotEqual(savedTransparency, before)
        let content = app.navigationBars["Content"]
        content.buttons["Done"].tap()
        XCTAssertTrue(edit.isHittable)
        XCTAssertTrue(edit.isEnabled)
        edit.tap()
        XCTAssertTrue(content.waitForExistence(timeout: 5))
        content.buttons["Done"].tap()

        app.terminate()
        app.launch()
        XCTAssertTrue(wallpaper.waitForExistence(timeout: 10))
        wallpaper.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        app.buttons["wallpaper-edit-content"].tap()
        XCTAssertTrue(layout.waitForExistence(timeout: 5))
        XCTAssertTrue(layout.buttons["3 Days"].isSelected)
        XCTAssertEqual(transparency.value as? String, savedTransparency)
        XCTAssertTrue(orientation.buttons["Stacks"].isSelected)
        XCTAssertTrue(timeIndicator.buttons["Mini Clock"].isSelected)
        orientation.buttons["Bars"].tap()
        XCTAssertFalse(timeIndicator.exists)
    }

    func testCalendarWallpaperEditsPaletteAndSelectsMultipleCalendars() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchWallpaper("calendar")
        let wallpaper = app.tabBars.buttons["home-wallpaper"]
        XCTAssertTrue(wallpaper.waitForExistence(timeout: 10))
        wallpaper.tap()
        app.buttons["wallpaper-edit-content"].tap()

        let calendars = app.buttons["wallpaper-calendars"]
        XCTAssertTrue(calendars.waitForExistence(timeout: 5))
        let before = calendars.value as? String
        calendars.tap()
        let picker = app.navigationBars["Calendars"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let all = app.cells.containing(.staticText, identifier: "All Calendars").firstMatch
        let choices = app.tables.cells
        XCTAssertGreaterThanOrEqual(choices.count, 3)
        all.tap()
        choices.element(boundBy: 1).tap()
        choices.element(boundBy: 2).tap()
        XCTAssertTrue(picker.exists)
        picker.buttons["Done"].tap()
        XCTAssertNotEqual(calendars.value as? String, "All Calendars")
        if before == "All Calendars" {
            calendars.tap()
            all.tap()
            picker.buttons["Done"].tap()
        }

        let customColors = app.switches["wallpaper-calendar-colors"]
        for _ in 0..<5 where !customColors.isHittable { app.swipeUp() }
        XCTAssertTrue(customColors.isHittable)
        XCTAssertEqual(customColors.label, "Custom Colors")
        let colorsWereEnabled = customColors.value as? String == "1"
        if colorsWereEnabled { customColors.tap() }
        let add = app.buttons["Add Color"]
        XCTAssertFalse(add.exists)
        customColors.tap()
        for _ in 0..<4 where !add.isHittable { app.swipeUp() }
        XCTAssertTrue(add.isHittable)
        let colorCount = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Edit Color ")).count
        add.tap()
        let adding = app.navigationBars["Add Color"]
        XCTAssertTrue(adding.waitForExistence(timeout: 5))
        adding.buttons["Done"].tap()

        let added = app.buttons["Edit Color \(colorCount + 1)"]
        XCTAssertTrue(added.waitForExistence(timeout: 5))
        if !added.isHittable { app.scrollViews["wallpaper-calendar-palette"].swipeLeft() }
        added.tap()
        let editing = app.navigationBars["Edit Color"]
        XCTAssertTrue(editing.waitForExistence(timeout: 5))
        editing.buttons["Delete Color"].tap()
        XCTAssertFalse(added.exists)
        if !colorsWereEnabled { customColors.tap() }
        app.navigationBars["Content"].buttons["Done"].tap()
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
            let appHeading = shortcuts.staticTexts["Luna Wallpaper"].firstMatch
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

        let canvas = shortcuts.otherElements["Scribble Canvas"].firstMatch
        let configured = shortcuts.otherElements["Configured Wallpaper"].firstMatch
        if !canvas.exists {
            let appHeading = shortcuts.staticTexts["Luna Wallpaper"].firstMatch
            if appHeading.isHittable { appHeading.tap() }
        }
        for _ in 0..<4 where !canvas.isHittable { shortcuts.swipeUp() }
        XCTAssertTrue(canvas.isHittable)
        XCTAssertTrue(configured.exists)
    }
}

extension XCUIApplication {
    func launchWallpaper(_ mode: String) {
        let original = launchArguments
        launchArguments += ["-wallpaper.showOnboarding", "YES"]
        launch()
        launchArguments = original
        let tile = buttons["wallpaper-type-\(mode)"]
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.tap()
        buttons["wallpaper-continue"].tap()
        XCTAssertTrue(tabBars.buttons["home-\(mode)"].waitForExistence(timeout: 6))
    }
}
