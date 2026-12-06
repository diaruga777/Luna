import UIKit

final class CalendarWallpaperPicker: UITableViewController {
    private let calendars: [CalendarWallpaperStore.CalendarChoice]
    private var selection: Set<String>?
    private let onDone: (Set<String>?) -> Void

    init(calendars: [CalendarWallpaperStore.CalendarChoice], selection: Set<String>?, onDone: @escaping (Set<String>?) -> Void) {
        self.calendars = calendars
        self.selection = selection
        self.onDone = onDone
        super.init(style: .insetGrouped)
        title = String(localized: "Calendars")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            onDone(self.selection)
            navigationController?.popViewController(animated: true)
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(calendars:selection:onDone:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .clear
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Calendar")
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : calendars.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Calendar", for: path)
        configure(cell, at: path)
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        if path.section == 0 {
            selection = nil
        } else {
            let id = calendars[path.row].id
            var ids = selection ?? Set(calendars.map(\.id))
            if ids.contains(id) { ids.remove(id) }
            else { ids.insert(id) }
            selection = ids
        }
        for visible in tableView.indexPathsForVisibleRows ?? [] {
            if let cell = tableView.cellForRow(at: visible) { configure(cell, at: visible) }
        }
    }

    private func configure(_ cell: UITableViewCell, at path: IndexPath) {
        var content = cell.defaultContentConfiguration()
        let included: Bool
        if path.section == 0 {
            content.text = String(localized: "All Calendars")
            included = selection == nil
        } else {
            let calendar = calendars[path.row]
            content.text = calendar.title
            content.secondaryText = calendar.account
            content.image = UIImage(systemName: "circle.fill")?.withTintColor(calendar.color.uiColor, renderingMode: .alwaysOriginal)
            included = selection?.contains(calendar.id) ?? true
        }
        cell.contentConfiguration = content
        cell.accessoryType = included ? .checkmark : .none
        if included { cell.accessibilityTraits.insert(.selected) }
        else { cell.accessibilityTraits.remove(.selected) }
    }
}

final class CalendarWallpaperPaletteRow: UIScrollView {
    private let swatches = UIStackView()

    init() {
        super.init(frame: .zero)
        accessibilityIdentifier = "wallpaper-calendar-palette"
        showsHorizontalScrollIndicator = false
        isDirectionalLockEnabled = true
        contentInsetAdjustmentBehavior = .never
        swatches.spacing = 4
        swatches.translatesAutoresizingMaskIntoConstraints = false
        addSubview(swatches)
        let height = heightAnchor.constraint(equalToConstant: 44)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            swatches.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
            swatches.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
            swatches.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
            swatches.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            swatches.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let overflows = contentSize.width > bounds.width
        if isScrollEnabled != overflows { isScrollEnabled = overflows }
    }

    func update(colors: [CalendarWallpaperSettings.Color], edit: @escaping (Int?) -> Void) {
        swatches.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, color) in colors.enumerated() {
            let title = String(localized: "Edit Color \(index + 1)")
            addSwatch("circle.fill", color: color.uiColor, title: title) { edit(index) }
        }
        addSwatch("plus.circle", color: nil, title: String(localized: "Add Color")) { edit(nil) }
    }

    private func addSwatch(_ symbol: String, color: UIColor?, title: String, action: @escaping () -> Void) {
        let button = UIButton(type: .system)
        let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 29))
        button.setImage(color.flatMap { image?.withTintColor($0, renderingMode: .alwaysOriginal) } ?? image, for: .normal)
        button.accessibilityLabel = title
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        swatches.addArrangedSubview(button)
    }
}
