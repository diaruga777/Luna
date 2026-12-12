import Foundation
import LunaMusicFiles
import LunaPodcastCore

@MainActor public final class MacPodcastController {
    public static let shared = MacPodcastController(library: .shared, downloads: .shared)
    private let library: PodcastLibraryController
    private let downloads: PodcastDownloads
    private var peerID: (() -> String)?
    private var request: VaultMusicCache.Request?
    private var refreshTask: Task<Void, Never>?

    public var isPaired: Bool { !(peerID?() ?? "").isEmpty }

    func isPaired(with episode: PodcastEpisode) -> Bool {
        guard let source = episode.macSource else { return false }
        return peerID?() == source.peerID
    }

    init(library: PodcastLibraryController, downloads: PodcastDownloads) {
        self.library = library
        self.downloads = downloads
        downloads.macPodcasts = self
    }

    public func configure(peer: @escaping () -> String, request: @escaping VaultMusicCache.Request) {
        peerID = peer
        self.request = request
    }

    public func refresh() async {
        guard !Task.isCancelled else { return }
        if let refreshTask { await refreshTask.value; return }
        guard let peer = peerID?(), !peer.isEmpty, request != nil else { return }
        let task = Task { await refresh(peer: peer) }
        refreshTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        refreshTask = nil
    }

    private func refresh(peer: String) async {
        await downloads.start()
        // A failed catalog fetch cannot strand an acknowledged playback completion.
        await deleteConsumedPodcasts(peer: peer)
        do {
            let catalog = try await catalog(peer: peer)
            try clearObsoleteDeletions(catalog, peer: peer)
            let episodes = try reconcileCatalog(catalog, peer: peer)
            for (file, episode) in episodes {
                try Task.checkCancellation()
                guard shouldTransfer(episode, peer: peer), downloads.localURL(episode.id) == nil else { continue }
                do {
                    try await transfer(file, episode: episode, peer: peer)
                } catch is CancellationError {
                    if Task.isCancelled || peerID?() != peer { return }
                } catch {
                    downloads.setMacDownload(episode, status: "failed", message: error.localizedDescription)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            for episode in library.state.episodes.values where episode.macSource?.peerID == peer {
                guard shouldTransfer(episode, peer: peer), downloads.localURL(episode.id) == nil else { continue }
                downloads.setMacDownload(episode, status: "waiting", message: "Waiting for Luna Mac")
            }
        }
    }

    private func catalog(peer: String) async throws -> [MacPodcastFile] {
        var files: [MacPodcastFile] = []
        var offset: Int64 = 0
        var generation: String?
        while true {
            let response = try await rpc(.init(.podcastCatalog, offset: offset, generation: generation), peer: peer)
            guard let page = response.podcasts, offset == 0 || generation == response.generation else {
                throw PodcastError("Couldn’t load podcasts from Luna Mac.")
            }
            generation = response.generation
            files.append(contentsOf: page)
            guard let next = response.nextOffset else { return files }
            guard next > offset, !page.isEmpty else { throw PodcastError("Couldn’t load podcasts from Luna Mac.") }
            offset = next
        }
    }

    private func reconcileCatalog(_ files: [MacPodcastFile], peer: String) throws -> [(MacPodcastFile, PodcastEpisode)] {
        let state = library.state
        var seen = Set<String>()
        let episodes: [(MacPodcastFile, PodcastEpisode)] = files.compactMap { file in
            let suffix = URL(fileURLWithPath: file.filename).pathExtension.lowercased()
            guard !file.id.isEmpty, !file.version.isEmpty, MusicFileProtocol.extensions.contains(suffix) else { return nil }
            let guid = PodcastIdentity.hash(peer) + ":" + PodcastIdentity.hash(file.id) + ":" + PodcastIdentity.hash(file.version)
            let id = PodcastIdentity.episode(showID: MacPodcastSource.showID, guid: guid)
            guard seen.insert(id).inserted, state.progress[id]?.macPodcastConsumed != true else { return nil }
            let url = MacPodcastSource.feedURL.appendingPathComponent(id).appendingPathExtension(suffix)
            var episode = PodcastEpisode(showID: MacPodcastSource.showID, guid: guid, title: file.title,
                                         publishedAt: file.createdAt, mediaURL: url)
            episode.macSource = .init(peerID: peer, fileID: file.id, version: file.version)
            episode.author = file.author
            if let duration = file.duration, duration.isFinite, duration > 0 { episode.duration = duration }
            if file.state == .ready { episode.byteCount = max(0, file.size ?? 0) }
            return (file, episode)
        }
        let missing = state.episodes.values.filter { episode in
            episode.macSource?.peerID == peer && !seen.contains(episode.id) &&
            state.progress[episode.id]?.lastPlayedAt == nil &&
            state.progress[episode.id]?.macPodcastConsumed != true && downloads.localURL(episode.id) == nil
        }
        for episode in missing { downloads.remove(episode.id, suppress: false) }
        let updates = episodes.map(\.1).filter { state.episodes[$0.id] != $0 }
        let ready = episodes.filter { $0.0.state == .ready }.map(\.1).sorted {
            if $0.publishedAt == $1.publishedAt { return $0.id < $1.id }
            return $0.publishedAt < $1.publishedAt
        }
        let unhandled = ready.filter { state.progress[$0.id]?.macPodcastQueueHandled != true }
        if !updates.isEmpty || !missing.isEmpty || !unhandled.isEmpty {
            try library.edit { state in
                if state.shows[MacPodcastSource.showID] == nil {
                    var show = PodcastShow(feedURL: MacPodcastSource.feedURL, title: "Luna Mac", id: MacPodcastSource.showID)
                    show.settings.automaticDownloadLimit = 0
                    show.settings.notifications = false
                    state.shows[show.id] = show
                }
                for episode in updates { state.episodes[episode.id] = episode }
                var queued = Set(state.queue)
                for episode in unhandled {
                    let id = episode.id
                    var progress = state.progress[id] ?? .init()
                    guard progress.macPodcastQueueHandled != true else { continue }
                    if progress.lastPlayedAt == nil, !progress.listened, state.currentEpisodeID != id,
                       queued.insert(id).inserted {
                        state.queue.append(id)
                    }
                    progress.macPodcastQueueHandled = true
                    progress.updatedAt = Date()
                    state.progress[id] = progress
                }
                for episode in missing {
                    let id = episode.id
                    state.episodes[id] = nil
                    state.progress[id] = nil
                    state.queue.removeAll { $0 == id }
                    if state.currentEpisodeID == id { state.currentEpisodeID = nil }
                }
            }
        }
        // Prefer the episode waiting to play, then the existing queue order.
        let current = library.state
        let prioritized = [current.currentEpisodeID].compactMap { $0 } + current.queue
        let priorities = Dictionary(prioritized.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return episodes.sorted {
            let left = priorities[$0.1.id] ?? Int.max
            let right = priorities[$1.1.id] ?? Int.max
            return left == right ? $0.1.publishedAt < $1.1.publishedAt : left < right
        }
    }

    private func transfer(_ file: MacPodcastFile, episode: PodcastEpisode, peer: String) async throws {
        if file.state == .failed {
            try downloads.discardMacPartial(episode)
            downloads.setMacDownload(episode, status: "failed", message: "The download on your Mac failed.")
            return
        }
        guard downloads.canTransferMacPodcasts else {
            downloads.setMacDownload(episode, status: "waiting", message: "Waiting for Wi-Fi")
            return
        }
        guard let size = file.size, size > 0 else {
            downloads.setMacDownload(episode, status: "downloading", message: "Downloading on Mac", fraction: file.progress)
            return
        }
        guard downloads.canStoreMacPodcast(episode, bytes: size) else {
            try downloads.discardMacPartial(episode)
            downloads.setMacDownload(episode, status: "waiting", message: "Your podcast download limit is full.")
            return
        }
        if downloads.macOffset(episode) > size { try downloads.discardMacPartial(episode) }

        // Bound each pass so a large transfer leaves time for catalog updates and deletions.
        let end = min(size, downloads.macOffset(episode) + Int64(MusicFileProtocol.chunkSize * 32))
        while downloads.macOffset(episode) < end {
            let offset = downloads.macOffset(episode)
            let length = Int(min(Int64(MusicFileProtocol.chunkSize), end - offset))
            reportTransfer(file, episode: episode, offset: offset, size: size)
            let response = try await rpc(.init(.podcastRead, path: file.id, version: file.version, offset: offset, length: length), peer: peer)
            guard shouldTransfer(episode, peer: peer), downloads.canTransferMacPodcasts,
                  downloads.macOffset(episode) == offset else { return }
            guard let data = response.data, data.count == length else {
                throw PodcastError("Luna Mac couldn’t send this audio.")
            }
            try downloads.appendMacPodcast(episode, data: data)
        }
        let offset = downloads.macOffset(episode)
        reportTransfer(file, episode: episode, offset: offset, size: size)
        if file.state == .ready, offset == size { try await downloads.installMacPodcast(episode, bytes: size) }
    }

    private func reportTransfer(_ file: MacPodcastFile, episode: PodcastEpisode, offset: Int64, size: Int64) {
        let fraction = min(1, Double(offset) / Double(size))
        if file.state == .downloading {
            let progress = file.progress.flatMap { $0.isFinite ? min(1, max(0, $0)) * fraction : nil }
            downloads.setMacDownload(episode, status: "downloading",
                                     message: offset < size ? "Receiving from Mac" : "Downloading on Mac", fraction: progress)
        } else {
            downloads.setMacDownload(episode, status: "downloading", message: "Receiving from Mac", fraction: fraction)
        }
    }

    private func shouldTransfer(_ episode: PodcastEpisode, peer: String) -> Bool {
        peerID?() == peer && library.state.episodes[episode.id]?.macSource == episode.macSource &&
            library.state.progress[episode.id]?.suppressAutomaticDownload != true &&
            library.state.progress[episode.id]?.macPodcastConsumed != true
    }

    private func deleteConsumedPodcasts(peer: String) async {
        for (id, source) in library.state.pendingMacPodcastDeletions ?? [:] where source.peerID == peer {
            downloads.remove(id, suppress: false)
            guard downloads.downloads[id] == nil else { continue }
            do {
                _ = try await rpc(.init(.podcastDelete, path: source.fileID, version: source.version), peer: peer)
                try library.edit { state in
                    guard state.pendingMacPodcastDeletions?[id] == source else { return }
                    state.pendingMacPodcastDeletions?[id] = nil
                }
            } catch {
                // Leave the request in the outbox so a reconnect retries it.
            }
        }
    }

    private func clearObsoleteDeletions(_ files: [MacPodcastFile], peer: String) throws {
        let versions = Dictionary(grouping: files, by: \.id).mapValues { Set($0.map(\.version)) }
        let obsolete = (library.state.pendingMacPodcastDeletions ?? [:]).filter { id, source in
            source.peerID == peer && downloads.downloads[id] == nil &&
                versions[source.fileID]?.contains(source.version) != true
        }
        guard !obsolete.isEmpty else { return }
        try library.edit { state in
            for id in obsolete.keys { state.pendingMacPodcastDeletions?[id] = nil }
        }
    }

    private func rpc(_ value: MusicFileRequest, peer: String) async throws -> MusicFileResponse {
        try Task.checkCancellation()
        guard peerID?() == peer, let request else { throw CancellationError() }
        let response = try JSONDecoder().decode(MusicFileResponse.self, from: await request(JSONEncoder().encode(value)))
        try Task.checkCancellation()
        guard peerID?() == peer else { throw CancellationError() }
        if let error = response.error { throw PodcastError(error) }
        return response
    }
}
