import XCTest
import MediaTools
import LunaMusicFiles
@testable import LunaVaultMacPeer
@testable import VideoCommand

final class VideoCommandTests: XCTestCase {
    func testFullVideoDownloadPublishesOnlyTheCompletedFileToVault() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        var registry = CompanionCommandRegistry()
        VideoCommand.register(in: &registry)
        let source = try XCTUnwrap(URL(string: "https://www.tiktok.com/@user/video/123"))
        XCTAssertNoThrow(try registry.prepare("download \(source)"))
        for rejected in ["download --help", "download file:///tmp/example.mp4",
                         "download https://127.0.0.1/example.mp4", "download \(source) --exec"] {
            XCTAssertThrowsError(try registry.prepare(rejected))
        }
        let job = UUID()
        let executable = URL(fileURLWithPath: "/usr/bin/false")
        let tools = MediaTools.Toolchain(brew: executable, ytDLP: executable,
            ffmpeg: executable, bin: executable.deletingLastPathComponent())
        let path = try await VideoCommand.save(source, job: job, root: root, tools: tools) { command in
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

    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
}
