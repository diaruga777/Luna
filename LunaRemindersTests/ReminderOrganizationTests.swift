import EventKit
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderOrganizationTests: XCTestCase {
    func testGroupEditsPreserveDraggedOrderAndAppendNewMembers() {
        let group = ReminderGroup(id: "group", name: "Trip", listIDs: ["c", "a", "b"])
        XCTAssertEqual(group.retainingOrder(of: ["a", "b", "c"]), ["c", "a", "b"])
        XCTAssertEqual(group.retainingOrder(of: ["b", "d", "c"]), ["c", "b", "d"])
    }

    func testListGroupSectionAndTemplateActions() async throws {
        _ = try SimulatorReminderFixture()
        let store = ReminderStore.shared
        var createdLists: [String] = []
        var groups: [String] = []
        let savedTemplates = Set(ReminderListTemplates.all.map(\.id))
        defer {
            try? ReminderGroups.delete(groups)
            for id in createdLists { try? store.deleteList(id, knownReminderIDs: []) }
            for template in ReminderListTemplates.all where !savedTemplates.contains(template.id) {
                try? ReminderListTemplates.remove(template.id)
            }
        }

        let createList = CreateLunaReminderListIntent()
        createList.name = "Trip " + UUID().uuidString
        createList.kind = .groceries
        let created = try await createList.perform()
        let list = try XCTUnwrap(created.value)
        createdLists.append(list.id)
        XCTAssertEqual(list.kind, .groceries)

        let createGroup = CreateLunaReminderGroupIntent()
        createGroup.name = "Weekend"
        createGroup.lists = [list]
        let grouped = try await createGroup.perform()
        let group = try XCTUnwrap(grouped.value)
        groups.append(group.id)
        XCTAssertEqual(group.lists.map(\.id), [list.id])

        let createSection = CreateLunaReminderSectionIntent()
        createSection.name = "Packing"
        createSection.list = list
        let createdSection = try await createSection.perform()
        let section = try XCTUnwrap(createdSection.value)
        let createTask = CreateLunaReminderIntent()
        createTask.text = "Map"
        createTask.notes = "The paper one"
        createTask.section = section
        createTask.alertTime = .now.addingTimeInterval(86_400)
        let createdTask = try await createTask.perform()
        let item = try XCTUnwrap(createdTask.value)
        XCTAssertEqual(item.section?.id, section.id)

        let upcoming = GetUpcomingLunaRemindersIntent()
        upcoming.list = list
        let found = try await upcoming.perform()
        XCTAssertEqual(found.value?.map(\.id), [item.id])

        let source = try store.list(id: list.id)
        try await ReminderListTemplates.capture(source, name: "Weekend Trip", includeCompleted: false)
        let template = try XCTUnwrap(ReminderListTemplates.all.last)
        let copied = try store.createList(from: template, name: "Bus trip")
        createdLists.append(copied.calendarIdentifier)
        let copiedItems = try await store.reminders(in: copied)
        XCTAssertEqual(copiedItems.map(\.title), ["Map"])
        XCTAssertEqual(copiedItems.first?.notes, "The paper one")
        let copiedSection = try XCTUnwrap(ReminderSections.items(in: copied.calendarIdentifier).first)
        XCTAssertEqual(copiedSection.name, "Packing")
        XCTAssertNotEqual(copiedSection.id, section.id)
        let copiedID = try XCTUnwrap(copiedItems.first?.calendarItemIdentifier)
        XCTAssertEqual(ReminderDetailsStore.shared.details(for: copiedID).sectionID, copiedSection.id)

        let deleteSections = DeleteLunaReminderSectionsIntent()
        deleteSections.sections = [section]
        _ = try await deleteSections.perform()
        XCTAssertTrue(ReminderSections.items(in: list.id).isEmpty)
        XCTAssertEqual(try store.reminder(id: item.id).title, "Map")
        try await store.deleteLists(createdLists)
        createdLists = []
        XCTAssertThrowsError(try store.list(id: list.id))
        XCTAssertTrue(ReminderGroups.all.first { $0.id == group.id }?.listIDs.isEmpty == true)
    }
}
