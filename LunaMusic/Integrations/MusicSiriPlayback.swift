import Foundation
import Intents
import LunaMusicCore

@MainActor enum MusicSiriPlaylistVocabulary {
    private static var publishedTitles: [String]?

    static func refresh(titles: [String]) {
        var seen = Set<String>()
        let titles = titles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert(MusicFileProtocol.normalized($0)).inserted }
        guard titles != publishedTitles else { return }
        INVocabulary.shared().setVocabularyStrings(NSOrderedSet(array: titles), of: .mediaPlaylistTitle)
        publishedTitles = titles
        LunaMusicShortcuts.updateAppShortcutParameters()
    }
}

/// SiriKit delivers natural-language media requests separately from App Shortcuts.
final class MusicSiriPlayback: NSObject, INPlayMediaIntentHandling {
    @MainActor func resolveMediaItems(for intent: INPlayMediaIntent) async -> [INPlayMediaMediaItemResolutionResult] {
        let library = await LibraryMusicPlayback.library()
        let matches = Self.matches(for: intent, in: LibraryMusicQuery.entities(in: library))
        switch matches.count {
        case 0: return [.unsupported()]
        case 1: return [.success(with: matches[0].siriItem)]
        default: return [.disambiguation(with: matches.prefix(10).map(\.siriItem))]
        }
    }

    @MainActor func handle(intent: INPlayMediaIntent) async -> INPlayMediaIntentResponse {
        let library = await LibraryMusicPlayback.library()
        let matches = Self.matches(for: intent, in: LibraryMusicQuery.entities(in: library))
        guard matches.count == 1 else {
            let code: INPlayMediaIntentResponseCode = library.authorizationStatus == .authorized
                ? .failure : .failureRequiringAppLaunch
            return INPlayMediaIntentResponse(code: code, userActivity: nil)
        }
        do {
            try await LibraryMusicPlayback.play(id: matches[0].id, in: library, shuffle: intent.playShuffled)
            return INPlayMediaIntentResponse(code: .success, userActivity: nil)
        } catch {
            return INPlayMediaIntentResponse(code: .failure, userActivity: nil)
        }
    }

    static func matches(for intent: INPlayMediaIntent, in library: [LibraryMusicEntity]) -> [LibraryMusicEntity] {
        let firstItem = intent.mediaItems?.first
        let search = intent.mediaSearch
        let playlist = [firstItem, intent.mediaContainer].compactMap { $0 }.first { $0.type == .playlist }
        let searchType = search?.mediaType ?? .unknown
        let isPlaylist = searchType == .playlist || firstItem?.type == .playlist
            || (firstItem == nil && playlist != nil)
            || ([.unknown, .music].contains(searchType) && Self.mentionsPlaylist(search?.mediaName ?? ""))
        let item = isPlaylist ? playlist : firstItem ?? intent.mediaContainer
        let identifiers = [item?.identifier, search?.mediaIdentifier].compactMap { $0 }
        let eligible = isPlaylist ? library.filter { $0.kind == "playlist" } : library
        for id in identifiers {
            let matches = eligible.filter { $0.id == id }
            if !matches.isEmpty { return matches }
        }
        // An ID Luna previously issued must still refer to the same item. Siri
        // can also supply an Apple catalog ID, which isn't a Luna library ID.
        let playlistPrefixes = ["playlist:apple:", "playlist:vault:"]
        let localPrefixes = isPlaylist ? playlistPrefixes
            : playlistPrefixes + ["song:apple:", "song:vault:", "artist:artist:", "album:album:"]
        if identifiers.contains(where: { id in
            localPrefixes.contains(where: id.hasPrefix)
        }) { return [] }

        let name = MusicFileProtocol.normalized(search?.mediaName ?? item?.title ?? "")
        if isPlaylist {
            return playlistMatches(name.isEmpty ? item?.title ?? "" : name, in: eligible)
        }
        let artist = MusicFileProtocol.normalized(search?.artistName ?? item?.artist ?? "")
        let album = MusicFileProtocol.normalized(search?.albumName ?? "")
        let itemType = item?.type ?? .unknown
        var type = [.unknown, .music].contains(searchType) && itemType != .unknown ? itemType : searchType
        var title = name
        // Siri may send "play ABBA" as music by an artist, with no media title.
        if title.isEmpty, !album.isEmpty, [.music, .unknown, .album, .song].contains(type) {
            title = album
            type = .album
        } else if title.isEmpty, !artist.isEmpty, [.music, .unknown, .artist, .song].contains(type) {
            title = artist
            type = .artist
        }
        guard !title.isEmpty else { return [] }

        let candidates = library.filter { entity in
            (type == .unknown || type == .music || type == entity.siriType)
                && (artist.isEmpty || MusicFileProtocol.normalized(entity.artistName ?? "") == artist)
                && (album.isEmpty || MusicFileProtocol.normalized(entity.albumName ?? "") == album)
        }
        let exact = candidates.filter { MusicFileProtocol.normalized($0.name) == title }
        if !exact.isEmpty {
            if type == .music || type == .unknown,
               let artist = exact.first(where: { $0.siriType == .artist }) {
                return [artist]
            }
            return exact
        }
        return candidates.filter { $0.name.localizedStandardContains(title) }
    }

    static func mentionsPlaylist(_ title: String) -> Bool {
        let title = MusicFileProtocol.normalized(title)
        return title.hasSuffix(" playlist") || title.hasPrefix("playlist ") || title.hasPrefix("my playlist ")
    }

    static func playlistMatches(_ name: String, in playlists: [LibraryMusicEntity]) -> [LibraryMusicEntity] {
        let title = MusicFileProtocol.normalized(name)
        guard !title.isEmpty else { return [] }
        let exact = playlists.filter { MusicFileProtocol.normalized($0.name) == title }
        if !exact.isEmpty { return exact }
        // Some requests include the surrounding words in the search text.
        let bareTitle = title.replacingOccurrences(of: #"^(?:my playlist |playlist |my )| playlist$"#,
                                                   with: "", options: .regularExpression)
        guard !bareTitle.isEmpty, bareTitle != "playlist" else { return [] }
        let bareExact = playlists.filter { MusicFileProtocol.normalized($0.name) == bareTitle }
        if !bareExact.isEmpty { return bareExact }
        return playlists.filter { $0.name.localizedStandardContains(bareTitle) }
    }
}

private extension LibraryMusicEntity {
    var siriType: INMediaItemType {
        switch kind {
        case "song": return .song
        case "album": return .album
        case "artist": return .artist
        case "playlist": return .playlist
        default: return .unknown
        }
    }

    var siriItem: INMediaItem {
        INMediaItem(identifier: id, title: name, type: siriType, artwork: nil, artist: artistName)
    }
}
