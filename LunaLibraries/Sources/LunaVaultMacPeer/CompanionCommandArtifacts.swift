#if os(macOS)
import Foundation
import LunaVaultBEP

enum CompanionCommandArtifacts {
    typealias Command = VaultMacCommand

    struct Collection: Sendable {
        var outputs: [Command.Artifact] = []
        var logs: [Command.Artifact] = []
        var missing: [String] = []
        var result: String?
        var limited = false
    }

    static func collect(files: CompanionCommandFiles, manifest: Command.Manifest,
                        finalLine: String, available: Int64) -> Collection {
        var result = Collection()
        var remaining = available
        var seen: [FileIdentity: Command.Artifact] = [:]

        func snapshot(_ handle: FileHandle, name: String) throws -> Command.Artifact {
            defer { try? handle.close() }
            let stat = try CompanionCommandFiles.info(handle.fileDescriptor)
            let identity = FileIdentity(device: stat.st_dev, inode: stat.st_ino)
            if let existing = seen[identity] { return existing }
            guard stat.st_size <= remaining else { throw Command.Failure("Command output reached its storage limit.") }
            let id = UUID()
            let temporary = "artifacts/\(id).part"
            let target = "artifacts/\(id)"
            defer { files.remove(temporary) }
            let copy = try files.openFile(temporary, flags: O_CREAT | O_EXCL | O_WRONLY, createParent: true)
            let (size, hash) = try CompanionCommandFiles.digest(handle, limit: remaining, writing: copy)
            try copy.close()
            try files.publish(temporary, as: target)
            remaining -= size
            let artifact = Command.Artifact(id: id, name: name, size: size, digest: hash)
            seen[identity] = artifact
            return artifact
        }

        func appendOutput(_ handle: FileHandle, name: String) throws {
            let item = try snapshot(handle, name: name)
            if !result.outputs.contains(where: { $0.id == item.id }) { result.outputs.append(item) }
        }

        for path in manifest.outputs {
            guard let input = try? files.openFile("work/outputs/" + path) else {
                result.missing.append(path)
                continue
            }
            do { try appendOutput(input, name: (path as NSString).lastPathComponent) }
            catch { result.missing.append(path); result.limited = true }
        }

        let cwd = files.url.appendingPathComponent("work", isDirectory: true)
        for path in candidates(in: finalLine).prefix(32) {
            guard !Task.isCancelled, let url = fileURL(path, cwd: cwd),
                  let input = try? openCandidate(url, files: files) else { continue }
            do { try appendOutput(input, name: url.lastPathComponent) }
            catch { result.limited = true }
        }

        if let file = try? files.openFile("work/result.txt") {
            defer { try? file.close() }
            if let data = try? file.read(upToCount: 32 * 1024 + 1) {
                result.result = String(data: data, encoding: .utf8)
                if data.count > 32 * 1024 { result.limited = true; result.result = nil }
            } else { result.result = "" }
        }

        for (path, name) in [("console.txt", "Console.txt"), ("transcript.bin", "Transcript.bin"),
                             ("stdout", "stdout"), ("stderr", "stderr")] {
            guard let input = try? files.openFile("logs/" + path) else { continue }
            // Logs already live in the immutable job area, so do not copy them.
            defer { try? input.close() }
            guard let (size, hash) = try? CompanionCommandFiles.digest(input) else { continue }
            let id = UUID()
            // Store a regular hard link in the same opaque artifact namespace.
            do {
                try files.parent(of: "artifacts/\(id)", create: true) { destination, name in
                    try files.parent(of: "logs/" + path) { origin, leaf in
                        guard linkat(origin, leaf, destination, name, 0) == 0 else { throw CompanionCommandFiles.ioError() }
                    }
                }
                result.logs.append(Command.Artifact(id: id, name: name, size: size, digest: hash))
            } catch { result.limited = true }
        }
        return result
    }

    private struct FileIdentity: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    private static func openCandidate(_ url: URL, files: CompanionCommandFiles) throws -> FileHandle {
        let prefix = files.url.standardizedFileURL.path + "/"
        if url.path.hasPrefix(prefix) { return try files.openFile(String(url.path.dropFirst(prefix.count))) }
        if url.resolvingSymlinksInPath().path.hasPrefix(prefix) { throw Command.Failure("An output uses a workspace alias.") }
        return try CompanionCommandFiles.absoluteFile(url)
    }

    static func fileURL(_ spelling: String, cwd: URL) -> URL? {
        guard !spelling.isEmpty, spelling.utf8.count <= 4096,
              !spelling.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        if spelling.lowercased().hasPrefix("file://") {
            guard let url = URL(string: spelling), url.isFileURL, url.query == nil, url.fragment == nil,
                  url.user == nil, url.password == nil, url.port == nil,
                  url.host?.lowercased() == nil || url.host?.lowercased() == "" || url.host?.lowercased() == "localhost"
            else { return nil }
            return URL(fileURLWithPath: url.path).standardizedFileURL
        }
        guard !spelling.contains("://") else { return nil }
        if spelling.hasPrefix("/") { return URL(fileURLWithPath: spelling).standardizedFileURL }
        if spelling.hasPrefix("~/") {
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(String(spelling.dropFirst(2))).standardizedFileURL
        }
        return cwd.appendingPathComponent(spelling).standardizedFileURL
    }

    static func candidates(in line: String) -> [String] {
        let line = line.trimmingCharacters(in: .whitespaces)
        var paths = [line]
        var token = ""
        var quote: Character?
        var quoted = false
        var escaping = false
        func flush() {
            if !token.isEmpty, quoted || ["/", "./", "../", "~/", "file://"].contains(where: { token.hasPrefix($0) }) {
                paths.append(token)
            }
            token = ""; quoted = false
        }
        for char in line {
            if escaping { token.append(char); escaping = false; continue }
            if let delimiter = quote {
                if char == delimiter { quote = nil }
                else if delimiter == "\"" && char == "\\" { escaping = true }
                else { token.append(char) }
            } else if char == "\\" { escaping = true }
            else if (char == "'" || char == "\"") && (token.isEmpty || quoted) { quote = char; quoted = true }
            else if char.isWhitespace { flush() }
            else { token.append(char) }
        }
        if quote == nil { flush() }
        return paths
    }
}
#endif
