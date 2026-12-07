import Foundation

struct ReminderSection: Codable, Equatable, Identifiable {
    let id: String
    var name: String
}

@MainActor
enum ReminderSections {
    private static let key = "reminders.sections"

    static func items(in listID: String) -> [ReminderSection] {
        (try? load()[listID]) ?? []
    }

    static func section(id: String, in listID: String) throws -> ReminderSection {
        guard let section = items(in: listID).first(where: { $0.id == id }) else {
            throw ReminderProblem.missingSection
        }
        return section
    }

    @discardableResult
    static func save(name: String, in listID: String, editing id: String? = nil, notify: Bool = true) throws -> ReminderSection {
        let list = try ReminderStore.shared.list(id: listID)
        guard list.allowsContentModifications else { throw ReminderProblem.readOnly }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ReminderProblem.emptySectionName }

        var lists = try load()
        var sections = lists[listID] ?? []
        let section: ReminderSection
        if let id {
            guard let index = sections.firstIndex(where: { $0.id == id }) else { throw ReminderProblem.missingSection }
            section = ReminderSection(id: id, name: name)
            guard sections[index] != section else { return section }
            sections[index] = section
        } else {
            section = ReminderSection(id: UUID().uuidString, name: name)
            sections.append(section)
        }
        lists[listID] = sections
        try write(lists)
        ReminderChangeNotifications.committed(.sectionChanged, notify: notify)
        return section
    }

    static func delete(_ id: String, in listID: String) throws {
        try delete([listID: [id]])
    }

    static func delete(_ assignments: [String: Set<String>], notify: Bool = true) throws {
        var lists = try load()
        for (listID, ids) in assignments {
            let list = try ReminderStore.shared.list(id: listID)
            guard list.allowsContentModifications else { throw ReminderProblem.readOnly }
            guard let sections = lists[listID], ids.isSubset(of: sections.map(\.id)) else {
                throw ReminderProblem.missingSection
            }
            lists[listID] = sections.filter { !ids.contains($0.id) }
        }
        guard !assignments.isEmpty else { return }
        try write(lists)
        ReminderChangeNotifications.committed(.sectionChanged, notify: notify)
    }

    static func install(_ names: [String], in listID: String) throws -> [ReminderSection] {
        guard !names.isEmpty else { return [] }
        var lists = try load()
        let sections = names.map { ReminderSection(id: UUID().uuidString, name: $0) }
        lists[listID] = sections
        try write(lists)
        return sections
    }

    static func removeList(_ id: String) throws {
        var lists = try load()
        guard lists.removeValue(forKey: id) != nil else { return }
        try write(lists)
    }

    private static func load() throws -> [String: [ReminderSection]] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return try JSONDecoder().decode([String: [ReminderSection]].self, from: data)
    }

    private static func write(_ sections: [String: [ReminderSection]]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(sections), forKey: key)
    }
}
