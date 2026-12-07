import UIKit

final class WallpaperAboutViewController: UITableViewController {
    private let sources: [(name: String, detail: String, url: URL)] = [
        ("wotd.site", String(localized: "Word of the Day"), URL(string: "https://wotd.site")!),
        ("FactFacts.com", String(localized: "Facts"), DailyWallpaperBlurb.factWebsite)
    ]

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "About")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        String(localized: "Wallpaper Sources")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sources.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let source = sources[indexPath.row]
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        content.text = source.name
        content.secondaryText = source.detail
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryView = UIImageView(image: UIImage(systemName: "arrow.up.right"))
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        UIApplication.shared.open(sources[indexPath.row].url)
    }
}
