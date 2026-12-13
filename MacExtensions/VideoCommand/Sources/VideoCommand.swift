import MediaTools
import LunaVaultMacPeer
import Darwin
import Foundation
import LunaMusicFiles
import LunaVaultBEP

public enum VideoCommand {
    public static func register(in registry: inout CompanionCommandRegistry) {
        registry.register("download", parse: { arguments in
            guard arguments.count == 1, let url = source(arguments[0]) else {
                throw VaultMacCommand.Failure("This download link is unsupported or invalid.")
            }
            return url
        }) { url, context in
            guard let tools = await MediaTools.detect() else {
                throw MusicFileError("Install yt-dlp and ffmpeg on Luna Mac.")
            }
            let path = try await save(url, job: context.id, root: context.root, tools: tools) {
                try await MediaTools.run($0)
            }
            return .init(text: path)
        }
    }

    private static let providers = [
        "youtube.com", "youtu.be", "youtube-nocookie.com",
        "instagram.com", "instagr.am", "tiktok.com", "facebook.com", "fb.watch", "fb.com",
        "reddit.com", "redd.it", "v.redd.it", "x.com", "twitter.com", "bsky.app",
    ]
    private static let directExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv", "avi", "flv", "wmv", "mpeg", "mpg",
        "m3u8", "mpd", "ts", "3gp", "ogv",
    ]

    static func source(_ value: String) -> URL? {
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(), host.contains("."), !host.hasSuffix("."),
              !host.hasSuffix(".local"), host.last?.isNumber == false else { return nil }
        guard providers.contains(where: { host == $0 || host.hasSuffix("." + $0) })
                || directExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    static func save(_ url: URL, job: UUID, root: URL, tools: MediaTools.Toolchain,
                     run: @Sendable (MediaTools.Command) async throws -> Data) async throws -> String {
        let root = root.resolvingSymlinksInPath()
        let files = try CompanionCommandFiles(root)
        let stagingName = ".download-" + job.uuidString
        let stagingPath = "Downloads/" + stagingName
        let staging = root.appendingPathComponent(stagingPath, isDirectory: true)
        try files.parent(of: stagingPath, create: true) { parent, name in
            guard mkdirat(parent, name, 0o700) == 0 else { throw CompanionCommandFiles.ioError() }
        }
        defer { try? FileManager.default.removeItem(at: staging) }

        let data = try await run(.init(executable: tools.ytDLP, arguments: [
            "--ignore-config", "--no-plugin-dirs", "--no-playlist", "--no-progress", "--no-colors",
            "--socket-timeout", "20", "--retries", "1", "--fragment-retries", "1",
            "--ffmpeg-location", tools.ffmpeg.path, "--max-filesize", String(VaultMacCommand.fileLimit),
            "--no-simulate", "--restrict-filenames", "--trim-filenames", "120",
            "--format", "bv*+ba/b/bv", "--print", "after_move:filepath",
            "--output", staging.appendingPathComponent("%(title)s-%(autonumber)s.%(ext)s").path,
            "--", url.absoluteString,
        ], bin: tools.bin, timeout: 3600, downloadDirectory: staging))

        try Task.checkCancellation()
        let paths = (String(data: data, encoding: .utf8) ?? "").split(whereSeparator: \.isNewline)
        guard paths.count == 1, let path = paths.first else {
            throw MusicFileError("Luna Mac couldn’t find a completed download.")
        }
        let output = URL(fileURLWithPath: String(path))
        guard output.deletingLastPathComponent().standardizedFileURL.path == staging.standardizedFileURL.path else {
            throw MusicFileError("The downloaded file is outside its download folder.")
        }
        let name = output.deletingPathExtension().lastPathComponent + "-" + job.uuidString
        let destination = "Downloads/" + name + "." + output.pathExtension
        let relative = stagingPath + "/" + output.lastPathComponent
        let handle = try files.openFile(relative)
        defer { try? handle.close() }
        let size = try CompanionCommandFiles.info(handle.fileDescriptor).st_size
        guard size > 0, size <= VaultMacCommand.fileLimit else {
            throw MusicFileError("The downloaded file is empty or too large.")
        }
        try files.publish(relative, as: destination)
        return destination
    }
}
