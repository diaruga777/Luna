import UIKit
import SafariServices
import LunaAppConfig
import LunaMusicCore

@MainActor
public enum MusicSettings {
    public static var connectionController: (() -> UIViewController)?
    public static var connectionError: String?

    static func connectionReveal(target: Any, action: Selector) -> UITapGestureRecognizer {
        ConnectionRevealGesture(target: target, action: action)
    }

    static func canReveal(in table: UITableView, with gesture: UITapGestureRecognizer) -> Bool {
        table.indexPathForRow(at: gesture.location(in: table)) == nil
            && (connectionController != nil || connectionError != nil)
    }

    static func openConnection(from screen: UIViewController) {
        if let controller = connectionController?() {
            screen.navigationController?.pushViewController(controller, animated: true)
        } else if let connectionError {
            let alert = UIAlertController(title: "Couldn’t Open Luna Mac", message: connectionError, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            screen.present(alert, animated: true)
        }
    }
}

@MainActor
private final class ConnectionRevealGesture: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        numberOfTapsRequired = 5
        cancelsTouchesInView = false
        delaysTouchesEnded = false
        delegate = self
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var hit = touch.view
        while let candidate = hit {
            if candidate is UITableViewCell || candidate is UIControl { return false }
            if candidate === view { return true }
            hit = candidate.superview
        }
        return false
    }
}

@MainActor
public final class MusicSettingsViewController: UITableViewController {
    private let vault = VaultMusicController.shared
    private var cached: [MusicSong] = []
    private var showsConnection = false
    private var observer: NSObjectProtocol?
    public init() { super.init(style: .insetGrouped); title = "Settings" }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    public override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.addGestureRecognizer(MusicSettings.connectionReveal(
            target: self, action: #selector(revealConnection(_:))))
        observer = NotificationCenter.default.addObserver(forName: .lunaMusicVaultChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        reload()
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    @objc private func revealConnection(_ gesture: UITapGestureRecognizer) {
        guard !showsConnection, MusicSettings.canReveal(in: tableView, with: gesture) else { return }
        showsConnection = true
        tableView.reloadData()
    }

    private func reload() { cached = vault.cachedSongs; tableView.reloadData() }
    public override func numberOfSections(in tableView: UITableView) -> Int { 6 }
    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return showsConnection ? 2 : 1
        case 1: return showsConnection ? 2 : 0
        case 3: return cached.count
        default: return 1
        }
    }
    public override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == 5 || (section == 1 && !showsConnection) { return nil }
        return ["Music Sources", "Automatic Downloads", "Podcasts", "Downloaded Songs (\(cached.count))", "Automations"][section]
    }
    public override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 2 || section == 4 || section == 5 { return nil }
        if !showsConnection && (section == 0 || section == 1) { return nil }
        if section == 0 { return MusicSettings.connectionError ?? vault.errorMessage ?? "Add songs to the Music folder inside your Mac’s Vault folder, organized by artist and album." }
        if section == 1 { return vault.cacheProgress ?? "Automatically download your most-played Vault playlists. Set to 0 to turn this off. Songs you download yourself are kept." }
        let bytes = cached.reduce(Int64(0)) { $0 + ($1.file?.size ?? 0) }
        return "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) on this iPhone. Swipe to remove a download. To download it again, choose Download."
    }
    public override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        cell.accessoryView = nil; cell.accessoryType = .none; cell.selectionStyle = .default
        var config = cell.defaultContentConfiguration()
        switch indexPath.section {
        case 2:
            config.text = "Podcast Settings"; config.image = UIImage(systemName: "dot.radiowaves.left.and.right")
            cell.accessoryType = .disclosureIndicator
        case 4:
            config.text = "Automations"; config.image = UIImage(systemName: "arrow.triangle.branch"); cell.accessoryType = .disclosureIndicator
        case 5:
            config.text = "Privacy Policy"
            config.image = UIImage(systemName: "hand.raised")
            cell.accessoryType = .disclosureIndicator
        case 0:
            let connectionRow = showsConnection && indexPath.row == 0
            config.text = connectionRow ? "Luna Mac" : "Apple Music Access"
            config.image = UIImage(systemName: connectionRow ? "desktopcomputer" : "music.note")
            cell.accessoryType = .disclosureIndicator
        case 1:
            if indexPath.row == 0 {
                config.text = "Top \(vault.state.automaticPlaylistCount) playlists"
                let stepper = UIStepper(); stepper.minimumValue = 0; stepper.maximumValue = 10
                stepper.value = Double(vault.state.automaticPlaylistCount)
                stepper.accessibilityLabel = "Playlists to download automatically"
                stepper.accessibilityValue = String(vault.state.automaticPlaylistCount)
                stepper.addAction(UIAction { [weak self, weak stepper] _ in
                    guard let self, let stepper else { return }
                    MusicStyle.run(from: self, errorTitle: "Couldn’t Save Setting") { try self.vault.setAutomaticPlaylistCount(Int(stepper.value)) }
                }, for: .valueChanged)
                cell.accessoryView = stepper; cell.selectionStyle = .none
            } else { config.text = "Retry Downloads"; config.image = UIImage(systemName: "arrow.down.circle") }
        default:
            let song = cached[indexPath.row]
            config.text = song.title; config.secondaryText = song.artist
            config.image = MusicStyle.image(song, size: 64) ?? UIImage(systemName: "music.note")
            config.imageProperties.maximumSize = CGSize(width: 44, height: 44)
        }
        cell.contentConfiguration = config; return cell
    }
    public override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 2 { navigationController?.pushViewController(PodcastSettingsViewController(), animated: true) }
        else if indexPath.section == 4 { navigationController?.pushViewController(AutomationSettingsViewController(app: .music), animated: true) }
        else if indexPath.section == 5 {
            let url = URL(string: "https://luna-site-bm6.pages.dev/privacy/music/")!
            present(SFSafariViewController(url: url), animated: true)
        } else if indexPath.section == 0, showsConnection, indexPath.row == 0 {
            MusicSettings.openConnection(from: self)
        } else if indexPath.section == 0, let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        else if indexPath.section == 1, indexPath.row == 1 { vault.retryDownloads() }
    }
    public override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 3 else { return nil }
        let song = cached[indexPath.row]
        let action = UIContextualAction(style: .destructive, title: "Remove Download") { [weak self] _, _, done in
            guard let self else { done(false); return }
            MusicStyle.run(from: self, errorTitle: "Couldn’t Remove Download") { try await self.vault.removeCachedSong(song); done(true) }
        }
        return UISwipeActionsConfiguration(actions: [action])
    }
}
