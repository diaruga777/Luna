import EventKit
import PhotosUI
import UniformTypeIdentifiers
import UIKit

final class ReminderWallpaperPreview: UIViewController {
    private typealias Settings = ReminderWallpaperSettings

    private enum Panel {
        case reminders, appearance, background

        var title: String {
            switch self {
            case .reminders: return String(localized: "Reminders")
            case .appearance: return String(localized: "Appearance")
            case .background: return String(localized: "Background")
            }
        }
    }

    private let store: ReminderStore
    private let pixels: CGSize
    private var settings: Settings
    private var photo: UIImage?
    private var list: ReminderWallpaper.List?
    private var rows: [ReminderWallpaper.Row] = []
    private var loadTask: Task<Void, Never>?
    private var urgencyTimer: Timer?

    private let imageView = UIImageView()
    private let status = UILabel()
    private var pendingPhoto: UUID?
    private let stage = UIView()
    private let editRegions = UIView()
    private var compactPreview: NSLayoutConstraint!
    private var fullPreview: NSLayoutConstraint!
    private var cropGestures: [UIGestureRecognizer] = []
    private weak var panelController: UIViewController?
    private var panel: Panel?
    private weak var cropZoom: UISlider?
    private weak var metadataPlacementGroup: UIStackView?
    private var colorSetting: WritableKeyPath<Settings, Settings.Color>?
    private lazy var cropActions = [
        cropAction(String(localized: "Move Photo Left"), x: -1, y: 0),
        cropAction(String(localized: "Move Photo Right"), x: 1, y: 0),
        cropAction(String(localized: "Move Photo Up"), x: 0, y: -1),
        cropAction(String(localized: "Move Photo Down"), x: 0, y: 1)
    ]

    init(store: ReminderStore, screen: UIScreen) {
        self.store = store
        pixels = ReminderWallpaper.portraitPixels(for: screen)
        settings = Settings.load() ?? Settings()
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(store:screen:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Wallpaper")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .secondarySystemGroupedBackground
        photo = ReminderWallpaperPhoto.load()
        configureLayout()

        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .action, primaryAction: UIAction { [weak self] _ in
            self?.share()
        })
        navigationItem.rightBarButtonItem?.accessibilityLabel = String(localized: "Share Wallpaper")

        NotificationCenter.default.addObserver(self, selector: #selector(remindersChanged),
                                               name: .EKEventStoreChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(remindersChanged),
                                               name: ReminderChangeNotifications.didCommit, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(remindersChanged),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(timeChanged),
                                               name: UIApplication.significantTimeChangeNotification, object: nil)
        reloadList()
    }

    private func configureLayout() {
        stage.translatesAutoresizingMaskIntoConstraints = false
        stage.layer.cornerRadius = 32
        stage.layer.cornerCurve = .continuous
        stage.layer.shadowColor = UIColor.black.cgColor
        stage.layer.shadowOpacity = 0.19
        stage.layer.shadowRadius = 24
        stage.layer.shadowOffset = CGSize(width: 0, height: 9)
        stage.backgroundColor = RemindersStyle.night
        view.addSubview(stage)

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imageView.layer.cornerRadius = stage.layer.cornerRadius
        imageView.layer.cornerCurve = .continuous
        imageView.clipsToBounds = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = String(localized: "Reminder wallpaper preview")
        stage.addSubview(imageView)

        cropGestures = [
            UIPanGestureRecognizer(target: self, action: #selector(panPhoto(_:))),
            UIPinchGestureRecognizer(target: self, action: #selector(zoomPhoto(_:)))
        ]
        for gesture in cropGestures { stage.addGestureRecognizer(gesture) }

        editRegions.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(editRegions)
        let outline = UIButton(primaryAction: UIAction { [weak self] _ in self?.openPanel(.reminders) })
        outline.translatesAutoresizingMaskIntoConstraints = false
        outline.layer.cornerRadius = 14
        outline.layer.cornerCurve = .continuous
        outline.layer.borderWidth = 1.5
        outline.layer.borderColor = UIColor.white.withAlphaComponent(0.68).cgColor
        outline.isAccessibilityElement = false
        editRegions.addSubview(outline)

        let list = editButton(.reminders, symbol: "list.bullet", id: "wallpaper-edit-reminders")
        let appearance = editButton(.appearance, symbol: "textformat", id: "wallpaper-edit-appearance")
        let background = editButton(.background, symbol: "photo", id: "wallpaper-edit-background")
        let listActions = UIStackView(arrangedSubviews: [list, appearance])
        listActions.distribution = .fillEqually
        listActions.spacing = 6
        listActions.translatesAutoresizingMaskIntoConstraints = false
        editRegions.addSubview(listActions)
        editRegions.addSubview(background)

        status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true
        status.textColor = .white
        status.textAlignment = .center
        status.numberOfLines = 0
        status.isHidden = true
        status.translatesAutoresizingMaskIntoConstraints = false
        stage.insertSubview(status, belowSubview: editRegions)

        let guide = view.safeAreaLayoutGuide
        fullPreview = stage.heightAnchor.constraint(equalTo: guide.heightAnchor, constant: -28)
        compactPreview = stage.heightAnchor.constraint(equalTo: guide.heightAnchor, multiplier: 0.52)
        fullPreview.priority = .defaultHigh
        compactPreview.priority = .defaultHigh
        let bodyStart = UILayoutGuide()
        editRegions.addLayoutGuide(bodyStart)
        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: guide.topAnchor, constant: 10),
            stage.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            stage.widthAnchor.constraint(equalTo: stage.heightAnchor, multiplier: pixels.width / pixels.height),
            stage.widthAnchor.constraint(lessThanOrEqualTo: guide.widthAnchor, constant: -24),
            stage.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            stage.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor, constant: -10),
            fullPreview,
            imageView.topAnchor.constraint(equalTo: stage.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            editRegions.topAnchor.constraint(equalTo: stage.topAnchor),
            editRegions.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
            editRegions.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            editRegions.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            bodyStart.topAnchor.constraint(equalTo: editRegions.topAnchor),
            bodyStart.leadingAnchor.constraint(equalTo: editRegions.leadingAnchor),
            bodyStart.widthAnchor.constraint(equalToConstant: 0),
            bodyStart.heightAnchor.constraint(equalTo: editRegions.heightAnchor, multiplier: 0.33),
            outline.topAnchor.constraint(equalTo: bodyStart.bottomAnchor),
            outline.heightAnchor.constraint(equalTo: editRegions.heightAnchor, multiplier: 0.42),
            outline.leadingAnchor.constraint(equalTo: editRegions.leadingAnchor, constant: 12),
            outline.trailingAnchor.constraint(equalTo: editRegions.trailingAnchor, constant: -12),
            listActions.bottomAnchor.constraint(equalTo: outline.topAnchor, constant: -4),
            listActions.leadingAnchor.constraint(equalTo: outline.leadingAnchor),
            listActions.trailingAnchor.constraint(equalTo: outline.trailingAnchor),
            background.centerXAnchor.constraint(equalTo: editRegions.centerXAnchor),
            background.bottomAnchor.constraint(equalTo: editRegions.bottomAnchor, constant: -19),
            background.widthAnchor.constraint(lessThanOrEqualTo: editRegions.widthAnchor, constant: -24),
            status.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 20),
            status.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -20)
        ])
    }

    private func editButton(_ panel: Panel, symbol: String, id: String) -> UIButton {
        var configuration = UIButton.Configuration.glass()
        configuration.title = panel.title
        configuration.image = UIImage(systemName: symbol)
        configuration.imagePadding = 5
        configuration.buttonSize = .small
        configuration.titleLineBreakMode = .byTruncatingTail
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.openPanel(panel)
        })
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.accessibilityIdentifier = id
        return button
    }

    @objc private func remindersChanged() {
        if panel == .reminders { showControls() }
        reloadList()
    }

    @objc private func timeChanged() { updateRows() }

    private func reloadList() {
        loadTask?.cancel()
        loadTask = nil
        status.isHidden = true
        guard ReminderStore.authorization == .fullAccess else {
            list = nil
            updateRows()
            return
        }
        loadTask = Task { [weak self, store, listID = settings.listID] in
            do {
                let loaded = try await ReminderWallpaper.load(listID: listID, from: store)
                guard !Task.isCancelled, let self else { return }
                loadTask = nil
                list = loaded
                updateRows()
            } catch {
                guard !Task.isCancelled, let self else { return }
                loadTask = nil
                list = nil
                status.text = error.localizedDescription
                status.isHidden = false
                updateRows()
            }
        }
        updatePreview()
    }

    private func updateRows() {
        let order = settings.order ?? store.reminderOrder
        let now = Date.now
        rows = list?.rows(using: settings, order: order, now: now) ?? []
        urgencyTimer?.invalidate()
        urgencyTimer = nil
        if let list, let nextChange = order.nextSoonChange(for: list.reminders, after: now, calendar: .current) {
            let timer = Timer(fire: nextChange, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRows() }
            }
            RunLoop.main.add(timer, forMode: .default)
            urgencyTimer = timer
        }
        updatePreview()
    }

    private var wallpaperContent: ReminderWallpaper.Content? {
        list.map { .reminders($0.heading, rows, total: $0.reminders.count) }
    }

    private func updatePreview() {
        let previewPixels = CGSize(width: 640, height: 640 * pixels.height / pixels.width)
        let canCrop = settings.background == .photo && photo != nil
        imageView.image = ReminderWallpaper.render(wallpaperContent, pixels: previewPixels,
                                                  settings: settings, photo: photo, lockScreen: true)
        cropGestures.forEach { $0.isEnabled = canCrop }
        imageView.accessibilityValue = list.map { list in
            let titles = rows.prefix(settings.rowLimit).map(\.title)
            return ([list.heading] + titles).joined(separator: ", ")
        }
        imageView.accessibilityCustomActions = canCrop ? cropActions : nil
        navigationItem.rightBarButtonItem?.isEnabled = list != nil && loadTask == nil
            && (settings.background != .photo || canCrop)
    }

    private func change(updateRows: Bool = false, photoChanged: Bool = false, _ update: (inout Settings) -> Void) {
        update(&settings)
        saveSettings(photoChanged: photoChanged)
        if updateRows { self.updateRows() }
        else { updatePreview() }
    }

    private func saveSettings(photoChanged: Bool = false) {
        guard photoChanged || Settings.load() != settings else { return }
        do {
            try Settings.save(settings)
            ReminderChangeNotifications.wallpaperDidChange()
        } catch { presentReminderError(error) }
    }

    private func share() {
        guard let content = wallpaperContent else { return }
        do {
            let data = try ReminderWallpaper.png(content, pixels: pixels, settings: settings, photo: photo)
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            let file = folder.appending(path: "Luna Reminders.png")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do { try data.write(to: file, options: .atomic) }
            catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            let activity = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            activity.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
            activity.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: folder) }
            present(activity, animated: true)
        } catch {
            presentReminderError(error)
        }
    }

    private func openPanel(_ panel: Panel) {
        guard presentedViewController == nil else { return }
        let controller = UIViewController()
        controller.title = panel.title
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction {
            [weak self] _ in
            self?.dismiss(animated: true) { self?.closePanel() }
        })
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .pageSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        navigation.sheetPresentationController?.largestUndimmedDetentIdentifier = .medium
        navigation.sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        navigation.sheetPresentationController?.delegate = self
        panelController = controller
        self.panel = panel
        showControls()
        present(navigation, animated: true)
        setPreviewCompact(true)
    }

    private func closePanel() {
        panel = nil
        panelController = nil
        setPreviewCompact(false)
    }

    private func setPreviewCompact(_ compact: Bool) {
        editRegions.isHidden = compact
        fullPreview.isActive = !compact
        compactPreview.isActive = compact
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.3) {
            self.view.layoutIfNeeded()
        }
    }

    private func showControls() {
        guard let panel, let panelController else { return }
        let form = ReminderForm()
        form.backgroundColor = .clear
        panelController.view = form
        switch panel {
        case .reminders: addListControls(to: form)
        case .appearance: addAppearanceControls(to: form)
        case .background: addBackgroundControls(to: form)
        }
    }

    private func addListControls(to form: ReminderForm) {
        switch ReminderStore.authorization {
        case .fullAccess:
            let calendars = store.lists
            let listChoices = [(nil as String?, String(localized: "Default List"))]
                + calendars.map { (Optional($0.calendarIdentifier), $0.title) }
            let accounts = Dictionary(uniqueKeysWithValues: calendars.map { ($0.calendarIdentifier, $0.source.title) })
            form.add(String(localized: "List"), menu("wallpaper-list", choices: listChoices, selected: settings.listID,
                                                    missingTitle: String(localized: "List Unavailable"), subtitle: { id in
                id.flatMap { accounts[$0] }
            }, image: { id in
                id.flatMap { ReminderListProfiles.profile(for: $0).iconImage }
            }) { [weak self] id in
                guard let self else { return }
                list = nil
                rows = []
                change { $0.listID = id }
                reloadList()
            })
        case .notDetermined:
            form.add(row: button(String(localized: "Allow Reminders Access"), image: "list.bullet") { [weak self] in
                self?.requestAccess()
            })
        case .denied:
            form.add(row: ReminderForm.label(String(localized: "Allow Reminders access to preview your lists.")))
            form.add(row: button(String(localized: "Open Settings"), image: "gear") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            })
        default:
            form.add(row: ReminderForm.label(String(localized: "Reminders access is unavailable.")))
        }

        let sortChoices: [(ReminderOrder, String, String)] = [
            (.automatic, String(localized: "Due Soon"), "sparkle"),
            (.due, ReminderOrder.due.label, "calendar"),
            (.newest, String(localized: "Newest"), "clock"),
            (.title, ReminderOrder.title.label, "textformat.abc"),
            (.priority, ReminderOrder.priority.label, "exclamationmark.2")
        ]
        form.add(String(localized: "Sort By"), choiceCards("wallpaper-order", choices: sortChoices,
                 selected: settings.order ?? store.reminderOrder) { [weak self] order in
            self?.change(updateRows: true) { $0.order = order }
        })

        let maximum = String(localized: "Maximum Rows")
        let stepper = UIStepper()
        stepper.minimumValue = Double(Settings.rowRange.lowerBound)
        stepper.maximumValue = Double(Settings.rowRange.upperBound)
        stepper.value = Double(settings.rowLimit)
        stepper.accessibilityIdentifier = "wallpaper-rows"
        stepper.accessibilityLabel = maximum
        let value = ReminderForm.label(settings.rowLimit.formatted())
        value.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .medium)
        stepper.addAction(UIAction { [weak self, weak stepper, weak value] _ in
            guard let stepper else { return }
            let count = Int(stepper.value)
            value?.text = count.formatted()
            self?.change { $0.rowLimit = count }
        }, for: .valueChanged)
        let row = UIStackView(arrangedSubviews: [value, stepper])
        row.alignment = .center
        row.spacing = 16
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        form.add(maximum, row)

        let toggles = Settings.Metadata.allCases.map { field in
            toggle(field.label, id: "wallpaper-\(field.rawValue)", isOn: settings.metadata.contains(field)) {
                [weak self] isOn in
                self?.change(updateRows: true) {
                    if isOn { $0.metadata.insert(field) }
                    else { $0.metadata.remove(field) }
                }
                self?.updateMetadataPlacement()
            }
        }
        let metadata = UIStackView(arrangedSubviews: toggles)
        metadata.axis = .vertical
        form.add(String(localized: "Show Details"), metadata)
        let placement = segments("wallpaper-metadata-placement", choices: Settings.MetadataPlacement.allCases,
                                 selected: settings.metadataPlacement ?? .below, label: { $0.label }) { [weak self] value in
            self?.change { $0.metadataPlacement = value }
        }
        placement.accessibilityLabel = String(localized: "Detail Position")
        let placementGroup = UIStackView(arrangedSubviews: [ReminderForm.label(String(localized: "Detail Position")), placement])
        placementGroup.axis = .vertical
        placementGroup.spacing = 8
        metadataPlacementGroup = placementGroup
        form.add(row: placementGroup)
        updateMetadataPlacement()
    }

    private func updateMetadataPlacement() {
        metadataPlacementGroup?.isHidden = settings.metadata.isEmpty
    }

    private func requestAccess() {
        Task { [weak self, store] in
            do {
                try await store.requireAccess()
            } catch where ReminderStore.authorization == .notDetermined {
                self?.presentReminderError(error)
            } catch {
                // The access controls show how to recover after a denial.
            }
            self?.remindersChanged()
        }
    }

    private func addAppearanceControls(to form: ReminderForm) {
        form.add(String(localized: "Font"), choiceCards("wallpaper-font",
                 choices: Settings.Typeface.allCases.map { ($0, $0.label, "Aa") },
                 selected: settings.typeface, sampleFont: { $0.font(24, weight: .semibold, heading: true) }) {
            [weak self] value in self?.change { $0.typeface = value }
        })
        form.add(String(localized: "Text Size"), segments("wallpaper-text-size", choices: Settings.TextSize.allCases,
                 selected: settings.textSize, label: { String($0.rawValue) }) { [weak self] value in
            self?.change { $0.textSize = value }
        })
        form.add(String(localized: "Bullet"), segments("wallpaper-bullet", choices: Settings.Bullet.allCases,
                 selected: settings.rowStyle, label: { $0.label }) { [weak self] value in
            self?.change { $0.rowStyle = value }
        })
        form.add(row: colorButton(String(localized: "Text Color"), setting: \.textColor))
        form.add(row: colorButton(String(localized: "Accent Color"), setting: \.accentColor))
        form.add(row: toggle(String(localized: "Show List Name"), id: "wallpaper-heading", isOn: settings.showHeading) {
            [weak self] value in self?.change { $0.showHeading = value }
        })
        form.add(row: toggle(String(localized: "Show Dividers"), id: "wallpaper-dividers", isOn: settings.showDividers) {
            [weak self] value in self?.change { $0.showDividers = value }
        })
    }

    private func addBackgroundControls(to form: ReminderForm) {
        let background = segments("wallpaper-background", choices: Settings.Background.allCases,
                                  selected: settings.background, label: { $0.label }) { [weak self] value in
            guard let self else { return }
            if value == .photo, photo == nil {
                showControls()
                pickPhoto()
                return
            }
            pendingPhoto = nil
            change { $0.background = value }
            showControls()
        }
        background.accessibilityLabel = String(localized: "Background Type")
        form.add(row: background)
        switch settings.background {
        case .solid:
            form.add(row: colorButton(String(localized: "Background Color"), setting: \.firstColor))
        case .gradient:
            form.add(row: colorButton(String(localized: "Start Color"), setting: \.firstColor))
            form.add(row: colorButton(String(localized: "End Color"), setting: \.secondColor))
        case .photo:
            form.add(row: button(photo == nil ? String(localized: "Choose Photo") : String(localized: "Change Photo"),
                                 image: "photo") { [weak self] in self?.pickPhoto() })
            guard photo != nil else { return }
            let hint = UILabel()
            hint.text = String(localized: "Drag or pinch the preview to crop.")
            hint.font = .preferredFont(forTextStyle: .footnote)
            hint.adjustsFontForContentSizeCategory = true
            hint.textColor = .secondaryLabel
            hint.numberOfLines = 0
            form.add(row: hint)
            let zoom = String(localized: "Zoom")
            let slider = slider(zoom, range: Settings.Crop.zoomRange, initial: settings.crop.zoom) { [weak self] value in
                self?.change { $0.crop.zoom = value }
            }
            cropZoom = slider
            form.add(zoom, slider)
            form.add(row: button(String(localized: "Reset Crop"), image: "arrow.counterclockwise") { [weak self] in
                self?.change { $0.crop = Settings.Crop() }
                self?.cropZoom?.value = 1
            })
            let dim = String(localized: "Dim Photo")
            form.add(dim, self.slider(dim, range: 0...0.8, initial: settings.photoShade) { [weak self] value in
                self?.change { $0.photoShade = value }
            })
        }
    }

    private func segments<Value: Equatable>(_ id: String, choices: [Value], selected: Value,
                                            label: (Value) -> String,
                                            select: @escaping (Value) -> Void) -> UISegmentedControl {
        let control = UISegmentedControl(items: choices.map(label))
        control.selectedSegmentIndex = choices.firstIndex(of: selected) ?? 0
        control.accessibilityIdentifier = id
        control.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        control.addAction(UIAction { [weak control] _ in
            guard let index = control?.selectedSegmentIndex, choices.indices.contains(index) else { return }
            select(choices[index])
        }, for: .valueChanged)
        return control
    }

    private func choiceCards<Value: Equatable>(_ id: String, choices: [(Value, String, String)], selected: Value,
                                               sampleFont: ((Value) -> UIFont)? = nil,
                                               select: @escaping (Value) -> Void) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        stack.accessibilityIdentifier = id
        let columns = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 1 : (sampleFont == nil ? 3 : 2)
        var buttons: [UIButton] = []
        for (index, (value, label, sample)) in choices.enumerated() {
            var configuration = UIButton.Configuration.tinted()
            configuration.cornerStyle = .large
            configuration.baseForegroundColor = RemindersStyle.accent
            configuration.title = sampleFont == nil ? label : sample
            configuration.subtitle = sampleFont == nil ? nil : label
            configuration.titleAlignment = .center
            configuration.titleLineBreakMode = .byWordWrapping
            configuration.imagePlacement = .top
            configuration.imagePadding = 5
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 4, bottom: 10, trailing: 4)
            if let sampleFont {
                configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                    var attributes = attributes
                    attributes.font = sampleFont(value)
                    return attributes
                }
            } else {
                configuration.image = UIImage(systemName: sample)
                configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                    var attributes = attributes
                    attributes.font = .preferredFont(forTextStyle: .footnote)
                    return attributes
                }
            }
            let button = UIButton(configuration: configuration)
            button.accessibilityLabel = label
            button.accessibilityIdentifier = "\(id)-\(index)"
            button.isSelected = value == selected
            button.configurationUpdateHandler = { button in
                button.configuration?.background.strokeColor = button.isSelected ? RemindersStyle.accent : .clear
                button.configuration?.background.strokeWidth = 1.5
            }
            buttons.append(button)
        }
        for (index, button) in buttons.enumerated() {
            button.addAction(UIAction { [weak stack, weak button] _ in
                stack?.arrangedSubviews.compactMap { $0 as? UIStackView }.flatMap(\.arrangedSubviews)
                    .compactMap { $0 as? UIButton }.forEach { $0.isSelected = $0 === button }
                select(choices[index].0)
            }, for: .touchUpInside)
        }
        for start in stride(from: 0, to: buttons.count, by: columns) {
            let row = UIStackView(arrangedSubviews: Array(buttons[start..<min(start + columns, buttons.count)]))
            row.spacing = 8
            row.distribution = .fillEqually
            stack.addArrangedSubview(row)
        }
        return stack
    }

    private func menu<Value: Equatable>(_ id: String, choices: [(Value, String)], selected: Value,
                                        missingTitle: String = "", tracksSelection: Bool = true,
                                        subtitle: ((Value) -> String?)? = nil,
                                        image: ((Value) -> UIImage?)? = nil,
                                        select: @escaping (Value) -> Void) -> UIButton {
        let button = ReminderForm.menuButton(id: id)
        button.configuration?.title = choices.first(where: { $0.0 == selected })?.1 ?? missingTitle
        button.changesSelectionAsPrimaryAction = tracksSelection
        if tracksSelection { button.configuration?.image = nil }
        button.menu = UIMenu(options: tracksSelection ? .singleSelection : [], children: choices.map { value, label in
            UIAction(title: label, subtitle: subtitle?(value), image: image?(value),
                     state: value == selected ? .on : .off) { _ in
                select(value)
            }
        })
        return button
    }

    private func toggle(_ label: String, id: String, isOn: Bool, change: @escaping (Bool) -> Void) -> UIView {
        let control = UISwitch()
        control.isOn = isOn
        control.addAction(UIAction { [weak control] _ in
            if let control { change(control.isOn) }
        }, for: .valueChanged)
        return ReminderForm.toggle(label, control: control, id: id)
    }

    private func button(_ title: String, image: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = title
        configuration.image = UIImage(systemName: image)
        configuration.imagePadding = 9
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.contentHorizontalAlignment = .leading
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func slider(_ label: String, range: ClosedRange<CGFloat>, initial: CGFloat,
                        change: @escaping (CGFloat) -> Void) -> UISlider {
        let slider = UISlider()
        slider.accessibilityLabel = label
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(initial)
        slider.addAction(UIAction { [weak slider] _ in
            if let slider { change(CGFloat(slider.value)) }
        }, for: .valueChanged)
        return slider
    }

    private func colorButton(_ title: String, setting: WritableKeyPath<Settings, Settings.Color>) -> UIButton {
        let button = button(title, image: "circle.fill") { [weak self] in
            guard let self else { return }
            colorSetting = setting
            let picker = UIColorPickerViewController()
            picker.delegate = self
            picker.supportsAlpha = false
            picker.selectedColor = settings[keyPath: setting].uiColor
            picker.sheetPresentationController?.detents = [.medium(), .large()]
            panelController?.present(picker, animated: true)
        }
        let color = settings[keyPath: setting].uiColor
        button.configuration?.image = UIImage(systemName: "circle.fill")?
            .withTintColor(color, renderingMode: .alwaysOriginal)
        return button
    }

    private func pickPhoto() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        panelController?.present(picker, animated: true)
    }

    private func cropAction(_ name: String, x: CGFloat, y: CGFloat) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: name) { [weak self] _ in
            guard let self, let photo else { return false }
            let frame = imageView.bounds
            let shift = CGPoint(x: x * frame.width * 0.1, y: y * frame.height * 0.1)
            change { $0.crop.pan(by: shift, image: photo.size, in: frame) }
            return true
        }
    }

    @objc private func panPhoto(_ recognizer: UIPanGestureRecognizer) {
        guard let photo else { return }
        if recognizer.state == .changed {
            settings.crop.pan(by: recognizer.translation(in: imageView), image: photo.size, in: imageView.bounds)
            recognizer.setTranslation(.zero, in: imageView)
            updatePreview()
        } else if recognizer.state == .ended || recognizer.state == .cancelled {
            saveSettings()
        }
    }

    @objc private func zoomPhoto(_ recognizer: UIPinchGestureRecognizer) {
        if recognizer.state == .changed {
            let range = Settings.Crop.zoomRange
            settings.crop.zoom = min(range.upperBound, max(range.lowerBound, settings.crop.zoom * recognizer.scale))
            recognizer.scale = 1
            cropZoom?.value = Float(settings.crop.zoom)
            updatePreview()
        } else if recognizer.state == .ended || recognizer.state == .cancelled {
            saveSettings()
        }
    }
}

extension ReminderWallpaperPreview: UIColorPickerViewControllerDelegate, PHPickerViewControllerDelegate,
                                   UISheetPresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        closePanel()
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        guard let colorSetting else { return }
        change { $0[keyPath: colorSetting] = Settings.Color(color) }
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        showControls()
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }
        let request = UUID()
        pendingPhoto = request
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, _ in
            let data = url.flatMap(ReminderWallpaperPhoto.prepare)
            Task { @MainActor [weak self] in
                guard let self, pendingPhoto == request else { return }
                pendingPhoto = nil
                do {
                    guard let data, let image = UIImage(data: data) else { throw ReminderProblem.photoFailed }
                    try ReminderWallpaperPhoto.save(data)
                    photo = image
                    change(photoChanged: true) {
                        $0.background = .photo
                        $0.crop = Settings.Crop()
                    }
                    if panel == .background { showControls() }
                } catch {
                    presentReminderError(error)
                }
            }
        }
    }
}
