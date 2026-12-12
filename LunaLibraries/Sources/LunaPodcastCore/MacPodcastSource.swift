import Foundation

public struct MacPodcastSource: Codable, Equatable, Sendable {
    public static let showID = "mac-podcasts"
    public static let feedURL = URL(string: "lunamusic://mac-podcasts")!

    public let peerID: String
    public let fileID: String
    public let version: String

    public init(peerID: String, fileID: String, version: String) {
        self.peerID = peerID
        self.fileID = fileID
        self.version = version
    }
}

public extension PodcastLibraryState {
    /// Persist the remote deletion together with the natural playback completion.
    mutating func consumeMacPodcast(_ id: String) {
        guard let source = episodes[id]?.macSource else { return }
        progress[id]?.macPodcastConsumed = true
        var deletions = pendingMacPodcastDeletions ?? [:]
        deletions[id] = source
        pendingMacPodcastDeletions = deletions
    }
}
