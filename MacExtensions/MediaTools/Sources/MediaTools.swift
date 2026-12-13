import Foundation
import Darwin
import LunaMusicFiles
import LunaVaultBEP

public enum MediaTools {
    public struct Toolchain: Sendable {
        public let brew: URL
        public let ytDLP: URL
        public let ffmpeg: URL
        public let bin: URL

        public init(brew: URL, ytDLP: URL, ffmpeg: URL, bin: URL) {
            self.brew = brew
            self.ytDLP = ytDLP
            self.ffmpeg = ffmpeg
            self.bin = bin
        }
    }

    public struct Command: Sendable {
        public let executable: URL
        public let arguments: [String]
        public let bin: URL
        public var timeout: TimeInterval = 120
        public var downloadDirectory: URL?

        public init(executable: URL, arguments: [String], bin: URL, timeout: TimeInterval = 120,
                    downloadDirectory: URL? = nil) {
            self.executable = executable
            self.arguments = arguments
            self.bin = bin
            self.timeout = timeout
            self.downloadDirectory = downloadDirectory
        }
    }

    public static func detect() async -> Toolchain? {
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

    public static func run(_ command: Command) async throws -> Data {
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
                    exceedsStorage = Self.exceedsStorage(in: directory)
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
                throw MusicFileError("Luna Mac couldn’t download the file.")
            }
            return try Data(contentsOf: output)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private static func exceedsStorage(in directory: URL) -> Bool {
        let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let capacity, capacity < 512 * 1024 * 1024 { return true }
        let keys: Set<URLResourceKey> = [.fileSizeKey]
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        let size = entries.reduce(Int64(0)) {
            $0 + Int64((try? $1.resourceValues(forKeys: keys).fileSize) ?? 0)
        }
        return size > 2 * VaultMacCommand.fileLimit
    }
}
