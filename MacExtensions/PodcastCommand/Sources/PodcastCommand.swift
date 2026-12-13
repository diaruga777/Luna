import Foundation
import Darwin
import LunaVaultBEP
import LunaVaultMacPeer
import LunaMusicFiles
import MediaTools

public enum PodcastCommand {
    public static func register(in registry: inout CompanionCommandRegistry, audio: CompanionYouTubeAudio = .shared) {
        registry.register("podcast", parse: { arguments in
            guard arguments.count == 1, let video = YouTubeAudioURL.videoID(arguments[0]) else {
                throw VaultMacCommand.Failure("Enter one valid YouTube link.")
            }
            return video
        }) { video, context in
            let (episode, digest) = try await CompanionPodcasts.shared.download(
                video: video, job: context.id, vaultRoot: context.root, audio: audio, status: context.report)
            let artifact = VaultMacCommand.Artifact(id: context.id, name: artifactName(episode.file.title),
                size: episode.file.size ?? 0, digest: digest)
            return .init(text: "Saved to Podcasts.", files: [
                .init(artifact: artifact, path: CompanionPodcasts.folder + "/" + episode.file.filename, stamp: episode.stamp)
            ])
        }
    }

    private static func artifactName(_ title: String) -> String {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        let safe = title.components(separatedBy: invalid).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String((safe.isEmpty ? "Podcast" : safe).prefix(60)) + ".mp3"
    }
}

extension CompanionPodcasts {
    func download(video: String, job: UUID, vaultRoot: URL, audio: CompanionYouTubeAudio,
                  status: @Sendable (String) async -> Void) async throws -> (Episode, Data) {
        let root = try await directory(vaultRoot)
        let files = try CompanionCommandFiles(root)
        sweepPartials(root: root, files: files)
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
        setPending(initial, in: root.path, id: job, path: partial)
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
                  var item = pending(in: root.path, id: job) else { throw MusicFileError("No playable audio was downloaded.") }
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
            let episode = Episode(file: item, stamp: CompanionCommandFiles.stamp(info))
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
            setPending(nil, in: root.path, id: job, path: partial)
            return (episode, digest)
        } catch {
            var failure = pending(in: root.path, id: job) ?? initial
            failure.state = .failed
            failure.error = error is CancellationError ? "Download cancelled." : "Luna Mac couldn’t finish the download."
            failure.size = nil
            setPending(failure, in: root.path, id: job, path: partial)
            Task {
                try? await Task.sleep(for: .seconds(300))
                setPending(nil, in: root.path, id: job, path: partial)
            }
            throw error
        }
    }

    private func describe(root: String, job: UUID, metadata: CompanionYouTubeAudio.Metadata) {
        guard let old = pending(in: root, id: job) else { return }
        setPending(.init(id: old.id, version: old.version, title: metadata.title,
            author: metadata.author, filename: old.filename, createdAt: old.createdAt,
            size: old.size, duration: metadata.duration, state: .downloading),
            in: root, id: job, path: ".\(job).part")
    }

    private func progress(root: String, job: UUID, seconds: Double) -> Double? {
        guard var file = pending(in: root, id: job), let duration = file.duration else { return nil }
        let value = min(0.99, max(0, seconds / duration))
        file.progress = value
        setPending(file, in: root, id: job, path: ".\(job).part")
        return value
    }

    private func sweepPartials(root: URL, files: CompanionCommandFiles) {
        let now = Date()
        let urls = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in urls {
            let name = url.lastPathComponent
            guard name.hasPrefix("."), name.hasSuffix(".part"),
                  let job = UUID(uuidString: String(name.dropFirst().dropLast(5))),
                  pending(in: root.path, id: job) == nil,
                  let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) > 3600 else { continue }
            files.remove(name)
        }
    }
}
