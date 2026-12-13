import XCTest
import MediaTools
import LunaMusicFiles
@testable import LunaVaultMacPeer
@testable import PodcastCommand

final class PodcastCommandTests: XCTestCase {
    func testMacCommandAcceptsOnlySingleVideoLinks() throws {
        var registry = CompanionCommandRegistry()
        PodcastCommand.register(in: &registry)
        let id = "dQw4w9WgXcQ"
        for url in ["https://youtu.be/\(id)?si=test", "https://www.youtube.com/watch?v=\(id)&list=abc",
                    "https://m.youtube.com/shorts/\(id)"] {
            XCTAssertNoThrow(try registry.prepare("podcast \(url)"))
            XCTAssertEqual(YouTubeAudioURL.videoID(url), id)
        }
        for command in ["", "printf test", "podcast https://example.com/\(id)",
                        "podcast https://youtu.be/\(id) --help", "podcast https://youtu.be@elsewhere.test/\(id)"] {
            XCTAssertThrowsError(try registry.prepare(command))
        }
    }

    func testInProgressBytesBecomeReadyWithoutChangingVersion() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try executable("source", script: """
        printf abc
        /bin/sleep 2
        printf def
        """, in: root)
        let encoder = try executable("encoder", script: "exec /bin/cat", in: root)
        let audio = CompanionYouTubeAudio(detector: {
            .init(brew: URL(fileURLWithPath: "/usr/bin/false"), ytDLP: source, ffmpeg: encoder, bin: root)
        }, runner: { _ in
            Data(#"{"id":"dQw4w9WgXcQ","title":"Episode","duration":2,"vcodec":"none"}"#.utf8)
        })
        let service = CompanionPodcasts.shared
        var registry = CompanionCommandRegistry()
        PodcastCommand.register(in: &registry, audio: audio)
        let invoke = try XCTUnwrap(registry.prepareIfRegistered("podcast https://youtu.be/dQw4w9WgXcQ"))
        let job = UUID()
        let download = Task { try await invoke(.init(id: job, root: root, report: { _ in })) }
        defer { download.cancel() }
        var pending: MacPodcastFile?
        for _ in 0..<40 {
            let catalog = try await service.perform(.init(.podcastCatalog), root: root)
            if let item = catalog.podcasts?.first, item.state == .downloading, item.size == 3 { pending = item; break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let partial = try XCTUnwrap(pending)
        let block = try await service.perform(.init(.podcastRead, path: partial.id, version: partial.version, length: 3), root: root)
        XCTAssertEqual(block.data, Data("abc".utf8))
        let result = try await download.value
        XCTAssertEqual(result.text, "Saved to Podcasts.")
        let file = try XCTUnwrap(result.files.first)
        XCTAssertEqual(file.artifact.name, "Episode.mp3")
        XCTAssertEqual(file.artifact.digest.count, 32)
        let input = try await file.location.open(in: root)
        defer { try? input.close() }
        XCTAssertEqual(try input.readToEnd(), Data("abcdef".utf8))
        let rediscovered = try await CompanionPodcasts().perform(.init(.podcastCatalog), root: root)
        let completed = try XCTUnwrap(rediscovered.podcasts?.first)
        XCTAssertEqual(completed.id, partial.id)
        XCTAssertEqual(completed.version, partial.version)
        XCTAssertEqual(completed.state, .ready)
        let rest = try await service.perform(.init(.podcastRead, path: partial.id, version: partial.version, offset: 3, length: 3), root: root)
        XCTAssertEqual(rest.data, Data("def".utf8))
    }

    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func executable(_ name: String, script: String, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
}
