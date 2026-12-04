import Foundation

struct ReminderStep: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var isComplete = false
}

struct ReminderDetails: Codable, Equatable {
    var isFlagged = false
    var tags: [String] = []
    var steps: [ReminderStep] = []
    var photos: [UUID] = []
    var sectionID: String?
    var alarmID: UUID?

    var isEmpty: Bool { self == Self() }

    static func tags(from text: String) -> [String] {
        var result: [String] = []
        for field in text.split(separator: ",") {
            let tag = field.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty, !result.contains(where: { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame }) else {
                continue
            }
            result.append(tag)
        }
        return result
    }
}

/// EventKit does not expose tags, subtasks, flags or photo attachments. Keep
/// Luna's additions with the app, keyed by the EventKit reminder identifier.
@MainActor
final class ReminderDetailsStore {
    static let shared = ReminderDetailsStore()

    private let folder: URL
    private var state: Result<[String: ReminderDetails], Error>

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Reminder Details")) {
        self.folder = folder
        let index = folder.appending(path: "details.json")
        state = Result {
            guard FileManager.default.fileExists(atPath: index.path) else { return [:] }
            return try JSONDecoder().decode([String: ReminderDetails].self, from: Data(contentsOf: index))
        }
    }

    private var index: [String: ReminderDetails] { (try? state.get()) ?? [:] }

    func details(for id: String?) -> ReminderDetails {
        id.flatMap { index[$0] } ?? ReminderDetails()
    }

    var alarmIDs: [String: UUID] { index.compactMapValues(\.alarmID) }

    func photoURL(for id: UUID) -> URL {
        folder.appending(path: id.uuidString).appendingPathExtension("jpg")
    }

    func save(_ details: ReminderDetails, id: String, replacing oldID: String? = nil,
              newPhotos: [UUID: Data] = [:]) throws {
        let existing = self.details(for: oldID ?? id)
        if details.isEmpty, existing.isEmpty, newPhotos.isEmpty { return }
        var updated = try state.get()
        let oldPhotos = Set((updated[oldID ?? id]?.photos ?? []) + (updated[id]?.photos ?? []))
        if let oldID { updated.removeValue(forKey: oldID) }
        updated[id] = details.isEmpty ? nil : details
        guard updated != index || !newPhotos.isEmpty else { return }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var written: [UUID] = []
        do {
            for (photo, data) in newPhotos where details.photos.contains(photo) {
                try data.write(to: photoURL(for: photo), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                written.append(photo)
            }
            try writeIndex(updated)
        } catch {
            for photo in written { try? FileManager.default.removeItem(at: photoURL(for: photo)) }
            throw error
        }
        for photo in oldPhotos.subtracting(details.photos) {
            try? FileManager.default.removeItem(at: photoURL(for: photo))
        }
    }

    func remove(ids: [String]) throws {
        var updated = try state.get()
        let removed = ids.flatMap { updated.removeValue(forKey: $0)?.photos ?? [] }
        guard updated != index else { return }
        try writeIndex(updated)
        for photo in removed { try? FileManager.default.removeItem(at: photoURL(for: photo)) }
    }

    private func writeIndex(_ values: [String: ReminderDetails]) throws {
        let data = try JSONEncoder().encode(values)
        try data.write(to: folder.appending(path: "details.json"),
                       options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        state = .success(values)
    }
}
