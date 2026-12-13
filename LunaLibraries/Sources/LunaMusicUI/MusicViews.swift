import UIKit
import LunaDesignSystem
import MediaPlayer
import AVKit
import LunaMusicCore
import LunaPodcastCore

@MainActor
internal enum MusicStyle {
    static let tint = UIColor.systemPink
    static func font(_ size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: size, weight: weight))
    }
    static func plainButton(_ symbol: String, label: String, size: CGFloat = 22, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol)
        configuration.baseForegroundColor = .label
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }
    static func setSelected(_ selected: Bool, on button: UIButton) {
        button.isSelected = selected
        button.configuration?.baseForegroundColor = selected ? .darkGray : .white
        button.configuration?.background.backgroundColor = UIColor.white.withAlphaComponent(selected ? 0.7 : 0.12)
        button.configuration?.cornerStyle = .capsule
        button.accessibilityTraits = selected ? [.button, .selected] : .button
    }
    static func image(_ item: MusicSong?, size: CGFloat = 300) -> UIImage? {
        item?.artworkImage(at: CGSize(width: size, height: size))
    }
    /// Sample a small palette so artwork contributes a calm background color,
    /// without making the cover itself legible behind controls.
    static func artworkColor(_ image: UIImage?) -> UIColor? {
        guard let cgImage = image?.cgImage else { return nil }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var bins: [Int: (weight: CGFloat, hue: CGFloat, saturation: CGFloat)] = [:]
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            guard pixels[offset + 3] > 200 else { continue }
            let color = UIColor(red: CGFloat(pixels[offset]) / 255, green: CGFloat(pixels[offset + 1]) / 255,
                                blue: CGFloat(pixels[offset + 2]) / 255, alpha: 1)
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
            color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
            guard saturation > 0.15, brightness > 0.12 else { continue }
            let key = Int(hue * 24)
            let weight = saturation * brightness
            let previous = bins[key] ?? (0, 0, 0)
            bins[key] = (previous.weight + weight, previous.hue + hue * weight, previous.saturation + saturation * weight)
        }
        guard let dominant = bins.values.max(by: { $0.weight < $1.weight }) else { return UIColor(white: 0.2, alpha: 1) }
        return UIColor(hue: dominant.hue / dominant.weight,
                       saturation: min(0.8, dominant.saturation / dominant.weight * 0.8), brightness: 0.3, alpha: 1)
    }
    static func artwork(_ image: UIImage? = nil, corner: CGFloat = 8) -> UIImageView {
        let view = UIImageView(image: image ?? UIImage(systemName: "music.note"))
        view.contentMode = image == nil ? .center : .scaleAspectFill
        view.backgroundColor = .secondarySystemBackground
        view.tintColor = .tertiaryLabel
        view.layer.cornerRadius = corner
        view.clipsToBounds = true
        return view
    }
    static func changeArtwork(_ view: UIImageView, to image: UIImage?, hasArtwork: Bool) {
        let update = {
            view.image = image ?? UIImage(systemName: "music.note")
            view.contentMode = hasArtwork ? .scaleAspectFill : .center
        }
        if view.window != nil && !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: view, duration: 0.25,
                              options: [.transitionCrossDissolve, .beginFromCurrentState],
                              animations: update)
        } else { update() }
    }
    static func run(from presenter: UIViewController, errorTitle: String = "Unable to Play", _ action: @escaping () async throws -> Void) {
        Task { do { try await action() } catch {
            let alert = UIAlertController(title: errorTitle, message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            presenter.present(alert, animated: true)
        } }
    }
}

@MainActor
internal enum MusicListFilter {
    static func menu(downloadedOnly: Bool, toggle: @escaping () -> Void) -> UIMenu {
        UIMenu(options: .displayInline, children: [
            UIAction(title: "Downloaded", image: UIImage(systemName: "arrow.down.circle"), state: downloadedOnly ? .on : .off) { _ in toggle() }
        ])
    }
}

@MainActor
public class MusicScreenViewController: UIViewController {
    let table = UITableView(frame: .zero, style: .plain)
    let mini = MusicMiniPlayer()
    private let playerBar = UIStackView()
    private let musicPill = UIButton(type: .system)
    private let podcastPill = UIButton(type: .system)
    var notificationTokens: [NSObjectProtocol] = []
    var tableTop: NSLayoutConstraint!
    private var defersUpdates = false
    private var deferredUpdates: [String: @MainActor () -> Void] = [:]
    func performWhenVisible(key: String, action: @escaping @MainActor () -> Void) {
        if defersUpdates { deferredUpdates[key] = action } else { action() }
    }
    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        defersUpdates = false
        updatePlayerSurface()
        let updates = deferredUpdates; deferredUpdates.removeAll()
        updates.values.forEach { $0() }
    }
    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        defersUpdates = true
    }
    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.tintColor = MusicStyle.tint
        table.backgroundColor = .clear
        table.separatorColor = .separator
        table.keyboardDismissMode = .interactive
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 76
        table.translatesAutoresizingMaskIntoConstraints = false
        playerBar.translatesAutoresizingMaskIntoConstraints = false
        playerBar.spacing = 8
        playerBar.alignment = .center
        playerBar.semanticContentAttribute = .forceLeftToRight
        for (button, surface, symbol, label) in [
            (musicPill, MediaPlaybackCoordinator.Surface.music, "music.note", "Music"),
            (podcastPill, .podcasts, "dot.radiowaves.left.and.right", "Podcasts")
        ] {
            var configuration: UIButton.Configuration
            if #available(iOS 26, *) { configuration = .glass() }
            else { configuration = .gray() }
            configuration.image = UIImage(systemName: symbol)
            configuration.cornerStyle = .capsule
            button.configuration = configuration
            button.tintColor = surface == .music ? MusicStyle.tint : .systemPurple
            button.accessibilityLabel = "Switch to " + label
            button.accessibilityIdentifier = "media.library." + surface.rawValue
            button.accessibilityHint = "Opens your " + label.lowercased() + " library"
            button.widthAnchor.constraint(equalToConstant: 56).isActive = true
            button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true
            button.addAction(UIAction { [weak self] _ in
                (self?.navigationController as? MediaLibraryNavigationController)?.select(surface)
            }, for: .touchUpInside)
        }
        [musicPill, mini, podcastPill].forEach(playerBar.addArrangedSubview)
        view.addSubview(table)
        view.addSubview(playerBar)
        updatePlayerSurface()
        tableTop = table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
        NSLayoutConstraint.activate([
            tableTop, table.leadingAnchor.constraint(equalTo: view.leadingAnchor), table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            playerBar.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            playerBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            playerBar.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            playerBar.widthAnchor.constraint(lessThanOrEqualToConstant: LunaLayout.readableWidth),
            playerBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8), playerBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 56)
        ])
        let preferredPlayerWidth = playerBar.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -32)
        preferredPlayerWidth.priority = .defaultHigh
        preferredPlayerWidth.isActive = true
        table.cellLayoutMarginsFollowReadableWidth = true
        table.contentInset.bottom = 72
        table.verticalScrollIndicatorInsets.bottom = 72
        mini.onOpen = { [weak self] in self?.presentPlayer() }
        observe(.lunaMusicPlaybackChanged) { [weak self] in self?.mini.refresh() }
        observe(.lunaPodcastPlaybackChanged) { [weak self] in self?.mini.refresh() }
        observe(.lunaMediaSurfaceChanged) { [weak self] in self?.mini.refresh() }
        mini.refresh()
    }
    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let inset = max(72, view.bounds.maxY - playerBar.frame.minY + 8)
        if abs(table.contentInset.bottom - inset) > 1 {
            table.contentInset.bottom = inset
            table.verticalScrollIndicatorInsets.bottom = inset
        }
    }
    private func updatePlayerSurface() {
        let library = (navigationController as? MediaLibraryNavigationController)?.surface ?? .music
        musicPill.isHidden = library == .music
        podcastPill.isHidden = library == .podcasts
        mini.library = library
        mini.refresh()
    }
    func observe(_ name: Notification.Name, action: @escaping @MainActor () -> Void) {
        notificationTokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task { @MainActor [weak self] in self?.performWhenVisible(key: name.rawValue, action: action) }
        })
    }
    deinit { notificationTokens.forEach(NotificationCenter.default.removeObserver) }
    func presentPlayer(queue: Bool? = nil) {
        if mini.surface == .podcasts { presentPodcastPlayer(queue: queue); return }
        view.endEditing(true)
        let controller = MusicPlayerViewController(showQueue: queue)
        controller.modalPresentationStyle = .fullScreen
        if !UIAccessibility.isReduceMotionEnabled {
            controller.preferredTransition = .zoom(options: nil) { [weak self] _ in self?.mini }
        }
        present(controller, animated: true)
    }
    func songMenu(_ item: MusicSong, downloadedOnly: Bool = false) -> UIMenu {
        return UIMenu(children: [
            UIAction(title: "Play", image: UIImage(systemName: "play.fill")) { [weak self] _ in
                guard let self else { return }
                MusicStyle.run(from: self) { try await MusicPlaybackController.shared.playSong(item, downloadedOnly: downloadedOnly) }
            },
            UIMenu(title: "Add to Playlist", image: UIImage(systemName: "text.badge.plus"), children: [UIAction(title: "New Playlist…", image: UIImage(systemName: "plus")) { [weak self] _ in self?.newPlaylist(items: [item]) }] + MusicLibraryController.shared.playlists.filter { $0.source == item.source && !$0.playlistAttributes.contains(.smart) && !$0.playlistAttributes.contains(.genius) }.map { playlist in
                UIAction(title: playlist.name ?? "Playlist") { [weak self] _ in
                    guard let self else { return }
                    MusicStyle.run(from: self, errorTitle: "Unable to Add Songs") { try await MusicLibraryController.shared.add([item], to: playlist) }
                }
            }),
            UIAction(title: "Play Next", image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")) { _ in MusicPlaybackController.shared.playNext(item) },
            UIAction(title: "Play Last", image: UIImage(systemName: "text.line.last.and.arrowtriangle.forward")) { _ in MusicPlaybackController.shared.playLater(item) }
        ] + (item.source == .vault && item.peer != VaultMusicController.importedPeer ? [UIAction(title: VaultMusicController.shared.isCached(item) ? "Remove Download" : "Download", image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in
            guard let self else { return }
            MusicStyle.run(from: self, errorTitle: "Download Unavailable") {
                if VaultMusicController.shared.isCached(item) { try await VaultMusicController.shared.removeCachedSong(item) }
                else { try VaultMusicController.shared.cacheSongs([item]) }
            }
        }] : []))
    }
    func newPlaylist(items: [MusicSong] = [], source: MusicSource? = nil, completion: ((MusicPlaylist) -> Void)? = nil) {
        if items.isEmpty && source == nil {
            let chooser = UIAlertController(title: "New Playlist", message: "Choose the music source for this playlist.", preferredStyle: .alert)
            for source in [MusicSource.apple, .vault] {
                chooser.addAction(UIAlertAction(title: source == .apple ? "Apple Music" : "Audio Files", style: .default) { [weak self] _ in self?.newPlaylist(source: source, completion: completion) })
            }
            chooser.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            present(chooser, animated: true); return
        }
        let alert = UIAlertController(title: "New Playlist", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "Playlist Name" }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let create = UIAlertAction(title: "Create", style: .default) { [weak self, weak alert] _ in
            guard let self, let name = alert?.textFields?.first?.text else { return }
            MusicStyle.run(from: self, errorTitle: "Unable to Create Playlist") {
                let playlist = try await MusicLibraryController.shared.createPlaylist(name: name, items: items, source: source ?? items.first?.source ?? .apple)
                completion?(playlist)
            }
        }
        create.isEnabled = false
        alert.addAction(create)
        alert.textFields?.first?.addAction(UIAction { [weak alert, weak create] _ in
            create?.isEnabled = !(alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }, for: .editingChanged)
        present(alert, animated: true)
    }
    func configureSong(_ cell: UITableViewCell, item: MusicSong, downloadedOnly: Bool = false) {
        var config = cell.defaultContentConfiguration()
        config.text = item.title ?? "Unknown Song"
        config.secondaryText = item.artist ?? "Unknown Artist"
        config.image = MusicStyle.image(item, size: 100) ?? UIImage(systemName: "music.note")
        config.imageProperties.maximumSize = CGSize(width: 48, height: 48)
        config.textProperties.numberOfLines = 1
        config.secondaryTextProperties.numberOfLines = 1
        config.imageProperties.cornerRadius = 6
        config.textProperties.font = MusicStyle.font(20)
        config.secondaryTextProperties.font = MusicStyle.font(17)
        config.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20)
        config.imageToTextPadding = 12
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        let more = UIButton(type: .system)
        more.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        more.tintColor = .secondaryLabel
        more.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.songMenu(item, downloadedOnly: downloadedOnly).children ?? [])
        }])
        more.showsMenuAsPrimaryAction = true
        more.accessibilityLabel = "More options for \(item.title ?? "song")"
        cell.accessoryView = more
        cell.backgroundColor = .clear
    }
}

@MainActor
internal final class MusicMiniPlayer: UIVisualEffectView {
    var onOpen: (() -> Void)?
    var library: MediaPlaybackCoordinator.Surface = .music
    private(set) var surface: MediaPlaybackCoordinator.Surface = .music
    let art = MusicStyle.artwork()
    let titleLabel = PodcastPlayerTitleView()
    let artistLabel = UILabel()
    private var play: UIButton!
    private var artworkID: MusicID?
    private var podcastArtworkID: String?
    private var nextButton: UIButton!
    override init(effect: UIVisualEffect? = nil) {
        let background: UIVisualEffect
        if #available(iOS 26, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            background = glass
        } else { background = UIBlurEffect(style: .systemChromeMaterial) }
        super.init(effect: effect ?? background)
        layer.cornerRadius = 30
        clipsToBounds = true
        titleLabel.font = MusicStyle.font(17, weight: .semibold)
        artistLabel.font = MusicStyle.font(17)
        artistLabel.textColor = .secondaryLabel
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        artistLabel.adjustsFontForContentSizeCategory = true
        let labels = UIStackView(arrangedSubviews: [titleLabel, artistLabel]); labels.axis = .vertical
        artistLabel.numberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        labels.clipsToBounds = true
        let open = UIButton(type: .custom)
        open.addAction(UIAction { [weak self] _ in self?.onOpen?() }, for: .touchUpInside)
        open.accessibilityLabel = "Open Now Playing"
        play = MusicStyle.plainButton("play.fill", label: "Play", size: 18) { [weak self] in
            guard let self else { return }
            Task {
                if self.surface == .podcasts {
                    let player = PodcastPlaybackController.shared
                    if player.isPlaying || player.isBuffering { player.pause() }
                    else { try? await player.resume() }
                } else {
                    let player = MusicPlaybackController.shared
                    if player.isPlaying || player.isBuffering { player.pause() }
                    else { try? await player.resume() }
                }
            }
        }
        nextButton = MusicStyle.plainButton("forward.fill", label: "Next Song", size: 16) { [weak self] in
            guard let self else { return }
            let coordinator = MediaPlaybackCoordinator.shared
            if self.surface == coordinator.active { coordinator.skip(.forward) }
            else if self.surface == .podcasts { PodcastPlaybackController.shared.skip(backward: false) }
            else { MusicPlaybackController.shared.next() }
        }
        play.tintColor = .label; nextButton.tintColor = .label
        let stack = UIStackView(arrangedSubviews: [art, labels, play, nextButton]); stack.spacing = 8; stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false; contentView.addSubview(stack)
        open.translatesAutoresizingMaskIntoConstraints = false; contentView.addSubview(open)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12), stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12), stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6), stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            art.widthAnchor.constraint(equalToConstant: 32), art.heightAnchor.constraint(equalTo: art.widthAnchor), play.widthAnchor.constraint(equalToConstant: 44), nextButton.widthAnchor.constraint(equalToConstant: 44), play.heightAnchor.constraint(greaterThanOrEqualToConstant: 44), nextButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            open.leadingAnchor.constraint(equalTo: contentView.leadingAnchor), open.topAnchor.constraint(equalTo: contentView.topAnchor), open.bottomAnchor.constraint(equalTo: contentView.bottomAnchor), open.trailingAnchor.constraint(equalTo: play.leadingAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func refresh() {
        let destination = MediaPlaybackCoordinator.shared.playingSurface ?? library
        let changed = surface != destination
        surface = destination
        if surface == .podcasts {
            let player = PodcastPlaybackController.shared
            let episode = player.currentEpisode
            let show = episode.flatMap { PodcastLibraryController.shared.state.shows[$0.showID] }
            titleLabel.text = episode?.title ?? "Podcasts"
            artistLabel.text = player.errorMessage ?? (player.isBuffering ? "Loading Audio…" : nil) ?? episode?.byline(show: show) ?? "Choose a podcast"
            let coverID = episode?.artworkURL?.absoluteString ?? episode?.id
            if changed || podcastArtworkID != coverID || art.image == nil {
                podcastArtworkID = coverID; artworkID = nil
                PodcastUI.artwork(episode, into: art)
            }
            play.configuration?.image = UIImage(systemName: player.isPlaying || player.isBuffering ? "pause.fill" : "play.fill")
            play.configuration?.showsActivityIndicator = player.isBuffering
            play.accessibilityValue = player.isBuffering ? "Loading Audio" : nil
            play.accessibilityLabel = player.isPlaying || player.isBuffering ? "Pause" : "Play"
            nextButton.configuration?.image = UIImage(systemName: "goforward.30"); nextButton.accessibilityLabel = "Skip Forward"
            return
        }
        play.configuration?.showsActivityIndicator = false
        play.accessibilityValue = nil
        podcastArtworkID = nil
        nextButton.configuration?.image = UIImage(systemName: "forward.fill"); nextButton.accessibilityLabel = "Next Song"
        let player = MusicPlaybackController.shared
        titleLabel.text = player.nowPlaying?.title ?? "Music"
        artistLabel.text = player.nowPlaying?.artist ?? "Choose a song from your library"
        if changed || artworkID != player.nowPlaying?.persistentID || art.image == nil {
            art.accessibilityIdentifier = nil
            MusicStyle.changeArtwork(art, to: MusicStyle.image(player.nowPlaying, size: 100), hasArtwork: MusicStyle.image(player.nowPlaying) != nil)
            artworkID = player.nowPlaying?.persistentID
        }
        play.configuration?.image = UIImage(systemName: (player.isPlaying || player.isBuffering) ? "pause.fill" : "play.fill")
        play.accessibilityLabel = (player.isPlaying || player.isBuffering) ? "Pause" : "Play"
    }
}
