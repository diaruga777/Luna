import UIKit

final class DailyWallpaperTagsViewController: UIViewController, UISearchBarDelegate {
    private var selected: Set<String>
    private let onChange: (Set<String>) -> Void
    private let search = UISearchBar()
    private let rows = UIStackView()
    private let status = UILabel()
    private let retry = UIButton(configuration: .tinted())
    private var tags: [String] = []
    private var layoutWidth: CGFloat = 0
    private var hasLoadedTags = false
    private var fetchTask: Task<Void, Never>?

    init(selected: Set<String>, onChange: @escaping (Set<String>) -> Void) {
        self.selected = selected
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(selected:onChange:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Fact Tags")
        search.placeholder = String(localized: "Search Tags")
        search.searchBarStyle = .minimal
        search.delegate = self

        rows.axis = .vertical
        rows.spacing = 8
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        status.textColor = .secondaryLabel
        status.numberOfLines = 0
        retry.configuration?.title = String(localized: "Try Again")
        retry.addAction(UIAction { [weak self] _ in self?.loadTags() }, for: .primaryActionTriggered)

        let form = ReminderForm(header: search)
        form.backgroundColor = .systemGroupedBackground
        form.add(row: rows)
        form.add(row: status)
        form.add(row: retry)
        view = form
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            (self: DailyWallpaperTagsViewController, _) in self.updateRows()
        }
        loadTags()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = rows.bounds.width
        guard width > 0, layoutWidth != width else { return }
        layoutWidth = width
        updateRows()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        updateRows()
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    private func loadTags() {
        retry.isHidden = true
        hasLoadedTags = false
        status.isHidden = false
        status.text = String(localized: "Loading tags…")
        fetchTask?.cancel()
        fetchTask = Task { [weak self] in
            do {
                let availableTags = try await DailyWallpaperBlurb.fetchTags()
                guard let self, !Task.isCancelled else { return }
                let selection = selected
                tags = Set(availableTags).union(selection).sorted { left, right in
                    if selection.contains(left) != selection.contains(right) { return selection.contains(left) }
                    return left.localizedStandardCompare(right) == .orderedAscending
                }
                hasLoadedTags = true
                updateRows()
            } catch {
                guard let self, !Task.isCancelled else { return }
                tags = selected.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                status.text = String(localized: "Couldn’t load tags.")
                retry.isHidden = false
                updateRows()
            }
        }
    }

    private func updateRows() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard layoutWidth > 0 else { return }
        let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = tags.filter { query.isEmpty || $0.localizedStandardContains(query) }
        if hasLoadedTags {
            status.text = filtered.isEmpty ? String(localized: "No matching tags") : nil
            status.isHidden = status.text == nil
        }
        var row: UIStackView?
        var usedWidth: CGFloat = 0
        for tag in filtered {
            let pill = makePill(tag)
            let width = min(layoutWidth, ceil(pill.intrinsicContentSize.width))
            if row == nil || usedWidth + rows.spacing + width > layoutWidth {
                let next = UIStackView()
                next.spacing = rows.spacing
                let leading = UIStackView(arrangedSubviews: [next])
                leading.axis = .vertical
                leading.alignment = .leading
                rows.addArrangedSubview(leading)
                row = next
                usedWidth = 0
            }
            pill.widthAnchor.constraint(equalToConstant: width).isActive = true
            row?.addArrangedSubview(pill)
            usedWidth += usedWidth == 0 ? width : rows.spacing + width
        }
    }

    private func makePill(_ tag: String) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = tag.capitalized
        configuration.cornerStyle = .capsule
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.contentInsets = .init(top: 8, leading: 14, bottom: 8, trailing: 14)
        let font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = font
            return attributes
        }
        let pill = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] action in
            guard let self, let button = action.sender as? UIButton else { return }
            if selected.contains(tag) { selected.remove(tag) }
            else { selected.insert(tag) }
            button.isSelected = selected.contains(tag)
            onChange(selected)
        })
        pill.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        pill.configurationUpdateHandler = { button in
            button.configuration?.baseBackgroundColor = button.isSelected ? .tintColor : .secondarySystemFill
            button.configuration?.baseForegroundColor = button.isSelected ? .tintColor : .label
            if button.isSelected { button.accessibilityTraits.insert(.selected) }
            else { button.accessibilityTraits.remove(.selected) }
        }
        pill.isSelected = selected.contains(tag)
        pill.setNeedsUpdateConfiguration()
        return pill
    }
}
