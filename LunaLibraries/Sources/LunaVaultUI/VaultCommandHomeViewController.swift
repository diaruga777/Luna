import UIKit
import LunaVaultBEP

public final class VaultCommandHomeViewController: UITableViewController {
    private let client: VaultMacCommandClient
    private var jobs: [VaultMacCommand.Snapshot] = []
    private var problem: String?
    private var activeRefresh: Task<Void, Never>?

    public init(client: VaultMacCommandClient) {
        self.client = client
        super.init(style: .insetGrouped)
        title = "Terminal"
        tabBarItem = UITabBarItem(title: "Terminal", image: UIImage(systemName: "terminal"), tag: 1)
        navigationItem.largeTitleDisplayMode = .always
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError() }

    public override func viewDidLoad() {
        super.viewDidLoad()
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self] _ in self?.reloadJobs() }, for: .valueChanged)
        refreshControl = refresh
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadJobs()
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        activeRefresh?.cancel()
    }

    public func showJob(_ id: UUID, animated: Bool = true) {
        guard let navigationController else { return }
        if let current = navigationController.topViewController as? VaultCommandJobViewController, current.id == id { return }
        navigationController.setViewControllers([self, VaultCommandJobViewController(client: client, id: id)], animated: animated)
    }

    private func reloadJobs() {
        activeRefresh?.cancel()
        activeRefresh = Task { [weak self, client] in
            let local = await client.localRecent()
            guard !Task.isCancelled else { return }
            self?.jobs = local
            self?.tableView.reloadData()
            do {
                let connection = try await client.connection()
                let recent = try await client.recent(on: connection)
                guard !Task.isCancelled else { return }
                self?.jobs = recent
                self?.problem = nil
            } catch {
                guard !Task.isCancelled else { return }
                self?.problem = error.localizedDescription
            }
            self?.refreshControl?.endRefreshing()
            self?.tableView.reloadData()
        }
    }

    public override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    public override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? "Recent Commands" : nil
    }

    public override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 { return problem ?? (client.allowsExecution ? nil : "Commands are disabled in demo mode.") }
        return client.allowsExecution && jobs.isEmpty ? "Commands from Vault and Shortcuts appear here." : nil
    }

    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 2 : jobs.count
    }

    public override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        if indexPath.section == 0 {
            content.text = indexPath.row == 0 ? "Open Mac Terminal" : "Run Command"
            content.image = UIImage(systemName: indexPath.row == 0 ? "terminal" : "play.square")
        } else {
            let job = jobs[indexPath.row]
            content.text = job.created.formatted(date: .abbreviated, time: .shortened)
            content.secondaryText = job.state.title
            content.image = UIImage(systemName: job.state.isFinished ? "clock.arrow.circlepath" : "ellipsis.circle")
        }
        content.imageProperties.tintColor = view.tintColor
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    public override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 1 { showJob(jobs[indexPath.row].id); return }
        if indexPath.row == 0 {
            navigationController?.pushViewController(VaultInteractiveTerminalViewController(client: client), animated: true)
        } else {
            let composer = VaultCommandComposerViewController(client: client) { [weak self] id in self?.showJob(id) }
            navigationController?.pushViewController(composer, animated: true)
        }
    }
}

extension UIViewController {
    func showVaultCommandError(_ error: Error, title: String = "Mac Command") {
        let alert = UIAlertController(title: title, message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
