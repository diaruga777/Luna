import UIKit

extension ReminderWallpaperSettings.ContentMode {
    var displayName: String { self == .wordOfDay ? String(localized: "Daily Word") : label }

    var symbol: String {
        switch self {
        case .reminders: "checklist"
        case .calendar: "calendar"
        case .note, .scribble: "note.text"
        case .wordOfDay: "book"
        }
    }

    var tint: UIColor {
        switch self {
        case .reminders: .systemBlue
        case .calendar: .systemRed
        case .note, .scribble: .systemOrange
        case .wordOfDay: .systemIndigo
        }
    }
}

final class WallpaperTypePicker: UIViewController {
    typealias Mode = ReminderWallpaperSettings.ContentMode
    private let selected: Mode?
    private let choose: (Mode) -> Void
    private let grid = UIStackView()

    init(selected: Mode? = nil, choose: @escaping (Mode) -> Void) {
        self.selected = selected
        self.choose = choose
        super.init(nibName: nil, bundle: nil)
        navigationItem.backButtonDisplayMode = .minimal
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let heading = UILabel()
        heading.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .systemFont(ofSize: 34, weight: .bold))
        heading.text = String(localized: "Choose a Wallpaper")
        heading.accessibilityTraits.insert(.header)
        let subtitle = UILabel()
        subtitle.font = .preferredFont(forTextStyle: .body)
        subtitle.textColor = .secondaryLabel
        subtitle.text = String(localized: "You can change this later in Settings.")
        for label in [heading, subtitle] {
            label.numberOfLines = 0
            label.textAlignment = .center
            label.adjustsFontForContentSizeCategory = true
        }
        grid.axis = .vertical
        grid.spacing = 14
        let content = UIStackView(arrangedSubviews: [heading, subtitle, grid])
        content.axis = .vertical
        content.spacing = 8
        content.setCustomSpacing(32, after: subtitle)
        content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(content)
        let frame = scroll.frameLayoutGuide
        let guide = scroll.contentLayoutGuide
        let center = content.centerYAnchor.constraint(equalTo: frame.centerYAnchor, constant: -24)
        center.priority = .defaultLow
        let width = content.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -40)
        width.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            guide.widthAnchor.constraint(equalTo: frame.widthAnchor),
            content.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            content.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -24),
            content.widthAnchor.constraint(lessThanOrEqualToConstant: 460), width, center
        ])
        buildGrid()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (picker: WallpaperTypePicker, _) in
            picker.buildGrid()
        }
    }

    private func buildGrid() {
        grid.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for start in stride(from: 0, to: Mode.editorModes.count, by: 2) {
            let row = UIStackView()
            row.spacing = grid.spacing
            row.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
            row.distribution = .fillEqually
            for mode in Mode.editorModes[start..<(start + 2)] {
                var config = UIButton.Configuration.filled()
                config.baseBackgroundColor = .secondarySystemGroupedBackground
                config.baseForegroundColor = .label
                config.cornerStyle = .fixed
                config.background.cornerRadius = 26
                config.image = UIImage(systemName: mode.symbol, withConfiguration:
                    UIImage.SymbolConfiguration(pointSize: 39, weight: .medium))?.withTintColor(mode.tint, renderingMode: .alwaysOriginal)
                config.imagePlacement = .top
                config.imagePadding = 18
                config.title = mode.displayName
                config.titleTextAttributesTransformer = .init { attributes in
                    var attributes = attributes
                    attributes.font = .preferredFont(forTextStyle: .headline)
                    return attributes
                }
                config.titleAlignment = .center
                config.titleLineBreakMode = .byWordWrapping
                if selected == mode {
                    config.background.strokeColor = RemindersStyle.accent
                    config.background.strokeWidth = 2
                }
                let tile = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.choose(mode) })
                tile.accessibilityIdentifier = "wallpaper-type-\(mode.rawValue)"
                if selected == mode { tile.accessibilityTraits.insert(.selected) }
                tile.heightAnchor.constraint(greaterThanOrEqualToConstant: 154).isActive = true
                row.addArrangedSubview(tile)
            }
            grid.addArrangedSubview(row)
        }
    }
}
