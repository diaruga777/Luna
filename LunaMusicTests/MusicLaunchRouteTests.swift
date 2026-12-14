import XCTest
import UIKit
import AVFoundation
import UserNotifications
@testable import LunaMusicCore
import LunaAudioPlayback
import LunaModels
import LunaStorage
@testable import LunaMusicUI
import LunaPodcastCore
import LunaDesignSystem
@testable import LunaMusicApp

final class MusicLaunchRouteTests: XCTestCase {
    func testApplePodcastLinksOpenAsPodcasts() {
        for suffix in ["", "?i=1000807031974"] {
            let url = URL(string: "https://podcasts.apple.com/au/podcast/id1364825229" + suffix)!
            XCTAssertEqual(MusicLaunchRoute(url: url), .podcast(url))
        }
        XCTAssertNil(MusicLaunchRoute(url: URL(string: "https://podcasts.apple.com/browse")!))
        XCTAssertNil(MusicLaunchRoute(url: URL(string: "https://example.com/podcast/id123")!))
    }

    func testQueueDeepLinkOpensQueue() {
        XCTAssertEqual(MusicLaunchRoute(url: URL(string: "lunamusic://queue")!), .queue)
    }
    func testSearchAndLibraryLinks() {
        for path in ["search", "library"] {
            XCTAssertEqual(MusicLaunchRoute(url: URL(string: "lunamusic://\(path)")!), .search)
        }
    }
    @MainActor func testMusicSettingsOpensPodcastCellularPreference() throws {
        let music = MusicSettingsViewController()
        let navigation = UINavigationController(rootViewController: music)
        music.loadViewIfNeeded()
        let section = try XCTUnwrap((0..<music.numberOfSections(in: music.tableView)).first {
            music.tableView(music.tableView, titleForHeaderInSection: $0) == "Podcasts"
        })
        music.tableView(music.tableView, didSelectRowAt: IndexPath(row: 0, section: section))
        let settings = try XCTUnwrap(navigation.topViewController as? PodcastSettingsViewController)
        settings.beginAppearanceTransition(true, animated: false)
        settings.endAppearanceTransition()
        let downloads = try XCTUnwrap((0..<settings.numberOfSections(in: settings.tableView)).first {
            settings.tableView(settings.tableView, titleForHeaderInSection: $0) == "Downloads"
        })
        let cells = (0..<settings.tableView(settings.tableView, numberOfRowsInSection: downloads)).map {
            settings.tableView(settings.tableView, cellForRowAt: IndexPath(row: $0, section: downloads))
        }
        let toggle = try XCTUnwrap(cells.compactMap { $0.accessoryView as? UISwitch }.first {
            $0.accessibilityLabel == "Download over Cellular"
        })
        XCTAssertEqual(toggle.isOn, PodcastLibraryController.shared.state.settings.cellularDownloads)
    }

    func testUnrelatedURLsAreIgnored() {
        XCTAssertNil(MusicLaunchRoute(url: URL(string: "https://queue")!))
        XCTAssertNil(MusicLaunchRoute(url: URL(string: "lunamusic://invalid")!))
    }
}

final class PodcastEpisodeNotificationTests: XCTestCase {
    @MainActor func testSystemDeliveryIncludesArtworkAndDrainsTheOutboxOnce() async throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_FIXTURE_URL"], let fixture = URL(string: base) else {
            throw XCTSkip("Run with the local podcast fixture server.")
        }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { throw XCTSkip("Allow notifications in the simulator first.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = PodcastLibraryController(url: directory.appendingPathComponent("library.json"))
        var show = PodcastShow(feedURL: fixture.appending(queryItems: [.init(name: "delivery", value: UUID().uuidString)]), title: "Notification Fixture")
        show.artworkURL = fixture.deletingLastPathComponent().appendingPathComponent("artwork.png")
        show.settings.automaticDownloadLimit = 0
        let episode = PodcastEpisode(showID: show.id, guid: "new", title: "New Episode", publishedAt: Date(), mediaURL: fixture.deletingLastPathComponent().appendingPathComponent("one.wav"))
        let store = try library.requireStore()
        _ = try await store.mergeInBackground(.init(show: show, episodes: []), follow: true)
        _ = try await store.mergeInBackground(.init(show: show, episodes: [episode]), recordNotifications: true)
        library.reloadState()
        await PodcastEpisodeNotifications.shared.deliverPending(in: library)
        XCTAssertEqual(library.state.pendingNotificationEpisodeIDs, [])
        var notifications: [UNNotification] = []
        for _ in 0..<40 {
            notifications = await center.deliveredNotifications().filter { $0.request.content.userInfo["podcastEpisodeID"] as? String == episode.id }
            if !notifications.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let notification = try XCTUnwrap(notifications.first)
        XCTAssertEqual(notification.request.content.title, "New Notification Fixture")
        XCTAssertEqual(notification.request.content.body, "New Episode")
        XCTAssertEqual(notification.request.content.attachments.count, 1)
        XCTAssertEqual(notification.request.content.attachments.first?.type, "public.jpeg")
        await PodcastEpisodeNotifications.shared.deliverPending(in: library)
        notifications = await center.deliveredNotifications().filter { $0.request.content.userInfo["podcastEpisodeID"] as? String == episode.id }
        XCTAssertEqual(notifications.count, 1)
        await PodcastEpisodeNotifications.shared.removeAlerts(for: show.id)
    }
    @MainActor func testNotificationCategoryHasBothBackgroundQueueActions() async throws {
        PodcastEpisodeNotifications.shared.register()
        let categories = await UNUserNotificationCenter.current().notificationCategories()
        let category = try XCTUnwrap(categories.first { $0.identifier == PodcastEpisodeNotifications.categoryID })
        XCTAssertEqual(category.actions.map(\.title), ["Add to Queue", "Play Next"])
        XCTAssertEqual(category.actions.map(\.identifier), [PodcastEpisodeNotifications.addToQueueID, PodcastEpisodeNotifications.playNextID])
        XCTAssertTrue(category.actions.allSatisfy { !$0.options.contains(.foreground) })
    }
    @MainActor func testExactNotificationCopyAndEpisodeRoute() {
        let show = PodcastShow(feedURL: URL(string: "https://example.com/feed")!, title: "A Podcast")
        let episode = PodcastEpisode(showID: show.id, guid: "new", title: "An Episode", publishedAt: Date(), mediaURL: URL(string: "https://example.com/audio.mp3")!)
        let content = PodcastEpisodeNotifications.content(show: show, episode: episode)
        XCTAssertEqual(content.title, "New A Podcast")
        XCTAssertEqual(content.body, "An Episode")
        XCTAssertEqual(content.userInfo["podcastEpisodeID"] as? String, episode.id)
        XCTAssertEqual(content.categoryIdentifier, PodcastEpisodeNotifications.categoryID)
        XCTAssertEqual(PodcastEpisodeNotifications.action(for: UNNotificationDefaultActionIdentifier), .open)
        XCTAssertEqual(PodcastEpisodeNotifications.action(for: UNNotificationDismissActionIdentifier), .ignore)
        XCTAssertEqual(PodcastEpisodeNotifications.action(for: "unknown"), .ignore)
    }
    @MainActor func testMutingClearsInterruptedNotificationsImmediately() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = PodcastLibraryController(url: directory.appendingPathComponent("library.json"))
        var show = PodcastShow(feedURL: URL(string: "https://example.com/feed")!, title: "A Podcast")
        show.followed = true
        let episode = PodcastEpisode(showID: show.id, guid: "new", title: "An Episode", publishedAt: Date(), mediaURL: URL(string: "https://example.com/audio.mp3")!)
        try library.edit {
            $0.shows[show.id] = show; $0.episodes[episode.id] = episode
            $0.pendingNotificationEpisodeIDs = [episode.id]
        }
        try await library.setNotifications(show.id, false)
        XCTAssertFalse(library.state.shows[show.id]!.settings.notifications)
        XCTAssertEqual(library.state.pendingNotificationEpisodeIDs, [])
        XCTAssertFalse(try PodcastStore(url: library.requireStore().url).state.shows[show.id]!.settings.notifications)
    }
    @MainActor func testNotificationActionsUseEpisodeMenuQueueSemantics() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = PodcastLibraryController(url: directory.appendingPathComponent("library.json"))
        let episodes = (0..<4).map { PodcastEpisode(showID: "show", guid: "\($0)", title: "\($0)", publishedAt: Date(), mediaURL: URL(string: "https://example.com/\($0).mp3")!) }
        try library.edit {
            $0.episodes = Dictionary(uniqueKeysWithValues: episodes.map { ($0.id, $0) })
            $0.currentEpisodeID = episodes[0].id
            $0.queue = [episodes[1].id]
        }
        XCTAssertEqual(PodcastEpisodeNotifications.action(for: PodcastEpisodeNotifications.addToQueueID), .addToQueue)
        try PodcastEpisodeNotifications.shared.enqueue(episodes[2].id, next: false, in: library)
        XCTAssertEqual(library.state.queue, [episodes[1].id, episodes[2].id])
        XCTAssertEqual(PodcastEpisodeNotifications.action(for: PodcastEpisodeNotifications.playNextID), .playNext)
        try PodcastEpisodeNotifications.shared.enqueue(episodes[3].id, next: true, in: library)
        XCTAssertEqual(library.state.queue, [episodes[3].id, episodes[1].id, episodes[2].id])
        try PodcastEpisodeNotifications.shared.enqueue(episodes[2].id, next: true, in: library)
        XCTAssertEqual(library.state.queue, [episodes[2].id, episodes[3].id, episodes[1].id])
        XCTAssertEqual(library.state.currentEpisodeID, episodes[0].id, "Actions must not start or replace playback")
        XCTAssertEqual(try PodcastStore(url: library.requireStore().url).state.queue, library.state.queue)
    }
}

final class ReaderMusicRouteTests: XCTestCase {
    func testReaderRouteAcceptsOnlyValidSaveIDs() {
        let id = UUID()
        XCTAssertEqual(MusicLaunchRoute(url: URL(string: "lunamusic://reader?save=\(id)")!), .reader(id))
        XCTAssertEqual(MusicLaunchRoute(url: URL(string: "lunamusic://reader")!), .reader(nil))
        XCTAssertNil(MusicLaunchRoute(url: URL(string: "lunamusic://reader?save=bad")!))
        XCTAssertNil(MusicLaunchRoute(url: URL(string: "lunamusic://reader?save=\(id)&save=\(id)")!))
    }
}

@MainActor final class ReaderPodcastIntegrationTests: XCTestCase {
    private var root: URL!
    private var saves: SavesStore!
    private var library: PodcastLibraryController!
    private var previousGeminiPreference = false
    override func setUp() async throws {
        previousGeminiPreference = AudioSettings.usesGeminiVoice
        AudioSettings.usesGeminiVoice = false
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        saves = SavesStore(containerURL: root.appendingPathComponent("shared"))
        library = PodcastLibraryController(url: root.appendingPathComponent("podcasts/library.json"))
    }
    override func tearDown() async throws {
        AudioSettings.usesGeminiVoice = previousGeminiPreference
        saves = nil; library = nil
        try? FileManager.default.removeItem(at: root)
    }
    private func save(_ title: String = "A text save", author: String? = nil) -> SavedItem {
        let item = saves.insertImported([SavesStore.ImportedLink(urlString: "https://example.com/\(UUID())", isArchived: false)])[0].item
        return saves.saveContent(ArticleContent(title: title, author: author, blocks: [.init(kind: .paragraph, text: "Here is the complete readable text of an article.", links: [])]), for: item)
    }
    private func controller(_ render: @escaping (AudioScript, URL, @escaping (Double) -> Void) async throws -> Double) -> ReaderPodcastController {
        ReaderPodcastController(saves: saves, library: library, directory: root.appendingPathComponent("podcasts/ReaderAudio"), render: render)
    }
    func testReaderBrowserOmitsReadArchivedPendingArchiveAndDeletedItems() async throws {
        let unread = save("Unread"), opened = save("Opened"), read = save("Read")
        let archived = save("Archived"), pending = save("Finished"), deleted = save("Deleted")
        saves.markReadState(.opened, for: opened.id)
        saves.markReadState(.read, for: read.id)
        saves.setArchived(true, for: archived.id)
        saves.markFinishedReading(pending.id)
        saves.delete(deleted)
        let reader = controller { _, _, _ in XCTFail("Browsing cannot generate audio"); return 0 }
        let items = await reader.items()
        XCTAssertEqual(Set(items.map(\.id)), Set([unread.id, opened.id]))
    }

    func testListeningCompletionMarksSourceFinishedAndDoesNotRecreateDeletedSaves() async throws {
        let item = save(), deleted = save("Deleted")
        let reader = controller { _, url, _ in try Data("audio".utf8).write(to: url); return 12 }
        let episode = try await reader.enqueue(item.id)
        let deletedEpisode = try await reader.enqueue(deleted.id)
        XCTAssertEqual(saves.item(withID: item.id)?.readState, .unopened, "Queueing must not mark it read")
        var external = episode; external.showID = "external-podcast"
        reader.didFinishListening(to: external)
        XCTAssertEqual(saves.item(withID: item.id)?.readState, .unopened)
        reader.didFinishListening(to: episode)
        reader.didFinishListening(to: episode) // Replayed completions are idempotent.
        XCTAssertEqual(saves.item(withID: item.id)?.readState, .read)
        XCTAssertEqual(saves.item(withID: item.id)?.readingProgress, 1)
        XCTAssertNotNil(saves.item(withID: item.id)?.pendingArchiveAt)
        let remaining = await reader.items()
        XCTAssertFalse(remaining.contains { $0.id == item.id })
        XCTAssertTrue(FileManager.default.fileExists(atPath: episode.mediaURL.path))
        saves.delete(deleted)
        reader.didFinishListening(to: deletedEpisode)
        XCTAssertNil(saves.item(withID: deleted.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: deletedEpisode.mediaURL.path))
    }

    func testQueueUsesReadersBundledIconAndClearsItWhenReusedForPodcast() throws {
        let icon = try XCTUnwrap(LunaAppIconImage.image(for: .reader))
        let episode = PodcastEpisode(showID: ReaderPodcastSource.showID, guid: UUID().uuidString,
            title: "Article", publishedAt: Date(), mediaURL: URL(fileURLWithPath: "/tmp/article.m4a"))
        let cell = PodcastPlayerQueueCell(style: .default, reuseIdentifier: nil)
        cell.configure(episode, progress: nil, artworkURL: nil)
        XCTAssertEqual(cell.artwork.image?.pngData(), icon.pngData())
        XCTAssertEqual(cell.artwork.accessibilityIdentifier, ReaderPodcastSource.showID)
        var podcast = episode; podcast.showID = "podcast"
        cell.configure(podcast, progress: nil, artworkURL: nil)
        XCTAssertNil(cell.artwork.accessibilityIdentifier)
        XCTAssertEqual(cell.artwork.image?.pngData(), UIImage(systemName: "dot.radiowaves.left.and.right")?.pngData())
    }

    func testExplicitGeminiUpgradeUsesRequestedVoiceAndReusesAudioWithoutDuplicatingQueue() async throws {
        let item = save(author: "Jane Smith")
        var deviceRenders = 0, geminiRenders = 0
        let reader = ReaderPodcastController(saves: saves, library: library,
            directory: root.appendingPathComponent("podcasts/ReaderAudio"),
            render: { _, url, _ in deviceRenders += 1; try Data("device".utf8).write(to: url); return 10 },
            renderGemini: { id, script, author, url, progress in
                XCTAssertEqual(id, item.id); XCTAssertFalse(script.spokenBlocks.isEmpty)
                XCTAssertEqual(author, "Jane Smith")
                geminiRenders += 1; try Data("gemini".utf8).write(to: url); progress(1); return 12
            }, preferredVoice: { .device }, geminiAvailable: { true })
        let device = try await reader.enqueue(item.id)
        var listened = PodcastEpisodeState(); listened.position = 5
        try library.edit { $0.progress[device.id] = listened }
        let gemini = try await reader.enqueue(item.id, voice: .gemini)
        let repeated = try await reader.enqueue(item.id, voice: .gemini)
        XCTAssertEqual(device.id, gemini.id); XCTAssertEqual(gemini.id, repeated.id)
        XCTAssertTrue(gemini.mediaURL.lastPathComponent.hasSuffix(".gemini.m4a"))
        XCTAssertEqual(deviceRenders, 1); XCTAssertEqual(geminiRenders, 1)
        XCTAssertEqual(library.state.queue, [gemini.id]); XCTAssertNil(library.state.progress[gemini.id])
        XCTAssertEqual(saves.item(withID: item.id)?.readState, .unopened)
        try reader.removeReadout(gemini)
        XCTAssertFalse(FileManager.default.fileExists(atPath: device.mediaURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: gemini.mediaURL.path))
    }
    func testDefaultAddFollowsReadersGeminiPreferenceAndFailureDoesNotUseDeviceSpeech() async throws {
        let item = save()
        var fail = true, calls = 0
        let reader = ReaderPodcastController(saves: saves, library: library,
            directory: root.appendingPathComponent("podcasts/ReaderAudio"),
            render: { _, _, _ in XCTFail("Gemini failure must not silently switch voices"); return 0 },
            renderGemini: { _, _, _, url, _ in
                calls += 1
                if fail { throw PodcastError("Quota reached") }
                try Data("gemini".utf8).write(to: url); return 12
            })
        AudioSettings.usesGeminiVoice = true
        do { _ = try await reader.enqueue(item.id); XCTFail("Expected quota failure") } catch {}
        XCTAssertTrue(library.state.queue.isEmpty); XCTAssertTrue(library.state.episodes.isEmpty)
        XCTAssertTrue(reader.progress.isEmpty)
        fail = false
        let episode = try await reader.enqueue(item.id)
        XCTAssertTrue(episode.mediaURL.lastPathComponent.hasSuffix(".gemini.m4a"))
        XCTAssertEqual(calls, 2)
    }
    func testCurrentReadoutCannotBeReplacedByAnotherVoice() async throws {
        let item = save()
        let reader = ReaderPodcastController(saves: saves, library: library,
            directory: root.appendingPathComponent("podcasts/ReaderAudio"),
            render: { _, url, _ in try Data("device".utf8).write(to: url); return 10 },
            renderGemini: { _, _, _, _, _ in XCTFail("Must not generate before current-episode check"); return 0 },
            preferredVoice: { .device })
        let episode = try await reader.enqueue(item.id)
        try library.edit { $0.currentEpisodeID = episode.id }
        do { _ = try await reader.enqueue(item.id, voice: .gemini); XCTFail("Expected current readout error") } catch {}
        XCTAssertEqual(library.state.episodes[episode.id]?.mediaURL, episode.mediaURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: episode.mediaURL.path))
    }
    func testGeminiActionsAreAvailableOnlyWhenReadersKeyIsConfigured() {
        for available in [false, true] {
            let reader = ReaderPodcastController(saves: saves, library: library,
                directory: root.appendingPathComponent("podcasts/ReaderAudio"), geminiAvailable: { available })
            let screen = ReaderPodcastsViewController(reader: reader, library: library)
            let actions = screen.queueMenu(UUID()).children.compactMap { $0 as? UIAction }
            XCTAssertEqual(actions.count, available ? 4 : 2)
            XCTAssertEqual(actions.contains(where: { $0.title == L10n.string("Music_reader_addGemini") }), available)
            XCTAssertEqual(actions.contains(where: { $0.title == L10n.string("Music_reader_nextGemini") }), available)
        }
    }
    func testSandboxRebasePreservesGeminiFilename() async throws {
        let item = save()
        let reader = ReaderPodcastController(saves: saves, library: library,
            directory: root.appendingPathComponent("podcasts/ReaderAudio"),
            renderGemini: { _, _, _, url, _ in try Data("gemini".utf8).write(to: url); return 12 })
        let episode = try await reader.enqueue(item.id, voice: .gemini)
        let oldRoot = root.appendingPathComponent("podcasts")
        let newRoot = root.appendingPathComponent("moved")
        try FileManager.default.copyItem(at: oldRoot, to: newRoot)
        let restored = PodcastLibraryController(url: newRoot.appendingPathComponent("library.json"))
        let rebased = try XCTUnwrap(restored.state.episodes[episode.id])
        XCTAssertEqual(rebased.mediaURL.lastPathComponent, episode.mediaURL.lastPathComponent)
        XCTAssertEqual(rebased.mediaURL.deletingLastPathComponent(), newRoot.appendingPathComponent("ReaderAudio", isDirectory: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: rebased.mediaURL.path))
    }

    func testBrowseRenderQueueReuseAndRestoreWithoutChangingReaderProgress() async throws {
        let item = save()
        _ = saves.insertImported([SavesStore.ImportedLink(urlString: "https://example.com/pending", isArchived: false)])
        var renders = 0
        let reader = controller { script, url, progress in
            renders += 1; XCTAssertFalse(script.spokenBlocks.isEmpty)
            try Data("local audio".utf8).write(to: url); progress(1); return 12
        }
        let items = await reader.items()
        XCTAssertEqual(items.map(\.id), [item.id])
        let episode = try await reader.enqueue(item.id)
        let repeated = try await reader.enqueue(item.id)
        XCTAssertEqual(episode.id, repeated.id); XCTAssertEqual(renders, 1)
        XCTAssertEqual(library.state.queue, [episode.id]); XCTAssertEqual(library.state.currentEpisodeID, nil)
        XCTAssertEqual(saves.item(withID: item.id)?.readState, .unopened)
        XCTAssertEqual(episode.duration, 12); XCTAssertTrue(episode.mediaURL.isFileURL)
        let restored = PodcastLibraryController(url: try library.requireStore().url)
        XCTAssertEqual(restored.state.queue, [episode.id]); XCTAssertEqual(restored.state.episodes[episode.id], episode)
        XCTAssertTrue(FileManager.default.fileExists(atPath: episode.mediaURL.path))
        XCTAssertTrue(PodcastDownloadPlan(state: library.state, sizes: [:]).episodeIDs.isEmpty)
    }
    func testConcurrentAddsShareOneRenderAndPlayNextPreservesPodcastOrder() async throws {
        let item = save()
        var renders = 0
        let reader = controller { _, url, _ in
            renders += 1; try await Task.sleep(for: .milliseconds(40))
            try Data("audio".utf8).write(to: url); return 10
        }
        let show = PodcastShow(feedURL: URL(string: "https://example.com/feed")!, title: "Podcast")
        let podcast = PodcastEpisode(showID: show.id, guid: "one", title: "One", publishedAt: Date(), mediaURL: URL(string: "https://example.com/audio.mp3")!)
        try library.edit { $0.shows[show.id] = show; $0.episodes[podcast.id] = podcast; $0.queue = [podcast.id] }
        async let a = reader.enqueue(item.id, next: true)
        async let b = reader.enqueue(item.id, next: true)
        let (first, second) = try await (a, b)
        XCTAssertEqual(first.id, second.id); XCTAssertEqual(renders, 1)
        XCTAssertEqual(library.state.queue, [first.id, podcast.id]); XCTAssertTrue(reader.progress.isEmpty)
    }
    func testDifferentSavesKeepSelectionOrderAcrossSlowGeneration() async throws {
        let first = save("First"), second = save("Second")
        var count = 0
        let reader = controller { _, url, _ in
            count += 1
            if count == 1 { try await Task.sleep(for: .milliseconds(80)) }
            try Data("audio".utf8).write(to: url); return 5
        }
        let a = Task { try await reader.enqueue(first.id) }
        await Task.yield()
        let b = Task { try await reader.enqueue(second.id) }
        let firstEpisode = try await a.value, secondEpisode = try await b.value
        XCTAssertEqual(library.state.queue, [firstEpisode.id, secondEpisode.id])
    }
    func testFailedRenderDoesNotQueuePartialAudioAndCanRetry() async throws {
        let item = save()
        var fail = true
        let reader = controller { _, url, _ in
            try Data("partial".utf8).write(to: url)
            if fail { throw PodcastError("A test failure") }; return 10
        }
        do { _ = try await reader.enqueue(item.id); XCTFail("Expected failure") } catch {}
        XCTAssertTrue(library.state.queue.isEmpty); XCTAssertTrue(library.state.episodes.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("podcasts/ReaderAudio").path)
        XCTAssertTrue(files.isEmpty); XCTAssertTrue(reader.progress.isEmpty)
        fail = false
        let episode = try await reader.enqueue(item.id)
        XCTAssertEqual(library.state.queue, [episode.id])
        try FileManager.default.removeItem(at: episode.mediaURL)
        _ = try await reader.enqueue(item.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: episode.mediaURL.path))
    }
    func testMissingSaveFailsWithoutCallingRenderer() async throws {
        let reader = controller { _, _, _ in XCTFail("No render expected"); return 0 }
        do { _ = try await reader.enqueue(UUID()); XCTFail("Expected missing save error") } catch {}
        XCTAssertTrue(library.state.queue.isEmpty)
    }
    func testRealSpeechPlaysAfterPodcastInTheSameQueue() async throws {
        let item = save("Readout Playback")
        let reader = ReaderPodcastController(saves: saves, library: library, directory: root.appendingPathComponent("podcasts/ReaderAudio"))
        let readout = try await reader.enqueue(item.id)
        XCTAssertGreaterThan(readout.duration, 0.5)
        let audioTracks = try await AVURLAsset(url: readout.mediaURL).loadTracks(withMediaType: .audio)
        XCTAssertFalse(audioTracks.isEmpty)
        let show = PodcastShow(feedURL: URL(string: "https://example.com/feed")!, title: "A podcast")
        var podcast = PodcastEpisode(showID: show.id, guid: "local-fixture", title: "Podcast fixture", publishedAt: Date(), mediaURL: readout.mediaURL)
        podcast.duration = readout.duration
        try library.edit { $0.shows[show.id] = show; $0.episodes[podcast.id] = podcast }
        let downloads = PodcastDownloads(directory: root.appendingPathComponent("downloads"), library: library, sessionConfiguration: .ephemeral)
        let playback = PodcastPlaybackController(library: library, downloads: downloads, readerCompletion: { reader.didFinishListening(to: $0) })
        defer { playback.pause(); downloads.stop() }
        try await playback.play(podcast)
        try await waitFor { playback.isPlaying && playback.position > 0.1 }
        playback.seek(to: max(0, readout.duration - 0.3))
        try await waitFor { playback.currentEpisode?.id == readout.id && playback.isPlaying && playback.position > 0.1 }
        XCTAssertTrue(library.state.queue.isEmpty)
        XCTAssertTrue(library.state.progress[podcast.id]?.listened == true)
        XCTAssertNil(playback.errorMessage)
        playback.seek(to: max(0, readout.duration - 0.3))
        try await waitFor { self.saves.item(withID: item.id)?.readState == .read }
        XCTAssertEqual(saves.item(withID: item.id)?.readingProgress, 1)
    }
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out waiting for real readout playback")
        throw PodcastError("Playback timed out")
    }
    func testRemovingReadoutDeletesOnlyMusicsCopyAndAllowsRegeneration() async throws {
        let item = save()
        var renders = 0
        let reader = controller { _, url, _ in renders += 1; try Data("audio".utf8).write(to: url); return 5 }
        let episode = try await reader.enqueue(item.id)
        try reader.removeReadout(episode)
        XCTAssertFalse(FileManager.default.fileExists(atPath: episode.mediaURL.path))
        XCTAssertNil(library.state.episodes[episode.id]); XCTAssertTrue(library.state.queue.isEmpty)
        XCTAssertNotNil(saves.content(for: item))
        _ = try await reader.enqueue(item.id)
        XCTAssertEqual(renders, 2)
    }
    func testReaderNavigationSelectsPodcastsWithoutStartingPlayback() {
        let navigation = MediaLibraryNavigationController()
        navigation.loadViewIfNeeded()
        navigation.openReader(saveID: nil)
        XCTAssertEqual(navigation.surface, .podcasts)
        XCTAssertTrue(navigation.topViewController is ReaderPodcastsViewController)
        XCTAssertEqual(navigation.viewControllers.count, 2)
    }
}
