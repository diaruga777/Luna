import EventKit
import PhotosUI
import UniformTypeIdentifiers
import UIKit

final class ReminderWallpaperPreview: UIViewController {
    private typealias Settings = ReminderWallpaperSettings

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
    private let tabs = UISegmentedControl(items: [
        String(localized: "Reminders"), String(localized: "Appearance"), String(localized: "Background")
    ])
    private let controls = UIView()
    private var form: ReminderForm?
    private weak var cropZoom: UISlider?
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
        title = String(localized: "Reminder Wallpaper")
        view.backgroundColor = RemindersStyle.paper
        photo = ReminderWallpaperPhoto.load()
        configureLayout()

        let automations = UIBarButtonItem(image: UIImage(systemName: "gearshape"), primaryAction: UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(ReminderAutomationSettings(), animated: true)
        })
        automations.accessibilityLabel = String(localized: "Automations")
        navigationItem.leftBarButtonItem = automations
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
        showControls()
        reloadList()
    }

    private func configureLayout() {
        let previewArea = UIView()
        previewArea.translatesAutoresizingMaskIntoConstraints = false
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imageView.layer.cornerRadius = 18
        imageView.layer.cornerCurve = .continuous
        imageView.layer.borderWidth = 1 / traitCollection.displayScale
        imageView.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        imageView.clipsToBounds = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = String(localized: "Reminder wallpaper preview")
        previewArea.addSubview(imageView)
        imageView.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(panPhoto(_:))))
        imageView.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(zoomPhoto(_:))))

        status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true
        status.textColor = .secondaryLabel
        status.textAlignment = .center
        status.numberOfLines = 0
        status.isHidden = true
        tabs.selectedSegmentIndex = 0
        tabs.addAction(UIAction { [weak self] _ in self?.showControls() }, for: .valueChanged)
        tabs.accessibilityIdentifier = "wallpaper-tabs"
        let panel = UIStackView(arrangedSubviews: [status, tabs, controls])
        panel.axis = .vertical
        panel.spacing = 8
        panel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(previewArea)
        view.addSubview(panel)
        let guide = view.safeAreaLayoutGuide
        let previewHeight = previewArea.heightAnchor.constraint(equalTo: guide.heightAnchor, multiplier: 0.54)
        previewHeight.priority = .defaultHigh
        let panelWidth = panel.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -32)
        panelWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            previewArea.topAnchor.constraint(equalTo: guide.topAnchor),
            previewArea.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            previewArea.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            previewArea.heightAnchor.constraint(lessThanOrEqualToConstant: 490),
            previewHeight,
            imageView.centerXAnchor.constraint(equalTo: previewArea.centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: previewArea.centerYAnchor),
            imageView.widthAnchor.constraint(equalTo: imageView.heightAnchor, multiplier: pixels.width / pixels.height),
            imageView.widthAnchor.constraint(lessThanOrEqualTo: previewArea.widthAnchor, constant: -32),
            imageView.heightAnchor.constraint(equalTo: previewArea.heightAnchor, constant: -22),
            panel.topAnchor.constraint(equalTo: previewArea.bottomAnchor),
            panel.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            panel.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            panel.widthAnchor.constraint(lessThanOrEqualToConstant: 530),
            panelWidth
        ])
    }

    @objc private func remindersChanged() {
        if tabs.selectedSegmentIndex == 0 { showControls() }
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
        let previewPixels = CGSize(width: 420, height: 420 * pixels.height / pixels.width)
        let canCrop = settings.background == .photo && photo != nil
        imageView.image = ReminderWallpaper.render(wallpaperContent, pixels: previewPixels,
                                                  settings: settings, photo: photo, lockScreen: true)
        imageView.isUserInteractionEnabled = canCrop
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

    private func showControls() {
        form?.removeFromSuperview()
        let form = ReminderForm()
        self.form = form
        form.translatesAutoresizingMaskIntoConstraints = false
        controls.addSubview(form)
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: controls.topAnchor),
            form.leadingAnchor.constraint(equalTo: controls.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
            form.bottomAnchor.constraint(equalTo: controls.bottomAnchor)
        ])
        switch tabs.selectedSegmentIndex {
        case 1: addAppearanceControls(to: form)
        case 2: addBackgroundControls(to: form)
        default: addListControls(to: form)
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

        let sortChoices = ReminderOrder.allCases.map { ($0, $0.label) }
        form.add(String(localized: "Sort By"),
                 menu("wallpaper-order", choices: sortChoices, selected: settings.order ?? store.reminderOrder) {
            [weak self] order in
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
            }
        }
        let metadata = UIStackView(arrangedSubviews: toggles)
        metadata.axis = .vertical
        form.add(String(localized: "Show Details"), metadata)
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
        form.add(String(localized: "Font"), menu("wallpaper-font", choices: Settings.Typeface.allCases.map { ($0, $0.label) },
                                                selected: settings.typeface) { [weak self] value in
            self?.change { $0.typeface = value }
        })
        form.add(String(localized: "Text Size"),
                 menu("wallpaper-text-size", choices: Settings.TextSize.allCases.map { ($0, $0.label) },
                      selected: settings.textSize) { [weak self] value in
            self?.change { $0.textSize = value }
        })
        form.add(String(localized: "Bullet"),
                 menu("wallpaper-bullet", choices: Settings.Bullet.allCases.map { ($0, $0.label) },
                      selected: settings.rowStyle) { [weak self] value in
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
        form.add(String(localized: "Type"),
                 menu("wallpaper-background", choices: Settings.Background.allCases.map { ($0, $0.label) },
                      selected: settings.background, tracksSelection: false) { [weak self] value in
            guard let self else { return }
            if value == .photo, photo == nil {
                pickPhoto()
                return
            }
            pendingPhoto = nil
            change { $0.background = value }
            showControls()
        })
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

    private func menu<Value: Equatable>(_ id: String, choices: [(Value, String)], selected: Value,
                                        missingTitle: String = "", tracksSelection: Bool = true,
                                        subtitle: ((Value) -> String?)? = nil,
                                        select: @escaping (Value) -> Void) -> UIButton {
        let button = ReminderForm.menuButton(id: id)
        button.configuration?.title = choices.first(where: { $0.0 == selected })?.1 ?? missingTitle
        button.changesSelectionAsPrimaryAction = tracksSelection
        if tracksSelection { button.configuration?.image = nil }
        button.menu = UIMenu(options: tracksSelection ? .singleSelection : [], children: choices.map { value, label in
            UIAction(title: label, subtitle: subtitle?(value), state: value == selected ? .on : .off) { _ in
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
            present(picker, animated: true)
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
        present(picker, animated: true)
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

extension ReminderWallpaperPreview: UIColorPickerViewControllerDelegate, PHPickerViewControllerDelegate {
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
                    if tabs.selectedSegmentIndex == 2 { showControls() }
                } catch {
                    presentReminderError(error)
                }
            }
        }
    }
}
