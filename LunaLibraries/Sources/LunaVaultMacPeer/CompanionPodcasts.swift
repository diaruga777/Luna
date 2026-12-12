#if os(macOS)
import Darwin
import Foundation
import LunaMusicFiles
import LunaVaultBEP

/// Staging and the published episode use the same append-only byte stream.
actor CompanionPodcasts {
    static let shared = CompanionPodcasts()
    static let folder = "Podcasts"
    private static let extensions = MusicFileProtocol.extensions.subtracting(["mp4"])

    struct Episode: Codable, Sendable {
        let file: MacPodcastFile
        let stamp: String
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

    private let audio: CompanionYouTubeAudio
    private var lastSweep: [String: Date] = [:]
    private var active: [String: [UUID: Pending]] = [:]
    private var pages: [String: [Page]] = [:]

    init(audio: CompanionYouTubeAudio = .shared) { self.audio = audio }

    func perform(_ request: MusicFileRequest, root: URL) async throws -> MusicFileResponse {
        let root = try await directory(root)
        let files = try CompanionCommandFiles(root)
        switch request.operation {
        case .podcastCatalog:
            guard request.offset >= 0 else { throw MusicFileError("Invalid podcast page.") }
            let page: Page
            if request.offset == 0 {
                sweepPartials(root: root, files: files)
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
                guard current.st_mode & S_IFMT == S_IFREG, Self.stamp(current) == item.stamp else {
                    throw MusicFileError("The podcast file changed on the Mac.")
                }
                guard unlinkat(parent, name, 0) == 0 || errno == ENOENT else { throw CompanionCommandFiles.ioError() }
            }
            files.remove(Self.sidecar(item.path))
            return .init()
        default: throw MusicFileError("Invalid podcast request.")
        }
    }

    func download(video: String, job: UUID, vaultRoot: URL,
                  status: @Sendable (String) async -> Void) async throws -> (Episode, Data) {
        let root = try await directory(vaultRoot)
        let files = try CompanionCommandFiles(root)
        let partial = ".\(job).part"
        let output = try files.openFile(partial, flags: O_WRONLY | O_CREAT | O_EXCL)
        defer {
            try? output.close()
            files.remove(partial)
        }
        let filename = "\(job).mp3"
        let began = Date()
        let initial = MacPodcastFile(id: Self.id(filename), version: job.uuidString, title: "Podcast",
            filename: filename, createdAt: began, size: 0, state: .downloading)
        active[root.path, default: [:]][job] = Pending(file: initial, partial: partial)
        do {
            await status("Preparing audio…")
            try await audio.download(video: video, output: output) { metadata in
                await self.describe(root: root.path, job: job, metadata: metadata)
                await status("Downloading audio…")
            } progress: { seconds in
                if let fraction = await self.progress(root: root.path, job: job, seconds: seconds) {
                    await status("Downloading audio · \(Int(fraction * 100))%")
                }
            }
            try Task.checkCancellation()
            try output.synchronize()
            let info = try CompanionCommandFiles.info(output.fileDescriptor)
            guard (1...512 * 1024 * 1024).contains(info.st_size),
                  var item = active[root.path]?[job]?.file else { throw MusicFileError("No playable audio was downloaded.") }
            item.state = .ready
            item.progress = 1
            item.size = info.st_size
            let input = try files.openFile(partial)
            let digestTask = Task.detached(priority: .utility) {
                defer { try? input.close() }
                return try CompanionCommandFiles.digest(input)
            }
            let (size, digest) = try await withTaskCancellationHandler {
                try await digestTask.value
            } onCancel: { digestTask.cancel() }
            try Task.checkCancellation()
            guard size == info.st_size else { throw MusicFileError("The staged podcast file changed.") }
            let episode = Episode(file: item, stamp: Self.stamp(info))
            let metadata = try files.openFile(Self.sidecar(filename), flags: O_WRONLY | O_CREAT | O_EXCL)
            do {
                try metadata.write(contentsOf: JSONEncoder().encode(episode))
                try metadata.synchronize()
                try metadata.close()
                try files.publish(partial, as: filename)
            } catch {
                try? metadata.close()
                files.remove(Self.sidecar(filename))
                throw error
            }
            active[root.path]?[job] = nil
            return (episode, digest)
        } catch {
            active[root.path]?[job]?.file.state = .failed
            active[root.path]?[job]?.file.error = error is CancellationError ? "Download cancelled." : "Luna Mac couldn’t finish the download."
            active[root.path]?[job]?.file.size = nil
            Task {
                try? await Task.sleep(for: .seconds(300))
                active[root.path]?[job] = nil
            }
            throw error
        }
    }

    func open(_ episode: Episode, vaultRoot: URL) async throws -> FileHandle {
        let root = try await directory(vaultRoot)
        let input = try CompanionCommandFiles(root).openFile(episode.file.filename)
        do { try verify(input, stamp: episode.stamp) }
        catch { try? input.close(); throw error }
        return input
    }

    private func describe(root: String, job: UUID, metadata: CompanionYouTubeAudio.Metadata) {
        guard let old = active[root]?[job]?.file else { return }
        active[root]?[job]?.file = .init(id: old.id, version: old.version, title: metadata.title,
            author: metadata.author, filename: old.filename, createdAt: old.createdAt,
            size: old.size, duration: metadata.duration, state: .downloading)
    }

    private func progress(root: String, job: UUID, seconds: Double) -> Double? {
        guard let duration = active[root]?[job]?.file.duration else { return nil }
        let value = min(0.99, max(0, seconds / duration))
        active[root]?[job]?.file.progress = value
        return value
    }

    private func directory(_ vaultRoot: URL) async throws -> URL {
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
        let stamp = Self.stamp(info)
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
        guard try Self.stamp(CompanionCommandFiles.info(input.fileDescriptor)) == stamp else {
            throw MusicFileError("The podcast file changed on the Mac.")
        }
    }

    private func sweepPartials(root: URL, files: CompanionCommandFiles) {
        let now = Date()
        guard now.timeIntervalSince(lastSweep[root.path] ?? .distantPast) > 600 else { return }
        lastSweep[root.path] = now
        let urls = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in urls {
            let name = url.lastPathComponent
            guard name.hasPrefix("."), name.hasSuffix(".part"),
                  let job = UUID(uuidString: String(name.dropFirst().dropLast(5))),
                  active[root.path]?[job] == nil,
                  let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) > 3600 else { continue }
            files.remove(name)
        }
    }

    private static func id(_ name: String) -> String { MusicFileProtocol.key(name) }

    private static func sidecar(_ name: String) -> String { ".\(id(name)).json" }

    private static func stamp(_ info: stat) -> String {
        let birth = info.st_birthtimespec
        let changed = info.st_mtimespec
        return "\(info.st_dev):\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec):\(changed.tv_sec):\(changed.tv_nsec):\(info.st_size)"
    }
}
#endif
