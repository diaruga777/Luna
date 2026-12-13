#if os(macOS)
import Darwin
import Foundation
import LunaMusicFiles
import LunaVaultBEP

/// Catalog of audio files in the shared folder, including any in-progress copies.
public actor CompanionPodcasts {
    public static let shared = CompanionPodcasts()
    public static let folder = "Podcasts"
    private static let extensions = MusicFileProtocol.extensions.subtracting(["mp4"])

    public struct Episode: Codable, Sendable {
        public let file: MacPodcastFile
        public let stamp: String

        public init(file: MacPodcastFile, stamp: String) {
            self.file = file
            self.stamp = stamp
        }
    }

    private struct Pending {
        var file: MacPodcastFile
        let partial: String
    }

    private struct Page {
        let generation: String
        let files: [MacPodcastFile]
        let created: Date
    }

    private var active: [String: [UUID: Pending]] = [:]
    private var pages: [String: [Page]] = [:]

    public init() {}

    public func pending(in directory: String, id: UUID) -> MacPodcastFile? {
        active[directory]?[id]?.file
    }

    public func setPending(_ file: MacPodcastFile?, in directory: String, id: UUID, path: String) {
        active[directory, default: [:]][id] = file.map { Pending(file: $0, partial: path) }
    }

    func perform(_ request: MusicFileRequest, root: URL) async throws -> MusicFileResponse {
        let root = try await directory(root)
        let files = try CompanionCommandFiles(root)
        switch request.operation {
        case .podcastCatalog:
            guard request.offset >= 0 else { throw MusicFileError("Invalid podcast page.") }
            let page: Page
            if request.offset == 0 {
                let entries = try catalog(root: root, files: files)
                let now = Date()
                if let last = pages[root.path]?.last, last.files == entries {
                    page = last
                } else {
                    page = Page(generation: UUID().uuidString, files: entries, created: now)
                    let retained = (pages[root.path] ?? []).filter { now.timeIntervalSince($0.created) < 60 }.suffix(15)
                    pages[root.path] = Array(retained) + [page]
                }
            } else {
                guard let match = pages[root.path]?.first(where: { $0.generation == request.generation }) else {
                    throw MusicFileError("The podcast folder changed. Refresh it again.")
                }
                page = match
            }
            let start = Int(min(request.offset, Int64(page.files.count)))
            let end = min(start + MusicFileProtocol.pageSize, page.files.count)
            return .init(nextOffset: end < page.files.count ? Int64(end) : nil, generation: page.generation,
                podcasts: Array(page.files[start..<end]))
        case .podcastRead:
            guard request.offset >= 0, (1...MusicFileProtocol.chunkSize).contains(request.length),
                  let item = try find(request.path, root: root, files: files), item.file.version == request.version,
                  let size = item.file.size, request.offset <= size,
                  Int64(request.length) <= size - request.offset else {
                throw MusicFileError("The podcast file or requested range is unavailable.")
            }
            let input = try files.openFile(item.path)
            defer { try? input.close() }
            try verify(input, stamp: item.stamp)
            try input.seek(toOffset: UInt64(request.offset))
            let data = try input.read(upToCount: request.length) ?? Data()
            guard data.count == request.length else { throw MusicFileError("The podcast transfer was interrupted.") }
            try verify(input, stamp: item.stamp)
            return .init(data: data)
        case .podcastDelete:
            guard let item = try find(request.path, root: root, files: files) else { return .init() }
            guard item.file.version == request.version, item.file.state == .ready else {
                throw MusicFileError("The podcast file changed on the Mac.")
            }
            try files.parent(of: item.path) { parent, name in
                var current = stat()
                guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
                    if errno == ENOENT { return }
                    throw CompanionCommandFiles.ioError()
                }
                guard current.st_mode & S_IFMT == S_IFREG, CompanionCommandFiles.stamp(current) == item.stamp else {
                    throw MusicFileError("The podcast file changed on the Mac.")
                }
                guard unlinkat(parent, name, 0) == 0 || errno == ENOENT else { throw CompanionCommandFiles.ioError() }
            }
            files.remove(Self.sidecar(item.path))
            return .init()
        default: throw MusicFileError("Invalid podcast request.")
        }
    }

    public func directory(_ vaultRoot: URL) async throws -> URL {
        let resolved = vaultRoot.resolvingSymlinksInPath()
        try await CompanionFileAccess.shared.checkDirectory(resolved)
        let access = try CompanionCommandFiles(resolved)
        try access.parent(of: Self.folder) { parent, name in
            guard mkdirat(parent, name, 0o700) == 0 || errno == EEXIST else {
                throw CompanionCommandFiles.ioError()
            }
        }
        return resolved.appendingPathComponent(Self.folder, isDirectory: true)
    }

    private typealias Entry = (file: MacPodcastFile, path: String, stamp: String?)

    private func catalog(root: URL, files: CompanionCommandFiles) throws -> [MacPodcastFile] {
        let stored = try filenames(root).compactMap { try ready($0, files: files)?.file }
        let pending = (active[root.path] ?? [:]).values.map { partial($0, files: files).file }
        return (stored + pending).sorted {
            $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
        }
    }

    private func find(_ id: String, root: URL, files: CompanionCommandFiles) throws -> Entry? {
        if let pending = active[root.path]?.values.first(where: { $0.file.id == id }) {
            return partial(pending, files: files)
        }
        guard let name = try filenames(root).first(where: { Self.id($0) == id }) else { return nil }
        return try ready(name, files: files)
    }

    private func filenames(_ root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).filter { name in
            !name.hasPrefix(".") && Self.extensions.contains((name as NSString).pathExtension.lowercased())
        }
    }

    private func partial(_ pending: Pending, files: CompanionCommandFiles) -> Entry {
        var file = pending.file
        if file.state == .downloading, let input = try? files.openFile(pending.partial) {
            file.size = try? CompanionCommandFiles.info(input.fileDescriptor).st_size
            try? input.close()
        }
        return (file, pending.partial, nil)
    }

    private func ready(_ name: String, files: CompanionCommandFiles) throws -> Entry? {
        guard let input = try? files.openFile(name) else { return nil }
        defer { try? input.close() }
        let info = try CompanionCommandFiles.info(input.fileDescriptor)
        guard info.st_size > 0 else { return nil }
        let stamp = CompanionCommandFiles.stamp(info)
        if let handle = try? files.openFile(Self.sidecar(name)) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 8192),
               let existing = try? JSONDecoder().decode(Episode.self, from: data),
               existing.stamp == stamp, existing.file.id == Self.id(name), existing.file.filename == name {
                return (existing.file, name, stamp)
            }
        }
        let modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
        // Give ordinary Finder copies a brief window to finish writing.
        guard Date().timeIntervalSince(modified) >= 3 else { return nil }
        let item = MacPodcastFile(id: Self.id(name), version: MusicFileProtocol.key(stamp),
            title: (name as NSString).deletingPathExtension, filename: name,
            createdAt: modified, size: info.st_size, state: .ready)
        return (item, name, stamp)
    }

    private func verify(_ input: FileHandle, stamp: String?) throws {
        guard let stamp else { return }
        guard try CompanionCommandFiles.stamp(CompanionCommandFiles.info(input.fileDescriptor)) == stamp else {
            throw MusicFileError("The podcast file changed on the Mac.")
        }
    }

    public static func id(_ name: String) -> String { MusicFileProtocol.key(name) }

    public static func sidecar(_ name: String) -> String { ".\(id(name)).json" }
}
#endif
