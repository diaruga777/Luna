import Foundation

struct ReminderGroup: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var listIDs: [String]

    func retainingOrder(of selected: [String]) -> [String] {
        let retained = Set(selected)
        let existing = Set(listIDs)
        return listIDs.filter(retained.contains) + selected.filter { !existing.contains($0) }
    }
}

@MainActor
enum ReminderGroups {
    private static let key = "reminders.groups"

    static var all: [ReminderGroup] { (try? load()) ?? [] }

    static func group(id: String) throws -> ReminderGroup {
        guard let group = try load().first(where: { $0.id == id }) else { throw ReminderProblem.missingGroup }
        return group
    }

    static func addList(_ listID: String, to group: ReminderGroup, notify: Bool = true) throws {
        var groups = try load()
        guard let index = groups.firstIndex(where: { $0.id == group.id }) else { throw ReminderProblem.missingGroup }
        groups[index].listIDs.append(listID)
        try write(groups)
        ReminderChangeNotifications.committed(.groupChanged, notify: notify)
    }

    @discardableResult
    static func save(name: String, listIDs: [String], editing id: String? = nil, notify: Bool = true) throws -> ReminderGroup {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ReminderProblem.emptyGroupName }

        var groups = try load()
        var seen = Set<String>()
        let listIDs = listIDs.filter { seen.insert($0).inserted }
        for listID in listIDs { _ = try ReminderStore.shared.list(id: listID) }
        for index in groups.indices where groups[index].id != id {
            groups[index].listIDs.removeAll(where: listIDs.contains)
        }
        let group = ReminderGroup(id: id ?? UUID().uuidString, name: name, listIDs: listIDs)
        if let id {
            guard let index = groups.firstIndex(where: { $0.id == id }) else { throw ReminderProblem.missingGroup }
            groups[index] = group
        } else {
            groups.append(group)
        }
        try write(groups)
        ReminderChangeNotifications.committed(.groupChanged, notify: notify)
        return group
    }

    static func delete(_ ids: [String], notify: Bool = true) throws {
        var groups = try load()
        groups.removeAll { ids.contains($0.id) }
        try write(groups)
        if !ids.isEmpty { ReminderChangeNotifications.committed(.groupChanged, notify: notify) }
    }

    static func removeList(_ id: String) throws {
        var groups = try load()
        for index in groups.indices { groups[index].listIDs.removeAll { $0 == id } }
        try write(groups)
    }

    private static func load() throws -> [ReminderGroup] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return try JSONDecoder().decode([ReminderGroup].self, from: data)
    }

    private static func write(_ groups: [ReminderGroup]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(groups), forKey: key)
    }
}
