import AVFoundation
import UIKit
import Combine
import Foundation
import MediaPlayer
import OSLog
import LunaPodcastCore

@MainActor
public final class MusicPlaybackController: ObservableObject {
    public static let shared = MusicPlaybackController()
    @Published public private(set) var nowPlaying: MusicSong?
    @Published public private(set) var queue: [MusicSong] = []
    @Published public private(set) var currentIndex = 0
    @Published public private(set) var isPlaying = false
    @Published public private(set) var isBuffering = false
    @Published public private(set) var playbackTime: TimeInterval = 0
    @Published public private(set) var duration: TimeInterval = 0
    @Published public private(set) var sourcePlaylistName: String?
    @Published public private(set) var shuffleEnabled = false
    @Published public private(set) var repeatMode: MPMusicRepeatMode = .none
    @Published public private(set) var errorMessage: String?

    public var hasRestorableQueue: Bool { nowPlaying != nil || pendingSnapshot != nil || !queue.isEmpty }
    public var willPlay: (() -> Void)?
    public var remoteSkip: ((MediaSkipGesture.Direction, TimeInterval) -> Void)?

    var observedSystemSkip: ((MediaSkipGesture.Direction, TimeInterval) -> Bool)?
    private let playbackLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "LunaMusic", category: "QueueSwitch")
    private var systemSample: SystemMusicPlaybackSample?
    private var ignoreSystemSkipsUntil: TimeInterval = 0
    private var expectedSystemSkip: (direction: MediaSkipGesture.Direction, deadline: TimeInterval)?
    private var systemPlayer: MPMusicPlayerApplicationController?
    private let makeSystemPlayer: () -> MPMusicPlayerApplicationController
    private var player: MPMusicPlayerApplicationController {
        if let systemPlayer { return systemPlayer }
        let player = makeSystemPlayer()
        systemPlayer = player
        player.beginGeneratingPlaybackNotifications()
        for name in [Notification.Name.MPMusicPlayerControllerNowPlayingItemDidChange,
                     .MPMusicPlayerControllerPlaybackStateDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: player, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
        return player
    }
    private let defaults: UserDefaults
    private let vault: VaultMusicController
    private let recencyKey = "LunaMusic.playlistLastPlayed.v1"
    private let snapshotKey = "LunaMusic.playbackQueue.v1"
    private var pendingSnapshot: MusicQueueSnapshot?
    private var needsPreparation = false
    private var isPreparing = false
    private var sourcePlaylistID: MusicID?
    private var lastPersistence = Date.distantPast
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var pendingPlaylistID: MusicID?
    private var requestID = UUID()
    private var queueMutation: Task<Void, Never>?
    private var unshuffledIDs: [MusicID] = []
    private var playedSystemQueueTail: MusicID?

    private var shouldReshuffleOnRepeat: Bool {
        guard shuffleEnabled, repeatMode == .all, let firstID = queue.first?.persistentID else { return false }
        return queue.dropFirst().contains { $0.persistentID != firstID }
    }
    private var systemRepeatMode: MPMusicRepeatMode {
        shouldReshuffleOnRepeat ? .none : repeatMode
    }

    private let filePlayer: AVPlayer
    lazy var fileSession: MPNowPlayingSession = {
        let session = MPNowPlayingSession(players: [filePlayer])
        session.automaticallyPublishesNowPlayingInfo = true
        return session
    }()
    private lazy var sessionActivation = MediaSessionActivation(session: fileSession) { [weak self] in
        self?.filePlaybackRequested == true && self?.filePlayer.currentItem != nil
    }
    private var loader: VaultMusicResourceLoader?
    public var isStreamingFromMac: Bool { loader != nil && errorMessage == nil }
    private var usesFileQueue = false
    private var unavailableLibraryAssets: Set<MusicID> = []
    private func libraryAssetURL(for song: MusicSong) -> URL? {
        guard let item = song.mediaItem, !item.isCloudItem, !item.hasProtectedAsset,
              !unavailableLibraryAssets.contains(song.persistentID) else { return nil }
        return item.assetURL
    }
    private func usesManagedQueue(_ songs: [MusicSong]) -> Bool {
        // Keep mixed Apple library queues contiguous in MediaPlayer so protected
        // songs retain native Next/Previous, including from headphones.
        songs.contains { $0.source == .vault } || songs.allSatisfy { libraryAssetURL(for: $0) != nil }
    }
    private var fileStatus: NSKeyValueObservation?
    private var fileArtworkTask: Task<Void, Never>?
    private var didPlayCurrent = false
    private var advancing = false
    private var interruptedPlaying = false
    private var filePlaybackRequested = false
    private var fileStalled = false
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var systemBack: (id: MusicID, target: Double?, completion: (Bool) -> Void)?
    private func cancelSystemBack() {
        let pending = systemBack; systemBack = nil; pending?.completion(false)
    }
    private func completeSystemBackIfApplied() {
        guard let pending = systemBack, nowPlaying != nil else { return }
        let actualTime = player.currentPlaybackTime
        guard actualTime.isFinite, actualTime >= 0 else { return }
        let applied: Bool
        if let target = pending.target {
            applied = nowPlaying?.persistentID == pending.id && abs(actualTime - target) <= 1
        } else {
            applied = nowPlaying?.persistentID != pending.id || actualTime <= 1
        }
        if applied { systemBack = nil; pending.completion(true) }
    }

    init(defaults: UserDefaults = .standard, vault: VaultMusicController = .shared, filePlayer: AVPlayer = AVPlayer(),
         makeSystemPlayer: @escaping () -> MPMusicPlayerApplicationController = { .applicationQueuePlayer }) {
        self.defaults = defaults; self.vault = vault; self.filePlayer = filePlayer
        self.makeSystemPlayer = makeSystemPlayer
        installFilePlayback()
        if let data = defaults.data(forKey: snapshotKey) {
            pendingSnapshot = try? JSONDecoder().decode(MusicQueueSnapshot.self, from: data)
            needsPreparation = pendingSnapshot != nil
        }
        observers.append(NotificationCenter.default.addObserver(forName: .lunaMusicLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.restoreIfNeeded() }
        })
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    deinit {
        timer?.invalidate()
        fileArtworkTask?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        for (command, target) in remoteTargets { command.removeTarget(target) }
    }

    /// Resolves saved IDs for the paused UI only. The system queue is untouched until Resume.
    public func restoreIfNeeded() async {
        guard needsPreparation, let snapshot = pendingSnapshot else { return }
        let library = MusicLibraryController.shared
        if !library.hasLoaded || library.isLoading { await library.reload(refreshVault: false) }
        guard needsPreparation, pendingSnapshot != nil, !library.isLoading else { return }
        let byID = Dictionary(library.songs.map { ($0.persistentID, $0) }, uniquingKeysWith: { first, _ in first })
        guard let restored = snapshot.resolving(availableIDs: Set(byID.keys)) else {
            pendingSnapshot = nil
            needsPreparation = false
            defaults.removeObject(forKey: snapshotKey)
            return
        }
        queue = restored.songIDs.compactMap { byID[$0] }
        usesFileQueue = usesManagedQueue(queue)
        currentIndex = restored.currentIndex
        nowPlaying = queue[currentIndex]
        duration = nowPlaying?.playbackDuration ?? 0
        playbackTime = min(restored.playbackTime, duration)
        unshuffledIDs = restored.originalSongIDs
        shuffleEnabled = restored.shuffleEnabled
        repeatMode = MPMusicRepeatMode(rawValue: restored.repeatMode) ?? .none
        sourcePlaylistName = restored.sourcePlaylistName
        sourcePlaylistID = restored.sourcePlaylistID
        isPlaying = false
        pendingSnapshot = nil
        changed()
    }

    /// Called by an explicit Play/Resume action, including Shortcuts and playback controls.
    public func resume() async throws {
        await restoreIfNeeded()
        guard hasRestorableQueue else { throw MusicPlaybackError.emptyQueue }
        willPlay?()
        if usesFileQueue {
            if advancing { return }
            filePlaybackRequested = true
            guard !queue.isEmpty else { throw MusicPlaybackError.emptyQueue }
            let waitingForFile = filePlayer.currentItem == nil && nowPlaying.map {
                $0.source == .vault || libraryAssetURL(for: $0) != nil
            } == true
            if needsPreparation || waitingForFile || filePlayer.currentItem?.status == .failed {
                let time = playbackTime
                try await selectFileQueueItem(at: currentIndex, time: time)
            } else if filePlayer.currentItem != nil {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                try AVAudioSession.sharedInstance().setActive(true)
                filePlayer.play()
                sessionActivation.request()
            } else { player.play() }
            return
        }
        guard !isPreparing else { return }
        guard needsPreparation else {
            guard nowPlaying != nil else { throw MusicPlaybackError.emptyQueue }
            player.play()
            refresh()
            return
        }
        try await prepareSystemQueue(recordPlaylistPlay: true)
    }

    private func prepareSystemQueue(recordPlaylistPlay: Bool) async throws {
        isPreparing = true
        let generation = UUID()
        requestID = generation
        defer {
            if requestID == generation && isPreparing {
                isPreparing = false
                isBuffering = false
            }
        }
        await queueMutation?.value
        guard requestID == generation else { throw CancellationError() }
        guard queue.indices.contains(currentIndex), let current = nowPlaying else { throw MusicPlaybackError.emptyQueue }
        let descriptor = MPMusicPlayerMediaItemQueueDescriptor(itemCollection: MPMediaItemCollection(items: queue.compactMap(\.mediaItem)))
        descriptor.startItem = current.mediaItem
        if let media = current.mediaItem { descriptor.setStartTime(playbackTime, for: media) }
        player.shuffleMode = .off
        player.repeatMode = systemRepeatMode
        resetSystemSkipObservation()
        player.setQueue(with: descriptor)
        let error: Error? = await withCheckedContinuation { continuation in
            player.prepareToPlay { continuation.resume(returning: $0) }
        }
        guard requestID == generation else { throw CancellationError() }
        if let error { throw error }
        needsPreparation = false
        isPreparing = false
        isBuffering = false
        if recordPlaylistPlay { pendingPlaylistID = sourcePlaylistID }
        errorMessage = nil
        player.repeatMode = systemRepeatMode
        player.play()
        refresh()
        changed()
    }

    public func playSong(_ item: MusicSong, in preferredPlaylist: MusicPlaylist? = nil, downloadedOnly: Bool = false) async throws {
        if !MusicLibraryController.shared.hasLoaded || MusicLibraryController.shared.isLoading {
            await MusicLibraryController.shared.reload(refreshVault: false)
        }
        let playlists = MusicLibraryController.shared.playlists
        let recency = defaults.dictionary(forKey: recencyKey) as? [String: Double] ?? [:]
        let candidates = playlists.map {
            MusicQueuePlanner.Playlist(id: $0.persistentID, songIDs: $0.items.filter { !downloadedOnly || !$0.isCloudItem }.map(\.persistentID),
                                       lastPlayed: (recency[$0.persistentID.rawValue] ?? recency[$0.persistentID.rawValue.replacingOccurrences(of: "apple:", with: "")]).map(Date.init(timeIntervalSince1970:)),
                                       isAutomatic: !$0.playlistAttributes.intersection([.smart, .genius]).isEmpty)
        }
        let preferred = preferredPlaylist.flatMap { playlist in
            candidates.first { $0.id == playlist.persistentID && $0.songIDs.contains(item.persistentID) }
        }
        let selected = preferred ?? MusicQueuePlanner.playlist(containing: item.persistentID, in: candidates)
        let playlist = preferredPlaylist?.persistentID == selected?.id ? preferredPlaylist : playlists.first { $0.persistentID == selected?.id }
        var generator = SystemRandomNumberGenerator()
        let ids = MusicQueuePlanner.songIDs(startingWith: item.persistentID, playlist: selected, using: &generator)
        var byID: [MusicID: MusicSong] = [item.persistentID: item]
        for song in playlist?.items ?? [] { byID[song.persistentID] = song }
        let ordered = ids.compactMap { byID[$0] }
        try await start(ordered, playlist: playlist, shuffled: selected != nil,
                        originalIDs: [item.persistentID] + (selected?.songIDs ?? []).filter { $0 != item.persistentID })
    }

    public func play(_ items: [MusicSong], playlist: MusicPlaylist? = nil, shuffle: Bool = false) async throws {
        let unique = deduplicated(items)
        try await start(shuffle ? unique.shuffled() : unique, playlist: playlist,
                        shuffled: shuffle, originalIDs: unique.map(\.persistentID))
    }

    private func start(_ items: [MusicSong], playlist: MusicPlaylist?, shuffled: Bool, originalIDs: [MusicID]) async throws {
        guard !items.isEmpty else { throw MusicPlaybackError.emptyQueue }
        willPlay?()
        playedSystemQueueTail = nil
        isPreparing = true
        if usesManagedQueue(items) {
            let generation = UUID(); requestID = generation
            if let queueMutation { await queueMutation.value }
            guard requestID == generation else { throw CancellationError() }
            systemPlayer?.stop(); filePlayer.pause(); loader?.cancel()
            isPreparing = false
            usesFileQueue = true; pendingSnapshot = nil; needsPreparation = false
            queue = items; unshuffledIDs = originalIDs; currentIndex = 0
            sourcePlaylistName = playlist?.name; sourcePlaylistID = playlist?.persistentID
            shuffleEnabled = shuffled; pendingPlaylistID = playlist?.persistentID
            do { try await selectFileQueueItem(at: 0) }
            catch { report(error); throw error }
            return
        }
        fileArtworkTask?.cancel(); fileArtworkTask = nil
        filePlayer.pause(); filePlayer.replaceCurrentItem(with: nil); loader?.cancel(); loader = nil
        usesFileQueue = false; filePlaybackRequested = false; isBuffering = false
        let id = UUID()
        requestID = id
        if let queueMutation { await queueMutation.value }
        guard requestID == id else { throw CancellationError() }
        pendingPlaylistID = nil
        pendingSnapshot = nil
        needsPreparation = false
        errorMessage = nil
        player.shuffleMode = .off
        resetSystemSkipObservation()
        player.setQueue(with: MPMediaItemCollection(items: items.compactMap(\.mediaItem)))
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                player.prepareToPlay { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                }
            }
            guard requestID == id else { throw CancellationError() }
            isPreparing = false
            queue = items
            unshuffledIDs = originalIDs
            sourcePlaylistName = playlist?.name
            sourcePlaylistID = playlist?.persistentID
            shuffleEnabled = shuffled
            pendingPlaylistID = playlist?.persistentID
            player.repeatMode = systemRepeatMode
            player.play()
            refresh()
        } catch {
            if requestID == id {
                isPreparing = false
                errorMessage = error.localizedDescription
                pendingPlaylistID = nil
                queue = []
                sourcePlaylistName = nil
                refresh()
            }
            throw error
        }
    }

    public func pause() {
        let preparing = isPreparing || advancing
        requestID = UUID(); isPreparing = false; advancing = false
        playedSystemQueueTail = nil
        resetSystemSkipObservation()
        sessionActivation.cancel()
        filePlaybackRequested = false; isBuffering = false
        filePlayer.pause()
        if systemPlayer?.playbackState == .playing { systemPlayer?.pause() }
        isPlaying = false
        if preparing { needsPreparation = true }
        changed()
    }

    public func togglePlayPause() {
        if !isPlaying && !isBuffering { willPlay?() }
        if usesFileQueue {
            if isPlaying || filePlaybackRequested {
                filePlaybackRequested = false; isBuffering = false; filePlayer.pause()
                if systemPlayer?.playbackState == .playing { systemPlayer?.pause() }
                isPlaying = false; changed()
            } else { Task { do { try await resume() } catch { report(error) } } }
            return
        }
        if isBuffering { pause() }
        else if needsPreparation {
            Task { do { try await resume() } catch { errorMessage = error.localizedDescription; changed() } }
        } else {
            if player.playbackState == .playing { player.pause() }
            else if nowPlaying != nil { player.play() }
            refresh()
        }
    }

    public func next() {
        cancelSystemBack()
        guard hasRestorableQueue else { return }
        if usesFileQueue { if needsPreparation { moveRestoredSelection(by: 1) } else { advanceFileQueue(by: 1) }; return }
        if needsPreparation { moveRestoredSelection(by: 1); return }
        if shouldReshuffleOnRepeat, player.indexOfNowPlayingItem == queue.count - 1 {
            restartShuffledSystemQueue(autoplay: player.playbackState == .playing)
            return
        }
        expectSystemSkip(.forward)
        player.skipToNextItem(); refresh()
    }
    public func previous(completion: ((Bool) -> Void)? = nil) {
        cancelSystemBack()
        if usesFileQueue {
            if playbackTime > 3 { seek(to: 0, completion: completion) }
            else if needsPreparation { moveRestoredSelection(by: -1); completion?(true) }
            else { advanceFileQueue(by: -1, completion: completion) }
            return
        }
        if needsPreparation {
            if playbackTime > 3 { seek(to: 0, completion: completion) }
            else { moveRestoredSelection(by: -1); completion?(true) }
            return
        }
        guard let id = nowPlaying?.persistentID else { completion?(false); return }
        let restart = player.currentPlaybackTime > 3
        if let completion { systemBack = (id, restart ? 0 : nil, completion) }
        expectSystemSkip(.backward)
        if restart { player.skipToBeginning() }
        else { player.skipToPreviousItem() }
        refresh()
    }
    public func seek(to time: TimeInterval, completion: ((Bool) -> Void)? = nil) {
        cancelSystemBack()
        guard time.isFinite else { completion?(false); return }
        if usesFileQueue, !needsPreparation {
            let value = min(max(0, time), duration)
            if filePlayer.currentItem != nil {
                filePlayer.seek(to: CMTime(seconds: value, preferredTimescale: 600)) { finished in
                    Task { @MainActor in completion?(finished) }
                }
            } else if nowPlaying?.source == .apple, let player = systemPlayer, !advancing {
                if let completion, let id = nowPlaying?.persistentID { systemBack = (id, value, completion) }
                else if let completion { completion(false) }
                player.currentPlaybackTime = value
                completeSystemBackIfApplied()
            } else {
                completion?(false)
                return
            }
            playbackTime = value; changed(); return
        }
        if needsPreparation { playbackTime = min(max(0, time), duration) }
        else {
            resetSystemSkipObservation()
            player.currentPlaybackTime = min(max(0, time), duration)
            refresh()
        }
        changed(); completion?(true)
    }
    public func cycleRepeat() {
        switch repeatMode {
        case .none, .default: setRepeat(.all)
        case .all: setRepeat(.one)
        case .one: setRepeat(.none)
        @unknown default: setRepeat(.none)
        }
    }

    public func setRepeat(_ mode: MPMusicRepeatMode) {
        repeatMode = mode
        if !needsPreparation && !usesFileQueue { systemPlayer?.repeatMode = systemRepeatMode }
        changed()
    }

    public func setShuffle(_ enabled: Bool) {
        guard shuffleEnabled != enabled else { return }
        shuffleEnabled = enabled
        if !needsPreparation && !usesFileQueue { systemPlayer?.repeatMode = systemRepeatMode }
        let order = unshuffledIDs
        mutateUpcoming { items in
            if enabled { items.shuffle() }
            else {
                let indices = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
                items.sort { (indices[$0.persistentID] ?? Int.max) < (indices[$1.persistentID] ?? Int.max) }
            }
        }
    }

    public func playNext(_ item: MusicSong) {
        guard nowPlaying != nil else { startFromIdle(item); return }
        adoptFileQueueIfNeeded(item)
        mutateUpcoming { items in
            items.removeAll { $0.persistentID == item.persistentID }
            items.insert(item, at: 0)
        }
    }
    public func playLater(_ item: MusicSong) {
        guard nowPlaying != nil else { startFromIdle(item); return }
        adoptFileQueueIfNeeded(item)
        mutateUpcoming { items in
            items.removeAll { $0.persistentID == item.persistentID }
            items.append(item)
        }
    }
    /// Indices are absolute positions in `queue`; played/current items cannot be edited.
    public func removeUpcoming(at index: Int) {
        guard queue.indices.contains(index), index > currentIndex else { return }
        let id = queue[index].persistentID
        mutateUpcoming { $0.removeAll { $0.persistentID == id } }
    }
    public func moveUpcoming(from source: Int, to destination: Int) {
        guard queue.indices.contains(source), source > currentIndex, destination > currentIndex else { return }
        let id = queue[source].persistentID
        let offset = destination - currentIndex - 1
        mutateUpcoming { items in
            guard let index = items.firstIndex(where: { $0.persistentID == id }) else { return }
            let item = items.remove(at: index)
            items.insert(item, at: min(max(0, offset), items.count))
        }
    }

    private func startFromIdle(_ item: MusicSong) {
        Task { do { try await playSong(item) } catch { errorMessage = error.localizedDescription; changed() } }
    }

    private func mutateUpcoming(_ transform: @escaping (inout [MusicSong]) -> Void) {
        let prior = queueMutation
        let generation = requestID
        queueMutation = Task { @MainActor [weak self] in
            await prior?.value
            guard let self, self.requestID == generation else { return }
            self.refresh()
            guard self.requestID == generation else { return }
            let index = self.currentIndex
            guard self.queue.indices.contains(index), let current = self.nowPlaying else { return }
            let expectedID = current.persistentID
            var upcoming = Array(self.queue.dropFirst(index + 1))
            transform(&upcoming)
            upcoming = self.deduplicated(upcoming).filter { $0.persistentID != expectedID }
            if self.needsPreparation || self.usesFileQueue {
                self.queue = Array(self.queue.prefix(index + 1)) + upcoming
                self.changed()
                return
            }
            self.resetSystemSkipObservation()
            let replacement = upcoming
            let result: (MPMusicPlayerControllerQueue, Error?) = await withCheckedContinuation { continuation in
                self.player.perform(queueTransaction: { mutable in
                    // A track may advance during the transaction: leave that newer queue intact.
                    guard self.player.nowPlayingItem.map { MusicID("apple:\($0.persistentID)") } == expectedID,
                          let actualIndex = mutable.items.firstIndex(where: { MusicID("apple:\($0.persistentID)") == expectedID }) else { return }
                    for item in mutable.items.dropFirst(actualIndex + 1) { mutable.remove(item) }
                    if !replacement.isEmpty {
                        let descriptor = MPMusicPlayerMediaItemQueueDescriptor(itemCollection: MPMediaItemCollection(items: replacement.compactMap(\.mediaItem)))
                        mutable.insert(descriptor, after: current.mediaItem)
                    }
                }, completionHandler: { queue, error in continuation.resume(returning: (queue, error)) })
            }
            guard self.requestID == generation else { return }
            if let error = result.1 { self.errorMessage = error.localizedDescription }
            else {
                self.queue = result.0.items.map(MusicSong.init)
                self.player.repeatMode = self.systemRepeatMode
            }
            self.refresh()
            self.changed()
        }
    }

    private func refresh() {
        guard !needsPreparation && !isPreparing else { return }
        if usesFileQueue { refreshFileQueue(); return }
        // A podcast-only background launch must not create an empty Apple Music
        // playback client alongside the app-owned podcast session.
        guard let player = systemPlayer else { return }
        let state = player.playbackState
        let item = player.nowPlayingItem.map(MusicSong.init)
        let index = player.indexOfNowPlayingItem
        // MediaPlayer can clear the current item at the end or reset to a paused
        // first item on a system Next command.
        let reachedEnd = state == .stopped || (state == .paused && index == 0 && item?.persistentID == queue.first?.persistentID)
        if reachedEnd, shouldReshuffleOnRepeat,
           let tail = playedSystemQueueTail, tail == queue.last?.persistentID {
            restartShuffledSystemQueue(autoplay: true)
            return
        }
        if state == .playing {
            if let item, index != NSNotFound {
                playedSystemQueueTail = index == queue.count - 1 ? item.persistentID : nil
            }
        } else {
            playedSystemQueueTail = nil
        }
        let time = player.currentPlaybackTime
        if observeSystemPlayback(state: state, item: item, index: index, position: time) { return }
        let oldID = nowPlaying?.persistentID
        let oldPlaying = isPlaying
        let oldIndex = currentIndex
        nowPlaying = item
        currentIndex = index == NSNotFound ? 0 : index
        isPlaying = state == .playing
        playbackTime = time.isFinite ? max(0, time) : 0
        duration = nowPlaying?.playbackDuration ?? 0
        completeSystemBackIfApplied()
        if isPlaying, let id = pendingPlaylistID {
            var recency = defaults.dictionary(forKey: recencyKey) as? [String: Double] ?? [:]
            recency[id.rawValue] = Date().timeIntervalSince1970
            defaults.set(recency, forKey: recencyKey)
            pendingPlaylistID = nil
        }
        if oldID != nowPlaying?.persistentID || oldPlaying != isPlaying || oldIndex != currentIndex { changed() }
        else if isPlaying && Date().timeIntervalSince(lastPersistence) >= 5 { persistQueue() }
    }

    private func resetSystemSkipObservation() {
        systemSample = nil
        expectedSystemSkip = nil
        ignoreSystemSkipsUntil = ProcessInfo.processInfo.systemUptime + 0.4
    }

    private func expectSystemSkip(_ direction: MediaSkipGesture.Direction) {
        // The coordinator already received this command. Ignore its observed
        // effect while keeping the opposite direction available for the gesture.
        expectedSystemSkip = (direction, ProcessInfo.processInfo.systemUptime + 0.6)
    }

    private func observeSystemPlayback(state: MPMusicPlaybackState, item: MusicSong?,
                                       index: Int, position: TimeInterval) -> Bool {
        guard let observedSystemSkip, state == .playing, position.isFinite, position >= 0,
              queue.indices.contains(index), let item, queue[index].persistentID == item.persistentID else {
            systemSample = nil
            return false
        }
        let time = ProcessInfo.processInfo.systemUptime
        let sample = SystemMusicPlaybackSample(index: index, position: position,
                                               duration: item.playbackDuration, time: time)
        let previous = systemSample
        systemSample = sample
        guard time >= ignoreSystemSkipsUntil, let previous,
              let direction = sample.skip(from: previous) else { return false }
        if let expected = expectedSystemSkip {
            expectedSystemSkip = nil
            if time <= expected.deadline && direction == expected.direction { return false }
        }

        // The system already applied this skip. If it completed a switch,
        // save the prior selection so Resume keeps the first skip's position.
        let switched = observedSystemSkip(direction, time)
        playbackLog.info("Observed system skip: \(String(describing: direction), privacy: .public), switch: \(switched, privacy: .public)")
        guard switched else { return false }
        pause()
        needsPreparation = true
        currentIndex = previous.index
        nowPlaying = queue[previous.index]
        duration = previous.duration
        playbackTime = previous.position
        changed()
        return true
    }

    private func restartShuffledSystemQueue(autoplay: Bool) {
        let generation = UUID()
        requestID = generation
        playedSystemQueueTail = nil
        needsPreparation = true
        var generator = SystemRandomNumberGenerator()
        queue = MusicQueuePlanner.reshuffledForRepeat(queue, identifiedBy: \.persistentID, using: &generator)
        isBuffering = autoplay
        isPlaying = false
        currentIndex = 0
        nowPlaying = queue.first
        duration = nowPlaying?.playbackDuration ?? 0
        playbackTime = 0
        changed()
        guard autoplay else { return }
        Task {
            guard requestID == generation, !isPreparing else { return }
            do { try await prepareSystemQueue(recordPlaylistPlay: false) }
            catch { report(error) }
        }
    }

    private func moveRestoredSelection(by offset: Int) {
        guard !queue.isEmpty else { return }
        currentIndex = min(max(0, currentIndex + offset), queue.count - 1)
        nowPlaying = queue[currentIndex]
        duration = nowPlaying?.playbackDuration ?? 0
        playbackTime = 0
        changed()
    }

    private func persistQueue() {
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else { return }
        let snapshot = MusicQueueSnapshot(songIDs: queue.map(\.persistentID), currentIndex: currentIndex,
                                          playbackTime: playbackTime, originalSongIDs: unshuffledIDs,
                                          shuffleEnabled: shuffleEnabled, repeatMode: repeatMode.rawValue,
                                          sourcePlaylistName: sourcePlaylistName, sourcePlaylistID: sourcePlaylistID)
        if let data = try? JSONEncoder().encode(snapshot) { defaults.set(data, forKey: snapshotKey) }
        lastPersistence = Date()
    }

    private func adoptFileQueueIfNeeded(_ song: MusicSong) {
        guard song.source == .vault, !usesFileQueue else { return }
        usesFileQueue = true; didPlayCurrent = isPlaying
        // Retain only the active Apple track in its queue; the shared queue owns continuation.
        if let current = nowPlaying?.mediaItem {
            player.perform(queueTransaction: { mutable in
                for item in mutable.items where item.persistentID != current.persistentID { mutable.remove(item) }
            }, completionHandler: { _, _ in })
        }
    }
    func installApplicationPlayerRemoteSkips(isActive: @escaping @MainActor () -> Bool) {
        let remote = MPRemoteCommandCenter.shared()
        for (command, direction) in [(remote.previousTrackCommand, MediaSkipGesture.Direction.backward),
                                     (remote.nextTrackCommand, .forward)] {
            command.isEnabled = true
            let target = command.addTarget { [weak self] _ in
                let time = ProcessInfo.processInfo.systemUptime
                return MediaRemoteCommandDelivery.perform {
                    guard isActive(), let self, self.nowPlaying?.source == .apple,
                          !self.needsPreparation, self.filePlayer.currentItem == nil, self.systemPlayer != nil else { return .noActionableNowPlayingItem }
                    // MediaPlayer may handle application-player commands internally.
                    // Route commands delivered here through the same path as Vault.
                    Task { @MainActor in
                        guard isActive(), self.nowPlaying?.source == .apple, self.filePlayer.currentItem == nil else { return }
                        self.receiveRemoteSkip(direction, at: time)
                    }
                    return .success
                }
            }
            remoteTargets.append((command, target))
        }
    }

    func receiveRemoteSkip(_ direction: MediaSkipGesture.Direction,
                           at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if let remoteSkip { remoteSkip(direction, time) }
        else if direction == .forward { next() } else { previous() }
    }
    private func installFilePlayback() {
        // Apple's buffering-rate predictor cannot predict a custom resource loader.
        filePlayer.automaticallyWaitsToMinimizeStalling = false
        observers.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, self.usesFileQueue, self.filePlaybackRequested,
                      note.object as? AVPlayerItem === self.filePlayer.currentItem else { return }
                self.advanceFileQueue(by: 1, ended: true)
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, self.usesFileQueue, self.filePlayer.currentItem != nil,
                      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
                if raw == AVAudioSession.InterruptionType.began.rawValue {
                    self.interruptedPlaying = self.filePlaybackRequested; self.filePlaybackRequested = false; self.filePlayer.pause()
                } else if self.interruptedPlaying,
                          let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                          AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                    self.filePlaybackRequested = true; self.filePlayer.play()
                }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, self.usesFileQueue,
                      (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                self.filePlaybackRequested = false; self.filePlayer.pause(); self.refresh()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, note.object as? AVPlayerItem === self.filePlayer.currentItem else { return }
                self.fileStalled = true
            }
        })
        let remote = fileSession.remoteCommandCenter
        func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (MPRemoteCommandEvent) -> Void) {
            command.isEnabled = true
            let target = command.addTarget { [weak self] event in
                guard Thread.isMainThread else {
                    Task { @MainActor in if self?.filePlayer.currentItem != nil { action(event) } }
                    return .success
                }
                return MainActor.assumeIsolated {
                    guard self?.filePlayer.currentItem != nil else { return .commandFailed }
                    action(event); return .success
                }
            }
            remoteTargets.append((command, target))
        }
        add(remote.playCommand) { [weak self] _ in Task { do { try await self?.resume() } catch { self?.report(error) } } }
        add(remote.pauseCommand) { [weak self] _ in self?.filePlaybackRequested = false; self?.filePlayer.pause(); self?.refresh() }
        add(remote.togglePlayPauseCommand) { [weak self] _ in self?.togglePlayPause() }
        add(remote.nextTrackCommand) { [weak self] _ in self?.receiveRemoteSkip(.forward) }
        add(remote.previousTrackCommand) { [weak self] _ in self?.receiveRemoteSkip(.backward) }
        add(remote.changePlaybackPositionCommand) { [weak self] event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { self?.seek(to: event.positionTime) }
        }
    }
    private func selectFileQueueItem(at index: Int, time: Double = 0) async throws {
        guard queue.indices.contains(index) else { return }
        let generation = UUID(); requestID = generation
        advancing = true
        defer { if requestID == generation { advancing = false } }
        fileArtworkTask?.cancel(); fileArtworkTask = nil
        fileStatus = nil; filePlayer.pause(); filePlayer.replaceCurrentItem(with: nil); loader?.cancel(); loader = nil
        resetSystemSkipObservation()
        systemPlayer?.stop(); needsPreparation = false; errorMessage = nil; didPlayCurrent = false
        fileStalled = false; filePlaybackRequested = true; isBuffering = true
        currentIndex = index; nowPlaying = queue[index]; playbackTime = time
        duration = queue[index].playbackDuration; isPlaying = false
        let song = queue[index]
        changed()
        let libraryURL = libraryAssetURL(for: song)
        if song.source == .vault || libraryURL != nil {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let item: AVPlayerItem
            if let url = libraryURL ?? vault.localURL(song) { item = AVPlayerItem(url: url) }
            else {
                guard let cache = vault.cache else { throw MusicFileError("Connect Luna Mac in Settings to stream this song.") }
                // Prime one MiB before playback. Range reads remain available for
                // tail metadata and seeking; no whole-file download is necessary.
                if let file = song.file, file.size > 0 {
                    _ = try await cache.range(song: song, offset: 0, length: Int(min(Int64(MusicFileProtocol.chunkSize * 2), file.size)))
                }
                guard requestID == generation else { throw CancellationError() }
                let resource = VaultMusicResourceLoader(song: song, cache: cache)
                loader = resource; item = AVPlayerItem(asset: resource.asset)
            }
            let artwork = song.artworkImage(at: CGSize(width: 512, height: 512))
            item.nowPlayingInfo = fileNowPlayingInfo(for: song, artwork: artwork)
            item.preferredForwardBufferDuration = 20
            item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
            fileStatus = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.requestID == generation, item.status == .failed else { return }
                    if libraryURL != nil {
                        // An advertised library URL can become inaccessible after
                        // a sync or download eviction. Keep the song in the queue.
                        self.unavailableLibraryAssets.insert(song.persistentID)
                        do { try await self.selectFileQueueItem(at: index, time: self.playbackTime) }
                        catch { self.report(error) }
                    } else {
                        self.report(item.error ?? MusicFileError("This song couldn’t play. Check your Mac connection and try again."))
                    }
                }
            }
            filePlayer.replaceCurrentItem(with: item)
            if loader != nil { changed() }
            if artwork == nil { loadEmbeddedArtwork(for: item, song: song) }
            guard requestID == generation else { throw CancellationError() }
            if time > 0 { await filePlayer.seek(to: CMTime(seconds: time, preferredTimescale: 600)) }
            guard requestID == generation else { throw CancellationError() }
            if filePlaybackRequested { filePlayer.play(); sessionActivation.request() }
        } else if let media = song.mediaItem {
            let descriptor = MPMusicPlayerMediaItemQueueDescriptor(itemCollection: MPMediaItemCollection(items: [media]))
            descriptor.setStartTime(time, for: media)
            player.shuffleMode = .off; player.repeatMode = .none; player.setQueue(with: descriptor)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                player.prepareToPlay { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }
            }
            guard requestID == generation else { throw CancellationError() }
            if filePlaybackRequested { player.play() }
        }
        refreshFileQueue()
    }
    private func advanceFileQueue(by offset: Int, ended: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard !queue.isEmpty else { completion?(false); return }
        let generation = requestID
        Task {
            guard requestID == generation else { completion?(false); return }
            var index = ended && repeatMode == .one ? currentIndex : currentIndex + offset
            if index >= queue.count {
                guard repeatMode == .all else { pause(); playbackTime = duration; changed(); return }
                if shouldReshuffleOnRepeat {
                    var generator = SystemRandomNumberGenerator()
                    queue = MusicQueuePlanner.reshuffledForRepeat(queue, identifiedBy: \.persistentID, using: &generator)
                }
                index = 0
            }
            do {
                try await selectFileQueueItem(at: max(0, index))
                if completion != nil, filePlayer.currentItem != nil {
                    let revision = requestID
                    while filePlayer.currentItem?.status == .unknown, requestID == revision {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    completion?(requestID == revision && filePlayer.currentItem?.status == .readyToPlay)
                } else { completion?(true) }
            } catch { report(error); completion?(false) }
        }
    }
    private func refreshFileQueue() {
        guard !advancing else { return }
        let oldPlaying = isPlaying
        let oldBuffering = isBuffering
        if filePlayer.currentItem != nil {
            if fileStalled && filePlaybackRequested, let item = filePlayer.currentItem {
                let time = filePlayer.currentTime().seconds
                let buffered = item.loadedTimeRanges.contains { range in
                    let span = range.timeRangeValue
                    return span.start.seconds <= time + 0.1 && CMTimeRangeGetEnd(span).seconds >= min(duration, time + 3)
                }
                if buffered { fileStalled = false; filePlayer.play() }
            }
            isPlaying = filePlayer.timeControlStatus == .playing
            let time = filePlayer.currentTime().seconds
            playbackTime = time.isFinite ? max(0, time) : 0
            if let length = filePlayer.currentItem?.duration.seconds, length.isFinite { duration = max(0, length) }
        } else if nowPlaying?.source == .apple, let player = systemPlayer {
            isPlaying = player.playbackState == .playing
            let time = player.currentPlaybackTime
            if time.isFinite && time > 0 { playbackTime = time }
            completeSystemBackIfApplied()
            if didPlayCurrent && player.playbackState == .stopped {
                didPlayCurrent = false; advanceFileQueue(by: 1, ended: true); return
            }
        }
        isBuffering = filePlaybackRequested && !isPlaying && errorMessage == nil
        if isPlaying {
            if filePlayer.currentItem != nil { sessionActivation.request() }
            didPlayCurrent = true
            if let id = pendingPlaylistID {
                var recency = defaults.dictionary(forKey: recencyKey) as? [String: Double] ?? [:]
                recency[id.rawValue] = Date().timeIntervalSince1970; defaults.set(recency, forKey: recencyKey)
                vault.recordPlay(playlistID: id); pendingPlaylistID = nil
            }
        }
        if oldPlaying != isPlaying || oldBuffering != isBuffering { changed() }
        else if isPlaying && Date().timeIntervalSince(lastPersistence) >= 5 { changed() }
    }
    private func loadEmbeddedArtwork(for item: AVPlayerItem, song: MusicSong) {
        fileArtworkTask = Task { [weak self, weak item] in
            guard let asset = item?.asset,
                  let metadata = try? await asset.load(.commonMetadata),
                  let tag = metadata.first(where: { $0.commonKey == .commonKeyArtwork }),
                  let data = try? await tag.load(.dataValue),
                  !Task.isCancelled, let self, let item, filePlayer.currentItem === item,
                  let image = UIImage(data: data) else { return }
            item.nowPlayingInfo = fileNowPlayingInfo(for: song, artwork: image)
        }
    }

    private func fileNowPlayingInfo(for song: MusicSong, artwork: UIImage?) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title ?? "Song",
            MPMediaItemPropertyArtist: song.artist ?? "Unknown Artist",
            MPMediaItemPropertyAlbumTitle: song.albumTitle ?? "",
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        return info
    }
    private func report(_ error: Error) {
        guard !(error is CancellationError) else { return }
        errorMessage = error.localizedDescription; filePlaybackRequested = false; isBuffering = false; isPlaying = false; changed()
    }

    private func changed() {
        persistQueue()
        NotificationCenter.default.post(name: .lunaMusicPlaybackChanged, object: self)
    }
    private func deduplicated(_ items: [MusicSong]) -> [MusicSong] {
        var seen = Set<MusicID>()
        return items.filter { seen.insert($0.persistentID).inserted }
    }
}

public enum MusicPlaybackError: LocalizedError {
    case emptyQueue
    public var errorDescription: String? { "There are no songs available to play." }
}

struct SystemMusicPlaybackSample {
    let index: Int
    let position: TimeInterval
    let duration: TimeInterval
    let time: TimeInterval

    func skip(from previous: Self) -> MediaSkipGesture.Direction? {
        let elapsed = time - previous.time
        guard elapsed >= 0, elapsed <= 0.6, position <= 0.8 else { return nil }
        if index == previous.index - 1 { return .backward }
        if index == previous.index, previous.position >= 2.5,
           previous.duration - previous.position > elapsed + 0.5 { return .backward }
        if index == previous.index + 1, previous.duration - previous.position > elapsed + 0.5 {
            return .forward
        }
        return nil
    }
}
