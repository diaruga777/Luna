import UIKit
import LunaCompanionSharing
import LunaMusicCore
import LunaMusicUI
import LunaPodcastCore

/// External navigation wins over the ordinary foreground search, including
/// URLs delivered after sceneDidBecomeActive during a warm launch.
final class MusicSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var library: MediaLibraryNavigationController?
    private var pendingRoute: MusicLaunchRoute?
    private var searchQuery = ""
    private var activationWork: DispatchWorkItem?
    private var routeObservers: [NSObjectProtocol] = []
    private var coldLaunch = true
    private var enteredBackground = false

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.tintColor = .systemPink
        let library = MediaLibraryNavigationController()
        self.library = library
        window.rootViewController = library
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "LunaMusic.browsingPodcasts") == nil {
            defaults.set(defaults.integer(forKey: "LunaMusic.browsingTab") == 1, forKey: "LunaMusic.browsingPodcasts")
        }
        self.window = window
        window.makeKeyAndVisible()
        routeObservers.append(NotificationCenter.default.addObserver(forName: .lunaPodcastOpenEpisode, object: nil, queue: .main) { [weak self] notification in
            guard let id = notification.userInfo?["id"] as? String else { return }
            Task { @MainActor in self?.openPodcastEpisode(id) }
        })
        let episodeID = MusicIntentRoute.pendingPodcastEpisodeID
        if let episodeID { openPodcastEpisode(episodeID) }
        let initialURL = options.urlContexts.map(\.url).first ?? MusicIntentRoute.pendingURL
        MusicIntentRoute.pendingURL = nil
        if let initialURL {
            if initialURL.isFileURL { openAudio([initialURL]) } else { capture(initialURL) }
        } else if episodeID == nil {
            // Start the system keyboard during the scene's launch transition.
            resumeLibrary()
        }
        for (name, route) in [(Notification.Name.lunaMusicOpenQueue, MusicLaunchRoute.queue), (.lunaMusicOpenSearch, .search)] {
            routeObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let url = notification.userInfo?["url"] as? URL
                Task { @MainActor in
                    MusicIntentRoute.pendingURL = nil
                    if let url { self?.capture(url) }
                    self?.navigate(route)
                }
            })
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        UserDefaults.standard.set(browsingPodcasts, forKey: "LunaMusic.browsingPodcasts")
        PodcastBackgroundServices.shared.background()
        MusicVaultWiring.background()
        enteredBackground = true
        activationWork?.cancel()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        defer { Task { await MusicShareImport.consume() } }
        if pendingRoute == nil, (coldLaunch || enteredBackground) {
            do {
                let inbox = try MusicAudioShareViewController.linkInbox()
                if let capture = try inbox.pending().first, let url = PodcastIdentity.webURL(capture.text) {
                    try inbox.remove(capture)
                    pendingRoute = .podcast(url)
                }
            } catch { PodcastLibraryController.shared.report(error) }
        }
        // Permission dialogs and Control Center do not constitute a new foreground.
        guard coldLaunch || enteredBackground || pendingRoute != nil else { return }
        if enteredBackground || pendingRoute != nil {
            // A warm URL can still arrive this turn and cancel default focus.
            activationWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.resumeLibrary() }
            activationWork = work
            DispatchQueue.main.async(execute: work)
        } else {
            library?.finishPendingSearchFocus()
        }
        coldLaunch = false
        enteredBackground = false
        PodcastBackgroundServices.shared.foreground()
        MusicVaultWiring.foreground()
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        let files = contexts.map(\.url).filter(\.isFileURL)
        if !files.isEmpty { openAudio(files); return }
        guard let url = contexts.map(\.url).first, let route = MusicLaunchRoute(url: url) else { return }
        capture(url)
        navigate(route)
    }

    private func openAudio(_ urls: [URL]) {
        if let file = urls.first, file.pathExtension.lowercased() == "webloc" {
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            do {
                let values = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: file))
                guard let url = PodcastIdentity.webURL(values["URL"]), let route = MusicLaunchRoute(url: url) else {
                    throw PodcastError("Choose an Apple Podcasts show or episode link.")
                }
                navigate(route)
            } catch { PodcastLibraryController.shared.report(error) }
            return
        }
        let sheet = MusicAudioShareViewController()
        sheet.sourceURLs = urls
        sheet.onComplete = { [weak sheet] in
            sheet?.dismiss(animated: true)
            Task { await MusicShareImport.consume() }
        }
        guard let root = window?.rootViewController else { return }
        var presenter = root
        while let presented = presenter.presentedViewController { presenter = presented }
        presenter.present(sheet, animated: true)
    }

    private func resumeLibrary() {
        if let id = MusicIntentRoute.pendingPodcastEpisodeID { openPodcastEpisode(id); return }
        if let route = pendingRoute {
            pendingRoute = nil
            apply(route)
        } else {
            let saved: MediaPlaybackCoordinator.Surface = UserDefaults.standard.bool(forKey: "LunaMusic.browsingPodcasts") ? .podcasts : .music
            let destination = MediaPlaybackCoordinator.shared.playingSurface ?? saved
            if destination == .podcasts {
                library?.select(.podcasts, animated: false) { [weak self] in self?.library?.podcasts.foregroundSearch() }
            } else {
                library?.foregroundSearch()
            }
        }
        Task { await MusicLibraryController.shared.reload() }
    }
    private var browsingPodcasts: Bool {
        library?.surface == .podcasts
    }

    private func openPodcastEpisode(_ id: String) {
        activationWork?.cancel()
        library?.openPodcastEpisode(id)
        MusicIntentRoute.pendingPodcastEpisodeID = nil
    }

    private func capture(_ url: URL) {
        pendingRoute = MusicLaunchRoute(url: url)
        searchQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
    }

    private func navigate(_ route: MusicLaunchRoute) {
        activationWork?.cancel()
        if window?.windowScene?.activationState == .foregroundActive {
            pendingRoute = nil
            apply(route)
        } else {
            pendingRoute = route
        }
    }

    private func apply(_ route: MusicLaunchRoute) {
        switch route {
        case .podcast(let url): library?.openPodcastLink(url)
        case .search: library?.foregroundSearch(query: searchQuery); searchQuery = ""
        case .reader(let id): library?.openReader(saveID: id)
        case .queue:
            if MediaPlaybackCoordinator.shared.active == .podcasts { library?.showPodcastQueue() }
            else { library?.showMusicQueue() }
        }
    }

    deinit {
        activationWork?.cancel()
        routeObservers.forEach(NotificationCenter.default.removeObserver)
    }
}
