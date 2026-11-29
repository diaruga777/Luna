#if canImport(MediaIntents)
import AppIntents
import CoreSpotlight
import Foundation
import LunaMusicCore
import MediaIntents

@available(iOS 27, *)
protocol MusicSiriEntity: AppEntity where ID == String {
    static var kind: LibraryMusicKind { get }
    var music: LibraryMusicEntity { get }
    init(music: LibraryMusicEntity)
}

@available(iOS 27, *)
extension MusicSiriEntity {
    var id: String { music.id }
    var displayRepresentation: DisplayRepresentation { music.displayRepresentation }
}

@available(iOS 27, *)
protocol MusicSiriEntityQuery: EntityStringQuery where Entity: MusicSiriEntity {}

@available(iOS 27, *)
extension MusicSiriEntityQuery {
    func entities(for identifiers: [String]) async throws -> [Entity] {
        try await LibraryMusicQuery().entities(for: identifiers)
            .filter { $0.kind == Entity.kind.rawValue }
            .map(Entity.init(music:))
    }

    @MainActor func entities(matching string: String) async throws -> [Entity] {
        let library = await LibraryMusicPlayback.library()
        let entities = LibraryMusicQuery.entities(in: library).filter { $0.kind == Entity.kind.rawValue }
        return MusicSiriAudioQuery.matches(string, in: entities).map(Entity.init(music:))
    }
}

@available(iOS 27, *)
@UnionValue
enum MusicSiriPlaylistOwner {
    case name(String)
}

@available(iOS 27, *)
@AppEntity(schema: .audio.playlist)
struct MusicSiriPlaylist: MusicSiriEntity, IndexedEntity {
    struct PlaylistQuery: MusicSiriEntityQuery { typealias Entity = MusicSiriPlaylist }
    static let kind: LibraryMusicKind = .playlist
    static let defaultQuery = PlaylistQuery()
    let music: LibraryMusicEntity

    init(music: LibraryMusicEntity) { self.music = music }

    var title: String { music.name }
    var owner: MusicSiriPlaylistOwner? { nil }
    var createdByMe: Bool? { id.hasPrefix("playlist:vault:") ? true : nil }
    var curatedForMe: Bool? { nil }
}

@available(iOS 27, *)
@AppEntity(schema: .audio.song)
struct MusicSiriSong: MusicSiriEntity {
    struct SongQuery: MusicSiriEntityQuery { typealias Entity = MusicSiriSong }
    static let kind: LibraryMusicKind = .song
    static let defaultQuery = SongQuery()
    let music: LibraryMusicEntity

    init(music: LibraryMusicEntity) { self.music = music }

    var title: String { music.name }
    var artistName: String { music.artistName ?? "" }
    var composerName: String? { nil }
    var albumTitle: String? { music.albumName }
    var artists: [MusicSiriArtist] { [] }
    var album: MusicSiriAlbum? { nil }
    var composers: [MusicSiriArtist] { [] }
    var internationalStandardRecordingCode: String? { nil }
}

@available(iOS 27, *)
@AppEntity(schema: .audio.album)
struct MusicSiriAlbum: MusicSiriEntity {
    struct AlbumQuery: MusicSiriEntityQuery { typealias Entity = MusicSiriAlbum }
    static let kind: LibraryMusicKind = .album
    static let defaultQuery = AlbumQuery()
    let music: LibraryMusicEntity

    init(music: LibraryMusicEntity) { self.music = music }

    var title: String { music.name }
    var artistName: String { music.artistName ?? "" }
    var artists: [MusicSiriArtist] { [] }
    var universalProductCode: String? { nil }
}

@available(iOS 27, *)
@AppEntity(schema: .audio.artist)
struct MusicSiriArtist: MusicSiriEntity {
    struct ArtistQuery: MusicSiriEntityQuery { typealias Entity = MusicSiriArtist }
    static let kind: LibraryMusicKind = .artist
    static let defaultQuery = ArtistQuery()
    let music: LibraryMusicEntity

    init(music: LibraryMusicEntity) { self.music = music }

    var name: String { music.name }
}

@available(iOS 27, *)
@UnionValue
enum MusicSiriAudioItem {
    case playlist(MusicSiriPlaylist)
    case song(MusicSiriSong)
    case album(MusicSiriAlbum)
    case artist(MusicSiriArtist)

    init?(music: LibraryMusicEntity) {
        switch LibraryMusicKind(rawValue: music.kind) {
        case .playlist: self = .playlist(MusicSiriPlaylist(music: music))
        case .song: self = .song(MusicSiriSong(music: music))
        case .album: self = .album(MusicSiriAlbum(music: music))
        case .artist: self = .artist(MusicSiriArtist(music: music))
        case nil: return nil
        }
    }

    var id: String {
        switch self {
        case .playlist(let item): return item.id
        case .song(let item): return item.id
        case .album(let item): return item.id
        case .artist(let item): return item.id
        }
    }
}

@available(iOS 27, *)
struct MusicSiriAudioQuery: IntentValueQuery {
    @MainActor func values(for input: AudioSearch) async throws -> [MusicSiriAudioItem] {
        guard case .searchQuery(let query) = input.criteria else { return [] }
        let library = await LibraryMusicPlayback.library()
        return Self.matches(query, in: LibraryMusicQuery.entities(in: library)).compactMap(MusicSiriAudioItem.init(music:))
    }

    static func matches(_ query: String, in library: [LibraryMusicEntity]) -> [LibraryMusicEntity] {
        let title = MusicFileProtocol.normalized(query)
        guard !title.isEmpty else { return [] }
        let exact = library.filter { MusicFileProtocol.normalized($0.name) == title }
        if MusicSiriPlayback.mentionsPlaylist(title) {
            return MusicSiriPlayback.playlistMatches(title, in: library.filter { $0.kind == "playlist" })
        }
        if !exact.isEmpty { return exact }
        if let separator = title.range(of: " by ", options: .backwards) {
            let name = String(title[..<separator.lowerBound])
            let artist = String(title[separator.upperBound...])
            let qualified = library.filter {
                MusicFileProtocol.normalized($0.name) == name && MusicFileProtocol.normalized($0.artistName ?? "") == artist
            }
            if !qualified.isEmpty { return qualified }
        }
        return library.filter { $0.name.localizedStandardContains(title) }
    }
}

@available(iOS 27, *)
@AppEnum(schema: .audio.playbackAttributes)
enum MusicSiriPlaybackAttribute: String {
    case shuffle, `repeat`
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.shuffle: "Shuffle", .repeat: "Repeat"]
}

@available(iOS 27, *)
@AppEnum(schema: .audio.queueInsertionLocation)
enum MusicSiriQueueLocation: String {
    case next, tail
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.next: "Play Next", .tail: "Play Later"]
}

@available(iOS 27, *)
@AppEntity(schema: .audio.warmupAudioQueueResult)
struct MusicSiriWarmedQueue: TransientAppEntity {
    var displayRepresentation: DisplayRepresentation { "Music Queue" }
}

@available(iOS 27, *)
@AppIntent(schema: .audio.playAudio)
struct PlaySiriLibraryAudioIntent {
    static let title: LocalizedStringResource = "Play Library Audio"
    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$audioEntity)") }
    var audioEntity: MusicSiriAudioItem
    var playbackAttributes: Set<MusicSiriPlaybackAttribute>
    var warmupAudioQueueResult: MusicSiriWarmedQueue?
    var queueLocation: MusicSiriQueueLocation?

    @MainActor func perform() async throws -> some IntentResult {
        guard queueLocation == nil else { throw MusicIntentError.unsupportedQueueLocation }
        let library = await LibraryMusicPlayback.library()
        try await LibraryMusicPlayback.play(id: audioEntity.id, in: library,
                                            shuffle: playbackAttributes.contains(.shuffle) ? true : nil)
        if playbackAttributes.contains(.repeat) {
            MusicPlaybackController.shared.setRepeat(.all)
        }
        return .result()
    }
}

@available(iOS 27, *)
@MainActor enum MusicSiriPlaylistIndex {
    private static var indexedTitles: [String: String]?

    static func refresh(playlists: [MusicPlaylist], in index: CSSearchableIndex) async {
        let entities = playlists.map { MusicSiriPlaylist(music: LibraryMusicEntity(playlist: $0)) }
        let titles = Dictionary(entities.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        guard indexedTitles != titles else { return }
        do {
            if let indexedTitles {
                let removed = indexedTitles.keys.filter { titles[$0] == nil }
                if !removed.isEmpty {
                    try await index.deleteAppEntities(identifiedBy: removed, ofType: MusicSiriPlaylist.self)
                }
            } else {
                try await index.deleteAppEntities(ofType: MusicSiriPlaylist.self)
            }
            let changed = entities.filter { indexedTitles?[$0.id] != $0.title }
            if !changed.isEmpty {
                try await index.indexAppEntities(changed, priority: 10)
            }
            indexedTitles = titles
        } catch {
            // A later library publication retries; Siri can also query the library directly.
        }
    }
}
#endif
