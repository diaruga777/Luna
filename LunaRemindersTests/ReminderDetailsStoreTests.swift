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
