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
    private let choose: (Mode) -> Void
    private let grid = UIStackView()

    private var selected = Mode.note
    private let preview = UIImageView()

    init(choose: @escaping (Mode) -> Void) {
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
        grid.spacing = 10
        let stage = UIView()
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.clipsToBounds = true
        preview.layer.cornerRadius = 22
        preview.layer.cornerCurve = .continuous
        preview.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stage.addSubview(preview)
        var config = UIButton.Configuration.filled()
        config.title = String(localized: "Continue")
        config.cornerStyle = .capsule
        config.buttonSize = .large
        config.baseBackgroundColor = RemindersStyle.accent
        config.baseForegroundColor = UIColor { $0.userInterfaceStyle == .dark ? RemindersStyle.night : .white }
        let next = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.choose(self.selected)
        })
        next.accessibilityIdentifier = "wallpaper-type-continue"
        next.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(next)
        let content = UIStackView(arrangedSubviews: [heading, subtitle, grid, stage])
        content.axis = .vertical
        content.spacing = 8
        content.setCustomSpacing(16, after: subtitle)
        content.setCustomSpacing(16, after: grid)
        content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(content)
        let frame = scroll.frameLayoutGuide
        let guide = scroll.contentLayoutGuide
        let fitHeight = content.heightAnchor.constraint(equalTo: frame.heightAnchor, constant: -28)
        fitHeight.priority = .defaultHigh - 1
        let width = content.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -40)
        width.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: next.topAnchor, constant: -8),
            next.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            next.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            next.widthAnchor.constraint(equalTo: content.widthAnchor),
            next.heightAnchor.constraint(greaterThanOrEqualToConstant: 54),
            preview.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            preview.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            preview.heightAnchor.constraint(equalTo: stage.heightAnchor),
            preview.widthAnchor.constraint(equalTo: preview.heightAnchor, multiplier: 400.0 / 870),
            preview.widthAnchor.constraint(lessThanOrEqualTo: stage.widthAnchor),
            stage.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),
            stage.heightAnchor.constraint(lessThanOrEqualToConstant: 600),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            guide.widthAnchor.constraint(equalTo: frame.widthAnchor),
            content.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            content.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -20),
            content.widthAnchor.constraint(lessThanOrEqualToConstant: 460), width, fitHeight
        ])
        updateSelection()
    }

    private func updateSelection() {
        preview.image = ReminderWallpaper.sample(selected)
        switch selected {
        case .reminders, .calendar:
            if ReminderStore.authorization != .fullAccess {
                Task {
                    do {
                        try await ReminderStore.shared.requireAccess()
                    } catch { presentReminderError(error) }
                }
            }
        default: break
        }
        Self.populate(grid, selected: selected) { [weak self] mode in
            guard let self, mode != self.selected else { return }
            self.selected = mode
            self.updateSelection()
        }
    }

    static func populate(_ grid: UIStackView, selected: Mode, choose: @escaping (Mode) -> Void) {
        grid.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for start in stride(from: 0, to: Mode.editorModes.count, by: 2) {
            let row = UIStackView()
            row.spacing = grid.spacing
            row.adaptToTextSize()
            row.distribution = .fillEqually
            for mode in Mode.editorModes[start..<(start + 2)] {
                var config = UIButton.Configuration.filled()
                config.baseBackgroundColor = .secondarySystemGroupedBackground
                config.baseForegroundColor = .label
                config.cornerStyle = .fixed
                config.background.cornerRadius = 18
                config.image = UIImage(systemName: mode.symbol, withConfiguration:
                    UIImage.SymbolConfiguration(pointSize: 23, weight: .medium))?.withTintColor(mode.tint, renderingMode: .alwaysOriginal)
                config.imagePlacement = .top
                config.imagePadding = 6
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
                let tile = UIButton(configuration: config, primaryAction: UIAction { _ in choose(mode) })
                tile.accessibilityIdentifier = "wallpaper-type-\(mode.rawValue)"
                if selected == mode { tile.accessibilityTraits.insert(.selected) }
                tile.heightAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true
                row.addArrangedSubview(tile)
            }
            grid.addArrangedSubview(row)
        }
    }
}

extension UIStackView {
    func adaptToTextSize() {
        axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (row: UIStackView, _) in
            row.axis = row.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        }
    }
}
