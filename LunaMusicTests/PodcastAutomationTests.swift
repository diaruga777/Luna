@testable import LunaCompanionSharing
import UIKit
import UniformTypeIdentifiers
import LunaCompanionShareCore
import XCTest
@testable import LunaMusicUI
import AVFoundation
@testable import LunaMusicCore
import LunaPodcastCore
import LunaMusicFiles

final class PodcastAudioTakeoverTests: XCTestCase {
    func testBackgroundDenialPromotesMixableSessionBeforeStartingPlayback() throws {
        let denied = NSError(domain: NSOSStatusErrorDomain, code: AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue)
        var options: [AVAudioSession.CategoryOptions] = []
        var activations: [Bool] = []
        try activatePodcastAudio(replaceOtherAudio: true, configure: { options.append($0) }, setActive: {
            activations.append($0)
            if activations.count == 1 { throw denied }
            XCTAssertEqual(options.last, activations.count == 2 ? .mixWithOthers : [])
        })
        XCTAssertEqual(options, [[], .mixWithOthers, []])
        XCTAssertEqual(activations, [true, true, true])
    }

    func testFailedPromotionRestoresNonmixableConfigurationAndReportsError() {
        let denied = NSError(domain: NSOSStatusErrorDomain, code: AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue)
        var options: [AVAudioSession.CategoryOptions] = []
        var activations: [Bool] = []
        XCTAssertThrowsError(try activatePodcastAudio(replaceOtherAudio: true, configure: { options.append($0) }, setActive: {
            activations.append($0)
            if activations.count == 1 || activations.count == 3 { throw denied }
        })) { XCTAssertEqual($0 as NSError, denied) }
        XCTAssertEqual(options, [[], .mixWithOthers, [], []])
        XCTAssertEqual(activations, [true, true, true, false])
    }

    func testDefaultPlaybackSurfacesDenialWithoutChangingMixingPolicy() {
        let denied = NSError(domain: NSOSStatusErrorDomain, code: AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue)
        var options: [AVAudioSession.CategoryOptions] = []
        XCTAssertThrowsError(try activatePodcastAudio(replaceOtherAudio: false, configure: { options.append($0) }, setActive: { _ in
            throw denied
        })) { XCTAssertEqual($0 as NSError, denied) }
        XCTAssertEqual(options, [[]])
    }
}

@MainActor final class PodcastAutomationTests: XCTestCase {
    func testDownloadedAudioFromRetiredSourceMigratesToImportedAudio() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("library.json")
        let downloads = root.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "overlong-audio", withExtension: "m4a"))
        let audio = try Data(contentsOf: fixture)
        try audio.write(to: downloads.appendingPathComponent("original.m4a"))
        let store = try PodcastStore(url: url)
        let source = PodcastShow(feedURL: URL(string: "lunamusic://retired-source")!, title: "Old Audio")
        let episode = PodcastEpisode(showID: source.id, guid: "retired", title: "Keep this", publishedAt: Date(timeIntervalSince1970: 30),
            mediaURL: URL(string: "https://example.test/original.m4a")!)
        var download = PodcastDownload(episodeID: episode.id, sourceURL: episode.mediaURL, filename: "original.m4a",
            bytes: Int64(audio.count), manual: true, status: "downloaded")
        download.preparedDuration = 20
        try JSONEncoder().encode([episode.id: download]).write(to: downloads.appendingPathComponent("downloads.json"))
        try store.update {
            $0.shows[source.id] = source
            $0.episodes[episode.id] = episode
            $0.queue = [episode.id]
        }

        let controller = PodcastLibraryController(url: url)
        let migrated = try XCTUnwrap(controller.state.episodes.values.first)
        XCTAssertNil(controller.state.shows[source.id])
        XCTAssertEqual(migrated.showID, PodcastAutomation.importedAudioShowID)
        XCTAssertEqual(controller.state.queue, [migrated.id])
        XCTAssertEqual(try Data(contentsOf: migrated.mediaURL), audio)
        XCTAssertEqual(migrated.duration, 20)
    }

    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PodcastAutomationTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }
    private func audio() throws -> URL {
        let source = directory.appendingPathComponent("Source.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
        buffer.frameLength = 22_050
        for index in 0..<22_050 { buffer.floatChannelData![0][index] = 0 }
        let file = try AVAudioFile(forWriting: source, settings: format.settings)
        try file.write(from: buffer)
        return source
    }
    func testImportCopiesFileQueuesAndDeduplicatesByKey() async throws {
        let source = try audio()
        let library = PodcastLibraryController(url: directory.appendingPathComponent("Library/library.json"))
        let list = try PodcastAutomation.createAudioList(name: "Articles", library: library)
        let episode = try await PodcastAutomation.importAudio(at: source, title: "An Article", listID: list.id,
            enqueue: true, importKey: "reader-save-1", library: library)
        XCTAssertNotEqual(source, episode.mediaURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: episode.mediaURL.path))
        XCTAssertEqual(library.state.queue, [episode.id])
        try FileManager.default.removeItem(at: source)
        // A retry can return the existing import even if the input has expired.
        let repeated = try await PodcastAutomation.importAudio(at: source, title: "Another Title", listID: list.id,
            enqueue: true, importKey: "reader-save-1", library: library)
        XCTAssertEqual(repeated.id, episode.id)
        XCTAssertEqual(library.state.episodes.count, 1)
        XCTAssertEqual(library.state.queue, [episode.id])
        XCTAssertEqual(repeated.title, "An Article")
    }
    func testImportWithoutQueueStillReturnsPlayableEpisode() async throws {
        let library = PodcastLibraryController(url: directory.appendingPathComponent("Library/library.json"))
        let episode = try await PodcastAutomation.importAudio(at: audio(), title: "", listID: nil, enqueue: false, library: library)
        XCTAssertEqual(episode.title, "Source")
        XCTAssertTrue(library.state.queue.isEmpty)
        XCTAssertNotNil(library.state.shows[episode.showID])
    }
    func testExternalAudioIsExcludedFromCloudLibrary() async throws {
        let library = PodcastLibraryController(url: directory.appendingPathComponent("Library/library.json"))
        let list = try PodcastAutomation.createAudioList(name: "Articles", library: library)
        let episode = try await PodcastAutomation.importAudio(at: audio(), title: "Article", listID: list.id, enqueue: true, library: library)
        let cloud = ReaderPodcastSource.cloudState(library.state)
        XCTAssertNil(cloud.shows[list.id]); XCTAssertNil(cloud.episodes[episode.id]); XCTAssertTrue(cloud.queue.isEmpty)
    }
    func testRejectsFeedAsLocalImportDestination() async throws {
        let library = PodcastLibraryController(url: directory.appendingPathComponent("Library/library.json"))
        let show = PodcastShow(feedURL: URL(string: "https://example.com/feed")!, title: "RSS")
        try library.edit { $0.shows[show.id] = show }
        do {
            _ = try await PodcastAutomation.importAudio(at: audio(), title: "Article", listID: show.id, enqueue: true, library: library)
            XCTFail("Expected a local audio list validation error")
        } catch { XCTAssertTrue(library.state.episodes.isEmpty) }
    }
    func testInitialProgressAndPositionTicksAreNotAutomationChanges() throws {
        var before = PodcastLibraryState()
        let episode = PodcastEpisode(showID: "show", guid: "episode", title: "Episode", publishedAt: Date(), mediaURL: URL(string: "https://example.com/audio.mp3")!)
        before.episodes[episode.id] = episode
        var after = before
        after.progress[episode.id] = PodcastEpisodeState()
        XCTAssertTrue(PodcastAutomation.changes(from: before, to: after).isEmpty)
        after.progress[episode.id]?.position = 12
        XCTAssertTrue(PodcastAutomation.changes(from: before, to: after).isEmpty)
        after.progress[episode.id]?.listened = true
        let changes = PodcastAutomation.changes(from: before, to: after)
        XCTAssertEqual(changes.map(\.itemID), [episode.id])
        XCTAssertEqual(changes.map(\.operation), ["updated"])
    }

}

@MainActor final class CompanionShareImportTests: XCTestCase {
    func testSharedPodcastLinkStaysOutOfBackgroundAudioImports() async throws {
        let url = URL(string: "https://podcasts.apple.com/podcast/id1364825229?i=1000807031974")!
        let provider = NSItemProvider(object: url as NSURL)
        let link = try await MusicAudioShareViewController.podcastURL(from: provider)
        XCTAssertEqual(link, url)
        let inbox = try MusicAudioShareViewController.linkInbox()
        let capture = CompanionShareCapture(kind: .podcast, text: link.absoluteString)
        try inbox.save(capture)
        defer { try? inbox.remove(capture) }
        XCTAssertEqual(try inbox.pending().first { $0.id == capture.id }?.text, url.absoluteString)
        XCTAssertFalse(try CompanionShareInbox.production("music").pending().contains { $0.id == capture.id })
    }

    func testExtensionlessSharedImageKeepsItsBytesAndGetsAUsableFileType() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { context in
            UIColor.systemPink.setFill(); context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }
        let bytes = try XCTUnwrap(image.pngData())
        let source = root.appendingPathComponent("image")
        try bytes.write(to: source)
        let provider = NSItemProvider(); provider.suggestedName = "image"
        provider.registerFileRepresentation(forTypeIdentifier: UTType.image.identifier, fileOptions: [], visibility: .all) { completion in
            completion(source, false, nil); return nil
        }
        let staged = try await SharedInput.file(provider, conformingTo: .image)
        defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        XCTAssertEqual(staged.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: staged), bytes)
    }
    func testUIKitImageObjectIsStoredAsAnImageInsteadOfAKeyedArchive() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { context in
            UIColor.systemPink.setFill(); context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }
        let url = try await SharedInput.file(NSItemProvider(object: image), conformingTo: .image)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertTrue(["png", "jpg", "jpeg", "heic"].contains(url.pathExtension))
        XCTAssertNotNil(UIImage(contentsOfFile: url.path))
    }
    func testArchivedUIKitImageFromAnotherProcessBecomesAUsableImageFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { context in
            UIColor.systemPink.setFill(); context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }
        let source = root.appendingPathComponent("image")
        try NSKeyedArchiver.archivedData(withRootObject: image, requiringSecureCoding: true).write(to: source)
        let provider = NSItemProvider(); provider.suggestedName = "image"
        provider.registerFileRepresentation(forTypeIdentifier: UTType.image.identifier, fileOptions: [], visibility: .all) { completion in
            completion(source, false, nil); return nil
        }
        let staged = try await SharedInput.file(provider, conformingTo: .image)
        defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        XCTAssertEqual(staged.pathExtension, "png")
        XCTAssertNotNil(UIImage(contentsOfFile: staged.path))
    }
    func testInboxCopiesBeforePublishingAndIgnoresIncompleteCaptures() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = CompanionShareInbox(root: root.appendingPathComponent("Inbox"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Audio.wav")
        try Data([1, 2, 3]).write(to: source)
        let capture = CompanionShareCapture(kind: .podcast, filenames: ["0-Audio.wav"], playNext: true)
        try inbox.save(capture, files: [source]); try FileManager.default.removeItem(at: source)
        XCTAssertEqual(try inbox.pending().map(\.id), [capture.id])
        XCTAssertEqual(try Data(contentsOf: inbox.directory(for: capture).appendingPathComponent("0-Audio.wav")), Data([1, 2, 3]))
        let invalid = CompanionShareCapture(kind: .song, filenames: ["../escape.wav"])
        XCTAssertThrowsError(try inbox.save(invalid, files: [source]))
        XCTAssertEqual(try inbox.pending().count, 1)
        try inbox.remove(capture); XCTAssertTrue(try inbox.pending().isEmpty)
    }
    func testPodcastPlayNextPreservesSelectionOrderAndReplayDoesNotDuplicate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = CompanionShareInbox(root: root.appendingPathComponent("Inbox"))
        let source = try makeAudio(root)
        let capture = CompanionShareCapture(kind: .podcast, filenames: ["0-First.wav", "1-Second.wav"], playNext: true)
        try inbox.save(capture, files: [source, source])
        let podcasts = PodcastLibraryController(url: root.appendingPathComponent("Podcasts/library.json"))
        let music = VaultMusicController(directory: root.appendingPathComponent("Music"))
        try await MusicShareImport.importCapture(capture, inbox: inbox, podcasts: podcasts, music: music)
        try await MusicShareImport.importCapture(capture, inbox: inbox, podcasts: podcasts, music: music)
        XCTAssertEqual(podcasts.state.episodes.count, 2)
        XCTAssertEqual(podcasts.state.queue.compactMap { podcasts.state.episodes[$0]?.title }, ["First", "Second"])
    }
    func testImportedSongSurvivesRestartAndCanBelongToSeveralPlaylists() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try makeAudio(root)
        let musicRoot = root.appendingPathComponent("Music")
        let music = VaultMusicController(directory: musicRoot)
        let first = try music.createPlaylist(name: "First", songs: [])
        let second = try music.createPlaylist(name: "Second", songs: [])
        for _ in 0..<2 {
            try await music.importSong(at: source, key: "test-song", title: "Audio", playlists: [first.persistentID, second.persistentID])
        }
        try FileManager.default.removeItem(at: source)
        let restored = VaultMusicController(directory: musicRoot)
        XCTAssertEqual(restored.songs.count, 1)
        let song = try XCTUnwrap(restored.songs.first)
        XCTAssertNotNil(restored.localURL(song))
        XCTAssertTrue(restored.playlists.allSatisfy { $0.items.map(\.persistentID) == [song.persistentID] })
        try await restored.removeCachedSong(song)
        XCTAssertNotNil(restored.localURL(song))
    }
    private func makeAudio(_ root: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("Original.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
        buffer.frameLength = 22_050
        buffer.floatChannelData![0].initialize(repeating: 0, count: 22_050)
        let audio = try AVAudioFile(forWriting: url, settings: format.settings)
        try audio.write(from: buffer)
        return url
    }
}

@MainActor final class MacPodcastTransferTests: XCTestCase {
    func testGrowingPodcastResumesByOffsetAndRetriesDeletionAfterNaturalCompletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "streaming", withExtension: "mp4"))
        let audio = try Data(contentsOf: fixture)
        let received = MusicFileProtocol.chunkSize + 77
        let transport = MacPodcastTestTransport(audio: audio, readableBytes: received)
        let (firstLibrary, firstDownloads, firstController) = makeClient(root, transport: transport)
        await firstController.refresh()
        let episode = try XCTUnwrap(firstLibrary.state.episodes.values.first)
        XCTAssertEqual(episode.macSource?.version, "first-version")
        XCTAssertEqual(firstDownloads.macOffset(episode), Int64(received))
        XCTAssertEqual(firstDownloads.progress[episode.id], 0.25)
        XCTAssertNil(firstDownloads.localURL(episode.id))
        XCTAssertTrue(firstLibrary.state.queue.isEmpty)
        firstDownloads.stop()

        await transport.finishDownload()
        let (library, downloads, controller) = makeClient(root, transport: transport)
        defer { downloads.stop() }
        await controller.refresh()
        let local = try XCTUnwrap(downloads.localURL(episode.id))
        XCTAssertEqual(try Data(contentsOf: local), audio)
        let offsets = await transport.readOffsets
        XCTAssertEqual(Array(offsets.prefix(3)), [0, Int64(MusicFileProtocol.chunkSize), Int64(received)])
        XCTAssertEqual(library.state.episodes.count, 1)
        XCTAssertEqual(library.state.queue, [episode.id])
        await controller.refresh()
        XCTAssertEqual(library.state.queue, [episode.id])
        try library.edit { $0.queue.removeAll() }
        await controller.refresh()
        XCTAssertTrue(library.state.queue.isEmpty)

        let store = try library.requireStore()
        try store.recordPlaybackStarted(episode.id)
        _ = try store.finishNaturally(episode.id, natural: false)
        library.reloadState()
        await controller.refresh()
        XCTAssertNotNil(downloads.localURL(episode.id))
        XCTAssertNil(library.state.pendingMacPodcastDeletions)

        try store.recordPlaybackStarted(episode.id)
        _ = try store.finishNaturally(episode.id)
        library.reloadState()
        await transport.failNextDeletion()
        await controller.refresh()
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path))
        XCTAssertNotNil(library.state.pendingMacPodcastDeletions?[episode.id])
        XCTAssertTrue(try PodcastStore(url: store.url).state.progress[episode.id]?.macPodcastConsumed == true)

        await controller.refresh()
        let deleted = await transport.deleted
        let deletionVersions = await transport.deletionVersions
        XCTAssertTrue(deleted)
        XCTAssertEqual(deletionVersions, ["first-version", "first-version"])
        XCTAssertNil(library.state.pendingMacPodcastDeletions?[episode.id])
        XCTAssertNil(downloads.localURL(episode.id))
        XCTAssertNil(ReaderPodcastSource.cloudState(library.state).episodes[episode.id])
    }

    func testCancelledTransferCanBeRequestedAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "overlong-audio", withExtension: "m4a"))
        let audio = try Data(contentsOf: fixture)
        let transport = MacPodcastTestTransport(audio: audio, readableBytes: audio.count / 2)
        let (library, downloads, controller) = makeClient(root, transport: transport)
        defer { downloads.stop() }
        await controller.refresh()
        let episode = try XCTUnwrap(library.state.episodes.values.first)
        XCTAssertGreaterThan(downloads.macOffset(episode), 0)
        downloads.remove(episode.id)
        XCTAssertEqual(downloads.macOffset(episode), 0)
        await transport.finishDownload()
        await controller.refresh()
        XCTAssertNil(downloads.localURL(episode.id))

        await downloads.download(episode)
        await controller.refresh()
        let installed = try XCTUnwrap(downloads.localURL(episode.id))
        XCTAssertEqual(try Data(contentsOf: installed), audio)
    }

    func testPlayerCompletionClearsBothCopiesWhenSleepAtEndIsEnabled() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "streaming", withExtension: "mp4"))
        let audio = try Data(contentsOf: fixture)
        let transport = MacPodcastTestTransport(audio: audio, readableBytes: 0, filename: "Episode.mp4")
        await transport.finishDownload()
        let (library, downloads, controller) = makeClient(root, transport: transport)
        defer { downloads.stop() }
        await controller.refresh()
        let episode = try XCTUnwrap(library.state.episodes.values.first)
        let local = try XCTUnwrap(downloads.localURL(episode.id))

        let player = PodcastPlaybackController(library: library, downloads: downloads)
        player.player.isMuted = true
        defer { player.pause(); player.player.replaceCurrentItem(with: nil) }
        try await player.play(episode)
        XCTAssertEqual((player.player.currentItem?.asset as? AVURLAsset)?.url, local)
        player.setSleepTimer(minutes: nil, endOfEpisode: true)
        try await player.advanceCompleted(autoplay: true, natural: true)
        for _ in 0..<80 {
            if await transport.deleted { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        let deleted = await transport.deleted
        XCTAssertTrue(deleted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path))
        XCTAssertTrue(library.state.progress[episode.id]?.macPodcastConsumed == true)
    }

    private func makeClient(_ root: URL, transport: MacPodcastTestTransport) -> (PodcastLibraryController, PodcastDownloads, MacPodcastController) {
        let library = PodcastLibraryController(url: root.appendingPathComponent("library.json"))
        let downloads = PodcastDownloads(directory: root.appendingPathComponent("Downloads"), library: library, sessionConfiguration: .ephemeral)
        let controller = MacPodcastController(library: library, downloads: downloads)
        controller.configure(peer: { "paired-mac" }, request: { try await transport.respond($0) })
        return (library, downloads, controller)
    }
}

private actor MacPodcastTestTransport {
    private let audio: Data
    private let filename: String
    private var readableBytes: Int
    private var ready = false
    private var rejectNextDeletion = false
    private(set) var deleted = false
    private(set) var readOffsets: [Int64] = []
    private(set) var deletionVersions: [String] = []

    init(audio: Data, readableBytes: Int, filename: String = "Episode.m4a") {
        self.filename = filename
        self.audio = audio
        self.readableBytes = readableBytes
    }

    func finishDownload() { ready = true; readableBytes = audio.count }
    func failNextDeletion() { rejectNextDeletion = true }

    func respond(_ payload: Data) throws -> Data {
        let request = try JSONDecoder().decode(MusicFileRequest.self, from: payload)
        let response: MusicFileResponse
        switch request.operation {
        case .podcastCatalog:
            let file = MacPodcastFile(id: "first", version: "first-version", title: "A Mac podcast", filename: filename,
                createdAt: .distantPast, size: Int64(readableBytes), progress: ready ? 1 : 0.25, state: ready ? .ready : .downloading)
            response = .init(podcasts: deleted ? [] : [file])
        case .podcastRead:
            guard request.path == "first", request.version == "first-version", request.offset >= 0,
                  request.length > 0, request.length <= MusicFileProtocol.chunkSize,
                  request.offset + Int64(request.length) <= Int64(readableBytes) else {
                throw PodcastError("Invalid podcast range in test.")
            }
            readOffsets.append(request.offset)
            let start = Int(request.offset)
            response = .init(data: audio.subdata(in: start..<(start + request.length)))
        case .podcastDelete:
            deletionVersions.append(request.version)
            if rejectNextDeletion {
                rejectNextDeletion = false
                throw URLError(.notConnectedToInternet)
            }
            guard request.path == "first", request.version == "first-version" else {
                throw PodcastError("Invalid podcast deletion in test.")
            }
            deleted = true
            response = .init()
        default:
            throw PodcastError("Unexpected music operation in test.")
        }
        return try JSONEncoder().encode(response)
    }
}
