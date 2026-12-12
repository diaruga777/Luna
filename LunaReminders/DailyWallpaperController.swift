import UIKit
import UniformTypeIdentifiers

final class DailyWallpaperController: UITableViewController, UIDocumentPickerDelegate {
    private typealias Source = DailyWallpaperBlurb.Source
    private var options = ReminderWallpaperSettings.load()?.dailyBlurb ?? .init()

    init() {
        super.init(style: .insetGrouped)
        title = ReminderWallpaperSettings.ContentMode.wordOfDay.displayName
        navigationItem.backButtonDisplayMode = .minimal
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func numberOfSections(in tableView: UITableView) -> Int {
        options.source == .wordOfDay ? 1 : 2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? Source.allCases.count : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? String(localized: "Source") : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1, options.source == .csv else { return nil }
        return String(localized: "Use one entry per row. Put quotes around entries with commas or line breaks.")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        content.imageProperties.tintColor = RemindersStyle.accent
        content.secondaryTextProperties.color = .secondaryLabel
        if indexPath.section == 0 {
            let source = Source.allCases[indexPath.row]
            content.text = source.label
            cell.accessibilityIdentifier = "wallpaper-daily-\(source.rawValue)"
            switch source {
            case .wordOfDay: content.image = UIImage(systemName: "book")
            case .facts: content.image = UIImage(systemName: "lightbulb")
            case .csv: content.image = UIImage(systemName: "doc.text")
            }
            if source == options.source {
                cell.accessoryType = .checkmark
                cell.accessibilityTraits.insert(.selected)
            }
        } else if options.source == .facts {
            content.text = String(localized: "Fact Tags")
            content.secondaryText = options.tags.isEmpty ? String(localized: "All tags") : String(localized: "\(options.tags.count) selected")
            content.image = UIImage(systemName: "tag")
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "wallpaper-daily-tags"
        } else {
            content.text = String(localized: "Choose CSV")
            content.secondaryText = DailyWallpaperBlurb.csvName
            content.image = UIImage(systemName: "folder")
            cell.accessibilityIdentifier = "wallpaper-daily-import"
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            update { $0.source = Source.allCases[indexPath.row] }
        } else if options.source == .facts {
            let tags = DailyWallpaperTagsViewController(selected: options.tags) { [weak self] selection in
                self?.update { $0.tags = selection }
            }
            navigationController?.pushViewController(tags, animated: true)
        } else {
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.commaSeparatedText], asCopy: true)
            picker.delegate = self
            present(picker, animated: true)
        }
    }

    private func update(_ change: (inout DailyWallpaperBlurb.Settings) -> Void) {
        var next = options
        change(&next)
        guard options != next else { return }
        var settings = ReminderWallpaperSettings.load() ?? .init()
        settings.dailyBlurb = next
        do {
            try ReminderWallpaperSettings.save(settings)
            options = next
            tableView.reloadData()
        } catch { presentReminderError(error) }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            try DailyWallpaperBlurb.importCSV(from: url)
            tableView.reloadData()
        } catch { presentReminderError(error) }
    }
}
