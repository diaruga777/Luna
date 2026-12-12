import XCTest
import LunaMusicFiles
@testable import LunaVaultMacPeer

final class MacPodcastTests: XCTestCase {
    func testMacCommandAcceptsOnlySingleVideoLinks() throws {
        let id = "dQw4w9WgXcQ"
        for url in ["https://youtu.be/\(id)?si=test", "https://www.youtube.com/watch?v=\(id)&list=abc",
                    "https://m.youtube.com/shorts/\(id)"] {
            XCTAssertEqual(try CompanionCommandService.namedCommand("podcast \(url)"), .podcast(id))
        }
        for command in ["", "printf test", "podcast https://example.com/\(id)",
                        "podcast https://youtu.be/\(id) --help", "podcast https://youtu.be@elsewhere.test/\(id)"] {
            XCTAssertThrowsError(try CompanionCommandService.namedCommand(command))
        }
    }

    func testFullVideoDownloadPublishesOnlyTheCompletedFileToVault() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try XCTUnwrap(URL(string: "https://www.tiktok.com/@user/video/123"))
        XCTAssertEqual(try CompanionCommandService.namedCommand("download \(source)"), .download(source))
        for rejected in ["download --help", "download file:///tmp/example.mp4",
                         "download https://127.0.0.1/example.mp4", "download \(source) --exec"] {
            XCTAssertThrowsError(try CompanionCommandService.namedCommand(rejected))
        }
        let job = UUID()
        let executable = URL(fileURLWithPath: "/usr/bin/false")
        let tools = CompanionYouTubeAudio.Toolchain(brew: executable, ytDLP: executable,
            ffmpeg: executable, bin: executable.deletingLastPathComponent())
        let path = try await CompanionVideoDownload.save(source, job: job, root: root, tools: tools) { command in
            XCTAssertEqual(Array(command.arguments.suffix(2)), ["--", source.absoluteString])
            let staging = try XCTUnwrap(command.downloadDirectory)
            XCTAssertTrue(staging.lastPathComponent.hasPrefix("."))
            let output = staging.appendingPathComponent("Fixture.mp4")
            try Data([42]).write(to: output)
            return Data((output.path + "\n").utf8)
        }
        XCTAssertEqual(path, "Downloads/Fixture-\(job.uuidString).mp4")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(path)), Data([42]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Downloads").path),
                       ["Fixture-\(job.uuidString).mp4"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Podcasts").path))
    }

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
        let service = CompanionPodcasts(audio: audio)
        let job = UUID()
        let download = Task { try await service.download(video: "dQw4w9WgXcQ", job: job, vaultRoot: root) { _ in } }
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
        let (completed, digest) = try await download.value
        XCTAssertEqual(digest.count, 32)
        let rediscovered = try await CompanionPodcasts().perform(.init(.podcastCatalog), root: root)
        XCTAssertEqual(rediscovered.podcasts, [completed.file])
        XCTAssertEqual(completed.file.id, partial.id)
        XCTAssertEqual(completed.file.version, partial.version)
        XCTAssertEqual(completed.file.state, .ready)
        let rest = try await service.perform(.init(.podcastRead, path: partial.id, version: partial.version, offset: 3, length: 3), root: root)
        XCTAssertEqual(rest.data, Data("def".utf8))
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

    private func executable(_ name: String, script: String, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
}
