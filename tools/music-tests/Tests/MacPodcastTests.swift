import XCTest
import LunaMusicFiles
@testable import LunaVaultMacPeer

final class MacPodcastTests: XCTestCase {
    func testFolderReadAndIdempotentVersionCheckedDeletion() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = CompanionMusicLibrary(vaultRoot: root)
        let empty = try await service.perform(.init(.podcastCatalog))
        XCTAssertEqual(empty.podcasts, [])
        let folder = root.appendingPathComponent("Podcasts")
        let episode = folder.appendingPathComponent("Episode.mp3")
        let outside = root.appendingPathComponent("External.mp3")
        try Data("external".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Alias.mp3"), withDestinationURL: outside)
        try write("original", to: episode)
        let first = try await service.perform(.init(.podcastCatalog))
        let original = try XCTUnwrap(first.podcasts?.first)
        XCTAssertEqual(first.podcasts?.count, 1)
        let data = try await service.perform(.init(.podcastRead, path: original.id, version: original.version, offset: 3, length: 3))
        XCTAssertEqual(data.data, Data("gin".utf8))
        try write("replacement", to: episode)
        do {
            _ = try await service.perform(.init(.podcastDelete, path: original.id, version: original.version))
            XCTFail("A stale deletion removed a replacement")
        } catch {}
        let second = try await service.perform(.init(.podcastCatalog))
        let replacement = try XCTUnwrap(second.podcasts?.first)
        XCTAssertEqual(replacement.id, original.id)
        XCTAssertNotEqual(replacement.version, original.version)
        let deletion = MusicFileRequest(.podcastDelete, path: replacement.id, version: replacement.version)
        _ = try await service.perform(deletion)
        _ = try await service.perform(deletion)
        XCTAssertFalse(FileManager.default.fileExists(atPath: episode.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func write(_ contents: String, to url: URL) throws {
        try Data(contents.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: url.path)
    }
}
