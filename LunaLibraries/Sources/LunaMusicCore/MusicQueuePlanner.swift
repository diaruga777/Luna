import Foundation

/// Pure selection policy, independent of authorization and the media-library service.
public enum MusicQueuePlanner {
    public struct Playlist: Equatable, Sendable {
        public let id: MusicID
        public let songIDs: [MusicID]
        public let lastPlayed: Date?
        public let isAutomatic: Bool

        public init(id: MusicID, songIDs: [MusicID], lastPlayed: Date? = nil, isAutomatic: Bool = false) {
            self.id = id
            self.songIDs = songIDs
            self.lastPlayed = lastPlayed
            self.isAutomatic = isAutomatic
        }
    }

    public static func playlist(containing songID: MusicID, in playlists: [Playlist]) -> Playlist? {
        playlists.filter { !$0.isAutomatic && $0.songIDs.contains(songID) }.sorted { lhs, rhs in
            if lhs.lastPlayed != rhs.lastPlayed {
                return (lhs.lastPlayed ?? .distantPast) > (rhs.lastPlayed ?? .distantPast)
            }
            let lhsCount = Set(lhs.songIDs).count
            let rhsCount = Set(rhs.songIDs).count
            if lhsCount != rhsCount { return lhsCount > rhsCount }
            return lhs.id < rhs.id
        }.first
    }

    public static func songIDs<R: RandomNumberGenerator>(startingWith selected: MusicID,
                                                         playlist: Playlist?,
                                                         using generator: inout R) -> [MusicID] {
        var seen: Set<MusicID> = [selected]
        var remaining = (playlist?.songIDs ?? []).filter { seen.insert($0).inserted }
        remaining.shuffle(using: &generator)
        return [selected] + remaining
    }

    static func reshuffledForRepeat<Song, ID: Hashable, R: RandomNumberGenerator>(
        _ queue: [Song], identifiedBy id: KeyPath<Song, ID>, using generator: inout R
    ) -> [Song] {
        guard queue.count > 1 else { return queue }
        let boundaryWeights = [0, 5, 10, 15, 20]
        // Use the most recent play of each song within the boundary window.
        let tail = queue.suffix(boundaryWeights.count)
        var recentDistances: [ID: Int] = [:]
        for index in tail.indices { recentDistances[tail[index][keyPath: id]] = queue.count - index }
        var remaining = queue.map { song in
            (song: song, distanceFromEnd: recentDistances[song[keyPath: id]] ?? boundaryWeights.count + 1)
        }
        var result: [Song] = []
        result.reserveCapacity(queue.count)
        for nextIndex in 0..<min(boundaryWeights.count, queue.count) {
            let weights = remaining.map { previous in
                let distance = previous.distanceFromEnd + nextIndex
                return distance <= boundaryWeights.count ? boundaryWeights[distance - 1] : 100
            }
            let totalWeight = weights.reduce(0, +)
            // Queue edits can leave multiple copies of the same song and no alternatives.
            guard totalWeight > 0 else { break }
            var draw = Int.random(in: 0..<totalWeight, using: &generator)
            for (index, weight) in weights.enumerated() {
                if draw < weight {
                    result.append(remaining.remove(at: index).song)
                    break
                }
                draw -= weight
            }
        }
        remaining.shuffle(using: &generator)
        result.append(contentsOf: remaining.map(\.song))
        return result
    }
}
