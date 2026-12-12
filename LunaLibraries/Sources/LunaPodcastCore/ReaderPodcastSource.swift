import Foundation

/// Reader readouts are device-local episodes, never an RSS subscription or cloud asset.
public enum ReaderPodcastSource {
    public static let showID = "luna-reader-readouts"
    public static func episodeID(_ saveID: UUID) -> String {
        PodcastIdentity.episode(showID: showID, guid: saveID.uuidString)
    }
    public static func cloudState(_ state: PodcastLibraryState) -> PodcastLibraryState {
        var result = state
        result.pendingMacPodcastDeletions = nil
        let localShows = Set(result.shows.values.filter { $0.id == showID || $0.feedURL.scheme == "lunamusic" }.map(\.id)).union([showID])
        let ids = Set(result.episodes.values.filter { localShows.contains($0.showID) || $0.mediaURL.isFileURL }.map(\.id))
        result.shows = result.shows.filter { !localShows.contains($0.key) }
        result.episodes = result.episodes.filter { !ids.contains($0.key) }
        result.progress = result.progress.filter { !ids.contains($0.key) }
        result.cursors = result.cursors.filter { !localShows.contains($0.key) }
        result.queue.removeAll { ids.contains($0) }; result.continuation.removeAll { ids.contains($0) }
        result.pendingNotificationEpisodeIDs?.removeAll { ids.contains($0) }
        if let id = result.currentEpisodeID, ids.contains(id) { result.currentEpisodeID = nil }
        if let id = result.lastPlayedEpisodeID, ids.contains(id) { result.lastPlayedEpisodeID = nil }
        for index in result.stations.indices { result.stations[index].showIDs.removeAll { localShows.contains($0) } }
        return result
    }
}
