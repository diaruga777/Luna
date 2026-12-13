import Foundation
import Combine
import LunaPodcastCore

@MainActor public final class MediaPlaybackCoordinator: ObservableObject {
    public enum Surface: String { case music, podcasts }
    public static let shared: MediaPlaybackCoordinator = {
        let coordinator = MediaPlaybackCoordinator()
        coordinator.music.installApplicationPlayerRemoteSkips { [weak coordinator] in
            coordinator?.active == .music
        }
        return coordinator
    }()
    @Published public private(set) var active: Surface
    @Published public private(set) var errorMessage: String?
    private var gesture = MediaSkipGesture()
    static let skipGestureKey = "LunaMusic.queueSwitchGesture"
    private let uptime: () -> TimeInterval
    @Published public private(set) var switching = false
    private var installed = false
    private let music: MusicPlaybackController
    private let podcasts: PodcastPlaybackController
    private let defaults: UserDefaults
    init(music: MusicPlaybackController = .shared, podcasts: PodcastPlaybackController = .shared,
         defaults: UserDefaults = .standard,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.music = music; self.podcasts = podcasts; self.defaults = defaults
        self.uptime = uptime
        active = Surface(rawValue: defaults.string(forKey: "LunaMusic.activeMedia") ?? "") ?? .music
    }
    public func install() {
        guard !installed else { return }; installed = true
        music.willPlay = { [weak self] in self?.activate(.music) }
        music.remoteSkip = { [weak self] direction, time in
            if self?.active == .music { self?.skip(direction, at: time) }
        }
        music.observedSystemSkip = { [weak self] direction, time in
            guard let self, self.active == .music else { return false }
            return self.skip(direction, at: time, alreadyApplied: true)
        }
        podcasts.remoteSkip = { [weak self] direction, time in
            if self?.active == .podcasts { self?.skip(direction, at: time) }
        }
        podcasts.willPlay = { [weak self] in self?.activate(.podcasts) }
    }
    private func activate(_ surface: Surface) {
        guard active != surface else { return }
        gesture.cancel()
        if surface == .music {
            podcasts.relinquishPlaybackSession()
            if podcasts.isPlaying || podcasts.isBuffering { podcasts.pause() }
        } else {
            if music.isPlaying || music.isBuffering { music.pause() }
        }
        active = surface; defaults.set(surface.rawValue, forKey: "LunaMusic.activeMedia")
        NotificationCenter.default.post(name: .lunaMediaSurfaceChanged, object: self)
    }
    /// A paused queue leaves the choice of library to the listener.
    public var playingSurface: Surface? {
        switch active {
        case .music: return music.isPlaying || music.isBuffering ? .music : nil
        case .podcasts: return podcasts.isPlaying || podcasts.isBuffering ? .podcasts : nil
        }
    }

    public var canSwitch: Bool {
        active == .music ? podcasts.hasRestorableQueue : music.hasRestorableQueue
    }
    public func skip(_ direction: MediaSkipGesture.Direction) {
        skip(direction, at: uptime())
    }

    @discardableResult
    private func skip(_ direction: MediaSkipGesture.Direction, at time: TimeInterval,
                      alreadyApplied: Bool = false) -> Bool {
        install()
        guard !switching else { return false }
        let order = defaults.string(forKey: Self.skipGestureKey)
            .flatMap(MediaSkipGesture.Order.init(rawValue:)) ?? .backwardThenForward
        switch gesture.receive(direction, at: time, canSwitch: canSwitch, order: order) {
        case .switchQueue:
            switching = true
            let wasPlaying = alreadyApplied ? music.isPlaying : nil
            Task { await finishSwitch(wasPlayingBeforeObservedSkip: wasPlaying) }
            return true
        case .backward:
            if !alreadyApplied {
                if active == .podcasts { podcasts.skip(backward: true) } else { music.previous() }
            }
        case .forward:
            if !alreadyApplied {
                if active == .podcasts { podcasts.skip(backward: false) } else { music.next() }
            }
        }
        return false
    }

    public func switchQueue() async {
        install()
        guard !switching else { return }
        gesture.cancel()
        switching = true
        await finishSwitch()
    }

    private func finishSwitch(wasPlayingBeforeObservedSkip: Bool? = nil) async {
        errorMessage = nil
        defer { switching = false }
        if active == .podcasts { await music.restoreIfNeeded() }
        guard canSwitch else { return }
        let previous = active
        let wasPlaying = wasPlayingBeforeObservedSkip ?? (previous == .music ? music.isPlaying : podcasts.isPlaying)
        do {
            if previous == .music { try await podcasts.resume() }
            else { try await music.resume() }
        } catch {
            errorMessage = error.localizedDescription
            activate(previous)
            if wasPlaying {
                do {
                    if previous == .music { try await music.resume() }
                    else { try await podcasts.resume() }
                } catch { errorMessage = error.localizedDescription }
            }
        }
    }
    public func toggle() async throws {
        install()
        if active == .podcasts {
            if podcasts.isPlaying || podcasts.isBuffering { podcasts.pause() }
            else { try await podcasts.resume() }
        } else {
            if music.isPlaying || music.isBuffering { music.pause() }
            else { try await music.resume() }
        }
    }
    /// Cancel playback even before audio starts, leaving paused or idle queues untouched.
    public func pause() {
        if active == .podcasts {
            if podcasts.isPlaying || podcasts.isBuffering { podcasts.pause() }
        } else {
            if music.isPlaying || music.isBuffering { music.pause() }
        }
    }
    /// Relative seeking preserves paused playback and never switches queues.
    public func seek(by seconds: TimeInterval, backward: Bool) async throws {
        guard seconds.isFinite, seconds >= 0 else {
            throw MediaSeekError.invalidDuration
        }
        guard seconds > 0 else { return }
        let surface = active
        if surface == .music { await music.restoreIfNeeded() }
        guard active == surface else { throw CancellationError() }
        var finished: Bool?
        let completion: (Bool) -> Void = { finished = $0 }
        let delta = backward ? -seconds : seconds
        if active == .podcasts {
            guard podcasts.hasRestorableQueue else { throw MediaSeekError.failed }
            podcasts.seek(to: podcasts.position + delta, completion: completion)
        } else {
            guard music.hasRestorableQueue else { throw MediaSeekError.failed }
            music.seek(to: music.playbackTime + delta, completion: completion)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while finished == nil, ContinuousClock.now < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(20))
        }
        guard finished == true else { throw MediaSeekError.failed }
    }
}

private enum MediaSeekError: LocalizedError {
    case invalidDuration, failed
    var errorDescription: String? {
        switch self {
        case .invalidDuration: return "Enter a positive number of seconds."
        case .failed: return "Unable to seek. Try again."
        }
    }
}
