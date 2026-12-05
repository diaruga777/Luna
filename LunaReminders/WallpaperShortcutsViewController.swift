import UIKit

final class WallpaperShortcutsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private typealias Mode = ReminderWallpaperSettings.ContentMode

    private enum Shortcut: String {
        // Keep these names in sync with the exported files. Shortcuts uses the filename on import.
        case newReminder = "New Reminder"
        case autoUpdateReminders = "Auto-Update Reminders Wallpaper"
        case newNote = "New Note"
        case newScribble = "New Scribble"
        case setCalendar = "Set Calendar Wallpaper"
        case autoUpdateCalendar = "Auto-Update Calendar Wallpaper"

        var resource: URL? {
            Bundle.main.url(forResource: rawValue, withExtension: "shortcut")
        }

        var observesNotifications: Bool {
            self == .autoUpdateReminders || self == .autoUpdateCalendar
        }

        var symbol: String {
            switch self {
            case .newReminder: return "checklist"
            case .newNote: return "note.text"
            case .newScribble: return "scribble"
            case .setCalendar: return "calendar"
            case .autoUpdateReminders, .autoUpdateCalendar: return "bell.badge"
            }
        }

        var detail: String {
            switch self {
            case .newReminder: return String(localized: "Add a reminder and refresh your Lock Screen.")
            case .newNote: return String(localized: "Write a note for your Lock Screen.")
            case .newScribble: return String(localized: "Put a new drawing on your Lock Screen.")
            case .setCalendar: return String(localized: "Put your calendar on your Lock Screen.")
            case .autoUpdateReminders: return String(localized: "Refresh your wallpaper when reminders change.")
            case .autoUpdateCalendar: return String(localized: "Refresh your wallpaper as your schedule changes.")
            }
        }
    }

    private let modes = Mode.allCases
    private let segments = UISegmentedControl(items: Mode.allCases.map(\.label))
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private var isInstalling = false

    private var shortcuts: [Shortcut] {
        switch modes[segments.selectedSegmentIndex] {
        case .reminders: return [.newReminder, .autoUpdateReminders]
        case .note: return [.newNote]
        case .scribble: return [.newScribble]
        case .calendar: return [.setCalendar, .autoUpdateCalendar]
        }
    }

    init(mode: ReminderWallpaperSettings.ContentMode) {
        super.init(nibName: nil, bundle: nil)
        segments.selectedSegmentIndex = modes.firstIndex(of: mode) ?? 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(mode:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Wallpaper Shortcuts")
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })

        segments.accessibilityIdentifier = "wallpaper-shortcut-mode"
        segments.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            table.reloadData()
            table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
        }, for: .valueChanged)
        table.dataSource = self
        table.delegate = self
        table.accessibilityIdentifier = "wallpaper-shortcut-list"
        table.register(UITableViewCell.self, forCellReuseIdentifier: "Shortcut")

        segments.translatesAutoresizingMaskIntoConstraints = false
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(segments)
        view.addSubview(table)
        NSLayoutConstraint.activate([
            segments.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            segments.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            segments.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            table.topAnchor.constraint(equalTo: segments.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        shortcuts.count
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        let available = shortcuts.filter { $0.resource != nil }
        guard !available.isEmpty else { return nil }

        let install = String(localized: "Tap a shortcut, then choose Add Shortcut.")
        guard available.contains(where: \.observesNotifications) else { return install }
        if #available(iOS 27, *) {
            let trigger = ReminderChangeNotifications.title
            let automation = String(localized: "For automatic updates, create a Notification automation in Shortcuts. Choose Luna Reminders, set the title filter to \(trigger), and run the Auto-Update shortcut.")
            return install + "\n\n" + automation
        }
        let automation = String(localized: "Tap an update notification to open Shortcuts, then run the Auto-Update shortcut.")
        return install + "\n\n" + automation
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Shortcut", for: indexPath)
        let shortcut = shortcuts[indexPath.row]
        let available = shortcut.resource != nil
        var content = UIListContentConfiguration.subtitleCell()
        content.text = shortcut.rawValue
        content.secondaryText = available ? shortcut.detail : String(localized: "Coming Soon")
        content.image = UIImage(systemName: shortcut.symbol)
        content.imageProperties.tintColor = available ? .systemIndigo : .tertiaryLabel
        content.textProperties.color = available ? .label : .secondaryLabel
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryType = available ? .disclosureIndicator : .none
        cell.selectionStyle = available ? .default : .none
        if available {
            cell.accessibilityTraits.remove(.notEnabled)
        } else {
            cell.accessibilityTraits.insert(.notEnabled)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        isInstalling || shortcuts[indexPath.row].resource == nil ? nil : indexPath
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let shortcut = shortcuts[indexPath.row]
        guard !isInstalling, let resource = shortcut.resource else { return }
        let cell = tableView.cellForRow(at: indexPath)
        isInstalling = true

        Task { [weak self, weak cell] in
            guard let self else { return }
            defer { isInstalling = false }
            do {
                let temporaryCopy = FileManager.default.temporaryDirectory
                    .appendingPathComponent(resource.lastPathComponent)
                try Data(contentsOf: resource).write(to: temporaryCopy, options: .atomic)
                if shortcut.observesNotifications {
                    try await ReminderChangeNotifications.setEnabled(true)
                }

                guard view.window != nil, navigationController?.isBeingDismissed != true else { return }
                // Open the signed file the same way as Luna Reader. If iOS can't open
                // it directly, offer the file through the system share sheet.
                if await UIApplication.shared.open(temporaryCopy) { return }
                guard view.window != nil, navigationController?.isBeingDismissed != true else { return }
                let share = UIActivityViewController(activityItems: [temporaryCopy], applicationActivities: nil)
                let source: UIView = (cell?.window != nil ? cell : nil) ?? tableView
                share.popoverPresentationController?.sourceView = source
                share.popoverPresentationController?.sourceRect = source.bounds
                present(share, animated: true)
            } catch {
                guard view.window != nil, navigationController?.isBeingDismissed != true else { return }
                presentReminderError(error)
            }
        }
    }
}
