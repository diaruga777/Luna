import Foundation
import AVFoundation
import UniformTypeIdentifiers
import LunaAppConfig
import LunaPodcastCore

@MainActor public enum PodcastAutomation {
    public static func recordChanges(_ old: PodcastLibraryState, _ new: PodcastLibraryState) {
        AppAutomation.record(.music, mutations: changes(from: old, to: new))
    }

    static func changes(from old: PodcastLibraryState, to new: PodcastLibraryState) -> [AutomationMutation] {
        var result: [AutomationMutation] = []
        func append(_ kind: String, _ id: String, _ operation: String) {
            result.append(AutomationMutation(kind: kind, itemID: id, operation: operation))
        }
        for id in Set(old.episodes.keys).union(new.episodes.keys).sorted() {
            if old.episodes[id] != new.episodes[id] {
                append("episode", id, new.episodes[id] == nil ? "deleted" : old.episodes[id] == nil ? "created" : "updated")
            } else if (old.progress[id]?.listened ?? false) != (new.progress[id]?.listened ?? false) {
                append("episode", id, "updated")
            }
        }
        for id in Set(old.shows.keys).union(new.shows.keys).sorted() {
            let a = old.shows[id], b = new.shows[id]
            if a?.title != b?.title || a?.followed != b?.followed || a?.settings != b?.settings {
                append("show", id, b == nil ? "deleted" : a == nil ? "created" : "updated")
            }
        }
        let oldStations = Dictionary(old.stations.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let newStations = Dictionary(new.stations.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for id in Set(oldStations.keys).union(newStations.keys).sorted() where oldStations[id] != newStations[id] {
            append("station", id, newStations[id] == nil ? "deleted" : oldStations[id] == nil ? "created" : "updated")
        }
        if old.queue != new.queue { append("queue", "podcasts", "updated") }
        return result
    }

    /// A local show is a named list of imported audio, using the existing podcast
    /// library and player. It is never fetched as a remote feed.
    @discardableResult public static func createAudioList(name: String, library: PodcastLibraryController = .shared) throws -> PodcastShow {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw PodcastError("Give the audio list a name.") }
        let id = "audio-list-" + UUID().uuidString
        var show = PodcastShow(feedURL: URL(string: "lunamusic://audio-list/" + id)!, title: name, id: id)
        show.followed = true; show.settings.automaticDownloadLimit = 0; show.settings.notifications = false
        try library.edit { $0.shows[id] = show }
        return show
    }
    static let importedAudioShowID = "external-audio"

    static func importedAudioShow() -> PodcastShow {
        let url = URL(string: "lunamusic://audio-list/" + importedAudioShowID)!
        var show = PodcastShow(feedURL: url, title: "Imported Audio", id: importedAudioShowID)
        show.followed = true
        show.settings.automaticDownloadLimit = 0
        show.settings.notifications = false
        return show
    }

    @discardableResult public static func importAudio(at source: URL, title: String, listID: String?, enqueue: Bool,
        next: Bool = false, importKey: String? = nil, library: PodcastLibraryController = .shared) async throws -> PodcastEpisode {
        let store = try library.requireStore()
        let show: PodcastShow
        if let listID {
            guard let existing = store.state.shows[listID], existing.feedURL.scheme == "lunamusic",
                  existing.feedURL.host == "audio-list" else { throw PodcastError("Choose a local audio list.") }
            show = existing
        } else {
            show = store.state.shows[importedAudioShowID] ?? importedAudioShow()
        }
        let key = importKey.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        let id = PodcastIdentity.episode(showID: show.id, guid: key)
        if let existing = store.state.episodes[id] {
            if enqueue { try store.enqueue(id, next: next); library.reloadState() }
            return existing
        }
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL, let type = UTType(filenameExtension: ext), type.conforms(to: .audio) else {
            throw PodcastError("Choose an audio file.")
        }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let duration = try await AVURLAsset(url: source).load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw PodcastError("This audio file couldn’t be played.") }
        try Task.checkCancellation()
        // Another call may have finished this import while duration loaded.
        if let existing = store.state.episodes[id] {
            if enqueue { try store.enqueue(id, next: next); library.reloadState() }
            return existing
        }
        let directory = store.url.deletingLastPathComponent().appendingPathComponent("ImportedAudio", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(id + "." + ext)
        // Hash-derived owned destination, never an arbitrary input path.
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.copyItem(at: source, to: destination)
        var episode = PodcastEpisode(showID: show.id, guid: key,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? source.deletingPathExtension().lastPathComponent : title,
            publishedAt: Date(), mediaURL: destination)
        episode.duration = duration; episode.mediaType = type.preferredMIMEType ?? "audio/mp4"
        episode.byteCount = (try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
        do {
            try library.edit { state in
                state.shows[show.id] = state.shows[show.id] ?? show
                state.episodes[id] = episode
                if enqueue { if next { state.queue.insert(id, at: 0) } else { state.queue.append(id) } }
            }
        } catch { try? FileManager.default.removeItem(at: destination); throw error }
        return episode
    }
}
