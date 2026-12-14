import UIKit
import Combine
import LunaMusicCore
import LunaPodcastCore

extension Notification.Name {
    static let lunaMusicSearchQueryChanged = Notification.Name("LunaMusic.searchQueryChanged")
}

/// Playback switches libraries, but browsing never switches playback. Each surface keeps its
/// navigation stack and scroll position; the root search text is shared.
@MainActor public final class MediaLibraryNavigationController: UINavigationController {
    public let music = MusicLibraryViewController()
    public let podcasts = PodcastLibraryViewController()
    public private(set) var surface: MediaPlaybackCoordinator.Surface = .music
    private var musicStack: [UIViewController] = []
    private var podcastStack: [UIViewController] = []
    private var searchObserver: NSObjectProtocol?

    private var playbackSubscription: AnyCancellable?

    public init() {
        super.init(rootViewController: music)
        // Ignore provisional activations until a switch succeeds or rolls back.
        // Only follow changes so manual browsing and explicit routes still work.
        let playback = MediaPlaybackCoordinator.shared
        playbackSubscription = playback.$active.combineLatest(playback.$switching)
            .compactMap { surface, switching in switching ? nil : surface }
            .prepend(playback.active)
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] destination in
                guard !playback.switching, playback.active == destination else { return }
                self?.select(destination, animated: false)
            }
        searchObserver = NotificationCenter.default.addObserver(forName: .lunaMusicSearchQueryChanged, object: nil, queue: .main) { [weak self] notification in
            guard let query = notification.userInfo?["query"] as? String,
                  let source = notification.userInfo?["source"] as? String else { return }
            Task { @MainActor [weak self] in self?.synchronizeSearch(query, from: source) }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func synchronizeSearch(_ query: String, from source: String) {
        if source == "music", let url = ApplePodcastLink.pastedURL(query), topViewController === music,
           music.rootSearch.field.text == query {
            openPodcastLink(url)
        } else if source == "music" { podcasts.applySharedSearchQuery(query) }
        else { music.applySharedSearchQuery(query) }
    }

    public func select(_ destination: MediaPlaybackCoordinator.Surface, animated: Bool = true, completion: (() -> Void)? = nil) {
        guard surface != destination else { completion?(); return }
        let rootSearch = visibleRootSearch
        music.cancelPendingSearchFocus()
        podcasts.rootSearch.cancelPendingFocus()
        let search = topViewController?.navigationItem.searchController
        let keepsSearchFocus = rootSearch?.field.isFirstResponder ?? (search?.searchBar.searchTextField.isFirstResponder == true)
        let sharedQuery = rootSearch?.field.text ?? search?.searchBar.text
        let destinationStack = destination == .music ? musicStack : podcastStack
        // Keep the keyboard attached to this window while UIKit swaps the two
        // navigation items and temporarily removes the outgoing text field.
        let handoffField: UITextField?
        if keepsSearchFocus, let rootSearch, destinationStack.count <= 1 {
            let field = UITextField(frame: .zero)
            field.isAccessibilityElement = false
            field.autocapitalizationType = rootSearch.field.autocapitalizationType
            field.autocorrectionType = rootSearch.field.autocorrectionType
            field.returnKeyType = rootSearch.field.returnKeyType
            view.addSubview(field)
            field.becomeFirstResponder()
            handoffField = field
        } else {
            handoffField = nil
        }
        let completeSwitch = {
            handoffField?.removeFromSuperview()
            completion?()
        }
        let finish = { [weak self] in
            guard let self else { completeSwitch(); return }
            // Avoid a crossfade gap between the outgoing and incoming keyboard
            // owners. UIKit installs the new navigation search on the next turn.
            self.replaceStack(destination, animated: animated) { [weak self] in
                guard let self, let owner = self.topViewController else { completeSwitch(); return }
                owner.loadViewIfNeeded()
                let incomingRootSearch = self.visibleRootSearch
                let incomingDetailSearch = owner.navigationItem.searchController as? LibrarySearchController
                if let sharedQuery {
                    if owner === self.music { self.music.applySharedSearchQuery(sharedQuery) }
                    else if owner === self.podcasts { self.podcasts.applySharedSearchQuery(sharedQuery) }
                    else if let incomingDetailSearch {
                        incomingDetailSearch.searchBar.text = sharedQuery
                        incomingDetailSearch.searchResultsUpdater?.updateSearchResults(for: incomingDetailSearch)
                    }
                }
                guard keepsSearchFocus, incomingRootSearch != nil || incomingDetailSearch != nil else {
                    completeSwitch()
                    return
                }
                self.view.layoutIfNeeded()
                DispatchQueue.main.async { [weak self, weak owner] in
                    if let self, let owner, self.surface == destination,
                       self.topViewController === owner, self.presentedViewController == nil {
                        incomingRootSearch?.focusSearch()
                        incomingDetailSearch?.focusSearch()
                    }
                    completeSwitch()
                }
            }
        }
        if !keepsSearchFocus { view.endEditing(true) }
        if let search = search as? LibrarySearchController, search.isActive {
            // Wait until UIKit finishes restoring the search owner's navigation
            // item before replacing the root, including for incoming deep links.
            let query = search.searchBar.text
            search.endSearch {
                // UIKit clears the field when ending search presentation. A
                // surface switch should retain the query for the return trip.
                search.searchBar.text = query
                search.searchResultsUpdater?.updateSearchResults(for: search)
                finish()
            }
        } else {
            finish()
        }
    }

    private func replaceStack(_ destination: MediaPlaybackCoordinator.Surface, animated: Bool, completion: @escaping () -> Void) {
        guard surface != destination else { completion(); return }
        if surface == .music { musicStack = viewControllers }
        else { podcastStack = viewControllers }
        surface = destination
        UserDefaults.standard.set(destination == .podcasts, forKey: "LunaMusic.browsingPodcasts")
        let stack = destination == .music ? musicStack : podcastStack
        let root: UIViewController = destination == .music ? music : podcasts
        // Replacing the root avoids a misleading Back button between surfaces.
        let update = { self.setViewControllers(stack.isEmpty ? [root] : stack, animated: false) }
        guard animated, !UIAccessibility.isReduceMotionEnabled, view.window != nil,
              let old = topViewController as? MusicScreenViewController,
              let pill = old.libraryPill.snapshotView(afterScreenUpdates: false) else {
            update()
            completion()
            return
        }
        let oldFrame = old.mini.convert(old.mini.bounds, to: view)
        // A snapshot of the glass view alone can drop its vibrancy labels.
        // Render the composited pixels just inside the old capsule instead.
        let image = UIGraphicsImageRenderer(size: oldFrame.size).image { context in
            context.cgContext.translateBy(x: -oldFrame.minX, y: -oldFrame.minY)
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        let contents = UIImageView(image: image)
        contents.layer.cornerCurve = .continuous
        contents.layer.cornerRadius = old.mini.layer.cornerRadius
        contents.clipsToBounds = true
        pill.frame = old.libraryPill.convert(old.libraryPill.bounds, to: view)
        // Capture the library separately so the glass and both icons never
        // participate in the navigation crossfade.
        let libraryBounds = CGRect(x: 0, y: 0, width: view.bounds.width, height: max(0, oldFrame.minY))
        let library = view.resizableSnapshotView(from: libraryBounds, afterScreenUpdates: false, withCapInsets: .zero)
        update()
        view.layoutIfNeeded()
        guard let next = topViewController as? MusicScreenViewController else { completion(); return }
        next.view.layoutIfNeeded()
        let bar = next.mini
        let bubble = next.libraryPill
        let target = bar.convert(bar.bounds, to: view)
        let offset = CGAffineTransform(translationX: oldFrame.midX - target.midX, y: oldFrame.midY - target.midY)
        let direction: CGFloat = destination == .music ? -1 : 1
        bar.transform = offset
        bar.contentView.alpha = 0
        contents.frame = oldFrame
        bubble.transform = CGAffineTransform(translationX: 64 * direction, y: 0).scaledBy(x: 0.45, y: 0.45)
        bubble.alpha = 0
        if let library {
            library.frame = next.view.convert(libraryBounds, from: view)
            next.view.insertSubview(library, belowSubview: next.playerBar)
        }
        view.addSubview(contents)
        view.addSubview(pill)
        UIView.animateKeyframes(withDuration: 0.62, delay: 0) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.65) {
                library?.alpha = 0
                pill.transform = CGAffineTransform(translationX: -64 * direction, y: 0).scaledBy(x: 0.45, y: 0.45)
                pill.alpha = 0
                contents.alpha = 0
            }
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 1) {
                bar.transform = .identity
                contents.frame = target
            }
            UIView.addKeyframe(withRelativeStartTime: 0.2, relativeDuration: 0.8) {
                bar.contentView.alpha = 1
                bubble.transform = .identity
                bubble.alpha = 1
            }
        } completion: { _ in
            [library, contents, pill].forEach { $0?.removeFromSuperview() }
            completion()
        }
    }

    public func showPodcasts(animated: Bool = true) {
        select(.podcasts, animated: animated)
    }

    private var visibleRootSearch: LibraryRootSearch? {
        if topViewController === music { return music.rootSearch }
        if topViewController === podcasts { return podcasts.rootSearch }
        return nil
    }

    public func finishPendingSearchFocus() {
        visibleRootSearch?.focusIfReady()
        (topViewController?.navigationItem.searchController as? LibrarySearchController)?.focusIfReady()
    }

    public func foregroundSearch(query: String = "") {
        if surface == .music { music.foregroundSearch(query: query) }
        else { route(to: .music) { self.music.foregroundSearch(query: query) } }
    }

    public func showMusicQueue() {
        route(to: .music) {
            let player = MusicPlayerViewController(showQueue: true)
            player.playerTransition.configure(player)
            self.present(player, animated: true)
        }
    }

    public func showPodcastQueue() {
        route(to: .podcasts) {
            let player = PodcastPlayerViewController(showQueue: true).playerContainer()
            self.present(player, animated: true)
        }
    }

    public func openReader(saveID: UUID?) {
        route(to: .podcasts) {
            self.setViewControllers([self.podcasts, ReaderPodcastsViewController(saveID: saveID)], animated: false)
        }
    }

    public func openPodcastLink(_ url: URL) {
        route(to: .podcasts) {
            self.setViewControllers([self.podcasts], animated: false)
            self.podcasts.openLink(url)
        }
    }

    public func openPodcastEpisode(_ id: String) {
        route(to: .podcasts) { self.podcasts.openEpisode(id) }
    }

    private func route(to destination: MediaPlaybackCoordinator.Surface, action: @escaping () -> Void) {
        music.cancelPendingSearchFocus()
        podcasts.rootSearch.cancelPendingFocus()
        view.endEditing(true)
        let apply = {
            self.select(destination, animated: false, completion: action)
        }
        if presentedViewController != nil { dismiss(animated: false, completion: apply) }
        else { apply() }
    }

    deinit {
        if let searchObserver { NotificationCenter.default.removeObserver(searchObserver) }
    }

}

/// A single navigation row stays installed while the field gains or loses focus.
@MainActor final class LibraryRootSearch: UIView, UITextFieldDelegate {
    let field = UISearchTextField()
    private let button = UIButton(type: .system)
    private let optionsLabel: String
    private weak var owner: UIViewController?
    private var pendingFocus = false
    var onQueryChange: ((String) -> Void)?
    var menu: UIMenu? { didSet { updateButton() } }

    init(placeholder: String, identifier: String, label: String, optionsLabel: String) {
        self.optionsLabel = optionsLabel
        super.init(frame: .zero)
        field.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: UIColor.secondaryLabel])
        field.accessibilityTraits.insert(.searchField)
        field.accessibilityIdentifier = identifier
        field.accessibilityLabel = label
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .search
        field.clearButtonMode = .whileEditing
        field.delegate = self
        field.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            onQueryChange?(field.text ?? "")
        }, for: .editingChanged)
        button.addAction(UIAction { [weak self] _ in self?.closeSearch() }, for: .touchUpInside)
        updateButton()

        let row = UIStackView(arrangedSubviews: [field, button])
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            // Match the vertical position of the focused stacked search bar.
            row.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 8),
            field.heightAnchor.constraint(equalTo: button.heightAnchor),
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalTo: button.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.layoutFittingExpandedSize.width, height: 60)
    }

    func install(on owner: UIViewController) {
        self.owner = owner
        owner.navigationItem.largeTitleDisplayMode = .never
        owner.navigationItem.titleView = self
        owner.additionalSafeAreaInsets.top = 6
    }

    func focusSearch() {
        pendingFocus = true
        focusIfReady()
    }

    func focusIfReady() {
        guard pendingFocus, let owner, owner.navigationController?.topViewController === owner,
              owner.presentedViewController == nil, field.window != nil else { return }
        if field.becomeFirstResponder() { pendingFocus = false }
    }

    func cancelPendingFocus() { pendingFocus = false }

    func textFieldDidBeginEditing(_ textField: UITextField) { updateButton() }
    func textFieldDidEndEditing(_ textField: UITextField) { updateButton() }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    private func closeSearch() {
        guard field.isFirstResponder else { return }
        field.resignFirstResponder()
        guard field.text?.isEmpty == false else { return }
        field.text = ""
        onQueryChange?("")
    }

    private func updateButton() {
        let focused = field.isFirstResponder
        var configuration: UIButton.Configuration
        if #available(iOS 26, *) { configuration = .glass() }
        else { configuration = .gray() }
        configuration.baseForegroundColor = .label
        configuration.cornerStyle = .capsule
        configuration.image = UIImage(systemName: focused ? "xmark" : "ellipsis")
        button.configuration = configuration
        button.menu = focused ? nil : menu
        button.showsMenuAsPrimaryAction = !focused
        button.accessibilityLabel = focused ? "Close Search" : optionsLabel
    }
}

/// Native navigation search for detail screens.
@MainActor final class LibrarySearchController: UISearchController, UISearchControllerDelegate {
    private var pendingSearchFocus = false
    private weak var owner: UIViewController?
    private var dismissalCompletion: (() -> Void)?
    init(placeholder: String, identifier: String, label: String) {
        super.init(searchResultsController: nil)
        delegate = self
        obscuresBackgroundDuringPresentation = false
        searchBar.placeholder = placeholder
        searchBar.searchTextField.font = .preferredFont(forTextStyle: .body)
        searchBar.searchTextField.accessibilityIdentifier = identifier
        searchBar.accessibilityLabel = label
        searchBar.autocapitalizationType = .none
        searchBar.autocorrectionType = .no
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func focusSearch() {
        pendingSearchFocus = true
        focusIfReady()
    }
    func focusIfReady() {
        guard pendingSearchFocus, let owner, owner.viewIfLoaded?.window != nil,
              owner.navigationController?.topViewController === owner,
              owner.presentedViewController == nil || owner.presentedViewController === self else { return }
        UIView.performWithoutAnimation {
            let alreadyPresented = isActive && !isBeingPresented
            if !isActive { isActive = true }
            searchBar.becomeFirstResponder()
            if alreadyPresented && searchBar.searchTextField.isFirstResponder { pendingSearchFocus = false }
        }
    }
    func didPresentSearchController(_ searchController: UISearchController) {
        // UIKit can replace the field's responder during navigation-search presentation.
        guard pendingSearchFocus else { return }
        UIView.performWithoutAnimation { searchBar.becomeFirstResponder() }
        pendingSearchFocus = false
    }
    func willDismissSearchController(_ searchController: UISearchController) {
        pendingSearchFocus = false
    }
    func didDismissSearchController(_ searchController: UISearchController) {
        let completion = dismissalCompletion
        dismissalCompletion = nil
        completion?()
    }
    func endSearch(completion: @escaping () -> Void) {
        guard isActive else { completion(); return }
        dismissalCompletion = completion
        isActive = false
    }
    func install(on owner: UIViewController) {
        self.owner = owner
        owner.navigationItem.searchController = self
        owner.navigationItem.preferredSearchBarPlacement = .stacked
        owner.navigationItem.hidesSearchBarWhenScrolling = false
        owner.definesPresentationContext = true
    }
}
