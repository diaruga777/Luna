#if os(macOS)
import Foundation
import LunaMusicFiles
import Darwin

public actor CompanionYouTubeAudio {
    public static let shared = CompanionYouTubeAudio()

    struct Toolchain: Sendable {
        let brew: URL
        let ytDLP: URL
        let ffmpeg: URL
        let bin: URL
    }

    struct Command: Sendable {
        let executable: URL
        let arguments: [String]
        let bin: URL
        var timeout: TimeInterval = 120
        var downloadDirectory: URL?
    }

    struct Metadata: Sendable {
        let title: String
        let author: String?
        let duration: Double?
    }

    private let detector: @Sendable () async -> Toolchain?
    private let runner: @Sendable (Command) async throws -> Data
    private var toolchain: Toolchain?
    private var upgradeTask: Task<Void, Error>?
    private var lastUpgrade = Date.distantPast

    init(detector: @escaping @Sendable () async -> Toolchain? = { await CompanionYouTubeAudio.detect() },
         runner: @escaping @Sendable (Command) async throws -> Data = { try await CompanionYouTubeAudio.run($0) }) {
        self.detector = detector
        self.runner = runner
    }

    @discardableResult public func refreshCapability() async -> Bool {
        toolchain = await detector()
        return toolchain != nil
    }

    func download(video: String, output: FileHandle, metadata: @Sendable (Metadata) async throws -> Void,
                  progress: @Sendable (Double) async -> Void) async throws {
        if toolchain == nil { await refreshCapability() }
        guard let tools = toolchain else { throw MusicFileError("Install yt-dlp and ffmpeg with Homebrew on Luna Mac.") }
        let url = YouTubeAudioURL.canonical(video).absoluteString
        let info = try await withUpgradeRetry(.init(executable: tools.ytDLP,
            arguments: Self.arguments + ["--skip-download", "--dump-single-json", "--", url], bin: tools.bin), tools: tools)
        let details = try Self.metadata(info, video: video)
        try await metadata(details)
        try await Self.transcode(tools: tools, url: url, output: output, progress: progress)
    }

    func downloadVideo(_ url: URL, job: UUID, vaultRoot: URL) async throws -> String {
        if toolchain == nil { await refreshCapability() }
        guard let tools = toolchain else { throw MusicFileError("Install yt-dlp and ffmpeg on Luna Mac.") }
        return try await CompanionVideoDownload.save(url, job: job, root: vaultRoot, tools: tools, run: runner)
    }

    private static let arguments = ["--ignore-config", "--no-plugin-dirs", "--no-playlist", "--no-warnings",
        "--no-progress", "--no-colors", "--socket-timeout", "20", "--retries", "1", "--fragment-retries", "1",
        "--format", "bestaudio[ext=m4a][protocol=https]/bestaudio[protocol=https]"]

    static func metadata(_ data: Data, video: String) throws -> Metadata {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["id"] as? String == video, json["vcodec"] as? String == "none",
              json["is_live"] as? Bool != true else {
            throw MusicFileError("YouTube didn’t provide audio for this video.")
        }
        let duration = (json["duration"] as? NSNumber)?.doubleValue
        return .init(title: String((json["title"] as? String ?? "Podcast").prefix(300)),
            author: (json["channel"] as? String ?? json["uploader"] as? String).map { String($0.prefix(300)) },
            duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
    }

    private static func transcode(tools: Toolchain, url: String, output: FileHandle,
                                  progress: @Sendable (Double) async -> Void) async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let progressURL = scratch.appendingPathComponent("progress")
        let pipe = Pipe()
        let source = Process()
        source.executableURL = tools.ytDLP
        source.arguments = arguments + ["--no-simulate", "--fixup", "never", "--output", "-", "--", url]
        source.standardInput = FileHandle.nullDevice
        source.standardOutput = pipe
        source.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = tools.bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        source.environment = environment
        let encoder = Process()
        encoder.executableURL = tools.ffmpeg
        encoder.arguments = ["-nostdin", "-hide_banner", "-loglevel", "error", "-progress", progressURL.path,
            "-i", "pipe:0", "-vn", "-c:a", "libmp3lame", "-b:a", "128k", "-write_xing", "0", "-f", "mp3", "pipe:1"]
        encoder.standardInput = pipe
        encoder.standardOutput = output
        encoder.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try encoder.run()
        do {
            try source.run()
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
            let deadline = ContinuousClock.now.advanced(by: .seconds(1800))
            while source.isRunning || encoder.isRunning {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw MusicFileError("The download timed out.") }
                let size = try CompanionCommandFiles.info(output.fileDescriptor).st_size
                guard size < 512 * 1024 * 1024 else { throw MusicFileError("The audio is larger than 512 MB.") }
                if let log = try? String(contentsOf: progressURL, encoding: .utf8),
                   let line = log.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("out_time_us=") }),
                   let micros = Double(line.dropFirst("out_time_us=".count)) {
                    await progress(micros / 1_000_000)
                }
                try await Task.sleep(for: .milliseconds(500))
            }
            try Task.checkCancellation()
            guard source.terminationStatus == 0, encoder.terminationStatus == 0 else {
                throw MusicFileError("Luna Mac couldn’t download or convert the audio.")
            }
        } catch {
            for process in [source, encoder] where process.isRunning { kill(process.processIdentifier, SIGKILL) }
            for process in [source, encoder] where process.processIdentifier > 0 { process.waitUntilExit() }
            throw error
        }
    }

    private func withUpgradeRetry(_ command: Command, tools: Toolchain) async throws -> Data {
        do { return try await runner(command) }
        catch {
            try Task.checkCancellation()
            // Share a concurrent upgrade and rate-limit subsequent failures. No
            // install, unpin, sudo, or upgrade of unrelated requested packages.
            if let upgradeTask { try await upgradeTask.value }
            else if Date().timeIntervalSince(lastUpgrade) >= 900 {
                lastUpgrade = Date()
                let runner = self.runner
                let task = Task {
                    _ = try await runner(Command(executable: tools.brew, arguments: ["update"], bin: tools.bin, timeout: 300))
                    _ = try await runner(Command(executable: tools.brew, arguments: ["upgrade", "yt-dlp"], bin: tools.bin, timeout: 600))
                }
                upgradeTask = task
                defer { upgradeTask = nil }
                try await task.value
            }
            try Task.checkCancellation()
            return try await runner(command)
        }
    }
    private static func detect() async -> Toolchain? {
        var candidates = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        candidates += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/brew" }
        for path in Array(NSOrderedSet(array: candidates)) as? [String] ?? candidates {
            guard FileManager.default.isExecutableFile(atPath: path) else { continue }
            let brew = URL(fileURLWithPath: path), bin = brew.deletingLastPathComponent()
            do {
                let installed = try await run(Command(executable: brew, arguments: ["list", "--formula", "--versions", "yt-dlp"], bin: bin, timeout: 10))
                guard String(data: installed, encoding: .utf8)?.split(whereSeparator: \.isWhitespace).first == "yt-dlp" else { continue }
                let prefixData = try await run(Command(executable: brew, arguments: ["--prefix", "yt-dlp"], bin: bin, timeout: 10))
                guard let prefix = String(data: prefixData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), prefix.hasPrefix("/") else { continue }
                // Keep Homebrew's stable opt path: resolving into Cellar here
                // would retry the old executable after a successful upgrade.
                let executable = URL(fileURLWithPath: prefix).appendingPathComponent("bin/yt-dlp")
                guard FileManager.default.isExecutableFile(atPath: executable.path) else { continue }
                _ = try await run(Command(executable: executable, arguments: ["--ignore-config", "--version"], bin: bin, timeout: 10))
                let ffmpeg = bin.appendingPathComponent("ffmpeg")
                guard FileManager.default.isExecutableFile(atPath: ffmpeg.path) else { continue }
                return Toolchain(brew: brew, ytDLP: executable, ffmpeg: ffmpeg, bin: bin)
            } catch { continue }
        }
        return nil
    }
    static func run(_ command: Command) async throws -> Data {
        let worker = Task.detached(priority: .utility) { () async throws -> Data in
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("luna-ytdlp-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            let output = staging.appendingPathComponent("stdout"), errors = staging.appendingPathComponent("stderr")
            _ = FileManager.default.createFile(atPath: output.path, contents: nil)
            _ = FileManager.default.createFile(atPath: errors.path, contents: nil)
            let out = try FileHandle(forWritingTo: output), err = try FileHandle(forWritingTo: errors)
            defer { try? out.close(); try? err.close() }
            let process = Process(); process.executableURL = command.executable; process.arguments = command.arguments
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = command.bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
            environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"; environment["HOMEBREW_NO_ANALYTICS"] = "1"
            environment["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
            process.environment = environment; process.standardOutput = out; process.standardError = err
            process.standardInput = FileHandle.nullDevice
            try Task.checkCancellation(); try process.run()
            let deadline = Date().addingTimeInterval(command.timeout)
            var interrupted = false
            var nextDiskCheck = Date.distantPast
            while process.isRunning {
                let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let errorSize = (try? errors.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let now = Date()
                var exceedsStorage = false
                if let directory = command.downloadDirectory, now >= nextDiskCheck {
                    exceedsStorage = CompanionVideoDownload.exceedsStorage(in: directory)
                    nextDiskCheck = now.addingTimeInterval(1)
                }
                if Task.isCancelled || now > deadline || size > 4 * 1024 * 1024 || errorSize > 1024 * 1024 || exceedsStorage {
                    interrupted = true; process.terminate()
                    try? await Task.sleep(for: .milliseconds(200))
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            process.waitUntilExit(); try Task.checkCancellation()
            guard !interrupted, process.terminationStatus == 0 else {
                // Do not send signed media URLs, headers or tool diagnostics to
                // the phone/UI. yt-dlp output is diagnostic data, not copy.
                throw MusicFileError(command.downloadDirectory == nil
                    ? "YouTube audio couldn’t be fetched on the Mac. Try again later."
                    : "Luna Mac couldn’t download the file.")
            }
            return try Data(contentsOf: output)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
}

enum YouTubeAudioURL {
    /// Strip sharing/tracking/playlist parameters and pass only a canonical
    /// single-video URL to the executable. No shell or arbitrary-site input.
    static func videoID(_ input: String) -> String? {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        let id: String?
        if ["youtu.be", "www.youtu.be"].contains(host), parts.count == 1 { id = parts.first }
        else if ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com", "www.youtube-nocookie.com"].contains(host) {
            if parts == ["watch"] {
                id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value
            } else if parts.count == 2, ["shorts", "live", "embed", "v"].contains(parts[0]) { id = parts[1] }
            else { id = nil }
        } else { id = nil }
        guard let id, id.utf8.count == 11,
              id.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return id
    }
    static func canonical(_ id: String) -> URL { URL(string: "https://www.youtube.com/watch?v=\(id)")! }

}
#endif
