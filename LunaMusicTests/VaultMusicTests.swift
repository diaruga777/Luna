import XCTest
import AVFoundation
import AudioToolbox
import Combine
@testable import LunaPodcastCore
import MediaPlayer
import UIKit
@testable import LunaMusicCore
@testable import LunaMusicUI

@MainActor final class MediaRemoteCommandTests: XCTestCase {
    func testOffMainRemoteCommandFinishesBeforeReturningItsActualStatus() async {
        var calls = 0
        let status = await Task.detached {
            MediaRemoteCommandDelivery.perform {
                calls += 1
                return .noActionableNowPlayingItem
            }
        }.value
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(status, .noActionableNowPlayingItem)
    }
    func testPodcastActivationAndIdlePauseNeverCreateAppleMusicPlayer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let saved = MusicQueueSnapshot(songIDs: [1], currentIndex: 0, playbackTime: 42,
                                      originalSongIDs: [1], shuffleEnabled: false, repeatMode: 0)
        defaults.set(try JSONEncoder().encode(saved), forKey: "LunaMusic.playbackQueue.v1")
        var creations = 0
        let music = MusicPlaybackController(defaults: defaults, vault: VaultMusicController(directory: root.appendingPathComponent("music")),
            makeSystemPlayer: { creations += 1; return .applicationQueuePlayer })
        let podcasts = PodcastPlaybackController(library: PodcastLibraryController(url: root.appendingPathComponent("podcasts.json")))
        let coordinator = MediaPlaybackCoordinator(music: music, podcasts: podcasts, defaults: defaults)
        coordinator.install()
        podcasts.willPlay?()
        music.pause()
        // Include the periodic refresh, which used to poll an empty system client.
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(creations, 0)
        XCTAssertEqual(coordinator.active, .podcasts)
        XCTAssertTrue(podcasts.session.automaticallyPublishesNowPlayingInfo)
        XCTAssertEqual(podcasts.handleRemotePlay(), .noActionableNowPlayingItem)
    }
    func testSessionActivatesWhenItBecomesEligibleAndNeverReclaimsPausedPlayback() async {
        var eligible = false, active = false, requested = true, attempts = 0
        let activation = MediaSessionActivation(canBecomeActive: { eligible }, isActive: { active },
            shouldActivate: { requested }, activate: { attempts += 1; active = true; return true })
        activation.request()
        await Task.yield()
        XCTAssertEqual(attempts, 0)
        eligible = true
        // Exercise the retry made by the Now Playing eligibility delegate.
        activation.nowPlayingSessionDidChangeCanBecomeActive(MPNowPlayingSession(players: [AVPlayer()]))
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(attempts, 1)
        activation.request()
        await Task.yield()
        XCTAssertEqual(attempts, 1)
        active = false; requested = false
        activation.nowPlayingSessionDidChangeCanBecomeActive(MPNowPlayingSession(players: [AVPlayer()]))
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(attempts, 1)
    }

    func testCancelledSessionActivationCannotStealPlayback() async {
        var attempts = 0
        let activation = MediaSessionActivation(canBecomeActive: { true }, isActive: { false },
            shouldActivate: { true }, activate: { attempts += 1; return true })
        activation.request(); activation.cancel()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(attempts, 0)
    }

    func testBothPlayersEnableHeadphoneCommandsAndUseUptimeForGestures() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let podcasts = PodcastPlaybackController(library: PodcastLibraryController(url: root.appendingPathComponent("library.json")))
        let music = MusicPlaybackController(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                            vault: VaultMusicController(directory: root.appendingPathComponent("music")))
        for remote in [podcasts.session.remoteCommandCenter, music.fileSession.remoteCommandCenter] {
            XCTAssertTrue(remote.nextTrackCommand.isEnabled)
            XCTAssertTrue(remote.previousTrackCommand.isEnabled)
        }
        XCTAssertTrue(podcasts.session.remoteCommandCenter.skipBackwardCommand.isEnabled)
        XCTAssertTrue(podcasts.session.remoteCommandCenter.skipForwardCommand.isEnabled)
        var received: [MediaSkipGesture.Direction] = []
        var times: [TimeInterval] = []
        let record: (MediaSkipGesture.Direction, TimeInterval) -> Void = { received.append($0); times.append($1) }
        podcasts.remoteSkip = record; music.remoteSkip = record
        let before = ProcessInfo.processInfo.systemUptime
        podcasts.receiveRemoteSkip(.forward); podcasts.receiveRemoteSkip(.backward)
        music.receiveRemoteSkip(.forward); music.receiveRemoteSkip(.backward)
        let after = ProcessInfo.processInfo.systemUptime
        XCTAssertEqual(received, [.forward, .backward, .forward, .backward])
        XCTAssertTrue(times.allSatisfy { $0 >= before && $0 <= after })
    }

    private func skipFixture(uptime: @escaping () -> TimeInterval,
                             order: MediaSkipGesture.Order? = nil,
                             active: MediaPlaybackCoordinator.Surface = .podcasts) throws
        -> (URL, MediaPlaybackCoordinator, PodcastPlaybackController, MusicPlaybackController) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = PodcastLibraryController(url: root.appendingPathComponent("library.json"))
        var episode = PodcastEpisode(showID: "show", guid: "remote", title: "Test", publishedAt: Date(), mediaURL: URL(string: "https://example.com/audio.mp3")!)
        episode.duration = 600
        try library.edit { state in
            state.episodes[episode.id] = episode; state.currentEpisodeID = episode.id
            var progress = PodcastEpisodeState(); progress.position = 100; state.progress[episode.id] = progress
            state.settings.skipForward = 45; state.settings.skipBack = 10
        }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(active.rawValue, forKey: "LunaMusic.activeMedia")
        defaults.set(order?.rawValue, forKey: MediaPlaybackCoordinator.skipGestureKey)
        let snapshot = MusicQueueSnapshot(songIDs: [1], currentIndex: 0, playbackTime: 0,
                                          originalSongIDs: [1], shuffleEnabled: false, repeatMode: 0)
        defaults.set(try JSONEncoder().encode(snapshot), forKey: "LunaMusic.playbackQueue.v1")
        let podcasts = PodcastPlaybackController(library: library)
        let music = MusicPlaybackController(defaults: defaults, vault: VaultMusicController(directory: root.appendingPathComponent("music")))
        let coordinator = MediaPlaybackCoordinator(music: music, podcasts: podcasts, defaults: defaults,
                                                   uptime: uptime)
        coordinator.install()
        XCTAssertTrue(coordinator.canSwitch)
        return (root, coordinator, podcasts, music)
    }

    func testSoftwareAndRemoteControlsShareImmediateBackAndGestureWindow() throws {
        for remoteBack in [false, true] {
            for remoteForward in [false, true] {
                for elapsed in [0.9, 1.0, 1.001] {
                    var now: TimeInterval = 100
                    let (root, coordinator, podcasts, _) = try skipFixture(uptime: { now })
                    defer { try? FileManager.default.removeItem(at: root) }
                    if remoteBack { podcasts.receiveRemoteSkip(.backward, at: now) } else { coordinator.skip(.backward) }
                    XCTAssertEqual(podcasts.position, 90, "Every back applies immediately")
                    now += elapsed
                    if remoteForward { podcasts.receiveRemoteSkip(.forward, at: now) } else { coordinator.skip(.forward) }
                    XCTAssertEqual(podcasts.position, elapsed <= 1 ? 90 : 135,
                                   "A switch consumes only forward and retains the applied back")
                }
            }
        }
    }

    func testConfiguredOrderControlsWhichSkipIsConsumed() throws {
        for order in [MediaSkipGesture.Order.forwardThenBackward, .none] {
            var now: TimeInterval = 100
            let (root, coordinator, podcasts, _) = try skipFixture(uptime: { now }, order: order)
            defer { try? FileManager.default.removeItem(at: root) }

            podcasts.receiveRemoteSkip(.forward, at: now)
            XCTAssertEqual(podcasts.position, 145)
            now += 0.5
            coordinator.skip(.backward)

            XCTAssertEqual(coordinator.switching, order == .forwardThenBackward)
            XCTAssertEqual(podcasts.position, order == .forwardThenBackward ? 145 : 135)
        }
    }

    func testMusicRemoteAndInAppSkipsSwitchToPodcasts() throws {
        var now: TimeInterval = 100
        let (root, coordinator, podcasts, music) = try skipFixture(uptime: { now }, active: .music)
        defer { try? FileManager.default.removeItem(at: root) }

        music.receiveRemoteSkip(.backward, at: now)
        now += 0.25
        podcasts.receiveRemoteSkip(.forward, at: now)
        XCTAssertFalse(coordinator.switching, "A command from the inactive session cannot finish the gesture")
        coordinator.skip(.forward)
        XCTAssertTrue(coordinator.switching)
    }

    func testObservedSystemSkipsCompleteTheGestureWithoutReplayingTheCommands() throws {
        var now: TimeInterval = 100
        let (root, coordinator, _, music) = try skipFixture(uptime: { now }, active: .music)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(music.observedSystemSkip?(.backward, now), false)
        XCTAssertFalse(coordinator.switching)
        now += 0.5
        XCTAssertEqual(music.observedSystemSkip?(.forward, now), true)
        XCTAssertTrue(coordinator.switching)
    }

    func testSystemSkipDirectionUsesTrackIndexAndDistinguishesNaturalEnd() {
        let playing = SystemMusicPlaybackSample(index: 2, position: 30, duration: 180, time: 100)
        let nearEnd = SystemMusicPlaybackSample(index: 2, position: 179.8, duration: 180, time: 100)
        let next = SystemMusicPlaybackSample(index: 3, position: 0.1, duration: 180, time: 100.2)
        let previous = SystemMusicPlaybackSample(index: 1, position: 0.1, duration: 180, time: 100.2)
        let restart = SystemMusicPlaybackSample(index: 2, position: 0.1, duration: 180, time: 100.2)
        let seek = SystemMusicPlaybackSample(index: 2, position: 12, duration: 180, time: 100.2)
        let delayed = SystemMusicPlaybackSample(index: 3, position: 0.1, duration: 180, time: 101)

        XCTAssertEqual(next.skip(from: playing), .forward)
        XCTAssertEqual(previous.skip(from: playing), .backward)
        XCTAssertEqual(restart.skip(from: playing), .backward)
        XCTAssertNil(next.skip(from: nearEnd))
        XCTAssertNil(restart.skip(from: nearEnd))
        XCTAssertNil(seek.skip(from: playing))
        XCTAssertNil(delayed.skip(from: playing))
    }

    func testPodcastRemoteSkipsReachTheirOwnPlayerWithoutCoordinator() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PodcastLibraryController(url: root.appendingPathComponent("library.json"))
        var episode = PodcastEpisode(showID: "show", guid: "test", title: "Test", publishedAt: Date(), mediaURL: URL(string: "https://example.com/audio.mp3")!)
        episode.duration = 600
        try library.edit { state in
            state.episodes[episode.id] = episode; state.currentEpisodeID = episode.id
            var progress = PodcastEpisodeState(); progress.position = 100; state.progress[episode.id] = progress
            state.settings.skipForward = 45; state.settings.skipBack = 10
        }
        let player = PodcastPlaybackController(library: library)
        player.receiveRemoteSkip(.forward)
        XCTAssertEqual(player.position, 145)
        player.receiveRemoteSkip(.backward)
        XCTAssertEqual(player.position, 135)
    }
}

final class VaultMusicTests: XCTestCase {
    func testRangeReadsDeduplicateAndVersionCacheIsolated() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data((0..<(MusicFileProtocol.chunkSize * 3)).map { UInt8($0 % 251) })
        let server = FakeMusicServer(bytes: bytes)
        let cache = try VaultMusicCache(root: root) { try await server.request($0) }
        let song = MusicSong(file: file(size: bytes.count), peer: "Mac")
        async let a = cache.range(song: song, offset: 10, length: 100)
        async let b = cache.range(song: song, offset: 20, length: 100)
        let (first, second) = try await (a, b)
        XCTAssertEqual(first, bytes.subdata(in: 10..<110)); XCTAssertEqual(second, bytes.subdata(in: 20..<120))
        let count = await server.readCount; XCTAssertEqual(count, 1)
        var changed = file(size: bytes.count); changed.version = "v2"
        _ = try await cache.range(song: MusicSong(file: changed, peer: "Mac"), offset: 10, length: 100)
        let updatedCount = await server.readCount; XCTAssertEqual(updatedCount, 2)
    }
    func testDownloadAtomicInstallationAndRemovalNeverMutatesServer() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data(repeating: 42, count: MusicFileProtocol.chunkSize + 31)
        let server = FakeMusicServer(bytes: bytes)
        let cache = try VaultMusicCache(root: root) { try await server.request($0) }
        let song = MusicSong(file: file(size: bytes.count), peer: "Mac")
        let url = try await cache.download(song)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertTrue(VaultMusicCache.complete(url, size: Int64(bytes.count)))
        try await cache.purge(keeping: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let operations = await server.operations
        XCTAssertTrue(operations.allSatisfy { $0 == .read })
    }
    func testIncompleteRangeNeverCreatesPlayableCache() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = try VaultMusicCache(root: root) { _ in try JSONEncoder().encode(MusicFileResponse(data: Data([0]))) }
        let song = MusicSong(file: file(size: 100), peer: "Mac")
        do { _ = try await cache.download(song); XCTFail("Incomplete download accepted") } catch {}
        XCTAssertFalse(VaultMusicCache.complete(VaultMusicCache.url(root: root, song: song), size: 100))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
    func testCancelledDownloadCleansStagingFile() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let server = FakeMusicServer(bytes: Data(repeating: 1, count: MusicFileProtocol.chunkSize * 3), delay: 100_000_000)
        let cache = try VaultMusicCache(root: root) { try await server.request($0) }
        let song = MusicSong(file: file(size: MusicFileProtocol.chunkSize * 3), peer: "Mac")
        let work = Task { try await cache.download(song) }
        try await Task.sleep(for: .milliseconds(20)); work.cancel()
        do { _ = try await work.value; XCTFail("Cancelled download succeeded") } catch {}
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
    @MainActor func testArtistAndAlbumMatchAcrossSourcesWithoutSongIDCollision() {
        let apple = MusicSong(TestAppleSong())
        var value = file(size: 100); value.artist = "beyonce"; value.albumArtist = "beyonce"; value.album = "Album"
        let vault = MusicSong(file: value, peer: "Mac")
        XCTAssertEqual(apple.artistPersistentID, vault.artistPersistentID)
        XCTAssertEqual(apple.albumPersistentID, vault.albumPersistentID)
        XCTAssertNotEqual(apple.persistentID, vault.persistentID)
    }
    @MainActor func testPlaylistSourceGuardsAndPickerFiltering() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let controller = VaultMusicController(directory: root)
        let server = FakeMusicServer(bytes: wave(seconds: 2))
        try controller.configure(peer: { "Mac" }, request: { try await server.request($0) })
        await controller.refresh()
        let song = try XCTUnwrap(controller.songs.first)
        let playlist = try controller.createPlaylist(name: "Offline", songs: [song])
        XCTAssertThrowsError(try controller.add([MusicSong(TestAppleSong())], to: playlist))
        let picker = MusicPlaylistSongPicker(playlist: playlist, songProvider: { [MusicSong(TestAppleSong()), song] }, addSongs: { _ in })
        picker.loadViewIfNeeded()
        XCTAssertEqual(picker.tableView(picker.tableView, numberOfRowsInSection: 0), 1)
        let restored = VaultMusicController(directory: root)
        XCTAssertEqual(restored.playlists.first?.items.map(\.persistentID), [song.persistentID])
    }
    @MainActor func testAutomaticCacheAndExplicitDeletionSurviveRelaunch() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let controller = VaultMusicController(directory: root)
        let server = FakeMusicServer(bytes: wave(seconds: 2))
        try controller.configure(peer: { "Mac" }, request: { try await server.request($0) })
        await controller.refresh()
        let song = try XCTUnwrap(controller.songs.first)
        let playlist = try controller.createPlaylist(name: "Most Played", songs: [song])
        controller.recordPlay(playlistID: playlist.persistentID)
        try await until { controller.isCached(song) }
        try await controller.removeCachedSong(song)
        XCTAssertFalse(controller.isCached(song))
        controller.recordPlay(playlistID: playlist.persistentID)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(controller.isCached(song))
        try controller.cacheSongs([song])
        try await until { controller.isCached(song) }
        try controller.setAutomaticPlaylistCount(0)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(controller.isCached(song))
        let restored = VaultMusicController(directory: root)
        XCTAssertEqual(restored.state.automaticPlaylistCount, 0)
        XCTAssertTrue(restored.isCached(song))
        XCTAssertTrue(restored.state.manual.contains(song.persistentID))
    }
    @MainActor func testRealAVPlayerStreamsSeeksAndCacheDecodesOffline() async throws {
        try AVAudioSession.sharedInstance().setCategory(.playback)
        try AVAudioSession.sharedInstance().setActive(true)
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "streaming", withExtension: "mp4"))
        let bytes = try Data(contentsOf: fixture)
        var info = file(size: bytes.count, duration: 180); info.path = "Artist/Album/streaming.mp4"
        let server = FakeMusicServer(bytes: bytes, delay: 500_000_000, fileInfo: info)
        let vault = VaultMusicController(directory: root)
        try vault.configure(peer: { "Mac" }, request: { try await server.request($0) })
        await vault.refresh()
        let song = try XCTUnwrap(vault.songs.first)
        let engine = AVPlayer()
        let player = MusicPlaybackController(defaults: UserDefaults(suiteName: UUID().uuidString)!, vault: vault, filePlayer: engine)
        try await player.play([song])
        try await until { player.isPlaying }
        let bytesRead = await server.bytesRead
        XCTAssertLessThan(bytesRead, bytes.count, "Playback should start without a full download")
        player.seek(to: 150)
        try await until { engine.currentTime().seconds >= 149 }
        player.togglePlayPause()
        try vault.cacheSongs([song])
        try await until { vault.isCached(song) }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(vault.localURL(song))), bytes)
        await server.setOffline()
        let before = await server.readCount
        let asset = AVURLAsset(url: try XCTUnwrap(vault.localURL(song)))
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        XCTAssertNotNil(output.copyNextSampleBuffer())
        reader.cancelReading()
        let after = await server.readCount
        XCTAssertEqual(before, after, "Offline decoding must not contact the Mac")
    }
    @MainActor func testVaultNowPlayingArtworkFollowsThePlayerItem() async throws {
        let root = temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = wave(seconds: 10)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        var firstFile = file(size: bytes.count)
        firstFile.artwork = try XCTUnwrap(image.pngData())
        var secondFile = firstFile
        secondFile.path = "Artist/Album/Second.wav"
        secondFile.title = "Second"
        secondFile.artwork = nil

        let vault = VaultMusicController(directory: root)
        let server = FakeMusicServer(bytes: bytes)
        try vault.configure(peer: { "Mac" }, request: { try await server.request($0) })
        let first = MusicSong(file: firstFile, peer: "Mac")
        let second = MusicSong(file: secondFile, peer: "Mac")
        let engine = AVPlayer()
        let player = MusicPlaybackController(defaults: UserDefaults(suiteName: UUID().uuidString)!, vault: vault, filePlayer: engine)
        defer { player.pause() }

        try await player.play([first, second])
        XCTAssertTrue(player.fileSession.automaticallyPublishesNowPlayingInfo)
        let item = try XCTUnwrap(engine.currentItem)
        let info = try XCTUnwrap(item.nowPlayingInfo)
        let artwork = try XCTUnwrap(info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, first.title)
        XCTAssertEqual(artwork.image(at: artwork.bounds.size)?.pngData(), UIImage(data: try XCTUnwrap(firstFile.artwork))?.pngData())
        XCTAssertNil(info[MPNowPlayingInfoPropertyPlaybackRate])

        player.pause()
        XCTAssertTrue(engine.currentItem === item)
        XCTAssertTrue(item.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork === artwork)
        player.next()
        try await until { engine.currentItem?.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "Second" }
        XCTAssertNil(engine.currentItem?.nowPlayingInfo?[MPMediaItemPropertyArtwork])
    }

    @MainActor func testVaultNowPlayingReadsUnindexedEmbeddedArtwork() async throws {
        let root = temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let waveURL = root.appendingPathComponent("source.wav")
        try wave(seconds: 3).write(to: waveURL)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        let tag = AVMutableMetadataItem()
        tag.identifier = .iTunesMetadataCoverArt
        tag.dataType = kCMMetadataBaseDataType_PNG as String
        tag.value = try XCTUnwrap(image.pngData()) as NSData
        let exporter = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: waveURL), presetName: AVAssetExportPresetAppleM4A))
        exporter.metadata = [tag]
        let songURL = root.appendingPathComponent("song.m4a")
        try await exporter.export(to: songURL, as: .m4a)

        let vault = VaultMusicController(directory: root)
        try await vault.importSong(at: songURL, key: "embedded-artwork", title: "Embedded Cover", playlists: [])
        let song = try XCTUnwrap(vault.songs.first)
        XCTAssertNil(song.file?.artwork)
        let engine = AVPlayer()
        let player = MusicPlaybackController(defaults: UserDefaults(suiteName: UUID().uuidString)!, vault: vault, filePlayer: engine)
        defer { player.pause() }
        try await player.play([song])
        try await until { engine.currentItem?.nowPlayingInfo?[MPMediaItemPropertyArtwork] != nil }
    }

    @MainActor func testVaultQueueTransportAndRepeat() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let vault = VaultMusicController(directory: root)
        let server = FakeMusicServer(bytes: wave(seconds: 10))
        try vault.configure(peer: { "Mac" }, request: { try await server.request($0) })
        await vault.refresh()
        let first = try XCTUnwrap(vault.songs.first)
        var secondFile = try XCTUnwrap(first.file); secondFile.path = "Artist/Album/Second.wav"
        let second = MusicSong(file: secondFile, peer: "Mac")
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let player = MusicPlaybackController(defaults: defaults, vault: vault)
        try await player.play([first, second])
        try await until { player.isPlaying }
        player.seek(to: 4)
        try await until { player.playbackTime >= 3.9 }
        player.togglePlayPause()
        XCTAssertFalse(player.isPlaying)
        try await player.resume()
        try await until { player.isPlaying }
        player.next()
        try await until { player.nowPlaying?.persistentID == second.persistentID && player.isPlaying }
        player.previous()
        try await until { player.nowPlaying?.persistentID == first.persistentID && player.isPlaying }
        player.cycleRepeat(); player.cycleRepeat()
        XCTAssertEqual(player.repeatMode, .one)
        player.togglePlayPause()
    }

    @MainActor func testShuffledVaultQueueRepeatsWithoutReplayingItsLastSongFirst() async throws {
        let root = temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = VaultMusicController(directory: root)
        let source = root.appendingPathComponent("source.wav")
        try wave(seconds: 30).write(to: source)
        for index in 1...4 {
            try await vault.importSong(at: source, key: "song-\(index)", title: "Song \(index)", playlists: [])
        }
        XCTAssertEqual(vault.songs.count, 4)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let engine = AVPlayer()
        let player = MusicPlaybackController(defaults: defaults, vault: vault, filePlayer: engine)
        defer { player.pause() }

        try await player.play(vault.songs, shuffle: true)
        let originalIDs = vault.songs.map(\.persistentID)
        player.cycleRepeat()

        for _ in 0..<2 {
            for index in 1..<vault.songs.count {
                player.next()
                try await until { player.currentIndex == index && engine.currentItem != nil }
            }
            let previousLast = player.nowPlaying?.persistentID
            let lastItem = try XCTUnwrap(engine.currentItem)
            NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: lastItem)
            try await until { player.currentIndex == 0 && engine.currentItem != nil && engine.currentItem !== lastItem }
            XCTAssertEqual(player.queue.map(\.persistentID).sorted(), originalIDs.sorted())
            XCTAssertEqual(player.nowPlaying?.persistentID, player.queue.first?.persistentID)
            XCTAssertNotEqual(player.nowPlaying?.persistentID, previousLast)
        }
        let data = try XCTUnwrap(defaults.data(forKey: "LunaMusic.playbackQueue.v1"))
        let snapshot = try JSONDecoder().decode(MusicQueueSnapshot.self, from: data)
        XCTAssertEqual(snapshot.originalSongIDs, originalIDs)
        XCTAssertEqual(snapshot.songIDs, player.queue.map(\.persistentID))
    }

    @MainActor func testPauseLeavesRestoredMusicAndPodcastQueuesUntouched() throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let snapshot = MusicQueueSnapshot(songIDs: [1], currentIndex: 0, playbackTime: 42,
                                         originalSongIDs: [1], shuffleEnabled: false, repeatMode: 0)
        let savedMusic = try JSONEncoder().encode(snapshot)
        defaults.set(savedMusic, forKey: "LunaMusic.playbackQueue.v1")
        let music = MusicPlaybackController(defaults: defaults, vault: VaultMusicController(directory: root.appendingPathComponent("music")))
        let library = PodcastLibraryController(url: root.appendingPathComponent("podcasts.json"))
        let episode = PodcastEpisode(showID: "test", guid: "pause", title: "Pause", publishedAt: Date(), mediaURL: URL(string: "https://example.com/podcast.mp3")!)
        try library.edit {
            $0.episodes[episode.id] = episode; $0.currentEpisodeID = episode.id
            $0.queue = [episode.id]
            var progress = PodcastEpisodeState(); progress.position = 75
            $0.progress[episode.id] = progress
        }
        let podcasts = PodcastPlaybackController(library: library)
        var changes = 0
        let observations = [music.objectWillChange.sink { changes += 1 },
                            podcasts.objectWillChange.sink { changes += 1 }]
        defer { observations.forEach { $0.cancel() } }
        for surface in [MediaPlaybackCoordinator.Surface.music, .podcasts] {
            defaults.set(surface.rawValue, forKey: "LunaMusic.activeMedia")
            let coordinator = MediaPlaybackCoordinator(music: music, podcasts: podcasts, defaults: defaults)
            coordinator.install()
            coordinator.pause(); coordinator.pause()
            XCTAssertEqual(changes, 0, "An idle pause must not mutate either player")
            XCTAssertEqual(coordinator.active, surface)
            XCTAssertFalse(music.isPlaying); XCTAssertFalse(podcasts.isPlaying)
            XCTAssertTrue(music.hasRestorableQueue)
            XCTAssertEqual(defaults.data(forKey: "LunaMusic.playbackQueue.v1"), savedMusic)
            XCTAssertEqual(podcasts.position, 75)
            XCTAssertEqual(library.state.queue, [episode.id])
            XCTAssertNil(podcasts.player.currentItem, "Pause must not prepare restored audio")
        }
    }
    @MainActor func testPauseCancelsMusicWhileFirstBytesAreLoading() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let vault = VaultMusicController(directory: root.appendingPathComponent("music"))
        let server = FakeMusicServer(bytes: wave(seconds: 10), delay: 300_000_000)
        try vault.configure(peer: { "Mac" }, request: { try await server.request($0) })
        await vault.refresh()
        let song = try XCTUnwrap(vault.songs.first)
        let music = MusicPlaybackController(defaults: UserDefaults(suiteName: UUID().uuidString)!, vault: vault)
        let podcasts = PodcastPlaybackController(library: PodcastLibraryController(url: root.appendingPathComponent("podcasts.json")))
        let coordinator = MediaPlaybackCoordinator(music: music, podcasts: podcasts,
                                                   defaults: UserDefaults(suiteName: UUID().uuidString)!)
        coordinator.install()
        defer { music.pause() }
        let request = Task { try await music.play([song]) }
        try await until { music.isBuffering }
        XCTAssertFalse(music.isPlaying)
        coordinator.pause()
        XCTAssertFalse(music.isBuffering)
        _ = try? await request.value
        XCTAssertFalse(music.isPlaying); XCTAssertFalse(music.isBuffering)
        XCTAssertEqual(music.nowPlaying?.persistentID, song.persistentID)
    }
    @MainActor func testRemoteSkipsAndQueueChordPreserveBothPlaybackPositions() async throws {
        let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let vault = VaultMusicController(directory: root.appendingPathComponent("music"))
        let server = FakeMusicServer(bytes: wave(seconds: 60))
        try vault.configure(peer: { "Mac" }, request: { try await server.request($0) })
        await vault.refresh()
        let first = try XCTUnwrap(vault.songs.first)
        var secondFile = try XCTUnwrap(first.file); secondFile.path = "Second.wav"
        let second = MusicSong(file: secondFile, peer: "Mac")
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let music = MusicPlaybackController(defaults: defaults, vault: vault)
        let library = PodcastLibraryController(url: root.appendingPathComponent("podcasts.json"))
        let media = try XCTUnwrap(Bundle(for: VaultMusicTests.self).url(forResource: "streaming", withExtension: "mp4"))
        var episode = PodcastEpisode(showID: "test", guid: "remote", title: "Remote", publishedAt: Date(), mediaURL: media)
        episode.duration = 180
        try library.edit { $0.episodes[episode.id] = episode; $0.settings.downloadByteLimit = 0 }
        let downloads = PodcastDownloads(directory: root.appendingPathComponent("Downloads"), library: library, sessionConfiguration: .ephemeral)
        let podcasts = PodcastPlaybackController(library: library, downloads: downloads)
        let coordinator = MediaPlaybackCoordinator(music: music, podcasts: podcasts, defaults: defaults)
        coordinator.install()
        defer { music.pause(); podcasts.pause(); downloads.stop() }

        try await music.play([first, second]); try await until { music.isPlaying && music.fileSession.isActive }
        music.receiveRemoteSkip(.forward)
        try await until { music.nowPlaying?.persistentID == second.persistentID && music.isPlaying }
        music.pause()
        music.receiveRemoteSkip(.backward)
        try await until { music.nowPlaying?.persistentID == first.persistentID }
        music.pause(); music.seek(to: 12)
        try await until { abs(music.playbackTime - 12) < 0.2 }

        try await podcasts.play(episode); try await until { podcasts.isPlaying && podcasts.session.isActive }
        podcasts.pause(); podcasts.seek(to: 60)
        try await until { abs(podcasts.player.currentTime().seconds - 60) < 0.2 }
        podcasts.receiveRemoteSkip(.forward)
        XCTAssertEqual(podcasts.position, 90, accuracy: 0.2)
        try await until { abs(podcasts.player.currentTime().seconds - 90) < 0.2 }
        podcasts.receiveRemoteSkip(.backward)
        XCTAssertEqual(podcasts.position, 75, accuracy: 0.2)
        try await until { abs(podcasts.player.currentTime().seconds - 75) < 0.2 }

        XCTAssertNil(coordinator.playingSurface)
        XCTAssertTrue(coordinator.canSwitch)
        podcasts.receiveRemoteSkip(.backward)
        XCTAssertEqual(podcasts.position, 60, accuracy: 0.2)
        try await until { abs(podcasts.player.currentTime().seconds - 60) < 0.2 }
        podcasts.receiveRemoteSkip(.forward)
        try await until { coordinator.active == .music && music.isPlaying && music.fileSession.isActive }
        XCTAssertEqual(coordinator.playingSurface, .music)
        XCTAssertEqual(podcasts.position, 60, accuracy: 0.2)
        XCTAssertEqual(music.nowPlaying?.persistentID, first.persistentID)
        XCTAssertGreaterThanOrEqual(music.playbackTime, 11.8)
        music.pause()
        music.receiveRemoteSkip(.backward)
        try await until { music.playbackTime < 0.2 }
        coordinator.skip(.forward)
        try await until { coordinator.active == .podcasts && podcasts.isPlaying && podcasts.session.isActive }
        XCTAssertEqual(coordinator.playingSurface, .podcasts)
        XCTAssertLessThan(music.playbackTime, 0.2)
        XCTAssertEqual(music.nowPlaying?.persistentID, first.persistentID)
        XCTAssertEqual(podcasts.currentEpisode?.id, episode.id)
        XCTAssertGreaterThanOrEqual(podcasts.position, 59.8)
        XCTAssertNil(coordinator.errorMessage)
    }
    @MainActor private func until(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<600 { if condition() { return }; try await Task.sleep(for: .milliseconds(50)) }
        XCTFail("Timed out waiting for playback/cache state", file: file, line: line)
        throw MusicFileError("Test timed out")
    }
    private func temporary() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); return root
    }
    private func file(size: Int, duration: Double = 10) -> MusicFile {
        MusicFile(path: "Artist/Album/Song.wav", version: "v1", size: Int64(size), title: "Song", artist: "Artist", album: "Album", duration: duration)
    }
    private func wave(seconds: Int) -> Data {
        let count = 44_100 * seconds * 2
        var data = Data()
        func text(_ value: String) { data.append(Data(value.utf8)) }
        func word(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func number(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        text("RIFF"); number(UInt32(36 + count)); text("WAVEfmt "); number(16); word(1); word(1)
        number(44_100); number(88_200); word(2); word(16); text("data"); number(UInt32(count))
        data.append(Data(count: count)); return data
    }
}
private final class TestAppleSong: MPMediaItem {
    override var persistentID: UInt64 { 1 }
    override var title: String? { "Apple Song" }
    override var artist: String? { "Beyoncé" }
    override var albumArtist: String? { "Beyoncé" }
    override var albumTitle: String? { "Album" }
}
private actor FakeMusicServer {
    let bytes: Data
    let delay: UInt64
    let fileInfo: MusicFile?
    var readCount = 0
    var bytesRead = 0
    var operations: [MusicFileRequest.Operation] = []
    var offline = false
    init(bytes: Data, delay: UInt64 = 0, fileInfo: MusicFile? = nil) { self.bytes = bytes; self.delay = delay; self.fileInfo = fileInfo }
    func setOffline() { offline = true }
    func request(_ data: Data) async throws -> Data {
        if offline { throw MusicFileError("Offline") }
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        let request = try JSONDecoder().decode(MusicFileRequest.self, from: data)
        operations.append(request.operation)
        if request.operation == .catalog {
            return try JSONEncoder().encode(MusicFileResponse(files: [fileInfo ?? MusicFile(path: "Artist/Album/Song.wav", version: "v1", size: Int64(bytes.count), title: "Song", artist: "Artist", album: "Album", duration: Double(bytes.count - 44) / 88_200)], generation: "test"))
        }
        readCount += 1; bytesRead += request.length
        return try JSONEncoder().encode(MusicFileResponse(data: bytes.subdata(in: Int(request.offset)..<Int(request.offset) + request.length)))
    }
}

@MainActor final class PodcastRuntimeTests: XCTestCase {
    func testNoHistoryResumeDoesNotTakeAudioOwnership() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = PodcastLibraryController(url: directory.appendingPathComponent("library.json"))
        let player = PodcastPlaybackController(library: library)
        var activations = 0; player.willPlay = { activations += 1 }
        try await player.resumeLastPodcast()
        try await player.resumeLastPodcast(pauseImmediately: true)
        XCTAssertEqual(activations, 0); XCTAssertNil(player.currentEpisode); XCTAssertFalse(player.isPlaying)
    }
    func testColdRestoreRetainsExactEpisodeAndPositionPaused() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = PodcastLibraryController(url: directory.appendingPathComponent("library.json"))
        let episode = PodcastEpisode(showID: "show", guid: "last", title: "Last Played", publishedAt: Date(), mediaURL: URL(string: "https://example.com/last.mp3")!)
        try library.edit { $0.episodes[episode.id] = episode }
        try library.requireStore().recordPlaybackStarted(episode.id)
        try library.requireStore().recordPosition(episode.id, position: 123.5)
        let restored = PodcastLibraryController(url: directory.appendingPathComponent("library.json"))
        let player = PodcastPlaybackController(library: restored)
        XCTAssertEqual(player.currentEpisode?.id, episode.id); XCTAssertEqual(player.position, 123.5); XCTAssertFalse(player.isPlaying)
    }
    func testRateAndSeekRejectNonFiniteValues() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = PodcastPlaybackController(library: PodcastLibraryController(url: directory.appendingPathComponent("library.json")))
        player.setRate(.nan); player.setRate(0); player.setRate(10); player.seek(to: .infinity)
        XCTAssertEqual(player.rate, 1); XCTAssertEqual(player.position, 0)
        player.setRate(1.5); XCTAssertEqual(player.rate, 1.5)
        player.setSleepTimer(minutes: nil, endOfEpisode: true); XCTAssertTrue(player.sleepAtEpisodeEnd)
        player.setSleepTimer(minutes: nil); XCTAssertFalse(player.sleepAtEpisodeEnd)
    }
}

@MainActor final class PodcastRegressionTests: XCTestCase {
    func testPlaybackPreparesSpokenAudioAndDoesNotQueueTheShow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = PodcastLibraryController(url: directory.appendingPathComponent("library.json"))
        let media = try XCTUnwrap(Bundle(for: VaultMusicTests.self).url(forResource: "streaming", withExtension: "mp4"))
        let episode = PodcastEpisode(showID: "show", guid: "one", title: "One", publishedAt: Date(), mediaURL: media)
        let other = PodcastEpisode(showID: "show", guid: "two", title: "Two", publishedAt: .distantPast, mediaURL: media)
        try library.edit { $0.episodes = [episode.id: episode, other.id: other]; $0.continuation = [other.id] }
        let player = PodcastPlaybackController(library: library)
        defer { player.pause() }
        try await player.play(episode)
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
        XCTAssertEqual(AVAudioSession.sharedInstance().mode, .spokenAudio)
        XCTAssertFalse(AVAudioSession.sharedInstance().categoryOptions.contains(.allowAirPlay))
        XCTAssertNotNil(player.player.currentItem)
        XCTAssertNil(player.errorMessage)
        XCTAssertTrue(library.state.queue.isEmpty)
        XCTAssertTrue(library.state.continuation.isEmpty)
        for _ in 0..<100 {
            if player.isPlaying || player.errorMessage != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNil(player.errorMessage)
        XCTAssertTrue(player.isPlaying, "The local podcast fixture must actually start playback")
    }

    func testOldAutomaticBacklogIsDiscardedButExplicitQueueSurvives() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.json")
        let store = try PodcastStore(url: url)
        let episode = PodcastEpisode(showID: "show", guid: "one", title: "One", publishedAt: Date(), mediaURL: URL(string: "https://example.com/one.mp3")!)
        try store.update { $0.episodes[episode.id] = episode; $0.currentEpisodeID = episode.id; $0.queue = ["explicit"]; $0.continuation = ["automatic"] }
        let restored = try PodcastStore(url: url)
        XCTAssertEqual(restored.state.queue, ["explicit"])
        XCTAssertTrue(restored.state.continuation.isEmpty)
        // Also ignore a stale backlog if introduced after loading.
        try restored.update { $0.queue = []; $0.continuation = [episode.id] }
        XCTAssertNil(try restored.finishNaturally(episode.id))
        XCTAssertTrue(restored.state.naturallyExhaustedQueue)
    }

    func testRepeatedDirectoryTapsPushOnlyOnceAndShowLoading() async throws {
        let controller = DelayedPodcastList()
        let navigation = UINavigationController(rootViewController: controller)
        navigation.loadViewIfNeeded(); controller.loadViewIfNeeded()
        let result = PodcastDirectoryResult(id: "test", title: "Test", author: "", collectionID: "test")
        controller.sections = [.init(title: "Shows", rows: [.directory(result)])]
        controller.openDirectory(result); controller.openDirectory(result)
        XCTAssertEqual(controller.openingDirectoryID, result.id)
        XCTAssertFalse(controller.table.allowsSelection)
        let cell = controller.tableView(controller.table, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertEqual(cell.accessoryView?.accessibilityIdentifier, "podcasts.opening")
        await controller.directoryTask?.value
        XCTAssertEqual(controller.loads, 1)
        XCTAssertEqual(navigation.viewControllers.count, 2)
        XCTAssertNil(controller.openingDirectoryID)
        XCTAssertTrue(controller.table.allowsSelection)
    }

    func testCancelledDirectoryLoadDoesNotPush() async throws {
        let controller = DelayedPodcastList()
        let navigation = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()
        controller.openDirectory(PodcastDirectoryResult(id: "test", title: "Test", author: "", collectionID: "test"))
        let task = controller.directoryTask
        controller.cancelDirectoryOpening()
        await task?.value
        XCTAssertEqual(navigation.viewControllers.count, 1)
        XCTAssertTrue(controller.table.allowsSelection)
    }

    func testPresentedPlayerFollowsQueueSwitchInBothDirections() async throws {
        let coordinator = MediaPlaybackCoordinator.shared
        coordinator.install()
        let previous = coordinator.active
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        MusicPlaybackController.shared.willPlay?()
        let host = MediaLibraryNavigationController(); window.rootViewController = host; window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            if previous == .music { MusicPlaybackController.shared.willPlay?() }
            else { PodcastPlaybackController.shared.willPlay?() }
        }
        let music = MusicPlayerViewController(showQueue: true)
        let presented = expectation(description: "Music player presented")
        host.present(music, animated: false) { presented.fulfill() }
        await fulfillment(of: [presented], timeout: 5)
        XCTAssertTrue(host.presentedViewController === music)
        // Exercise the same surface notifications sent by a successful switch,
        // without requiring an Apple Music account in the simulator.
        PodcastPlaybackController.shared.willPlay?()
        for _ in 0..<40 {
            if let navigation = host.presentedViewController as? UINavigationController,
               (navigation.topViewController as? PodcastPlayerViewController)?.showsQueue == true,
               navigation.topViewController?.viewIfLoaded?.window != nil,
               !navigation.isBeingPresented { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(host.surface, .podcasts)
        XCTAssertEqual(((host.presentedViewController as? UINavigationController)?.topViewController as? PodcastPlayerViewController)?.showsQueue, true)
        MusicPlaybackController.shared.willPlay?()
        for _ in 0..<40 {
            if host.presentedViewController is MusicPlayerViewController { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(host.surface, .music)
        XCTAssertTrue(host.presentedViewController is MusicPlayerViewController)
        XCTAssertEqual(host.presentedViewController?.view.accessibilityIdentifier, "music.playback.queue")
        host.dismiss(animated: false)
    }

    func testSearchShowsHorizonLoadingAndClearingCancelsIt() {
        let controller = PodcastBrowserViewController()
        let owner = UIViewController()
        controller.loadViewIfNeeded(); controller.navigationOwner = owner; controller.mode = 3
        let search = owner.navigationItem.searchController!
        search.searchBar.text = "Some More News"
        controller.updateSearchResults(for: search)
        XCTAssertTrue(controller.isSearching)
        XCTAssertEqual(controller.table.tableFooterView?.subviews.first?.accessibilityIdentifier, "podcasts.loading")
        search.searchBar.text = ""
        controller.updateSearchResults(for: search)
        XCTAssertFalse(controller.isSearching)
    }
}

@MainActor private final class DelayedPodcastList: PodcastListViewController {
    var loads = 0
    override func directoryDestination(_ result: PodcastDirectoryResult) async throws -> UIViewController {
        loads += 1
        try await Task.sleep(for: .milliseconds(50))
        return UIViewController()
    }
}

@MainActor final class PodcastLoadingTests: XCTestCase {
    private func library() -> (PodcastLibraryController, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PodcastLoadingProtocol.self]
        return (PodcastLibraryController(url: root.appendingPathComponent("library.json"), session: URLSession(configuration: configuration)), root)
    }
    func testPastedLinksNavigateWithoutFollowingOrLeavingResults() async throws {
        let (library, root) = library()
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PodcastLoadingProtocol.self]
        let directory = PodcastDirectory(session: URLSession(configuration: configuration))
        for address in ["https://podcast.test/feed", "https://podcasts.apple.com/us/podcast/id123",
                        "https://podcasts.apple.com/us/podcast/id123?i=456"] {
            let controller = PodcastLibraryViewController()
            let navigation = UINavigationController(rootViewController: controller)
            navigation.loadViewIfNeeded()
            controller.loadViewIfNeeded()
            let browser = try XCTUnwrap(controller.children.first as? PodcastBrowserViewController)
            browser.podcasts = library
            browser.directory = directory
            controller.rootSearch.field.text = address
            controller.rootSearch.onQueryChange?(address)
            for _ in 0..<100 where browser.isSearching { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(controller.rootSearch.field.text, "")
            XCTAssertEqual(library.state.shows.values.first?.followed, false)
            if address.contains("?i=") {
                let page = try XCTUnwrap(navigation.topViewController as? PodcastEpisodeViewController)
                XCTAssertEqual(page.episode.guid, "one")
            } else {
                XCTAssertTrue(navigation.topViewController is PodcastShowViewController)
            }
        }
        let show = try XCTUnwrap(library.state.shows.values.first)
        XCTAssertEqual(show.directoryID, "123")
        let sharing = try XCTUnwrap(PodcastSharing(show: show, from: UIViewController()))
        XCTAssertEqual(sharing.menu.children.map(\.title), ["Share Show", "Share RSS Feed"])
    }

    func testPrefetchedShowOpensWithoutSecondFetchOrFollowing() async throws {
        let (library, root) = library(); defer { try? FileManager.default.removeItem(at: root) }
        let url = URL(string: "https://podcast.test/\(UUID()).xml")!
        let result = PodcastDirectoryResult(id: "show", title: "Show", author: "", feedURL: url, collectionID: "show")
        await library.prefetch(result)
        XCTAssertTrue(library.state.shows.isEmpty)
        let id = try await library.addFeed(url, follow: false)
        XCTAssertEqual(PodcastLoadingProtocol.count(url), 1)
        XCTAssertEqual(library.state.shows[id]?.followed, false)
        _ = try await library.addFeed(url, follow: false)
        XCTAssertEqual(PodcastLoadingProtocol.count(url), 1)
    }
    func testTargetedRefreshIsNotLostBehindAnotherShowRefresh() async throws {
        let (library, root) = library(); defer { try? FileManager.default.removeItem(at: root) }
        let first = PodcastShow(feedURL: URL(string: "https://podcast.test/\(UUID()).xml")!, title: "First")
        let second = PodcastShow(feedURL: URL(string: "https://podcast.test/\(UUID()).xml")!, title: "Second")
        try library.edit { $0.shows = [first.id: first, second.id: second] }
        async let a: Void = library.refresh(showIDs: [first.id], force: true)
        async let b: Void = library.refresh(showIDs: [second.id], force: true)
        _ = await (a, b)
        XCTAssertNotNil(library.state.shows[first.id]?.lastRefresh)
        XCTAssertNotNil(library.state.shows[second.id]?.lastRefresh)
        XCTAssertFalse(library.isRefreshing)
        XCTAssertTrue(library.refreshingShowIDs.isEmpty)
    }
    func testCategoryShowsLoadingImmediately() {
        let controller = PodcastCategoryViewController(category: ("1303", "Comedy"))
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [PodcastLoadingProtocol.self]
        controller.directory = PodcastDirectory(session: URLSession(configuration: configuration))
        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.table.tableFooterView?.subviews.first?.accessibilityIdentifier, "podcasts.loading")
    }
    func testFailedAudioClearsLoadingAndSurfacesError() async throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_STREAM_FIXTURE_URL"], let url = URL(string: base) else { throw XCTSkip("Run with the local podcast fixture.") }
        let (library, root) = library(); defer { try? FileManager.default.removeItem(at: root) }
        let episode = PodcastEpisode(showID: "missing", guid: UUID().uuidString, title: "Missing", publishedAt: Date(), mediaURL: url.deletingLastPathComponent().appendingPathComponent("missing.mp4"))
        try library.edit { $0.episodes[episode.id] = episode }
        let player = PodcastPlaybackController(library: library); defer { player.pause() }
        try? await player.play(episode)
        for _ in 0..<50 {
            if player.errorMessage != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNotNil(player.errorMessage)
        XCTAssertFalse(player.isBuffering); XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isLoadingChapters)
    }
    func testPauseWhileAudioIsLoadingClearsSpinnerAndDoesNotStartLater() async throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_STREAM_FIXTURE_URL"], let url = URL(string: base) else { throw XCTSkip("Run with the throttled local podcast fixture.") }
        let (library, root) = library(); defer { try? FileManager.default.removeItem(at: root) }
        let episode = PodcastEpisode(showID: "delayed", guid: UUID().uuidString, title: "Delayed", publishedAt: Date(), mediaURL: url.deletingLastPathComponent().appendingPathComponent("delayed.mp4"))
        try library.edit { $0.episodes[episode.id] = episode }
        let player = PodcastPlaybackController(library: library)
        let request = Task { try await player.play(episode) }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(player.isBuffering); XCTAssertFalse(player.isPlaying)
        player.pause(); XCTAssertFalse(player.isBuffering)
        _ = try? await request.value
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertFalse(player.isPlaying); XCTAssertFalse(player.isBuffering)
    }
    func testRemoteAudioStartsBeforeWholeFileArrives() async throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_STREAM_FIXTURE_URL"], let url = URL(string: base) else { throw XCTSkip("Run with the throttled local podcast fixture.") }
        let (library, root) = library(); defer { try? FileManager.default.removeItem(at: root) }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "session", value: UUID().uuidString)]
        let mediaURL = components.url!
        var episode = PodcastEpisode(showID: "stream", guid: UUID().uuidString, title: "Incremental stream", publishedAt: Date(), mediaURL: mediaURL)
        episode.artworkURL = url.deletingLastPathComponent().appendingPathComponent("slow-art.png")
        episode.chaptersURL = url.deletingLastPathComponent().appendingPathComponent("chapters.json")
        episode.transcripts = [.init(url: url.deletingLastPathComponent().appendingPathComponent("transcript.vtt"), type: "text/vtt")]
        try library.edit { $0.episodes[episode.id] = episode }
        let player = PodcastPlaybackController(library: library); defer { player.pause() }
        let started = Date()
        try await player.play(episode)
        for _ in 0..<150 {
            if player.isPlaying || player.errorMessage != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNil(player.errorMessage); XCTAssertTrue(player.isPlaying)
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
        for _ in 0..<10 {
            if !player.isLoadingTranscript && !player.isLoadingChapters { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(player.transcript.first?.text.trimmingCharacters(in: .whitespacesAndNewlines), "Ready before artwork.")
        XCTAssertEqual(player.chapters.first?.title, "Introduction")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "Slow artwork must not delay audio, transcripts, or chapters")
        components.path = "/stats"
        let statsURL = components.url!
        let (data, _) = try await URLSession.shared.data(from: statsURL)
        let stats = try JSONDecoder().decode([String: Int].self, from: data)
        XCTAssertLessThan(try XCTUnwrap(stats["bytes"]), try XCTUnwrap(stats["total"]), "Playback must start before the entire asset is delivered")
        player.pause(); XCTAssertFalse(player.isBuffering)
    }
}

private final class PodcastLoadingProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var requests: [URL: Int] = [:]
    private var work: DispatchWorkItem?
    static func count(_ url: URL) -> Int { lock.lock(); defer { lock.unlock() }; return requests[url] ?? 0 }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.lock.lock(); Self.requests[url, default: 0] += 1; Self.lock.unlock()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let data: Data
            if url.host == "itunes.apple.com" {
                let episode = url.query?.contains("entity=podcastEpisode") == true
                let json = episode
                    ? #"{"results":[{"collectionId":123,"trackId":456,"kind":"podcast-episode","episodeGuid":"one","feedUrl":"https://podcast.test/feed"}]}"#
                    : #"{"results":[{"collectionId":123,"trackId":123,"feedUrl":"https://podcast.test/feed"}]}"#
                data = Data(json.utf8)
            } else {
                data = Data("<rss version=\"2.0\"><channel><title>Fixture</title><item><guid>one</guid><title>Episode</title><enclosure url=\"https://podcast.test/one.mp3\" type=\"audio/mpeg\"/></item></channel></rss>".utf8)
            }
            self.client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "v1"])!, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data); self.client?.urlProtocolDidFinishLoading(self)
        }
        self.work = work; DispatchQueue.global().asyncAfter(deadline: .now() + 0.1, execute: work)
    }
    override func stopLoading() { work?.cancel() }
}

@MainActor final class PodcastPlayerLayoutTests: XCTestCase {
    private var window: UIWindow?
    private var directory: URL!
    private var previousSurface: MediaPlaybackCoordinator.Surface!
    override func setUp() {
        super.setUp()
        MediaPlaybackCoordinator.shared.install()
        previousSurface = MediaPlaybackCoordinator.shared.active
        PodcastPlaybackController.shared.willPlay?()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() {
        window?.isHidden = true; window = nil
        try? FileManager.default.removeItem(at: directory)
        if previousSurface == .music { MusicPlaybackController.shared.willPlay?() }
        super.tearDown()
    }
    private func fixture(queue: Bool = false, size: CGSize = CGSize(width: 393, height: 852), category: UIContentSizeCategory = .large) throws -> (PodcastPlayerViewController, PodcastLibraryController) {
        let library = PodcastLibraryController(url: directory.appendingPathComponent("library.json"))
        let show = PodcastShow(feedURL: URL(string: "https://example.com/feed")!, title: "Odd Lots")
        let artURL = URL(string: "https://example.com/layout-art")!
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 400)).image { context in
            UIColor(red: 0.18, green: 0.03, blue: 0.3, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
            ("Odd Lots" as NSString).draw(at: CGPoint(x: 35, y: 265), withAttributes: [.font: UIFont.systemFont(ofSize: 65), .foregroundColor: UIColor.white])
        }
        PodcastUI.images.setObject(image, forKey: artURL as NSURL)
        var episode = PodcastEpisode(showID: show.id, guid: "current", title: "How AI Is Upending the World of Work and Everything Else", publishedAt: Date(timeIntervalSince1970: 1791504000), mediaURL: URL(string: "https://example.com/audio.mp3")!)
        episode.artworkURL = artURL; episode.duration = 3621
        var next = episode; next.id = "next"; next.title = "Nate Soares on How AI Risk Changes the World"; next.duration = 4571
        next.summary = String(repeating: "A long description that must not squeeze the queue title. ", count: 20)
        try library.edit { state in
            state.shows[show.id] = show; state.episodes[episode.id] = episode; state.episodes[next.id] = next
            state.lastPlayedEpisodeID = episode.id; state.queue = [next.id]
        }
        let controller = PodcastPlayerViewController(showQueue: queue, player: PodcastPlaybackController(library: library), library: library)
        let navigation = UINavigationController(rootViewController: controller)
        navigation.traitOverrides.preferredContentSizeCategory = category
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene); window.frame = CGRect(origin: .zero, size: size)
        self.window = window; window.rootViewController = navigation; window.makeKeyAndVisible()
        navigation.view.layoutIfNeeded(); controller.view.layoutIfNeeded()
        return (controller, library)
    }
    private func descendants<T: UIView>(_ view: UIView, _ type: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, type) }
    }
    private func capture(_ name: String) throws {
        let window = try XCTUnwrap(window)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        try image.pngData()?.write(to: URL(fileURLWithPath: "/tmp/\(name).png"))
    }
    func testQueueMorphKeepsPlaybackControlsAndNavigationInPlace() throws {
        let (controller, _) = try fixture()
        let slider = try XCTUnwrap(descendants(controller.view, UISlider.self).first)
        let volume = try XCTUnwrap(descendants(controller.view, MPVolumeView.self).first)
        let button = try XCTUnwrap(descendants(controller.view, UIButton.self).first { $0.accessibilityIdentifier == "podcasts.playback.queueButton" })
        let sliderFrame = slider.frame, volumeFrame = volume.frame
        try capture("Podcast-player-artwork")
        button.sendActions(for: .touchUpInside)
        controller.setQueue(true, animated: false); controller.view.layoutIfNeeded()
        XCTAssertTrue(controller.showsQueue)
        XCTAssertEqual(controller.navigationController?.viewControllers.count, 1)
        XCTAssertTrue(controller.navigationController?.isNavigationBarHidden == true)
        XCTAssertEqual(slider.frame, sliderFrame); XCTAssertEqual(volume.frame, volumeFrame)
        XCTAssertEqual(button.accessibilityValue, "Shown")
        let queue = try XCTUnwrap(controller.children.first as? PodcastQueueViewController)
        queue.view.layoutIfNeeded(); queue.table.layoutIfNeeded()
        let cell = try XCTUnwrap(queue.table.cellForRow(at: IndexPath(row: 0, section: 0)) as? PodcastPlayerQueueCell)
        XCTAssertGreaterThanOrEqual(cell.heading.bounds.height, cell.heading.font.lineHeight - 1); XCTAssertEqual(cell.detail.numberOfLines, 1)
        XCTAssertEqual(queue.tableView(queue.table, editingStyleForRowAt: IndexPath(row: 0, section: 0)), .none)
        XCTAssertFalse(queue.tableView(queue.table, shouldIndentWhileEditingRowAt: IndexPath(row: 0, section: 0)))
        XCTAssertGreaterThan(cell.heading.bounds.width, 150)
        try capture("Podcast-player-queue")
        controller.setQueue(false, animated: false); controller.view.layoutIfNeeded()
        XCTAssertFalse(controller.showsQueue); XCTAssertEqual(slider.frame, sliderFrame); XCTAssertEqual(volume.frame, volumeFrame)
    }
    func testSmallLandscapeAndLargeTextKeepMetadataAboveTimeline() throws {
        for (size, category) in [(CGSize(width: 320, height: 568), UIContentSizeCategory.large), (CGSize(width: 393, height: 852), .extraExtraExtraLarge), (CGSize(width: 852, height: 393), .large)] {
            let (controller, _) = try fixture(size: size, category: category)
            let title = try XCTUnwrap(descendants(controller.view, PodcastPlayerTitleView.self).first)
            let slider = try XCTUnwrap(descendants(controller.view, UISlider.self).first)
            let titleRect = title.convert(title.bounds, to: controller.view)
            XCTAssertGreaterThanOrEqual(title.bounds.height, title.font.lineHeight - 1)
            XCTAssertGreaterThan(title.bounds.width, 100)
            if size.width < size.height { XCTAssertLessThan(titleRect.maxY, slider.frame.minY) }
            for button in descendants(controller.view, UIButton.self).filter({ ["Playback Speed", "Sleep Timer", "Play", "Playing Next"].contains($0.accessibilityLabel ?? "") }) {
                XCTAssertGreaterThanOrEqual(button.bounds.height, 44)
            }
            controller.setQueue(true, animated: false); controller.view.layoutIfNeeded()
            try capture("Podcast-player-\(Int(size.width))-\(category.rawValue)")
            window?.isHidden = true
        }
    }
    func testScrubberCommitsAccessibilityAndTouchReleasePositions() throws {
        let (controller, library) = try fixture()
        let slider = try XCTUnwrap(descendants(controller.view, UISlider.self).first)
        XCTAssertGreaterThanOrEqual(slider.bounds.height, 44)
        slider.value = 123; slider.sendActions(for: .valueChanged)
        let id = try XCTUnwrap(library.state.lastPlayedEpisodeID)
        XCTAssertEqual(library.state.progress[id]?.position ?? -1, 123, accuracy: 0.001)
        slider.value = 456; slider.sendActions(for: .touchUpOutside)
        XCTAssertEqual(library.state.progress[id]?.position ?? -1, 456, accuracy: 0.001)
    }
    func testQueueRemovalAndClearEditOnlyUpcomingEpisodes() throws {
        let (controller, library) = try fixture(queue: true)
        let queue = try XCTUnwrap(controller.children.first as? PodcastQueueViewController)
        queue.view.layoutIfNeeded(); queue.table.layoutIfNeeded()
        let id = try XCTUnwrap(library.state.queue.first)
        let path = IndexPath(row: 0, section: 0)
        let cell = queue.tableView(queue.table, cellForRowAt: path)
        let action = try XCTUnwrap(cell.accessibilityCustomActions?.first)
        XCTAssertTrue(action.actionHandler?(action) == true)
        XCTAssertTrue(library.state.queue.isEmpty)
        XCTAssertNotNil(library.state.lastPlayedEpisodeID)
        try library.edit { $0.queue = [id] }
        let clear = try XCTUnwrap(descendants(queue.view, UIButton.self).first { $0.accessibilityLabel == "Clear Queue" })
        clear.isEnabled = true; clear.sendActions(for: .touchUpInside)
        XCTAssertTrue(library.state.queue.isEmpty); XCTAssertNotNil(library.state.lastPlayedEpisodeID)
    }
}

@MainActor final class MusicTextLayoutTests: XCTestCase {
    func testLongMiniPlayerTitleStaysInsidePlaybackControls() throws {
        let mini = MusicMiniPlayer()
        mini.titleLabel.text = String(repeating: "An exceptionally long podcast episode title ", count: 12)
        mini.artistLabel.text = String(repeating: "Long show name ", count: 20)
        mini.frame = CGRect(x: 0, y: 0, width: 280, height: 76)
        mini.layoutIfNeeded()
        let title = mini.titleLabel.convert(mini.titleLabel.bounds, to: mini)
        let artist = mini.artistLabel.convert(mini.artistLabel.bounds, to: mini)
        XCTAssertGreaterThan(title.width, 40)
        XCTAssertLessThanOrEqual(title.maxY, artist.minY + 1)
        for button in mini.contentView.subviews.flatMap({ ($0 as? UIStackView)?.arrangedSubviews ?? [] }).compactMap({ $0 as? UIButton }) {
            let rect = button.convert(button.bounds, to: mini)
            XCTAssertLessThanOrEqual(title.maxX, rect.minX)
            XCTAssertGreaterThanOrEqual(rect.height, 44)
        }
    }

    func testTickerScrollsOnlyOverflowingTextAndStopsWhenRemoved() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController(); window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let ticker = PodcastPlayerTitleView(frame: CGRect(x: 0, y: 80, width: 160, height: 30))
        ticker.font = .systemFont(ofSize: 20)
        ticker.text = String(repeating: "An episode title ", count: 10)
        controller.view.addSubview(ticker); ticker.layoutIfNeeded()
        let label = try XCTUnwrap(ticker.subviews.first as? UILabel)
        XCTAssertTrue(ticker.clipsToBounds)
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertGreaterThan(label.bounds.width, ticker.bounds.width)
            XCTAssertNotNil(label.layer.animation(forKey: "titleScroll"))
        }
        ticker.text = "Short"; ticker.layoutIfNeeded()
        XCTAssertNil(label.layer.animation(forKey: "titleScroll"))
        ticker.text = String(repeating: "Long again ", count: 20); ticker.layoutIfNeeded()
        ticker.removeFromSuperview(); ticker.layoutIfNeeded()
        XCTAssertNil(label.layer.animation(forKey: "titleScroll"))
    }

    func testDescriptionExpandsAndCollapsesWithoutLosingText() throws {
        let content = String(repeating: "A long description with more to read. ", count: 30)
        let description = PodcastDescriptionView(text: content)
        func height() -> CGFloat {
            description.systemLayoutSizeFitting(CGSize(width: 280, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        }
        description.frame = CGRect(x: 0, y: 0, width: 280, height: height())
        description.layoutIfNeeded()
        let button = try XCTUnwrap(description.arrangedSubviews.compactMap { $0 as? UIButton }.first)
        let label = try XCTUnwrap(description.arrangedSubviews.compactMap { $0 as? UILabel }.first)
        let collapsed = height()
        XCTAssertFalse(button.isHidden)
        button.sendActions(for: .touchUpInside)
        XCTAssertGreaterThan(height(), collapsed * 2)
        XCTAssertEqual(label.numberOfLines, 0)
        XCTAssertEqual(label.text, content)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(height(), collapsed, accuracy: 1)
        XCTAssertEqual(label.numberOfLines, 4)
    }

    func testShortDescriptionDoesNotNeedDisclosure() {
        let description = PodcastDescriptionView(text: "A short description.")
        description.frame = CGRect(x: 0, y: 0, width: 280, height: 100)
        description.layoutIfNeeded()
        XCTAssertTrue(description.arrangedSubviews.compactMap { $0 as? UIButton }.first?.isHidden == true)
    }
}

@MainActor final class PodcastQueueDownloadTests: XCTestCase {
    private func fixture(cap: Int64, sizesKnown: Bool = true) throws -> (PodcastLibraryController, PodcastDownloads, [PodcastEpisode], URL) {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_DOWNLOAD_FIXTURE_URL"], let url = URL(string: base) else {
            throw XCTSkip("Run with the local podcast download fixture.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = PodcastLibraryController(url: root.appendingPathComponent("library.json"))
        let episodes = (0..<3).map { index -> PodcastEpisode in
            var episode = PodcastEpisode(showID: "local", guid: "episode-\(index)", title: "Episode \(index)", publishedAt: Date(), mediaURL: url.appendingPathComponent(index == 1 ? "two.wav" : "one.wav"))
            episode.mediaType = "audio/wav"; episode.duration = 30
            episode.byteCount = sizesKnown ? 480_044 : 0
            return episode
        }
        try library.edit {
            $0.episodes = Dictionary(uniqueKeysWithValues: episodes.map { ($0.id, $0) })
            $0.currentEpisodeID = episodes[0].id; $0.lastPlayedEpisodeID = episodes[0].id
            $0.queue = episodes.dropFirst().map(\.id); $0.settings.downloadByteLimit = cap
        }
        let downloads = PodcastDownloads(directory: root.appendingPathComponent("Downloads"), library: library, sessionConfiguration: .ephemeral)
        return (library, downloads, episodes, root)
    }
    private func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while !predicate(), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        guard predicate() else {
            XCTFail("Podcast download/playback did not settle within 20 seconds", file: file, line: line)
            throw PodcastError("Podcast fixture timed out")
        }
    }
    func testQueueDownloadsWithinCapAndRestoresPausedEpisodeFromDisk() async throws {
        let (library, downloads, episodes, root) = try fixture(cap: 960_088, sizesKnown: false)
        defer { downloads.stop(); try? FileManager.default.removeItem(at: root) }
        await downloads.reconcile()
        try await waitUntil { downloads.localURL(episodes[1].id) != nil }
        XCTAssertNotNil(downloads.localURL(episodes[0].id))
        XCTAssertNil(downloads.localURL(episodes[2].id)); XCTAssertEqual(downloads.totalBytes, 960_088)
        let restored = PodcastDownloads(directory: root.appendingPathComponent("Downloads"), library: library, sessionConfiguration: .ephemeral)
        defer { restored.stop() }
        await restored.start()
        XCTAssertNotNil(restored.localURL(episodes[0].id)); XCTAssertEqual(restored.totalBytes, 960_088)
        XCTAssertEqual(restored.cachedDuration(episodes[0].id) ?? -1, 30, accuracy: 0.01)
        let player = PodcastPlaybackController(library: library, downloads: restored)
        player.player.isMuted = true
        defer { player.pause(); player.player.replaceCurrentItem(with: nil) }
        try await player.resume()
        XCTAssertTrue((player.player.currentItem?.asset as? AVURLAsset)?.url.isFileURL == true)
        try await waitUntil { player.isPlaying }
        player.pause(); try await player.resume()
        XCTAssertTrue((player.player.currentItem?.asset as? AVURLAsset)?.url.isFileURL == true)
    }
    func testDownloadPreparesIndexedMP3AndRestoresMetadataWithoutOpeningAudio() async throws {
        guard ProcessInfo.processInfo.environment["LUNA_PODCAST_LONG_MP3_FIXTURE"] != nil,
              let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_DOWNLOAD_FIXTURE_URL"], let baseURL = URL(string: base) else {
            throw XCTSkip("Run both fixture server and tests with the generated long MP3")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = PodcastLibraryController(url: root.appendingPathComponent("library.json"))
        let episode = PodcastEpisode(showID: "long", guid: UUID().uuidString, title: "Long MP3", publishedAt: Date(), mediaURL: baseURL.appendingPathComponent("long.mp3"))
        try library.edit {
            $0.episodes[episode.id] = episode; $0.currentEpisodeID = episode.id
            $0.settings.downloadByteLimit = 100_000_000
            $0.progress[episode.id] = PodcastEpisodeState(); $0.progress[episode.id]?.position = 3600
        }
        let directory = root.appendingPathComponent("Downloads")
        let downloads = PodcastDownloads(directory: directory, library: library, sessionConfiguration: .ephemeral)
        defer { downloads.stop(); try? FileManager.default.removeItem(at: root) }
        await downloads.reconcile()
        try await waitUntil { downloads.localURL(episode.id) != nil }
        let local = try XCTUnwrap(downloads.localURL(episode.id))
        XCTAssertEqual(local.pathExtension, "mov")
        let tracks = try await AVURLAsset(url: local).loadTracks(withMediaType: .audio)
        let format = try await XCTUnwrap(tracks.first).load(.formatDescriptions)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(try XCTUnwrap(format.first)), kAudioFormatMPEGLayer3, "Indexing must preserve compressed MP3 packets, not transcode")
        let restored = PodcastDownloads(directory: directory, library: library, sessionConfiguration: .ephemeral)
        defer { restored.stop() }
        XCTAssertEqual(restored.cachedDuration(episode.id) ?? -1, 7200, accuracy: 1)
        let player = PodcastPlaybackController(library: library, downloads: restored)
        defer { player.pause(); player.player.replaceCurrentItem(with: nil) }
        XCTAssertNil(player.player.currentItem)
        XCTAssertEqual(player.duration, 7200, accuracy: 1)
    }
    func testIndexContainerOverheadKeepsOriginalWhenCapIsExact() async throws {
        guard let path = ProcessInfo.processInfo.environment["LUNA_PODCAST_LONG_MP3_FIXTURE"],
              let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_DOWNLOAD_FIXTURE_URL"], let baseURL = URL(string: base) else {
            throw XCTSkip("Run with the long MP3 fixture")
        }
        let bytes = try XCTUnwrap((try FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = PodcastLibraryController(url: root.appendingPathComponent("library.json"))
        var episode = PodcastEpisode(showID: "cap", guid: UUID().uuidString, title: "MP3 at cap", publishedAt: Date(), mediaURL: baseURL.appendingPathComponent("long.mp3"))
        episode.byteCount = bytes
        try library.edit { $0.episodes[episode.id] = episode; $0.currentEpisodeID = episode.id; $0.settings.downloadByteLimit = bytes }
        let downloads = PodcastDownloads(directory: root.appendingPathComponent("Downloads"), library: library, sessionConfiguration: .ephemeral)
        defer { downloads.stop(); try? FileManager.default.removeItem(at: root) }
        await downloads.reconcile(); try await waitUntil { downloads.localURL(episode.id) != nil }
        XCTAssertEqual(downloads.localURL(episode.id)?.pathExtension, "mp3")
        XCTAssertEqual(downloads.totalBytes, bytes)
        XCTAssertEqual(downloads.cachedDuration(episode.id) ?? -1, 7200, accuracy: 1)
    }
    func testFailedOptionalPreparationPreservesCompletedTransfer() async throws {
        let (library, original, episodes, root) = try fixture(cap: 480_044)
        original.stop()
        let downloads = PodcastDownloads(directory: root.appendingPathComponent("Downloads"), library: library, sessionConfiguration: .ephemeral,
            prepareAudio: { _, _, _ in throw CancellationError() })
        defer { downloads.stop(); try? FileManager.default.removeItem(at: root) }
        await downloads.reconcile()
        try await waitUntil { downloads.localURL(episodes[0].id) != nil }
        XCTAssertEqual(downloads.totalBytes, 480_044)
        XCTAssertNil(downloads.cachedDuration(episodes[0].id))
        XCTAssertEqual(downloads.downloads[episodes[0].id]?.status, "downloaded")
    }
    func testQueueReorderEvictsLowerPriorityAndEnqueueTriggersDownload() async throws {
        let (library, downloads, episodes, root) = try fixture(cap: 960_088)
        defer { downloads.stop(); try? FileManager.default.removeItem(at: root) }
        await downloads.reconcile(); try await waitUntil { downloads.localURL(episodes[1].id) != nil }
        try library.requireStore().enqueue(episodes[2].id, next: true)
        try await waitUntil { downloads.localURL(episodes[2].id) != nil }
        XCTAssertNotNil(downloads.localURL(episodes[0].id)); XCTAssertNil(downloads.localURL(episodes[1].id))
        XCTAssertEqual(downloads.totalBytes, 960_088)
    }
    func testNaturalCompletionDeletesAndRefillsIncludingSleepAtEnd() async throws {
        let (library, downloads, episodes, root) = try fixture(cap: 960_088)
        defer { downloads.stop(); try? FileManager.default.removeItem(at: root) }
        await downloads.reconcile(); try await waitUntil { downloads.localURL(episodes[1].id) != nil }
        let player = PodcastPlaybackController(library: library, downloads: downloads)
        player.player.isMuted = true
        defer { player.pause(); player.player.replaceCurrentItem(with: nil) }
        try await player.resume(); try await waitUntil { player.isPlaying }
        let firstFile = try XCTUnwrap(downloads.localURL(episodes[0].id))
        // Deliver AVPlayer's natural-end event directly: Simulator audio output
        // can stall its clock, while this still exercises the real end observer.
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: player.player.currentItem)
        try await waitUntil { player.currentEpisode?.id == episodes[1].id && player.isPlaying }
        try await waitUntil { downloads.localURL(episodes[2].id) != nil }
        XCTAssertNil(downloads.localURL(episodes[0].id)); XCTAssertFalse(FileManager.default.fileExists(atPath: firstFile.path))
        XCTAssertTrue((player.player.currentItem?.asset as? AVURLAsset)?.url.isFileURL == true)
        XCTAssertEqual(downloads.totalBytes, 960_088)
        player.setSleepTimer(minutes: nil, endOfEpisode: true)
        // Deliver AVPlayer's natural-end event directly: Simulator audio output
        // can stall its clock, while this still exercises the real end observer.
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: player.player.currentItem)
        try await waitUntil { library.state.progress[episodes[1].id]?.listened == true && downloads.localURL(episodes[1].id) == nil }
        XCTAssertFalse(player.isPlaying); XCTAssertEqual(library.state.queue, [episodes[2].id])
        XCTAssertNotNil(downloads.localURL(episodes[2].id))
    }
    func testUnderreportedEnclosureCannotExceedCapOrSkipQueueOrder() async throws {
        let (library, downloads, episodes, root) = try fixture(cap: 100_000)
        defer { downloads.stop(); try? FileManager.default.removeItem(at: root) }
        try library.edit { $0.episodes[episodes[0].id]?.byteCount = 1 }
        await downloads.reconcile()
        try await waitUntil { downloads.downloads[episodes[0].id]?.bytes == 480_044 && downloads.downloads[episodes[0].id]?.status == "waiting" }
        XCTAssertEqual(downloads.totalBytes, 0)
        XCTAssertNil(downloads.localURL(episodes[0].id)); XCTAssertNil(downloads.downloads[episodes[1].id])
    }
}

@MainActor final class PodcastTransportTests: XCTestCase {
    private var root: URL!
    private var playback: PodcastPlaybackController!
    private var downloads: PodcastDownloads!
    private var library: PodcastLibraryController!
    private var episodes: [PodcastEpisode] = []
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        library = PodcastLibraryController(url: root.appendingPathComponent("library.json"))
        let media = try XCTUnwrap(Bundle(for: VaultMusicTests.self).url(forResource: "streaming", withExtension: "mp4"))
        episodes = (0..<3).map {
            var episode = PodcastEpisode(showID: "transport", guid: "\($0)", title: "Transport \($0)", publishedAt: Date(), mediaURL: media)
            episode.duration = 180; return episode
        }
        try library.edit { $0.episodes = Dictionary(uniqueKeysWithValues: episodes.map { ($0.id, $0) }); $0.settings.downloadByteLimit = 0 }
        downloads = PodcastDownloads(directory: root.appendingPathComponent("Downloads"), library: library, sessionConfiguration: .ephemeral)
        playback = PodcastPlaybackController(library: library, downloads: downloads)
    }
    override func tearDown() {
        playback.pause(); playback = nil; downloads.stop(); downloads = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }
    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Playback did not settle: \(playback.errorMessage ?? "no error"), status=\(playback.player.timeControlStatus.rawValue) item=\(playback.player.currentItem?.status.rawValue ?? -1) rate=\(playback.player.rate) time=\(playback.player.currentTime().seconds) ranges=\(playback.player.currentItem?.loadedTimeRanges ?? [])", file: file, line: line)
        throw PodcastError("Transport test timed out")
    }
    private func startQueue() async throws {
        try await playback.playEpisodes(episodes)
        try await waitFor { playback.isPlaying }
    }
    private func configureDelayedNextEpisode() throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_STREAM_FIXTURE_URL"], let url = URL(string: base) else {
            throw XCTSkip("Run with the throttled local podcast fixture.")
        }
        var components = URLComponents(url: url.deletingLastPathComponent().appendingPathComponent("handoff.mp4"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "session", value: UUID().uuidString)]
        episodes[1].mediaURL = components.url!
        try library.edit { $0.episodes[episodes[1].id] = episodes[1] }
    }
    private func beginChimingHandoff() async throws -> AVAudioPlayer {
        try configureDelayedNextEpisode()
        try await startQueue()
        XCTAssertNil(playback.queueDownloadChime)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: playback.player.currentItem)
        try await waitFor { playback.currentEpisode?.id == episodes[1].id && playback.queueDownloadChime != nil }
        XCTAssertTrue(playback.isBuffering)
        return try XCTUnwrap(playback.queueDownloadChime)
    }
    func testNaturalHandoffRepeatsChimeUntilNextAudioStarts() async throws {
        let chime = try await beginChimingHandoff()
        XCTAssertTrue(chime.isPlaying)
        XCTAssertEqual(chime.duration, 2, accuracy: 0.001)
        XCTAssertEqual(chime.numberOfLoops, -1)
        let started = chime.deviceCurrentTime
        try await Task.sleep(for: .seconds(2.2))
        XCTAssertTrue(chime.isPlaying, "Waiting should outlast the first chime")
        XCTAssertGreaterThan(chime.deviceCurrentTime - started, chime.duration)
        XCTAssertTrue(playback.isBuffering)
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
        XCTAssertNil(playback.queueDownloadChime)
        XCTAssertFalse(chime.isPlaying)
        XCTAssertNil(playback.errorMessage)
        // Seeking must not restart a cue over an episode that has begun.
        playback.seek(to: 30)
        XCTAssertNil(playback.queueDownloadChime)
    }
    func testPauseStopsHandoffChimeAndPreventsLatePlayback() async throws {
        let chime = try await beginChimingHandoff()
        playback.pause()
        XCTAssertNil(playback.queueDownloadChime); XCTAssertFalse(chime.isPlaying)
        try await Task.sleep(for: .seconds(7))
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertNil(playback.queueDownloadChime)
    }
    func testErrorStopsHandoffChime() async throws {
        let chime = try await beginChimingHandoff()
        playback.fail(PodcastError("Fixture download failure"))
        XCTAssertNil(playback.queueDownloadChime); XCTAssertFalse(chime.isPlaying)
        XCTAssertFalse(playback.isBuffering); XCTAssertFalse(playback.isPlaying)
        XCTAssertEqual(playback.errorMessage, "Fixture download failure")
    }
    func testAudioInterruptionStopsHandoffChime() async throws {
        let chime = try await beginChimingHandoff()
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(),
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        try await waitFor { playback.queueDownloadChime == nil }
        XCTAssertFalse(chime.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertFalse(playback.isPlaying)
    }
    func testSelectingAnotherEpisodeStopsHandoffChime() async throws {
        let chime = try await beginChimingHandoff()
        try await playback.play(episodes[2])
        XCTAssertNil(playback.queueDownloadChime); XCTAssertFalse(chime.isPlaying)
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.currentEpisode?.id, episodes[2].id)
    }
    func testExplicitPlayDoesNotChime() async throws {
        try configureDelayedNextEpisode()
        try await playback.play(episodes[1])
        XCTAssertTrue(playback.isBuffering); XCTAssertNil(playback.queueDownloadChime)
        playback.pause()
    }
    func testSleepAtEndDoesNotChime() async throws {
        try configureDelayedNextEpisode()
        try await startQueue()
        playback.setSleepTimer(minutes: nil, endOfEpisode: true)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: playback.player.currentItem)
        try await waitFor { library.state.progress[episodes[0].id]?.listened == true }
        XCTAssertNil(playback.queueDownloadChime); XCTAssertFalse(playback.isPlaying)
        XCTAssertEqual(playback.currentEpisode?.id, episodes[0].id)
    }
    func testResumeIntentDoesNotReplayCompletedHistoryWithEmptyQueue() async throws {
        let store = try library.requireStore()
        try store.recordPlaybackStarted(episodes[0].id)
        try store.recordPosition(episodes[0].id, position: 180)
        try store.markListened(episodes[0].id, true)
        library.reloadState()
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        let history = library.state
        var starts = 0
        playback.willPlay = { starts += 1 }
        try await playback.resumeLastPodcast()
        try await playback.resumeLastPodcast(pauseImmediately: true)
        XCTAssertEqual(starts, 0)
        XCTAssertNil(playback.player.currentItem)
        XCTAssertEqual(library.state, history)
        XCTAssertTrue(library.state.progress[episodes[0].id]?.listened == true)
    }
    func testResumeIntentPreservesColdQueueAndNaturallyAdvances() async throws {
        try library.requireStore().recordPlaybackStarted(episodes[0].id)
        try library.requireStore().recordPosition(episodes[0].id, position: 177)
        let queue = [episodes[2].id, episodes[1].id]
        try library.edit { $0.queue = queue }
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        try await playback.resumeLastPodcast()
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.currentEpisode?.id, episodes[0].id)
        XCTAssertEqual(library.state.queue, queue)
        XCTAssertEqual(try PodcastStore(url: library.requireStore().url).state.queue, queue)
        try await waitFor { playback.currentEpisode?.id == episodes[2].id && playback.isPlaying }
        XCTAssertTrue(library.state.progress[episodes[0].id]?.listened == true)
        XCTAssertEqual(library.state.queue, [episodes[1].id])
        XCTAssertNil(playback.queueDownloadChime)
    }
    func testRepeatedResumeIntentPreservesWarmQueueAndPosition() async throws {
        try await startQueue()
        playback.seek(to: 60)
        try await waitFor { abs(playback.player.currentTime().seconds - 60) < 2 }
        playback.pause()
        let queue = library.state.queue
        try await playback.resumeLastPodcast()
        try await waitFor { playback.isPlaying }
        let item = playback.player.currentItem
        try await playback.resumeLastPodcast()
        XCTAssertTrue(playback.player.currentItem === item)
        XCTAssertEqual(playback.position, 60, accuracy: 2)
        XCTAssertEqual(library.state.queue, queue)
    }
    func testImmediatePauseFollowsNaturalCompletionDuringHandoff() async throws {
        try library.requireStore().recordPlaybackStarted(episodes[0].id)
        try library.requireStore().recordPosition(episodes[0].id, position: 179)
        try library.edit { $0.queue = [episodes[1].id, episodes[2].id] }
        playback = PodcastPlaybackController(library: library, downloads: downloads)

        try await playback.resumeLastPodcast(pauseImmediately: true)

        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
        XCTAssertTrue(library.state.progress[episodes[0].id]?.listened == true)
        XCTAssertEqual(library.state.queue, [episodes[2].id])
        XCTAssertFalse(playback.isPlaying)
        XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(playback.position, 0, accuracy: 0.05)
        XCTAssertEqual(playback.player.currentTime().seconds, 0, accuracy: 0.05)
        XCTAssertEqual(playback.handleRemotePlay(), .success)
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
    }
    func testResumeIntentDoesNotRemoveLastPlayedEpisodeFromQueue() async throws {
        try library.requireStore().recordPlaybackStarted(episodes[0].id)
        try library.requireStore().recordPosition(episodes[0].id, position: 177)
        let queue = [episodes[1].id, episodes[0].id, episodes[2].id]
        try library.edit { $0.currentEpisodeID = episodes[2].id; $0.queue = queue }
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        try await playback.resumeLastPodcast()
        XCTAssertEqual(playback.currentEpisode?.id, episodes[0].id)
        XCTAssertEqual(library.state.queue, queue)
        XCTAssertEqual(try PodcastStore(url: library.requireStore().url).state.queue, queue)
    }
    func testResumeIntentFallbackDoesNotRequeueInterruptedEpisode() async throws {
        try library.requireStore().recordPlaybackStarted(episodes[0].id)
        let queue = [episodes[1].id, episodes[2].id]
        try library.edit { $0.queue = queue; $0.naturallyExhaustedQueue = true }
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        try await playback.resumeLastPodcast()
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
        XCTAssertEqual(library.state.queue, queue)
        XCTAssertEqual(try PodcastStore(url: library.requireStore().url).state.queue, queue)
    }
    func testResumeIntentAtSavedEOFDoesNotConsumeQueueDuringPreparation() async throws {
        try library.requireStore().recordPlaybackStarted(episodes[0].id)
        try library.requireStore().recordPosition(episodes[0].id, position: 180)
        let queue = [episodes[1].id, episodes[2].id]
        // Missing RSS duration is resolved only after the intent opens the asset.
        try library.edit { $0.episodes[episodes[0].id]?.duration = 0; $0.queue = queue }
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        try await playback.resumeLastPodcast()
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.currentEpisode?.id, episodes[0].id)
        XCTAssertLessThan(playback.position, 2)
        XCTAssertEqual(library.state.queue, queue)
    }
    func testResumeIntentKeepsRestoredNextEpisodeAfterCompletedLastPlayed() async throws {
        try library.requireStore().recordPlaybackStarted(episodes[0].id)
        try library.requireStore().recordPosition(episodes[0].id, position: 180)
        try library.requireStore().markListened(episodes[0].id, true)
        try library.edit { $0.queue = [episodes[1].id, episodes[2].id] }
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
        XCTAssertEqual(library.state.lastPlayedEpisodeID, episodes[0].id)
        let queue = library.state.queue
        try await playback.resumeLastPodcast()
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
        XCTAssertEqual(library.state.queue, queue)
        playback.seek(to: 179)
        try await waitFor { playback.currentEpisode?.id == episodes[2].id && playback.isPlaying }
        XCTAssertTrue(library.state.queue.isEmpty)
    }
    func testPlayingAnotherEpisodeQueuesInterruptedEpisodeAndResumesItsPosition() async throws {
        try await startQueue()
        var sought = false
        playback.seek(to: 60, completion: { sought = $0 })
        try await waitFor { sought }
        // Include an existing copy to ensure interruption moves rather than duplicates it.
        try library.edit { $0.queue = [episodes[1].id, episodes[2].id, episodes[0].id] }
        try await playback.play(episodes[1])
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
        XCTAssertEqual(library.state.queue, [episodes[0].id, episodes[2].id])
        let saved = try XCTUnwrap(library.state.progress[episodes[0].id]?.position)
        XCTAssertEqual(saved, 60, accuracy: 2)
        XCTAssertFalse(library.state.progress[episodes[0].id]?.listened == true)
        let restored = try PodcastStore(url: library.requireStore().url)
        XCTAssertEqual(restored.state.queue, [episodes[0].id, episodes[2].id])
        XCTAssertEqual(restored.state.progress[episodes[0].id]?.position, saved)
        playback.seek(to: playback.duration)
        try await waitFor { playback.currentEpisode?.id == episodes[0].id && playback.isPlaying }
        XCTAssertEqual(playback.player.currentTime().seconds, saved, accuracy: 2)
        XCTAssertEqual(library.state.queue, [episodes[2].id])
    }
    func testPlayingAnotherEpisodePreservesColdPausedEpisode() async throws {
        try library.requireStore().recordPlaybackStarted(episodes[0].id)
        try library.requireStore().recordPosition(episodes[0].id, position: 45)
        library.reloadState()
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        try library.edit { $0.queue = [episodes[2].id] }
        try await playback.play(episodes[1])
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
        XCTAssertEqual(library.state.queue, [episodes[0].id, episodes[2].id])
        XCTAssertEqual(library.state.progress[episodes[0].id]?.position, 45)
    }
    func testPlayingSameEpisodeDoesNotQueueItself() async throws {
        try await startQueue()
        try await playback.play(episodes[0])
        XCTAssertEqual(library.state.queue, [episodes[1].id, episodes[2].id])
    }
    func testPlayingAnotherEpisodeDoesNotRequeueCompletedEpisode() async throws {
        try library.requireStore().recordPlaybackStarted(episodes[0].id)
        try library.requireStore().recordPosition(episodes[0].id, position: 180)
        try library.requireStore().markListened(episodes[0].id, true)
        library.reloadState()
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        try await playback.play(episodes[1])
        XCTAssertTrue(library.state.queue.isEmpty)
    }
    func testPausedBackReportsActualSeekCompletionAndSupersededSeekFails() async throws {
        try await playback.playEpisodes(episodes)
        playback.pause()
        var setupFinished = false
        playback.seek(to: 60, completion: { setupFinished = $0 })
        try await waitFor { setupFinished }
        var backFinished = false
        playback.skip(backward: true, completion: { backFinished = $0 })
        XCTAssertEqual(playback.position, 45, accuracy: 0.2)
        XCTAssertFalse(backFinished, "The requested position is not seek completion")
        try await waitFor { backFinished }
        XCTAssertEqual(playback.player.currentTime().seconds, 45, accuracy: 0.2)
        XCTAssertFalse(playback.isPlaying)
        var superseded: Bool?
        playback.seek(to: 30, completion: { superseded = $0 })
        playback.seek(to: 90)
        XCTAssertEqual(superseded, false)
        try await waitFor { abs(playback.player.currentTime().seconds - 90) < 0.2 }
    }

    func testRapidSeeksWhilePlayingAndPausedCommitLatestTarget() async throws {
        try await startQueue()
        playback.seek(to: 30); playback.seek(to: 90); playback.seek(to: 60)
        try await waitFor { abs(playback.player.currentTime().seconds - 60) < 2 && playback.isPlaying }
        playback.pause(); playback.seek(to: 120); playback.seek(to: 45)
        try await waitFor { abs(playback.player.currentTime().seconds - 45) < 0.2 }
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(playback.isPlaying); XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(playback.position, 45, accuracy: 0.2)
        XCTAssertEqual(library.state.progress[episodes[0].id]?.position ?? -1, 45, accuracy: 0.2)
        try await playback.resume(); try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.position, 45, accuracy: 2)
    }
    func testSeekOnColdRestoredPlayerPersistsAndResumesAtTarget() async throws {
        try library.requireStore().recordPlaybackStarted(episodes[0].id)
        try library.requireStore().recordPosition(episodes[0].id, position: 20)
        library.reloadState()
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        playback.seek(to: 80)
        XCTAssertNil(playback.player.currentItem)
        XCTAssertEqual(library.state.progress[episodes[0].id]?.position, 80)
        try await playback.resume(); try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.player.currentTime().seconds, 80, accuracy: 2)
    }
    func testSeekToEndAdvancesExplicitQueueWithoutNaturalFallback() async throws {
        try await startQueue()
        playback.seek(to: playback.duration)
        try await waitFor { playback.currentEpisode?.id == episodes[1].id && playback.isPlaying }
        XCTAssertEqual(library.state.queue, [episodes[2].id])
        XCTAssertTrue(library.state.progress[episodes[0].id]?.listened == true)
        XCTAssertFalse(library.state.naturallyExhaustedQueue)
        playback.seek(to: playback.duration)
        try await waitFor { playback.currentEpisode?.id == episodes[2].id && playback.isPlaying }
        playback.seek(to: playback.duration)
        try await waitFor { playback.player.currentItem == nil }
        XCTAssertFalse(library.state.naturallyExhaustedQueue)
        try await playback.resume(); try await waitFor { playback.isPlaying }
        XCTAssertLessThan(playback.position, 2)
    }
    func testPauseImmediatelyAfterTerminalSeekWinsOverQueuedPlay() async throws {
        try await startQueue()
        playback.seek(to: playback.duration); playback.pause()
        try await waitFor { playback.currentEpisode?.id == episodes[1].id }
        XCTAssertFalse(playback.isPlaying); XCTAssertNil(playback.player.currentItem)
    }
    func testActualAudioEndAdvancesQueueAndFinalItemCanReplay() async throws {
        try await playback.playEpisodes(Array(episodes.prefix(2)))
        try await waitFor { playback.isPlaying }
        playback.seek(to: 179)
        try await waitFor { playback.currentEpisode?.id == episodes[1].id && playback.isPlaying }
        playback.seek(to: 179)
        try await waitFor { playback.player.currentItem == nil }
        XCTAssertTrue(library.state.naturallyExhaustedQueue)
        try await playback.resume(); try await waitFor { playback.isPlaying }
        XCTAssertLessThan(playback.position, 2)
    }
    func testBackgroundCheckpointSavesLiveClock() async throws {
        try await startQueue()
        try await waitFor { playback.player.currentTime().seconds - playback.position > 0.15 }
        let livePosition = playback.player.currentTime().seconds
        playback.persistPosition()

        let reopened = try PodcastStore(url: library.requireStore().url)
        XCTAssertEqual(reopened.state.progress[episodes[0].id]?.position ?? -1, livePosition, accuracy: 0.05)
    }

    func testColdResumeKeepsPositionBeyondUnderreportedFeedDuration() async throws {
        var episode = episodes[0]; episode.duration = 60
        try library.edit { $0.episodes[episode.id] = episode; $0.queue = [episodes[1].id] }
        try library.requireStore().recordPlaybackStarted(episode.id)
        try library.requireStore().recordPosition(episode.id, position: 80)
        library.reloadState()

        playback = PodcastPlaybackController(library: library, downloads: downloads)
        XCTAssertEqual(playback.currentEpisode?.id, episode.id)
        XCTAssertEqual(library.state.queue, [episodes[1].id])
        try await playback.resume(); try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.currentEpisode?.id, episode.id)
        XCTAssertEqual(playback.player.currentTime().seconds, 80, accuracy: 1)
        XCTAssertFalse(library.state.progress[episode.id]?.listened == true)
        XCTAssertEqual(library.state.queue, [episodes[1].id])
    }

    func testMissingFeedDurationRecoversSavedEOFIntoQueuedEpisode() async throws {
        var episode = episodes[0]; episode.duration = 0
        try library.edit { $0.episodes[episode.id] = episode; $0.queue = [episodes[1].id] }
        try library.requireStore().recordPlaybackStarted(episode.id)
        try library.requireStore().recordPosition(episode.id, position: 180)
        library.reloadState()
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        try await playback.resume(); try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
    }
    func testSeekBackIntoCompletedEpisodeResumesChosenPosition() async throws {
        try await playback.play(episodes[0]); try await waitFor { playback.isPlaying }
        playback.seek(to: playback.duration)
        try await waitFor { playback.player.currentItem == nil }
        playback.seek(to: 45)
        try await playback.resume(); try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.player.currentTime().seconds, 45, accuracy: 2)
        XCTAssertFalse(library.state.progress[episodes[0].id]?.listened == true)
    }
    func testNotificationQueueActionsPreservePlayingItemAndSystemTransport() async throws {
        try await startQueue()
        let item = try XCTUnwrap(playback.player.currentItem)
        let session = playback.session
        for next in [false, true] {
            let before = playback.player.currentTime().seconds
            try PodcastEpisodeNotifications.shared.enqueue(episodes[2].id, next: next, in: library)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(playback.player.currentItem === item)
            XCTAssertTrue(playback.session === session)
            XCTAssertTrue(playback.session.isActive)
            XCTAssertTrue(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
            XCTAssertGreaterThan(playback.player.currentTime().seconds, before)
            XCTAssertEqual(playback.currentEpisode?.id, episodes[0].id)
            XCTAssertEqual(item.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, episodes[0].title)
            XCTAssertEqual(library.state.queue, next ? [episodes[2].id, episodes[1].id] : [episodes[1].id, episodes[2].id])
        }
        playback.pause()
        XCTAssertEqual(playback.handleRemotePlay(), .success)
        try await waitFor { playback.isPlaying }
        XCTAssertTrue(playback.player.currentItem === item)
    }
    private func interruption(_ type: AVAudioSession.InterruptionType, shouldResume: Bool = false) {
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), userInfo: [
            AVAudioSessionInterruptionTypeKey: type.rawValue,
            AVAudioSessionInterruptionOptionKey: shouldResume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0
        ])
    }
    func testQueueActionsDuringRepeatedInterruptionResumeSameEpisodeAndRemoteControls() async throws {
        for next in [false, true] {
            try await startQueue()
            let item = try XCTUnwrap(playback.player.currentItem)
            let position = playback.position
            interruption(.began)
            try await waitFor { !playback.isPlaying && playback.player.rate == 0 }
            try PodcastEpisodeNotifications.shared.enqueue(episodes[2].id, next: next, in: library)
            interruption(.began)
            await Task.yield()
            interruption(.ended, shouldResume: true)
            try await waitFor { playback.isPlaying && playback.session.isActive }
            XCTAssertTrue(playback.player.currentItem === item)
            XCTAssertEqual(playback.currentEpisode?.id, episodes[0].id)
            XCTAssertGreaterThanOrEqual(playback.position, position)
            XCTAssertEqual(library.state.queue, next ? [episodes[2].id, episodes[1].id] : [episodes[1].id, episodes[2].id])
            playback.pause()
            XCTAssertEqual(playback.handleRemotePlay(), .success)
            try await waitFor { playback.isPlaying }
        }
    }
    func testInterruptionWithoutResumePermissionLeavesQueueActionPaused() async throws {
        try await startQueue()
        interruption(.began)
        try PodcastEpisodeNotifications.shared.enqueue(episodes[2].id, next: true, in: library)
        interruption(.ended)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(playback.handleRemotePlay(), .success)
        try await waitFor { playback.isPlaying }
    }
    func testUserPauseDuringInterruptionPreventsAutomaticResume() async throws {
        try await startQueue()
        interruption(.began)
        try await waitFor { !playback.isPlaying && playback.player.rate == 0 }
        playback.pause()
        try PodcastEpisodeNotifications.shared.enqueue(episodes[2].id, next: false, in: library)
        interruption(.ended, shouldResume: true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.player.rate, 0)
    }
    func testInterruptionDoesNotStartAnAlreadyPausedPodcast() async throws {
        try await startQueue(); playback.pause()
        interruption(.began)
        try PodcastEpisodeNotifications.shared.enqueue(episodes[2].id, next: false, in: library)
        interruption(.ended, shouldResume: true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(playback.isPlaying); XCTAssertEqual(playback.player.rate, 0)
    }
    func testNativePlayerPauseCannotBeUndoneBySeek() async throws {
        try await startQueue(); playback.player.pause()
        try await waitFor { !playback.isPlaying && !playback.isBuffering }
        playback.seek(to: 60)
        try await waitFor { abs(playback.player.currentTime().seconds - 60) < 0.2 }
        XCTAssertEqual(playback.player.rate, 0)
        playback.player.playImmediately(atRate: playback.rate)
        try await waitFor { playback.isPlaying }
        playback.toggle()
        XCTAssertFalse(playback.isPlaying); XCTAssertEqual(playback.player.rate, 0)
    }
    func testNativePauseDeliveredOffMainCannotBeUndoneBySeek() async throws {
        try await startQueue()
        let nativePlayer = playback.player
        await Task.detached { nativePlayer.pause() }.value
        try await waitFor { !playback.isPlaying && !playback.isBuffering }
        playback.seek(to: 60)
        try await waitFor { abs(playback.player.currentTime().seconds - 60) < 0.2 }
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(playback.handleRemotePlay(), .success)
        try await waitFor { playback.isPlaying }
    }
    func testPausedSeekToEndPreparesNextWithoutStartingAudio() async throws {
        try await startQueue(); playback.pause()
        playback.seek(to: playback.duration)
        try await waitFor { playback.currentEpisode?.id == episodes[1].id }
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.position, 0); XCTAssertNil(playback.player.currentItem)
        try await playback.resume(); try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
    }
    func testDuplicateEndAndLateEndAfterPauseCannotAutoplay() async throws {
        try await startQueue()
        let first = try XCTUnwrap(playback.player.currentItem)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: first)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: first)
        try await waitFor { playback.currentEpisode?.id == episodes[1].id && playback.isPlaying }
        XCTAssertEqual(library.state.queue, [episodes[2].id])
        playback.pause()
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: playback.player.currentItem)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
        XCTAssertFalse(playback.isPlaying); XCTAssertEqual(library.state.queue, [episodes[2].id])
    }
    func testRestorationRecoversCompletedEpisodeAndPendingNextPaused() throws {
        try library.requireStore().recordPlaybackStarted(episodes[0].id)
        try library.requireStore().recordPosition(episodes[0].id, position: 180)
        try library.requireStore().markListened(episodes[0].id, true)
        try library.edit { $0.queue = [episodes[1].id, episodes[2].id] }
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        XCTAssertEqual(playback.currentEpisode?.id, episodes[1].id)
        XCTAssertEqual(playback.position, 0); XCTAssertFalse(playback.isPlaying)
        XCTAssertEqual(library.state.lastPlayedEpisodeID, episodes[0].id)
        XCTAssertEqual(library.state.queue, [episodes[2].id])
        let restored = PodcastPlaybackController(library: library, downloads: downloads)
        XCTAssertEqual(restored.currentEpisode?.id, episodes[1].id)
    }
    func testSpeedWhilePausedDoesNotStartPlaybackAndSkipsSeek() async throws {
        try await startQueue(); playback.pause(); playback.setRate(1.75)
        playback.seek(to: 60)
        try await waitFor { abs(playback.player.currentTime().seconds - 60) < 0.2 }
        playback.skip(backward: true)
        try await waitFor { abs(playback.player.currentTime().seconds - 45) < 0.2 }
        playback.skip(backward: false)
        try await waitFor { abs(playback.player.currentTime().seconds - 75) < 0.2 }
        XCTAssertEqual(playback.player.rate, 0)
        try await playback.resume(); try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.player.rate, 1.75)
    }
}

@MainActor final class PodcastLocalResumeTests: XCTestCase {
    private var root: URL!
    private var library: PodcastLibraryController!
    private var downloads: PodcastDownloads!
    private var playback: PodcastPlaybackController!
    private var episode: PodcastEpisode!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        library = PodcastLibraryController(url: root.appendingPathComponent("library.json"))
        let directory = root.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try XCTUnwrap(Bundle(for: VaultMusicTests.self).url(forResource: "streaming", withExtension: "mp4"))
        try install(fixture, position: 80)
    }
    private func install(_ fixture: URL, position: Double) throws {
        let directory = root.appendingPathComponent("Downloads")
        let filename = "saved." + fixture.pathExtension
        let local = directory.appendingPathComponent(filename)
        try FileManager.default.copyItem(at: fixture, to: local)
        let bytes = try XCTUnwrap((try FileManager.default.attributesOfItem(atPath: local.path)[.size] as? NSNumber)?.int64Value)
        // The publisher is unreachable; a restored episode must use disk alone.
        episode = PodcastEpisode(showID: "offline", guid: UUID().uuidString, title: "Saved episode", publishedAt: Date(), mediaURL: URL(string: "http://127.0.0.1:1/unreachable.mp3")!)
        let record = PodcastDownload(episodeID: episode.id, sourceURL: episode.mediaURL, filename: filename, bytes: bytes, manual: false, status: "downloaded", preparedDuration: 180)
        try JSONEncoder().encode([episode.id: record]).write(to: directory.appendingPathComponent("downloads.json"))
        try library.edit {
            $0.episodes[episode.id] = episode; $0.currentEpisodeID = episode.id; $0.lastPlayedEpisodeID = episode.id
            $0.progress[episode.id] = PodcastEpisodeState(); $0.progress[episode.id]?.position = position
            $0.settings.downloadByteLimit = bytes + 1
        }
        downloads = PodcastDownloads(directory: directory, library: library, sessionConfiguration: .ephemeral)
        playback = PodcastPlaybackController(library: library, downloads: downloads)
    }
    override func tearDown() {
        playback?.pause(); playback?.player.replaceCurrentItem(with: nil); playback = nil
        downloads?.stop(); downloads = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }
    func testCompletedHistoryStartsDownloadedNewerEpisodeWithoutReplayingOrStreaming() async throws {
        var next = episode!
        next.guid = "newer"; next.id = PodcastIdentity.episode(showID: episode.showID, guid: next.guid)
        next.title = "Next downloaded episode"; next.publishedAt = episode.publishedAt.addingTimeInterval(86400)
        var remote = next
        remote.guid = "remote"; remote.id = PodcastIdentity.episode(showID: episode.showID, guid: remote.guid)
        remote.publishedAt = episode.publishedAt.addingTimeInterval(1)
        var older = next
        older.guid = "older"; older.id = PodcastIdentity.episode(showID: episode.showID, guid: older.guid)
        older.publishedAt = episode.publishedAt.addingTimeInterval(-86400)
        let directory = root.appendingPathComponent("Downloads")
        let original = try XCTUnwrap(downloads.downloads[episode.id])
        var records = downloads.downloads
        for item in [next, older] {
            let filename = item.id + ".mp4"
            try FileManager.default.copyItem(at: directory.appendingPathComponent(original.filename!), to: directory.appendingPathComponent(filename))
            records[item.id] = PodcastDownload(episodeID: item.id, sourceURL: item.mediaURL, filename: filename, bytes: original.bytes, manual: true, status: "downloaded", preparedDuration: 180)
        }
        records[remote.id] = PodcastDownload(episodeID: remote.id, sourceURL: remote.mediaURL, filename: "missing.mp4", bytes: original.bytes, manual: true, status: "downloaded")
        playback.pause(); playback.player.replaceCurrentItem(with: nil); downloads.stop()
        try JSONEncoder().encode(records).write(to: directory.appendingPathComponent("downloads.json"))
        var show = PodcastShow(feedURL: URL(string: "http://127.0.0.1:1/feed")!, title: "Offline", id: episode.showID)
        show.followed = true
        try library.edit {
            $0.shows[show.id] = show
            for item in [next, remote, older] { $0.episodes[item.id] = item }
            $0.settings.downloadByteLimit = original.bytes * 4
        }
        let store = try library.requireStore()
        try store.recordPlaybackStarted(episode.id)
        try store.markListened(episode.id, true)
        library.reloadState()
        let played = library.state.progress[episode.id]
        downloads = PodcastDownloads(directory: directory, library: library, sessionConfiguration: .ephemeral)
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        try await playback.resumeLastPodcast()
        XCTAssertEqual(playback.currentEpisode?.id, next.id)
        XCTAssertTrue((playback.player.currentItem?.asset as? AVURLAsset)?.url.isFileURL == true)
        XCTAssertEqual(library.state.progress[episode.id], played)
        XCTAssertTrue(library.state.queue.isEmpty)
    }
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<1500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PodcastError("Local resume timed out: \(playback.errorMessage ?? "no error")")
    }
    func testAudioTakeoverRetriesAfterInterruptionAndStopsOnExplicitPause() async throws {
        var attempts = 0
        let denied = NSError(domain: NSOSStatusErrorDomain, code: AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue)
        playback.activateAudioSession = { [unowned self] replacing, _ in
            XCTAssertTrue(replacing)
            XCTAssertNotNil(playback.player.currentItem, "Claim audio only after preparing the episode")
            XCTAssertEqual(playback.player.currentTime().seconds, 80, accuracy: 0.05)
            attempts += 1
            if attempts == 1 {
                NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
            }
            throw denied
        }
        let request = Task { try await playback.resumeLastPodcast(replaceOtherAudio: true) }
        defer { request.cancel() }
        try await waitFor { attempts >= 2 }
        playback.pause()
        do { try await request.value; XCTFail("Paused takeover must not report success") }
        catch is CancellationError { }
        XCTAssertEqual(attempts, 2)
        XCTAssertFalse(playback.isPlaying)
        XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(library.state.progress[episode.id]?.position, 80)
    }
    func testAudioTakeoverStopsRetryingAfterThreeSeconds() async throws {
        let denied = NSError(domain: NSOSStatusErrorDomain, code: AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue)
        var firstAttempt: ContinuousClock.Instant?
        var attempts = 0
        playback.activateAudioSession = { _, _ in
            if firstAttempt == nil { firstAttempt = .now }
            attempts += 1
            throw denied
        }

        do {
            try await playback.resumeLastPodcast(replaceOtherAudio: true)
            XCTFail("A denied takeover must not report success")
        } catch {
            XCTAssertEqual(error as NSError, denied)
        }

        let elapsed = ContinuousClock.now - (try XCTUnwrap(firstAttempt))
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(2750))
        XCTAssertLessThan(elapsed, .seconds(4))
        XCTAssertGreaterThan(attempts, 1)
        XCTAssertFalse(playback.isPlaying)
        XCTAssertFalse(playback.isBuffering)
    }
    func testAudioTakeoverSurvivesNewRouteAndCanReclaimAPausedEpisode() async throws {
        var attempts = 0
        let activate = playback.activateAudioSession
        playback.activateAudioSession = { replacing, restart in
            XCTAssertTrue(replacing)
            attempts += 1
            try activate(replacing, restart)
        }
        let request = Task { try await playback.resumeLastPodcast(replaceOtherAudio: true) }
        defer { request.cancel() }
        try await waitFor { playback.isPlaying }
        let initialAttempts = attempts
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])
        try await request.value
        XCTAssertGreaterThan(attempts, initialAttempts)
        XCTAssertTrue(playback.isPlaying)
        XCTAssertTrue(playback.session.isActive)

        let item = playback.player.currentItem
        playback.pause()
        let position = playback.position
        let attemptsBeforeReclaim = attempts
        try await playback.resumeLastPodcast(pauseImmediately: true, replaceOtherAudio: true)
        XCTAssertGreaterThan(attempts, attemptsBeforeReclaim)
        XCTAssertTrue(playback.player.currentItem === item)
        XCTAssertEqual(playback.player.currentTime().seconds, position, accuracy: 0.05)
        XCTAssertFalse(playback.isPlaying)
    }
    func testRestoredDownloadStartsColdOfflineWithoutLaunchPreparation() async throws {
        XCTAssertNil(playback.player.currentItem)
        await Task.yield()
        XCTAssertNil(playback.player.currentItem)
        XCTAssertEqual(playback.position, 80, accuracy: 0.1)
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertNil(library.state.progress[episode.id]?.lastPlayedAt)
        let started = Date()
        try await playback.resumeLastPodcast()
        try await waitFor { playback.isPlaying }
        let latency = Date().timeIntervalSince(started)
        print("LOCAL_PODCAST_RESUME_SECONDS=\(latency)")
        XCTAssertLessThan(latency, 1, "A prepared local file must not spend seconds loading on Play")
        XCTAssertTrue((playback.player.currentItem?.asset as? AVURLAsset)?.url.isFileURL == true)
        XCTAssertGreaterThan(playback.player.currentTime().seconds, 80)
        XCTAssertFalse(playback.isBuffering)
        XCTAssertNil(playback.errorMessage)
    }
    func testIdleRestoredPlayerNeverOpensAudioUntilPlay() async throws {
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(playback.player.currentItem)
        let started = Date()
        try await playback.resume()
        try await waitFor { playback.isPlaying }
        let latency = Date().timeIntervalSince(started)
        print("IMMEDIATE_LOCAL_RESUME_SECONDS=\(latency)")
        XCTAssertLessThan(latency, 1)
        XCTAssertEqual(playback.player.currentTime().seconds, 80, accuracy: 1)
        XCTAssertFalse(playback.isBuffering)
    }
    func testPauseDuringColdLocalSeekCannotPlayLater() async throws {
        let request = Task { try await playback.resume() }
        await Task.yield()
        playback.pause()
        _ = try? await request.value
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.position, 80, accuracy: 0.1)
    }
    func testCoordinatorPauseDuringResumeCancelsPodcastStartup() async throws {
        // Keep audio unavailable so Pause interrupts startup deterministically.
        playback.seek(to: 0)
        downloads.stop()
        downloads = PodcastDownloads(directory: root.appendingPathComponent("Uncached"), library: library, sessionConfiguration: .ephemeral)
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let music = MusicPlaybackController(defaults: defaults, vault: VaultMusicController(directory: root.appendingPathComponent("music")))
        let coordinator = MediaPlaybackCoordinator(music: music, podcasts: playback, defaults: defaults)
        coordinator.install()
        let request = Task { try await playback.resumeLastPodcast(pauseImmediately: true) }
        try await waitFor { playback.isBuffering }
        XCTAssertEqual(coordinator.active, .podcasts)
        XCTAssertTrue(playback.isBuffering)
        XCTAssertFalse(playback.isPlaying)
        coordinator.pause()
        do { try await request.value; XCTFail("Paused startup must not report success") }
        catch is CancellationError { }
        XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.player.rate, 0)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(playback.currentEpisode?.id, episode.id)
        XCTAssertNil(library.state.progress[episode.id]?.lastPlayedAt)
    }
    func testResumeThenImmediatePauseKeepsActiveSessionAndCanPlayAgain() async throws {
        // Reproduce the old two-action shortcut with no delay between actions.
        try await playback.resumeLastPodcast()
        playback.pause()
        XCTAssertTrue(playback.session.isActive)
        XCTAssertGreaterThan(playback.player.currentTime().seconds, 80)
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        let item = playback.player.currentItem
        try await playback.resume()
        try await waitFor { playback.isPlaying }
        XCTAssertTrue(playback.player.currentItem === item)
    }
    func testPauseCancelsRemotePlayBeforeItsTaskStarts() async throws {
        XCTAssertEqual(playback.handleRemotePlay(), .success)
        playback.pause()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertNil(library.state.progress[episode.id]?.lastPlayedAt)
    }
    func testNewRemotePlaySupersedesStartupWithoutBeingPausedByOldTask() async throws {
        XCTAssertEqual(playback.handleRemotePlay(), .success)
        await Task.yield()
        XCTAssertEqual(playback.handleRemotePlay(), .success)
        try await waitFor { playback.isPlaying }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(playback.isPlaying)
        XCTAssertGreaterThan(playback.player.rate, 0)
        XCTAssertEqual(playback.currentEpisode?.id, episode.id)
    }
    func testPauseImmediatelyPrimesColdAndInterruptedPodcastAndRestoresPosition() async throws {
        var next = episode!; next.id = "next"; next.title = "Next episode"
        try library.edit { $0.episodes[next.id] = next; $0.queue = [next.id, episode.id] }
        var starts = 0
        playback.willPlay = { starts += 1 }
        for _ in 1...2 {
            let position = playback.position
            let startsBeforePrime = starts
            try await playback.resumeLastPodcast(pauseImmediately: true)
            XCTAssertEqual(starts, startsBeforePrime + 1)
            XCTAssertEqual(playback.currentEpisode?.id, episode.id)
            XCTAssertEqual(library.state.queue, [next.id, episode.id])
            XCTAssertTrue(playback.session.isActive)
            XCTAssertTrue(playback.session.remoteCommandCenter.playCommand.isEnabled)
            XCTAssertEqual(playback.player.rate, 0)
            XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
            XCTAssertEqual(playback.position, position, accuracy: 0.05)
            XCTAssertEqual(playback.player.currentTime().seconds, position, accuracy: 0.05)
            XCTAssertEqual(try PodcastStore(url: library.requireStore().url).state.progress[episode.id]?.position ?? -1,
                           position, accuracy: 0.05)
            let info = try XCTUnwrap(playback.player.currentItem?.nowPlayingInfo)
            XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, episode.title)
            XCTAssertNil(info[MPNowPlayingInfoPropertyPlaybackRate], "AVFoundation publishes transport state directly")
            XCTAssertNotNil(library.state.progress[episode.id]?.lastPlayedAt)
            let paused = playback.position
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(playback.player.currentTime().seconds, paused, accuracy: 0.05)
            let item = playback.player.currentItem
            XCTAssertEqual(playback.handleRemotePlay(), .success)
            try await waitFor { playback.isPlaying }
            XCTAssertTrue(playback.player.currentItem === item)
            XCTAssertGreaterThan(playback.position, paused)
            playback.pause()
            // Another audio app can take ownership while our app-local session
            // remains active. The next invocation must reclaim it, then rewind.
            NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
            try await Task.sleep(for: .milliseconds(100))
        }
    }
    func testRepeatedImmediatePauseDuringPrimingRestoresOriginalPosition() async throws {
        let position = playback.position
        let first = Task { try await playback.resumeLastPodcast(pauseImmediately: true) }
        defer { first.cancel() }
        try await waitFor { playback.isPlaying && playback.session.isActive }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertGreaterThan(playback.player.currentTime().seconds, position)

        try await playback.resumeLastPodcast(pauseImmediately: true)
        do { try await first.value }
        catch is CancellationError { }

        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(playback.position, position, accuracy: 0.05)
        XCTAssertEqual(playback.player.currentTime().seconds, position, accuracy: 0.05)
        XCTAssertEqual(library.state.progress[episode.id]?.position ?? -1, position, accuracy: 0.05)
        XCTAssertEqual(playback.handleRemotePlay(), .success)
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.position, position, accuracy: 0.2)
    }
    func testNativePauseDuringPrimingRestoresOriginalPosition() async throws {
        let position = playback.position
        let request = Task { try await playback.resumeLastPodcast(pauseImmediately: true) }
        defer { request.cancel() }
        try await waitFor { playback.isPlaying && playback.session.isActive }
        try await Task.sleep(for: .milliseconds(250))
        playback.player.pause()
        do { try await request.value }
        catch is CancellationError { }

        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(playback.position, position, accuracy: 0.05)
        XCTAssertEqual(playback.player.currentTime().seconds, position, accuracy: 0.05)
        XCTAssertEqual(library.state.progress[episode.id]?.position ?? -1, position, accuracy: 0.05)
        XCTAssertEqual(playback.handleRemotePlay(), .success)
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.position, position, accuracy: 0.2)
    }
    func testCancelledPrimingAfterAudioStartsRestoresOriginalPosition() async throws {
        let position = playback.position
        let request = Task { try await playback.resumeLastPodcast(pauseImmediately: true) }
        defer { request.cancel() }
        try await waitFor { playback.isPlaying && playback.session.isActive }
        try await Task.sleep(for: .milliseconds(250))
        request.cancel()
        do { try await request.value; XCTFail("Cancelled priming must not report success") }
        catch is CancellationError { }

        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(playback.position, position, accuracy: 0.05)
        XCTAssertEqual(playback.player.currentTime().seconds, position, accuracy: 0.05)
        XCTAssertEqual(library.state.progress[episode.id]?.position ?? -1, position, accuracy: 0.05)
        XCTAssertEqual(playback.handleRemotePlay(), .success)
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.position, position, accuracy: 0.2)
    }
    func testPauseImmediatelyLeavesActivePausedPodcastUntouched() async throws {
        try await playback.resumeLastPodcast(pauseImmediately: true)
        var finished = false
        playback.seek(to: 81.375) { finished = $0 }
        try await waitFor { finished }
        let item = playback.player.currentItem
        let history = library.state.progress[episode.id]
        var starts = 0
        playback.willPlay = { starts += 1 }

        for _ in 0..<2 { try await playback.resumeLastPodcast(pauseImmediately: true) }

        XCTAssertEqual(starts, 0, "An active paused podcast must never be restarted")
        XCTAssertTrue(playback.player.currentItem === item)
        XCTAssertEqual(playback.position, 81.375, accuracy: 0.01)
        XCTAssertEqual(library.state.progress[episode.id]?.lastPlayedAt, history?.lastPlayedAt)
        XCTAssertEqual(library.state.progress[episode.id]?.position, history?.position)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(playback.player.currentTime().seconds, 81.375, accuracy: 0.01)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
    }
    func testPauseImmediatelyPausesActivePlayingPodcastWithoutRestartingIt() async throws {
        try await playback.resumeLastPodcast()
        let position = playback.player.currentTime().seconds
        var starts = 0
        playback.willPlay = { starts += 1 }

        try await playback.resumeLastPodcast(pauseImmediately: true)

        XCTAssertEqual(starts, 0)
        XCTAssertEqual(playback.player.currentTime().seconds, position, accuracy: 0.05)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertFalse(playback.isPlaying)
    }
    func testPauseImmediatelyReclaimsPodcastAfterSwitchingToMusic() async throws {
        let music = MusicPlaybackController(defaults: UserDefaults(suiteName: UUID().uuidString)!,
            vault: VaultMusicController(directory: root.appendingPathComponent("other-music")))
        let coordinator = MediaPlaybackCoordinator(music: music, podcasts: playback,
            defaults: UserDefaults(suiteName: UUID().uuidString)!)
        coordinator.install()
        try await playback.resumeLastPodcast(pauseImmediately: true)
        XCTAssertEqual(coordinator.active, .podcasts)
        music.willPlay?()
        XCTAssertEqual(coordinator.active, .music)
        let position = playback.position
        var starts = 0
        let activate = playback.willPlay
        playback.willPlay = { starts += 1; activate?() }

        try await playback.resumeLastPodcast(pauseImmediately: true)

        XCTAssertEqual(starts, 1)
        XCTAssertEqual(coordinator.active, .podcasts)
        XCTAssertEqual(playback.position, position, accuracy: 0.05)
        XCTAssertEqual(playback.player.rate, 0)
        withExtendedLifetime(coordinator) {}
    }
    func testCancelledImmediatePauseCannotLeaveAudioPlaying() async throws {
        let request = Task { try await playback.resumeLastPodcast(pauseImmediately: true) }
        try await waitFor { playback.isBuffering }
        request.cancel()
        do { try await request.value; XCTFail("Cancelled startup must not report success") }
        catch is CancellationError { }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.player.rate, 0)
    }
    private func shortcutCoordinator() -> MediaPlaybackCoordinator {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set("podcasts", forKey: "LunaMusic.activeMedia")
        let music = MusicPlaybackController(defaults: defaults, vault: VaultMusicController(directory: root.appendingPathComponent("music")))
        let coordinator = MediaPlaybackCoordinator(music: music, podcasts: playback, defaults: defaults)
        coordinator.install()
        return coordinator
    }
    func testSeparateResumeWaitPauseAndSeekCanResumeOnFirstBackgroundCommand() async throws {
        let coordinator = shortcutCoordinator()
        try await playback.resumeLastPodcast(pauseImmediately: false)
        try await Task.sleep(for: .seconds(1))
        coordinator.pause()
        let paused = playback.position
        let item = playback.player.currentItem
        try await coordinator.seek(by: 1, backward: true)
        XCTAssertEqual(playback.position, paused - 1, accuracy: 0.05)
        XCTAssertEqual(playback.player.currentTime().seconds, paused - 1, accuracy: 0.05)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertFalse(playback.isPlaying)
        XCTAssertTrue(playback.player.currentItem === item)
        XCTAssertEqual(coordinator.active, .podcasts)
        let playback = try XCTUnwrap(playback)
        let status = await Task.detached {
            MediaRemoteCommandDelivery.perform {
                let result = playback.handleRemotePlay()
                // Check before replying to the simulated off-main callback.
                return result == .success && playback.player.rate > 0 ? .success : .commandFailed
            }
        }.value
        XCTAssertEqual(status, .success)
        try await waitFor { playback.isPlaying }
        XCTAssertTrue(playback.player.currentItem === item)
    }
    func testRelativeSeekWhileColdPausedClampsAndRejectsInvalidDurations() async throws {
        let coordinator = shortcutCoordinator()
        try await coordinator.seek(by: 1, backward: true)
        XCTAssertEqual(playback.position, 79)
        try await coordinator.seek(by: 2, backward: false)
        XCTAssertEqual(playback.position, 81)
        try await coordinator.seek(by: 500, backward: true)
        XCTAssertEqual(playback.position, 0)
        for seconds in [-1, Double.nan, Double.infinity] {
            do { try await coordinator.seek(by: seconds, backward: false); XCTFail("Invalid duration must fail") }
            catch { }
        }
        coordinator.pause()
        XCTAssertEqual(playback.position, 0)
        XCTAssertEqual(coordinator.active, .podcasts)
        XCTAssertNil(playback.player.currentItem)
        XCTAssertFalse(playback.isPlaying)
    }
    func testNewPlaySupersedesPendingImmediatePause() async throws {
        let request = Task { try await playback.resumeLastPodcast(pauseImmediately: true) }
        try await waitFor { playback.isBuffering }
        try await playback.resume()
        do { try await request.value; XCTFail("Superseded startup must not pause the new Play") }
        catch is CancellationError { }
        try await waitFor { playback.isPlaying }
        XCTAssertGreaterThan(playback.player.rate, 0)
    }
    func testArtworkCanArriveAfterImmediatePauseAndSurvivesResume() async throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_STREAM_FIXTURE_URL"],
              let url = URL(string: base) else { throw XCTSkip("Run with the local podcast fixture.") }
        episode.artworkURL = url.deletingLastPathComponent().appendingPathComponent("art.png")
        try library.edit { $0.episodes[episode.id] = episode }
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        try await playback.resumeLastPodcast(pauseImmediately: true)
        XCTAssertEqual(playback.player.rate, 0)
        try await waitFor { playback.player.currentItem?.nowPlayingInfo?[MPMediaItemPropertyArtwork] != nil }
        XCTAssertTrue(playback.session.isActive)
        XCTAssertFalse(playback.isPlaying)
        let item = playback.player.currentItem
        try await playback.resume()
        try await waitFor { playback.isPlaying }
        XCTAssertTrue(playback.player.currentItem === item)
        XCTAssertNotNil(playback.player.currentItem?.nowPlayingInfo?[MPMediaItemPropertyArtwork])
    }
    func testImmediatePauseWaitsForDelayedStreamToActuallyStart() async throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_STREAM_FIXTURE_URL"],
              let url = URL(string: base) else { throw XCTSkip("Run with the throttled local podcast fixture.") }
        downloads.stop()
        episode.mediaURL = url.deletingLastPathComponent().appendingPathComponent("delayed.mp4")
        try library.edit {
            $0.episodes[episode.id] = episode; $0.progress[episode.id]?.position = 0
            $0.settings.downloadByteLimit = 0
        }
        downloads = PodcastDownloads(directory: root.appendingPathComponent("Uncached"), library: library, sessionConfiguration: .ephemeral)
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        let request = Task { try await playback.resumeLastPodcast(pauseImmediately: true) }
        try await waitFor { playback.isBuffering }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(playback.isBuffering, "An elapsed delay alone is not playback readiness")
        try await request.value
        XCTAssertEqual(playback.player.currentTime().seconds, 0, accuracy: 0.05)
        XCTAssertTrue(playback.session.isActive)
        XCTAssertFalse(playback.isPlaying); XCTAssertFalse(playback.isBuffering)
        XCTAssertEqual(playback.player.rate, 0)
        try await playback.resume()
        try await waitFor { playback.isPlaying }
    }
    func testSeekBeforeColdResumeKeepsLatestTarget() async throws {
        playback.seek(to: 100); playback.seek(to: 50)
        try await playback.resume()
        try await waitFor { playback.isPlaying }
        XCTAssertEqual(playback.player.currentTime().seconds, 50, accuracy: 1)
    }
    func testCachedDurationAtEOFRecoversExplicitQueueWithoutOpeningOldAudio() async throws {
        playback.pause(); playback.player.replaceCurrentItem(with: nil)
        var next = episode!; next.guid = "next"; next.id = "next"
        try library.edit {
            $0.episodes[next.id] = next; $0.queue = [next.id]; $0.progress[episode.id]?.position = 180
        }
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        try await playback.resume()
        try await waitFor { playback.currentEpisode?.id == next.id }
        XCTAssertTrue(library.state.progress[episode.id]?.listened == true)
    }
    func testLegacyMetadataUpgradeRunsOnlyWhenExplicitlyScheduled() async throws {
        XCTAssertNil(downloads.downloads[episode.id]?.preparationVersion)
        XCTAssertNil(playback.player.currentItem)
        await downloads.prepareExistingDownloads()
        XCTAssertEqual(downloads.downloads[episode.id]?.preparationVersion, 1)
        XCTAssertEqual(downloads.cachedDuration(episode.id) ?? -1, 180, accuracy: 0.1)
        XCTAssertNil(playback.player.currentItem)
    }
    func testLegacyUpgradeDoesNotTouchActiveEpisode() async throws {
        downloads.stop()
        let id = episode.id
        downloads = PodcastDownloads(directory: root.appendingPathComponent("Downloads"), library: library, sessionConfiguration: .ephemeral, activeEpisodeID: { id })
        let record = downloads.downloads[id]
        await downloads.prepareExistingDownloads()
        XCTAssertEqual(downloads.downloads[id], record)
    }
    func testLegacyPreparationCannotResurrectRemovedDownload() async throws {
        let work = Task { await downloads.prepareExistingDownloads() }
        await Task.yield()
        downloads.remove(episode.id)
        await work.value
        XCTAssertNil(downloads.localURL(episode.id))
        XCTAssertNil(downloads.downloads[episode.id])
    }
    func testLegacyMP3UpgradePersistsIndexWithoutOpeningPlayer() async throws {
        guard let path = ProcessInfo.processInfo.environment["LUNA_PODCAST_LONG_MP3_FIXTURE"] else { throw XCTSkip("Supply the generated long MP3") }
        downloads.stop()
        try install(URL(fileURLWithPath: path), position: 3600)
        try library.edit { $0.settings.downloadByteLimit = 100_000_000 }
        let original = try XCTUnwrap(downloads.localURL(episode.id))
        XCTAssertNil(playback.player.currentItem)
        await downloads.prepareExistingDownloads()
        let indexed = try XCTUnwrap(downloads.localURL(episode.id))
        XCTAssertNotEqual(indexed, original)
        XCTAssertEqual(indexed.pathExtension, "mov")
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        XCTAssertNil(playback.player.currentItem)
        let restored = PodcastDownloads(directory: root.appendingPathComponent("Downloads"), library: library, sessionConfiguration: .ephemeral)
        defer { restored.stop() }
        XCTAssertEqual(restored.localURL(episode.id), indexed)
        XCTAssertEqual(restored.cachedDuration(episode.id) ?? -1, 7200, accuracy: 1)
    }
    func testIndexedLongMP3ColdOpenAndSeekReadiness() async throws {
        guard let path = ProcessInfo.processInfo.environment["LUNA_PODCAST_LONG_MP3_FIXTURE"] else { throw XCTSkip("Supply the generated long MP3") }
        let source = root.appendingPathComponent("readiness.mp3")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: source)
        let prepared = try await Task.detached(priority: .utility) {
            try await PodcastAudioPreparation.prepare(source, mediaType: "audio/mpeg", suffix: "mp3")
        }.value
        let player = AVPlayer()
        defer { player.replaceCurrentItem(with: nil) }
        XCTAssertNil(player.currentItem)
        let started = Date()
        let asset = AVURLAsset(url: prepared.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        let item = AVPlayerItem(asset: asset, automaticallyLoadedAssetKeys: [.tracks])
        player.replaceCurrentItem(with: item)
        let finished = await player.seek(to: CMTime(seconds: 3600, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        try await waitFor { item.status == .readyToPlay }
        let latency = Date().timeIntervalSince(started)
        print("INDEXED_COLD_OPEN_AND_SEEK_SECONDS=\(latency)")
        XCTAssertTrue(finished)
        XCTAssertEqual(item.status, .readyToPlay)
        XCTAssertEqual(player.currentTime().seconds, 3600, accuracy: 0.1)
        XCTAssertLessThan(latency, 0.5, "Indexed audio must not parse the whole episode during Play")
        XCTAssertEqual(player.rate, 0)
    }
    func testLongMP3ResumeLatency() async throws {
        guard let path = ProcessInfo.processInfo.environment["LUNA_PODCAST_LONG_MP3_FIXTURE"] else { throw XCTSkip("Supply a generated two-hour MP3 fixture to measure long episode startup") }
        playback.pause(); playback.player.replaceCurrentItem(with: nil); downloads.stop()
        try install(URL(fileURLWithPath: path), position: 3600)
        let source = try XCTUnwrap(downloads.localURL(episode.id))
        let prepared = try await Task.detached(priority: .utility) {
            try await PodcastAudioPreparation.prepare(source, mediaType: "audio/mpeg", suffix: "mp3")
        }.value
        XCTAssertNotEqual(prepared.url, source, "MP3 must be indexed at download time using passthrough")
        let directory = root.appendingPathComponent("Downloads")
        let record = PodcastDownload(episodeID: episode.id, sourceURL: episode.mediaURL, filename: prepared.url.lastPathComponent,
            bytes: try XCTUnwrap((try FileManager.default.attributesOfItem(atPath: prepared.url.path)[.size] as? NSNumber)?.int64Value),
            manual: false, status: "downloaded", preparedDuration: prepared.duration)
        try JSONEncoder().encode([episode.id: record]).write(to: directory.appendingPathComponent("downloads.json"))
        try library.edit { $0.settings.downloadByteLimit = record.bytes + 1 }
        downloads.stop()
        downloads = PodcastDownloads(directory: directory, library: library, sessionConfiguration: .ephemeral)
        playback = PodcastPlaybackController(library: library, downloads: downloads)
        XCTAssertNil(playback.player.currentItem)
        let started = Date()
        try await playback.resume()
        try await waitFor { playback.isPlaying }
        let latency = Date().timeIntervalSince(started)
        print("LONG_MP3_RESUME_SECONDS=\(latency)")
        XCTAssertLessThan(latency, 1)
        XCTAssertEqual((playback.player.currentItem?.asset as? AVURLAsset)?.url, prepared.url)
        XCTAssertEqual(playback.player.currentTime().seconds, 3600, accuracy: 1)
    }
}

@MainActor final class MusicResponsivenessTests: XCTestCase {
    func testHiddenPodcastScreensDeferAndCoalesceReloads() async throws {
        let controller = CountingPodcastList()
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        try await Task.sleep(for: .milliseconds(50))
        let baseline = controller.reloads
        controller.viewDidDisappear(false)
        for _ in 0..<5 { NotificationCenter.default.post(name: .lunaPodcastsChanged, object: nil) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(controller.reloads, baseline)
        controller.viewWillAppear(false)
        XCTAssertEqual(controller.reloads, baseline + 1)
    }
    func testPositionCheckpointDoesNotRebuildPodcastLists() async throws {
        let controller = CountingPodcastList()
        controller.loadViewIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        let baseline = controller.reloads
        NotificationCenter.default.post(name: .lunaPodcastsChanged, object: nil, userInfo: ["positionOnly": true])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(controller.reloads, baseline)
    }
    func testLibraryRowsStayConsistentWhileSearchIsPending() async throws {
        let controller = MusicLibraryViewController()
        controller.loadViewIfNeeded()
        controller.applySharedSearchQuery("No Such Song")
        // UIKit may request an existing category cell during the debounce.
        let cell = controller.tableView(controller.table, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertEqual((cell.contentConfiguration as? UIListContentConfiguration)?.text, "Playlists")
        controller.applySharedSearchQuery("")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(controller.tableView(controller.table, numberOfRowsInSection: 0), 4)
    }
    func testCollectionSearchCannotApplyObsoleteResultsAfterClearing() async throws {
        let songs = (0..<2000).map { index in
            MusicResult.song(MusicSong(file: MusicFile(path: "song-\(index).mp3", version: "1", size: 1, title: "Song \(index)", artist: "Artist", album: "Album"), peer: "test"))
        }
        let controller = MusicCollectionViewController(title: "Songs", results: songs)
        controller.loadViewIfNeeded()
        let search = try XCTUnwrap(controller.navigationItem.searchController)
        search.searchBar.text = "Song 1999"
        controller.updateSearchResults(for: search)
        // Let the detached search start, then clear it before it may publish.
        try await Task.sleep(for: .milliseconds(125))
        search.searchBar.text = ""
        controller.updateSearchResults(for: search)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(controller.tableView(controller.table, numberOfRowsInSection: 0), 2000)
        search.searchBar.text = "Song 1999"
        controller.updateSearchResults(for: search)
        for _ in 0..<100 {
            if controller.tableView(controller.table, numberOfRowsInSection: 0) == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(controller.tableView(controller.table, numberOfRowsInSection: 0), 1)
    }
    func testEpisodeSummaryIsBoundedAndMenuDoesNotRetainScreen() {
        var episode = PodcastEpisode(showID: "notes", guid: "long", title: "Long notes", publishedAt: Date(), mediaURL: URL(string: "https://example.com/notes.mp3")!)
        episode.summary = String(repeating: "<p>Hello &amp; world.</p>", count: 1000)
        let cell = PodcastEpisodeCell(style: .default, reuseIdentifier: nil)
        weak var releasedOwner: UIViewController?
        do {
            let owner = UIViewController(); releasedOwner = owner
            cell.configure(episode, owner: owner)
            XCTAssertLessThanOrEqual(cell.summary.text?.count ?? 0, 500)
            XCTAssertTrue(cell.summary.text?.hasPrefix("Hello & world.") == true)
        }
        XCTAssertNil(releasedOwner)
    }
}

@MainActor final class PodcastEpisodeListLayoutTests: XCTestCase {
    func testEpisodeTitlesScrollWithoutIncreasingRowHeight() throws {
        let title = "What will computer chips look like in 2040? A tour of Intel’s most advanced factories and the future of computing"
        var episode = PodcastEpisode(showID: "layout", guid: "long-title", title: title, publishedAt: Date(), mediaURL: URL(string: "https://example.com/episode.mp3")!)
        episode.summary = "A short summary beneath the complete episode title."
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for width: CGFloat in [320, 402] {
            for category: UIContentSizeCategory in [.large, .accessibilityExtraExtraExtraLarge] {
                let controller = PodcastListViewController()
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: width, height: 1800)
                window.rootViewController = controller
                controller.traitOverrides.preferredContentSizeCategory = category
                window.makeKeyAndVisible()
                defer { window.isHidden = true }
                var shortEpisode = episode; shortEpisode.id += "-short"; shortEpisode.title = "Short"
                controller.sections = [.init(title: "Latest Episodes", rows: [.episode(episode), .episode(shortEpisode)])]
                controller.reload()
                controller.view.layoutIfNeeded()
                controller.table.layoutIfNeeded()
                let cell = try XCTUnwrap(controller.table.cellForRow(at: IndexPath(row: 0, section: 0)) as? PodcastEpisodeCell)
                cell.layoutIfNeeded()
                XCTAssertEqual(cell.heading.text, title)
                XCTAssertGreaterThan(cell.heading.bounds.width, 0)
                XCTAssertEqual(cell.heading.bounds.height, ceil(cell.heading.font.lineHeight), accuracy: 1)
                let label = try XCTUnwrap(cell.heading.subviews.first as? UILabel)
                XCTAssertEqual(cell.heading.accessibilityLabel, title)
                XCTAssertTrue(cell.heading.accessibilityTraits.contains(.button))
                if !UIAccessibility.isReduceMotionEnabled {
                    XCTAssertGreaterThan(label.bounds.width, cell.heading.bounds.width)
                    XCTAssertNotNil(label.layer.animation(forKey: "titleScroll"))
                }
                let shortCell = try XCTUnwrap(controller.table.cellForRow(at: IndexPath(row: 1, section: 0)) as? PodcastEpisodeCell)
                shortCell.layoutIfNeeded()
                XCTAssertEqual(cell.bounds.height, shortCell.bounds.height, accuracy: 1, "Title length must not increase row height")
                XCTAssertGreaterThanOrEqual(cell.summary.frame.minY, cell.heading.frame.maxY)
                XCTAssertLessThanOrEqual(cell.more.convert(cell.more.bounds, to: cell.contentView).maxX, cell.contentView.bounds.width)
                let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: cell.bounds).image { _ in cell.drawHierarchy(in: cell.bounds, afterScreenUpdates: true) })
                attachment.name = "Compact episode ticker \(Int(width)) \(category.rawValue)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testEpisodeMenuKeepsDownloadsWithoutBookmarks() {
        let episode = PodcastEpisode(showID: "layout", guid: "menu", title: "Episode", publishedAt: Date(), mediaURL: URL(string: "https://example.com/episode.mp3")!)
        let menu = PodcastUI.episodeMenu(episode, from: UIViewController())
        let titles = menu.children.compactMap { ($0 as? UIAction)?.title }
        XCTAssertTrue(titles.contains("Download Episode"))
        XCTAssertTrue(titles.contains("Play Next"))
        XCTAssertFalse(titles.contains("Save Episode"))
        XCTAssertFalse(titles.contains("Unsave Episode"))
    }
}

@MainActor private final class CountingPodcastList: PodcastListViewController {
    var reloads = 0
    override func reload() { reloads += 1; super.reload() }
}

@MainActor final class MediaLibraryNavigationTests: XCTestCase {
    func testLibraryAndMiniPlayerFollowPlaybackInBothDirections() async throws {
        let coordinator = MediaPlaybackCoordinator.shared
        coordinator.install()
        let previous = coordinator.active
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        MusicPlaybackController.shared.willPlay?()
        let navigation = MediaLibraryNavigationController()
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKeyAndVisible()
            if previous == .podcasts { PodcastPlaybackController.shared.willPlay?() }
        }
        let detail = MusicScreenViewController()
        navigation.pushViewController(detail, animated: false)
        PodcastPlaybackController.shared.willPlay?()
        for _ in 0..<40 where navigation.surface != .podcasts {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(navigation.topViewController === navigation.podcasts)
        let browser = try XCTUnwrap(navigation.podcasts.children.first as? PodcastBrowserViewController)
        XCTAssertEqual(browser.mini.surface, .podcasts)
        MusicPlaybackController.shared.willPlay?()
        for _ in 0..<40 where navigation.surface != .music {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(navigation.topViewController === detail)
        XCTAssertEqual(detail.mini.surface, .music)
    }

    func testSwitchingKeepsBothStacksWithoutChangingActiveAudio() {
        let navigation = MediaLibraryNavigationController()
        navigation.loadViewIfNeeded()
        let musicDetail = MusicScreenViewController()
        navigation.pushViewController(musicDetail, animated: false)
        let active = MediaPlaybackCoordinator.shared.active
        navigation.select(.podcasts, animated: false)
        XCTAssertTrue(navigation.viewControllers.first === navigation.podcasts)
        let podcastDetail = PodcastListViewController()
        navigation.pushViewController(podcastDetail, animated: false)
        navigation.select(.music, animated: false)
        XCTAssertTrue(navigation.topViewController === musicDetail)
        navigation.select(.podcasts, animated: false)
        XCTAssertTrue(navigation.topViewController === podcastDetail)
        XCTAssertEqual(MediaPlaybackCoordinator.shared.active, active)
        navigation.foregroundSearch(query: "Example")
        XCTAssertTrue(navigation.topViewController === navigation.music)
        XCTAssertEqual(navigation.music.rootSearch.field.text, "Example")
    }

    func testRootListRemainsTappableDuringKeyboardPresentation() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let navigation = MediaLibraryNavigationController()
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previousWindow?.makeKeyAndVisible() }

        for surface: MediaPlaybackCoordinator.Surface in [.music, .podcasts] {
            navigation.select(surface, animated: false)
            navigation.view.layoutIfNeeded()
            if surface == .music { navigation.foregroundSearch() }
            else { navigation.podcasts.foregroundSearch() }
            let root = try XCTUnwrap(navigation.topViewController)
            let search = try XCTUnwrap(root.navigationItem.titleView as? LibraryRootSearch)
            XCTAssertTrue(search.field.isFirstResponder)

            let content = try XCTUnwrap(root.view)
            let point = CGPoint(x: content.bounds.midX, y: content.safeAreaInsets.top + 30)
            let target = try XCTUnwrap(content.hitTest(point, with: nil))
            let frame = content.convert(CGRect(x: 0, y: content.bounds.midY, width: content.bounds.width,
                                              height: content.bounds.height / 2), to: scene.screen.coordinateSpace)
            NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: scene.screen, userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: frame,
                UIResponder.keyboardAnimationDurationUserInfoKey: 0.3
            ])
            XCTAssertTrue(content.hitTest(point, with: nil) === target)
            search.field.resignFirstResponder()
        }
    }

    func testPodcastRootSearchClearsBackToSelectionRows() throws {
        let root = PodcastLibraryViewController()
        root.loadViewIfNeeded()
        let browser = try XCTUnwrap(root.children.first as? PodcastBrowserViewController)
        XCTAssertTrue(root.navigationItem.titleView === root.rootSearch)
        func titles() -> [String] {
            browser.sections.flatMap(\.rows).compactMap { if case .action(let title, _, _) = $0 { return title }; return nil }
        }
        let expected = ["Home", "New"] + (ReaderPodcastsViewController.isReaderInstalled ? ["Luna Reader"] : [])
            + ["Shows", "Latest Episodes", "Downloaded", "Played"]
        XCTAssertEqual(titles().filter { $0 != "Luna Mac" }, expected)
        root.applySharedSearchQuery("A podcast")
        XCTAssertTrue(browser.isSearching)
        XCTAssertTrue(titles().isEmpty)
        root.applySharedSearchQuery("")
        XCTAssertFalse(browser.isSearching)
        XCTAssertFalse(titles().contains("Saved"))
        XCTAssertTrue(titles().contains("Downloaded"))
    }

    func testBrowsingOtherSurfaceCanOpenItsPausedPlayer() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let navigation = MediaLibraryNavigationController()
        window.rootViewController = navigation; window.makeKeyAndVisible()
        defer { navigation.dismiss(animated: false); window.isHidden = true }
        let active = MediaPlaybackCoordinator.shared.active
        if active == .music { navigation.showPodcastQueue() }
        else { navigation.showMusicQueue() }
        try await Task.sleep(for: .milliseconds(700))
        let presented = navigation.presentedViewController
        if active == .music {
            XCTAssertTrue((presented as? UINavigationController)?.topViewController is PodcastPlayerViewController)
        } else { XCTAssertTrue(presented is MusicPlayerViewController) }
        XCTAssertEqual(MediaPlaybackCoordinator.shared.active, active)
    }
}

@MainActor final class PodcastAutomaticDownloadExpiryTests: XCTestCase {
    func testReconciliationExpiresOnlyUnstartedAutomaticFilesAndDoesNotRefetchThem() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = PodcastLibraryController(url: root.appendingPathComponent("library.json"))
        let directory = root.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var show = PodcastShow(feedURL: URL(string: "https://example.com/feed")!, title: "Expiry", id: "expiry")
        show.followed = true; show.settings.automaticDownloadLimit = -1
        let names = ["expired", "recent", "manual", "started", "rewound", "queued", "active"]
        var episodes: [String: PodcastEpisode] = [:]
        var records: [String: PodcastDownload] = [:]
        for name in names {
            let episode = PodcastEpisode(showID: show.id, guid: name, title: name, publishedAt: Date(), mediaURL: URL(string: "http://127.0.0.1:1/\(name).mp3")!)
            episodes[name] = episode
            let filename = name + ".mp3"
            try Data(repeating: 0, count: 8).write(to: directory.appendingPathComponent(filename))
            var record = PodcastDownload(episodeID: episode.id, sourceURL: episode.mediaURL, filename: filename, bytes: 8, manual: name == "manual", status: "downloaded")
            record.createdAt = Date().addingTimeInterval(-Double(name == "recent" ? 6 : 8) * 86400)
            records[episode.id] = record
        }
        let expiredID = episodes["expired"]!.id
        try library.edit {
            $0.shows[show.id] = show
            $0.episodes = Dictionary(uniqueKeysWithValues: episodes.values.map { ($0.id, $0) })
            $0.currentEpisodeID = expiredID // A stale selection alone cannot keep an unstarted file forever.
            $0.queue = [episodes["queued"]!.id]
            var started = PodcastEpisodeState(); started.position = 12
            $0.progress[episodes["started"]!.id] = started
            started.position = 0; started.lastPlayedAt = Date().addingTimeInterval(-86400)
            $0.progress[episodes["rewound"]!.id] = started
        }
        try JSONEncoder().encode(records).write(to: directory.appendingPathComponent("downloads.json"))
        let activeID = episodes["active"]!.id
        let downloads = PodcastDownloads(directory: directory, library: library, sessionConfiguration: .ephemeral, activeEpisodeID: { activeID })
        defer { downloads.stop() }
        await downloads.reconcile()
        XCTAssertNil(downloads.downloads[expiredID])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("expired.mp3").path))
        XCTAssertTrue(library.state.progress[expiredID]?.suppressAutomaticDownload == true)
        for name in names where name != "expired" { XCTAssertNotNil(downloads.localURL(episodes[name]!.id), name) }
        let restored = PodcastDownloads(directory: directory, library: library, sessionConfiguration: .ephemeral, activeEpisodeID: { activeID })
        defer { restored.stop() }
        await restored.reconcile()
        XCTAssertNil(restored.downloads[expiredID], "Expired episodes must not immediately download again after manifest restoration")
        XCTAssertTrue(try PodcastStore(url: library.requireStore().url).state.progress[expiredID]?.suppressAutomaticDownload == true)
    }
}
