import EventKit
import UIKit
import Foundation
import XCTest
@testable import LunaReminders

final class ReminderDetailsStoreTests: XCTestCase {
    @MainActor
    func testDetailsAndPhotosFollowAChangedEventKitIdentifier() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReminderDetailsStore(folder: folder)
        let photoID = UUID()
        let photo = Data([1, 2, 3])
        let details = ReminderDetails(isFlagged: true, tags: ReminderDetails.tags(from: "Errands, errands, Film"),
                                      steps: [ReminderStep(title: "Find claim ticket", isComplete: true)],
                                      photos: [photoID])
        XCTAssertEqual(details.tags, ["Errands", "Film"])
        try store.save(details, id: "original", newPhotos: [photoID: photo])
        XCTAssertEqual(try Data(contentsOf: store.photoURL(for: photoID)), photo)

        try store.save(details, id: "moved", replacing: "original")
        let restored = ReminderDetailsStore(folder: folder)
        XCTAssertTrue(restored.details(for: "original").isEmpty)
        XCTAssertEqual(restored.details(for: "moved"), details)
        XCTAssertEqual(try Data(contentsOf: restored.photoURL(for: photoID)), photo)

        try restored.remove(ids: ["moved"])
        XCTAssertTrue(restored.details(for: "moved").isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: restored.photoURL(for: photoID).path))
    }
}

@MainActor
final class ReminderInlinePresentationTests: XCTestCase {
    func testMenusCheckSavedValuesInTheFirstLevel() throws {
        let controller = RemindersViewController()
        let store = EKEventStore()
        let edit = InlineReminderEdit(reminder: EKReminder(eventStore: store), isNew: true,
                                      details: .init(tags: ["Family", "Weekend"]))
        let place = ReminderPlace(address: "Home", coordinate: .init(latitude: 10, longitude: 20))
        edit.location = ReminderLocation(place: place, proximity: .leaving, radius: 200)
        let due = ReminderDue(date: Date.now.addingTimeInterval(7200), includesTime: true)
        edit.due = due

        func checked(_ elements: [UIMenuElement]) throws -> [String] {
            let group = try XCTUnwrap(elements.first as? UIMenu)
            XCTAssertTrue(group.options.contains(.displayInline))
            return group.children.compactMap { $0 as? UIAction }.filter { $0.state == .on }.map(\.title)
        }
        XCTAssertEqual(try checked(controller.inlineLocationMenu(for: edit).children), ["Leaving: Home"])
        XCTAssertEqual(try checked(controller.inlineTimeActions(for: edit)), [due.label])
        XCTAssertEqual(try checked(controller.inlineTagsMenu(for: edit).children), edit.tags)
    }

    func testSavedLocationAndActiveToolsResetBetweenRows() {
        let store = EKEventStore()
        let editor = ReminderInlineEditor()
        for direction in ReminderProximity.allCases {
            let reminder = EKReminder(eventStore: store)
            let alarm = EKAlarm()
            alarm.structuredLocation = EKStructuredLocation(title: "Home")
            alarm.proximity = direction.eventKitValue
            reminder.addAlarm(alarm)
            reminder.dueDateComponents = ReminderDue(date: .now, includesTime: true).components
            let edit = InlineReminderEdit(reminder: reminder, isNew: false,
                                          details: .init(isFlagged: true, tags: ["Weekend"]))
            editor.updateTools(for: edit)
            XCTAssertEqual(edit.location?.proximity, direction)
            XCTAssertEqual(editor.locationButton.configuration?.title, "Home")
            XCTAssertEqual(editor.locationButton.accessibilityValue, direction.title + ": Home")
            let tools = [editor.locationButton, editor.timeButton, editor.tagsButton, editor.flagButton]
            XCTAssertTrue(tools.allSatisfy { $0.accessibilityTraits.contains(.selected) })
            editor.updateTools(for: InlineReminderEdit(reminder: EKReminder(eventStore: store),
                                                        isNew: true, details: .init()))
            for button in tools {
                XCTAssertNil(button.configuration?.title)
                XCTAssertNil(button.accessibilityValue)
                XCTAssertFalse(button.accessibilityTraits.contains(.selected))
            }
        }
    }
}
