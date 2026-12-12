import EventKit
import PhotosUI
import UniformTypeIdentifiers
import UIKit

final class ReminderWallpaperPreview: UIViewController {
    private typealias Settings = ReminderWallpaperSettings

    private enum Panel {
        case content, appearance, background

        var title: String {
            switch self {
            case .content: return String(localized: "Content")
            case .appearance: return String(localized: "Appearance")
            case .background: return String(localized: "Background")
            }
        }
    }

    private let store: ReminderStore
    private let pixels: CGSize
    private let portraitWidth: CGFloat
    private var settings: Settings
    private var persistedSettings: Settings
    private var photo: UIImage?
    private var scribble: WallpaperScribble?
    private weak var scribbleThumbnail: UIImageView?
    private var list: ReminderWallpaper.List?
    private var rows: [ReminderWallpaper.Row] = []
    private var calendar: CalendarWallpaper?
    private var dailyText: String?
    private var calendarAuthorization: EKAuthorizationStatus?
    private var calendarChoices: [CalendarWallpaperStore.CalendarChoice] = []
    private var loadTask: Task<Void, Never>?
    private var previewTimer: Timer?

    private let imageView = UIImageView()
    private let shortcutsIcon = WallpaperShortcutsIndicator(image: nil)
    private let shortcutsGlow = WallpaperShortcutsGlow()
    private let status = UILabel()
    private enum ImageChoice { case background, scribble }
    private var imageChoice: ImageChoice?
    private var pendingImage: UUID?
    private var pendingTrigger = false
    private let stage = UIView()
    private let editRegions = UIView()
    private var compactPreview: NSLayoutConstraint!
    private var fullPreview: NSLayoutConstraint!
    private var cropGestures: [UIGestureRecognizer] = []
    private lazy var gradientGesture = WallpaperGradientGesture(target: self, action: #selector(editGradient(_:)))
    private lazy var dismissTap = UITapGestureRecognizer(target: self, action: #selector(dismissPanel))
    private let gradientHandles = [UIView(), UIView()]
    private var gradientSwapsFingers = false
    private weak var backgroundButton: UIButton?
    private let contentRegion = UIControl()
    private var contentSides: [NSLayoutConstraint] = []
    private weak var editContentButton: UIButton?
    private var emptyCalendarEditItem: UIBarButtonItem?
    private var thumbnailSettings: Settings?
    private weak var panelController: UIViewController?
    private var panel: Panel?
    private weak var metadataPlacementGroup: UIStackView?
    private var applyPickedColor: ((UIColor) -> Void)?
    private weak var textColorRow: WallpaperColorRow?
    private weak var accentColorRow: WallpaperColorRow?
    private lazy var cropActions = [
        cropAction(String(localized: "Move Photo Left"), x: -1, y: 0),
        cropAction(String(localized: "Move Photo Right"), x: 1, y: 0),
        cropAction(String(localized: "Move Photo Up"), x: 0, y: -1),
        cropAction(String(localized: "Move Photo Down"), x: 0, y: 1),
        zoomAction(String(localized: "Zoom In"), factor: 1.25),
        zoomAction(String(localized: "Zoom Out"), factor: 0.8)
    ]

    init(store: ReminderStore, screen: UIScreen) {
        self.store = store
        pixels = ReminderWallpaper.portraitPixels(for: screen)
        portraitWidth = ReminderWallpaper.portraitWidth(for: screen)
        let saved = Settings.load() ?? Settings()
        settings = saved
        persistedSettings = saved
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(store:screen:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Wallpaper")
        navigationItem.largeTitleDisplayMode = .never
        configureShortcutsButton()
        view.backgroundColor = .secondarySystemGroupedBackground
        photo = ReminderWallpaperPhoto.load()
        scribble = WallpaperScribble.load()
        configureLayout()

        NotificationCenter.default.addObserver(self, selector: #selector(eventStoreChanged),
                                               name: .EKEventStoreChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(eventStoreChanged),
                                               name: ReminderChangeNotifications.didCommit, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(eventStoreChanged),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(timeChanged),
                                               name: UIApplication.significantTimeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(timeChanged),
                                               name: .NSCalendarDayChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(finishPendingEdits),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        reloadContent()
    }

    private func configureShortcutsButton() {
        shortcutsIcon.image = UIImage(named: "ShortcutsAppIcon.png").map { thumbnail($0, side: 26) }
            ?? UIImage(systemName: "square.on.square")
        shortcutsIcon.translatesAutoresizingMaskIntoConstraints = false

        let button = UIButton(type: .system)
        button.addAction(UIAction { [weak self] _ in
            guard let self, presentedViewController == nil else { return }
            let shortcuts = WallpaperShortcutsViewController(mode: settings.mode)
            let navigation = UINavigationController(rootViewController: shortcuts)
            navigation.modalPresentationStyle = .pageSheet
            navigation.sheetPresentationController?.prefersGrabberVisible = true
            present(navigation, animated: true)
        }, for: .primaryActionTriggered)
        button.accessibilityLabel = String(localized: "Wallpaper Shortcuts")
        button.accessibilityIdentifier = "wallpaper-shortcuts"
        shortcutsGlow.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(shortcutsGlow)
        button.addSubview(shortcutsIcon)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
            shortcutsGlow.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            shortcutsGlow.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            shortcutsGlow.topAnchor.constraint(equalTo: button.topAnchor),
            shortcutsGlow.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            shortcutsIcon.widthAnchor.constraint(equalToConstant: 26),
            shortcutsIcon.heightAnchor.constraint(equalTo: shortcutsIcon.widthAnchor),
            shortcutsIcon.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            shortcutsIcon.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: button)
        NotificationCenter.default.addObserver(self, selector: #selector(updateShortcutsDiscovery),
                                               name: WallpaperShortcutsDiscovery.didUpdate, object: nil)
        updateShortcutsDiscovery()
    }

    @objc private func updateShortcutsDiscovery() {
        let hasNewShortcuts = !WallpaperShortcutsDiscovery.hasSeen
        shortcutsIcon.showsBadge = hasNewShortcuts
        shortcutsGlow.isHighlighted = hasNewShortcuts
        navigationItem.rightBarButtonItem?.customView?.accessibilityValue =
            hasNewShortcuts ? String(localized: "New") : nil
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
        for gesture in cropGestures {
            stage.addGestureRecognizer(gesture)
            gesture.delegate = self
            dismissTap.require(toFail: gesture)
        }
        stage.addGestureRecognizer(gradientGesture)
        stage.addGestureRecognizer(dismissTap)
        dismissTap.require(toFail: gradientGesture)
        dismissTap.isEnabled = false

        editRegions.translatesAutoresizingMaskIntoConstraints = false
        editRegions.tintAdjustmentMode = .normal
        stage.addSubview(editRegions)
        let openContent: UIActionHandler = { [weak self] _ in self?.openPanel(.content) }
        contentRegion.translatesAutoresizingMaskIntoConstraints = false
        contentRegion.layer.cornerRadius = 14
        contentRegion.layer.cornerCurve = .continuous
        contentRegion.layer.borderWidth = 1.5
        contentRegion.isAccessibilityElement = false
        contentRegion.addAction(UIAction(handler: openContent), for: .touchUpInside)
        editRegions.addSubview(contentRegion)

        var edit = UIButton.Configuration.glass()
        edit.cornerStyle = .capsule
        edit.title = String(localized: "Edit")
        edit.baseForegroundColor = .white
        edit.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 22, bottom: 5, trailing: 22)
        edit.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .preferredFont(forTextStyle: .footnote)
            return attributes
        }
        let editContent = UIButton(configuration: edit, primaryAction: UIAction(handler: openContent))
        editContent.translatesAutoresizingMaskIntoConstraints = false
        editContent.accessibilityHint = String(localized: "Opens content settings")
        editContent.accessibilityIdentifier = "wallpaper-edit-content"
        editRegions.addSubview(editContent)
        editContentButton = editContent
        let emptyEdit = UIBarButtonItem(title: String(localized: "Edit"), primaryAction: UIAction(handler: openContent))
        emptyEdit.accessibilityIdentifier = "wallpaper-edit-content"
        emptyCalendarEditItem = emptyEdit

        let appearance = editButton(.appearance, id: "wallpaper-edit-appearance")
        appearance.configuration?.attributedTitle = AttributedString("Aa", attributes: AttributeContainer([
            .font: UIFont.systemFont(ofSize: 17, weight: .semibold)
        ]))
        let colors = editButton(.appearance, id: "wallpaper-edit-colors", showColors: true)
        colors.configuration?.image = WallpaperColorRow.spectrumIcon()
        colors.accessibilityLabel = String(localized: "Colors")
        let actions = UIStackView(arrangedSubviews: [appearance, colors])
        actions.spacing = 10
        actions.translatesAutoresizingMaskIntoConstraints = false
        editRegions.addSubview(actions)
        let background = editButton(.background, id: "wallpaper-edit-background", size: 60)
        backgroundButton = background
        editRegions.addSubview(background)
        for handle in gradientHandles {
            handle.isUserInteractionEnabled = false
            handle.isHidden = true
            handle.layer.cornerRadius = 33
            handle.layer.borderWidth = 2
            handle.layer.borderColor = UIColor.white.cgColor
            handle.layer.shadowColor = UIColor.black.cgColor
            handle.layer.shadowOpacity = 0.65
            handle.layer.shadowRadius = 4
            handle.layer.shadowOffset = .zero
            handle.bounds.size = CGSize(width: 66, height: 66)
            stage.addSubview(handle)
        }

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
        contentSides = [
            contentRegion.leadingAnchor.constraint(equalTo: editRegions.leadingAnchor, constant: 12),
            editRegions.trailingAnchor.constraint(equalTo: contentRegion.trailingAnchor, constant: 12)
        ]
        NSLayoutConstraint.activate(contentSides)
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
            contentRegion.topAnchor.constraint(equalTo: bodyStart.bottomAnchor),
            contentRegion.heightAnchor.constraint(equalTo: editRegions.heightAnchor, multiplier: 0.42),
            editContent.centerXAnchor.constraint(equalTo: contentRegion.centerXAnchor),
            editContent.bottomAnchor.constraint(equalTo: contentRegion.bottomAnchor, constant: -9),
            actions.bottomAnchor.constraint(equalTo: contentRegion.topAnchor, constant: -7),
            actions.centerXAnchor.constraint(equalTo: editRegions.centerXAnchor),
            background.centerXAnchor.constraint(equalTo: editRegions.centerXAnchor),
            background.bottomAnchor.constraint(equalTo: editRegions.bottomAnchor, constant: -29),
            status.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 20),
            status.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -20)
        ])
    }

    private func editButton(_ panel: Panel, id: String, size: CGFloat = 44, showColors: Bool = false) -> UIButton {
        var configuration = UIButton.Configuration.glass()
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.openPanel(panel, showColors: showColors)
        })
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: size).isActive = true
        button.widthAnchor.constraint(equalTo: button.heightAnchor).isActive = true
        button.accessibilityIdentifier = id
        button.accessibilityLabel = panel.title
        return button
    }

    @objc private nonisolated func eventStoreChanged() {
        Task { @MainActor [weak self] in self?.reloadChangedContent() }
    }

    private func reloadChangedContent() {
        switch settings.mode {
        case .reminders:
            if panel == .content { showControls() }
            reloadList()
        case .calendar:
            reloadCalendar(refreshControls: true)
        case .wordOfDay:
            reloadDailyBlurb()
        case .note, .scribble:
            break
        }
    }

    @objc private func timeChanged() {
        if settings.mode == .calendar { reloadCalendar() }
        else if settings.mode == .wordOfDay { reloadDailyBlurb() }
        else { updateRows() }
    }

    private func reloadContent() {
        reloadList()
        if settings.mode == .calendar { reloadCalendar() }
        if settings.mode == .wordOfDay { reloadDailyBlurb() }
    }

    private func reloadDailyBlurb(debounce: Bool = false) {
        loadTask?.cancel()
        let options = settings.dailyBlurb ?? .init()
        dailyText = DailyWallpaperBlurb.previousText(for: options)
        status.isHidden = true
        updatePreview()
        let midnight = Calendar.autoupdatingCurrent.dateInterval(of: .day, for: .now)?.end
        schedulePreviewUpdate(at: midnight) { $0.reloadDailyBlurb() }
        loadTask = Task { [weak self] in
            do {
                if debounce { try await Task.sleep(for: .milliseconds(350)) }
                let text = try await DailyWallpaperBlurb.text(for: options)
                guard let self, !Task.isCancelled else { return }
                dailyText = text
                updatePreview()
            } catch {
                guard let self, !Task.isCancelled, dailyText == nil else { return }
                status.text = error.localizedDescription
                status.isHidden = false
            }
        }
    }

    private func reloadCalendar(refreshControls: Bool = false) {
        let authorization = CalendarWallpaperStore.authorization
        let store = CalendarWallpaperStore.shared
        let options = settings.calendar ?? .init()
        let schedule = try? store.schedule(settings: options)
        let choices = schedule?.calendars ?? []
        let refresh = calendarAuthorization != authorization || calendarChoices != choices
        calendarAuthorization = authorization
        calendarChoices = choices
        calendar = schedule?.wallpaper
        status.text = calendarStatus(authorization: authorization, options: options)
        status.isHidden = status.text == nil
        schedulePreviewUpdate(at: schedule?.nextBoundary) { $0.reloadCalendar() }
        if refreshControls && refresh && panel == .content { showControls() }
        updatePreview()
    }

    private func calendarStatus(authorization: EKAuthorizationStatus, options: CalendarWallpaperSettings) -> String? {
        guard authorization == .fullAccess else {
            return String(localized: "Allow full Calendar access in Edit to see your events.")
        }
        guard options.layout != .day, calendar?.isEmpty != false else { return nil }
        if calendarChoices.isEmpty {
            return String(localized: "No calendars are available from Apple Calendar.")
        }
        if let ids = options.calendarIDs, !calendarChoices.contains(where: { ids.contains($0.id) }) {
            return String(localized: "Choose calendars in Edit to see your events.")
        }
        return String(localized: "No calendar events to show.")
    }

    private func reloadList() {
        loadTask?.cancel()
        loadTask = nil
        status.isHidden = true
        guard settings.mode == .reminders, ReminderStore.authorization == .fullAccess else {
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
        let order = settings.sortOrder(fallback: store.reminderOrder)
        let now = Date.now
        rows = list?.rows(using: settings, order: order, now: now) ?? []
        let next = list.flatMap { order.reminderOrder?.nextSoonChange(for: $0.reminders, after: now, calendar: .current) }
        schedulePreviewUpdate(at: next) { $0.updateRows() }
        updatePreview()
    }

    private func schedulePreviewUpdate(at date: Date?, update: @escaping (ReminderWallpaperPreview) -> Void) {
        previewTimer?.invalidate()
        previewTimer = date.map { date in
            let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self { update(self) }
                }
            }
            RunLoop.main.add(timer, forMode: .default)
            return timer
        }
    }

    private var wallpaperContent: ReminderWallpaper.Content? {
        switch settings.mode {
        case .reminders: return list.map { .reminders($0.heading, rows, total: $0.reminders.count) }
        case .note:
            if settings.resolvedNoteKind == .scribble { return scribble.map { .scribble($0) } }
            guard let note = settings.noteText, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return .text(note)
        case .scribble: return scribble.map { .scribble($0) }
        case .calendar: return calendar.map { .calendar($0) }
        case .wordOfDay: return dailyText.map { .text($0) }
        }
    }

    private func updatePreview() {
        let width: CGFloat = panel == nil ? 640 : 460
        let previewPixels = CGSize(width: width, height: width * pixels.height / pixels.width)
        let canCrop = settings.background == .photo && photo != nil
        let content = wallpaperContent
        let image = ReminderWallpaper.render(content, pixels: previewPixels, settings: settings, photo: photo,
                                             lockScreen: true, portraitWidth: portraitWidth)
        let isCalendar = settings.mode == .calendar
        for side in contentSides { side.constant = isCalendar ? 3 : 12 }
        let emptyDay = isCalendar && calendar?.layout == .day && calendar?.isEmpty == true
        contentRegion.isHidden = emptyDay
        editContentButton?.isHidden = emptyDay
        navigationItem.leftBarButtonItem = emptyDay ? emptyCalendarEditItem : nil
        imageView.image = image ?? ReminderWallpaper.render(nil, pixels: previewPixels, settings: settings,
                                                             photo: photo, lockScreen: true)
        cropGestures.forEach { $0.isEnabled = canCrop }
        gradientGesture.isEnabled = settings.background == .gradient
        updateBackgroundThumbnail()
        switch settings.mode {
        case .reminders:
            imageView.accessibilityValue = list.map { list in
                ([list.heading] + rows.prefix(settings.rowLimit).map(\.title)).joined(separator: ", ")
            }
        case .note:
            imageView.accessibilityValue = settings.resolvedNoteKind == .text
                ? settings.noteText : scribble.map { _ in Settings.NoteKind.scribble.label }
        case .wordOfDay: imageView.accessibilityValue = dailyText
        case .scribble: imageView.accessibilityValue = scribble == nil ? nil : Settings.ContentMode.scribble.label
        case .calendar:
            imageView.accessibilityValue = calendar.map {
                ReminderWallpaper.calendarAccessibilitySummary($0, pixels: previewPixels, settings: settings,
                                                                portraitWidth: portraitWidth)
            }
        }
        var actions = canCrop ? cropActions : []
        if panel != nil {
            actions.append(UIAccessibilityCustomAction(name: String(localized: "Close Settings")) { [weak self] _ in
                self?.dismissPanel()
                return true
            })
        }
        imageView.accessibilityCustomActions = actions
    }

    private func sampledBackground(width: CGFloat) -> UIImage? {
        let size = CGSize(width: width, height: (width * pixels.height / pixels.width).rounded())
        return ReminderWallpaper.render(nil, pixels: size, settings: settings, photo: photo)
    }

    private func updateBackgroundThumbnail() {
        guard panel == nil else { return }
        if let previous = thumbnailSettings, previous.background == settings.background,
           previous.firstColor == settings.firstColor, previous.secondColor == settings.secondColor,
           previous.gradient == settings.gradient, previous.photoShade == settings.photoShade,
           previous.crop == settings.crop { return }
        thumbnailSettings = settings
        let background = sampledBackground(width: 74)
        if settings.background == .photo, let photo {
            backgroundButton?.configuration?.image = thumbnail(background ?? photo, side: 36)
        } else {
            backgroundButton?.configuration?.image = backgroundIcon(over: background)
        }
        let ink = WallpaperPalette.suggestions(over: background).first?.0 ?? .white
        contentRegion.layer.borderColor = ink.withAlphaComponent(0.52).cgColor
    }

    private func change(updateRows: Bool = false, fileChanged: Bool = false, finish: Bool = true, notify: Bool = true,
                        _ update: (inout Settings) -> Void) {
        update(&settings)
        saveSettings(fileChanged: fileChanged, finish: finish, notify: notify)
        if updateRows { self.updateRows() }
        else { updatePreview() }
    }

    private func saveSettings(fileChanged: Bool = false, finish: Bool = true, notify: Bool = true) {
        if fileChanged || persistedSettings != settings {
            do {
                try Settings.save(settings)
                persistedSettings = settings
                if notify { pendingTrigger = ReminderChangeNotifications.isEnabled }
            } catch { showError(error) }
        }
        if finish { finishPendingEdits() }
    }

    @objc private func finishPendingEdits() {
        guard pendingTrigger else { return }
        pendingTrigger = false
        ReminderChangeNotifications.wallpaperDidChange()
    }

    private func showError(_ error: Error) {
        (panelController ?? self).presentReminderError(error)
    }

    private func openPanel(_ panel: Panel, showColors: Bool = false) {
        guard presentedViewController == nil else { return }
        let controller = PanelContentController()
        controller.title = panel.title
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction {
            [weak self] _ in
            self?.dismissPanel()
        })
        let navigation = PanelNavigationController(rootViewController: controller)
        navigation.onDismiss = { [weak self] coordinator in
            self?.expandPreviewDuringDismissal(coordinator)
        }
        navigation.modalPresentationStyle = .pageSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        navigation.sheetPresentationController?.largestUndimmedDetentIdentifier = .medium
        navigation.sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        navigation.sheetPresentationController?.delegate = self
        panelController = controller
        self.panel = panel
        showControls(showColors: showColors)
        present(navigation, animated: true)
        compactPreviewForPanel()
        updatePreview()
    }

    @objc private func dismissPanel() {
        guard panel != nil, panelController?.presentedViewController == nil else { return }
        panelController?.view.endEditing(true)
        dismiss(animated: true) { [weak self] in self?.closePanel() }
    }

    private func closePanel() {
        finishPendingEdits()
        panel = nil
        panelController = nil
        editRegions.isUserInteractionEnabled = true
        editRegions.accessibilityElementsHidden = false
        dismissTap.isEnabled = false
        layoutPreview(compact: false)
        editContentButton?.setNeedsUpdateConfiguration()
        updatePreview()
    }

    private func compactPreviewForPanel() {
        editRegions.isUserInteractionEnabled = false
        editRegions.accessibilityElementsHidden = true
        dismissTap.isEnabled = true
        let changes = { [weak self] in self?.layoutPreview(compact: true) }
        if !UIAccessibility.isReduceMotionEnabled,
           let coordinator = panelController?.transitionCoordinator,
           coordinator.animate(alongsideTransition: { _ in changes() }) { return }
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0.18 : 0.3) { changes() }
    }

    private func layoutPreview(compact: Bool) {
        editRegions.alpha = compact ? 0 : 1
        let resize = {
            self.fullPreview.isActive = !compact
            self.compactPreview.isActive = compact
            self.view.layoutIfNeeded()
        }
        if UIAccessibility.isReduceMotionEnabled { UIView.performWithoutAnimation(resize) }
        else { resize() }
    }

    private func expandPreviewDuringDismissal(_ coordinator: UIViewControllerTransitionCoordinator?) {
        guard let coordinator, coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.layoutPreview(compact: false)
        }, completion: { [weak self] context in
            if context.isCancelled { self?.layoutPreview(compact: true) }
        }) else {
            UIView.animate(withDuration: 0.25) { self.layoutPreview(compact: false) }
            return
        }
    }

    private final class PanelNavigationController: UINavigationController {
        var onDismiss: ((UIViewControllerTransitionCoordinator?) -> Void)?

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if isBeingDismissed { onDismiss?(transitionCoordinator) }
        }
    }

    private final class PanelContentController: UIViewController {
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            (view as? ReminderForm)?.applyInitialScrollPosition()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            (view as? ReminderForm)?.applyInitialScrollPosition()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            (view as? ReminderForm)?.initialScrollTarget = nil
        }
    }

    private func showControls(showColors: Bool = false, animateContent: Bool = false) {
        guard let panel, let panelController else { return }
        if panel == .content, let form = panelController.viewIfLoaded as? ReminderForm {
            form.replaceRows(animated: animateContent) { self.addContentControls(to: form) }
            return
        }
        let form = ReminderForm(header: panel == .content ? contentModes() : nil)
        form.backgroundColor = .clear
        panelController.view = form
        switch panel {
        case .content: addContentControls(to: form)
        case .appearance: addAppearanceControls(to: form, showColors: showColors)
        case .background: addBackgroundControls(to: form)
        }
    }

    private func contentModes() -> UISegmentedControl {
        let modes = segments("wallpaper-content-mode", choices: Settings.ContentMode.editorModes, selected: settings.mode,
                             label: { $0.label }) { [weak self] mode in
            guard let self, settings.mode != mode else { return }
            panelController?.view.endEditing(true)
            change {
                $0.noteKind = $0.resolvedNoteKind
                $0.contentMode = mode
            }
            reloadContent()
            showControls(animateContent: true)
        }
        modes.apportionsSegmentWidthsByContent = true
        modes.accessibilityLabel = Panel.content.title
        return modes
    }

    private func addContentControls(to form: ReminderForm) {
        switch settings.mode {
        case .reminders: addListControls(to: form)
        case .note:
            let kinds = segments("wallpaper-note-kind", choices: Settings.NoteKind.allCases,
                                 selected: settings.resolvedNoteKind, label: { $0.label }) { [weak self] kind in
                guard let self, settings.resolvedNoteKind != kind else { return }
                panelController?.view.endEditing(true)
                change {
                    $0.contentMode = .note
                    $0.noteKind = kind
                }
                showControls(animateContent: true)
            }
            kinds.accessibilityLabel = String(localized: "Note Type")
            form.add(row: kinds)
            if settings.resolvedNoteKind == .text { addNoteControls(to: form) }
            else { addScribbleControls(to: form) }
        case .scribble: addScribbleControls(to: form)
        case .calendar: addCalendarControls(to: form)
        case .wordOfDay: addDailyBlurbControls(to: form)
        }
    }

    private func addCalendarControls(to form: ReminderForm) {
        addCalendarSourceControls(to: form)
        let options = settings.calendar ?? .init()
        let layoutTitle = String(localized: "Layout")
        let choices = CalendarWallpaperSettings.WeekStart.allCases.map { ($0, $0.label) }
        let weekStart = menu(String(localized: "Week Starts On"), id: "wallpaper-calendar-week-start",
                             choices: choices, selected: options.weekStart) { [weak self] start in
            self?.changeCalendar { $0.weekStart = start }
        }
        let weekStartRow = ReminderForm.selectorPanel(weekStart)
        let indicatorTitle = String(localized: "Time Indicator")
        let indicator = segments("wallpaper-calendar-time-indicator", choices: CalendarWallpaperSettings.TimeIndicator.allCases,
                                 selected: options.resolvedTimeIndicator, label: { $0.label }) { [weak self] value in
            self?.changeCalendar { $0.timeIndicator = value }
        }
        indicator.accessibilityLabel = indicatorTitle
        let indicatorRow = UIStackView(arrangedSubviews: [ReminderForm.label(indicatorTitle), indicator])
        indicatorRow.axis = .vertical
        indicatorRow.spacing = 8
        indicatorRow.isHidden = options.layout == .day || options.resolvedOrientation != .stacks

        let orientationTitle = String(localized: "Orientation")
        let orientation = segments("wallpaper-calendar-orientation", choices: CalendarWallpaperSettings.Orientation.allCases,
                                   selected: options.resolvedOrientation, label: { $0.label }) {
            [weak self, weak form, weak indicatorRow] value in
            self?.changeCalendar { $0.orientation = value }
            form?.updateLayout(animated: false) { indicatorRow?.isHidden = value != .stacks }
        }
        orientation.accessibilityLabel = orientationTitle
        let orientationRow = UIStackView(arrangedSubviews: [ReminderForm.label(orientationTitle), orientation])
        orientationRow.axis = .vertical
        orientationRow.spacing = 8
        orientationRow.isHidden = options.layout == .day

        let layouts = segments("wallpaper-calendar-layout", choices: CalendarWallpaperSettings.Layout.allCases,
                               selected: options.layout, label: { $0.label }) {
            [weak self, weak form, weak orientationRow, weak indicatorRow] layout in
            UIView.performWithoutAnimation {
                if layout == .week {
                    if let indicatorRow, weekStartRow.superview == nil {
                        form?.insert(row: weekStartRow, after: indicatorRow)
                    }
                } else {
                    weekStartRow.removeFromSuperview()
                }
                orientationRow?.isHidden = layout == .day
                indicatorRow?.isHidden = layout == .day || self?.settings.calendar?.resolvedOrientation != .stacks
                form?.layoutIfNeeded()
            }
            self?.changeCalendar { $0.layout = layout }
        }
        layouts.accessibilityLabel = layoutTitle
        form.add(layoutTitle, layouts)
        form.add(row: orientationRow)
        form.add(row: indicatorRow)
        if options.layout == .week { form.add(row: weekStartRow) }

        let allDay = toggle(String(localized: "All-Day Events"), id: "wallpaper-calendar-all-day",
                            isOn: options.showAllDay) { [weak self] value in
            self?.changeCalendar { $0.showAllDay = value }
        }
        let titles = toggle(String(localized: "Event Titles"), id: "wallpaper-calendar-titles",
                            isOn: options.showTitles) { [weak self] value in
            self?.changeCalendar { $0.showTitles = value }
        }
        let palette = CalendarWallpaperPaletteRow()
        updateCalendarPalette(palette)
        palette.isHidden = !options.useCustomColors
        let colors = toggle(String(localized: "Custom Colors"), id: "wallpaper-calendar-colors",
                            isOn: options.useCustomColors) { [weak self, weak form, weak palette] value in
            self?.changeCalendar { $0.useCustomColors = value }
            form?.updateLayout(animated: true) { palette?.isHidden = !value }
        }
        form.add(row: dividedRows([allDay, titles, colors]))
        form.add(row: palette)
        let transparency = String(localized: "Color Transparency")
        let control = slider(transparency, range: 0...1, initial: 1 - options.eventOpacity) { [weak self] value, finish in
            self?.change(finish: finish) {
                var calendar = $0.calendar ?? .init()
                calendar.colorTransparency = value
                $0.calendar = calendar
            }
        }
        control.accessibilityIdentifier = "wallpaper-calendar-transparency"
        form.add(transparency, control)
        addMidnightUpdateControl(to: form)
    }

    private func updateCalendarPalette(_ row: CalendarWallpaperPaletteRow) {
        let palette = (settings.calendar ?? .init()).palette
        row.update(colors: palette) { [weak self, weak row] index in
            guard let self, let row else { return }
            editCalendarColor(at: index, in: palette, row: row)
        }
    }

    private func editCalendarColor(at index: Int?, in palette: [Settings.Color], row: CalendarWallpaperPaletteRow) {
        guard let navigation = panelController?.navigationController else { return }
        let picker = UIColorPickerViewController()
        picker.title = index == nil ? String(localized: "Add Color") : String(localized: "Edit Color")
        picker.supportsAlpha = false
        picker.selectedColor = index.map { palette[$0].uiColor } ?? CalendarWallpaperSettings.defaultColors[0].uiColor

        let save: ([Settings.Color]) -> Void = { [weak self, weak row, weak navigation] colors in
            guard let self else { return }
            changeCalendar { $0.customColors = colors }
            if let row { updateCalendarPalette(row) }
            navigation?.popViewController(animated: true)
        }
        picker.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak picker] _ in
            guard let picker else { return }
            var colors = palette
            let color = Settings.Color(picker.selectedColor)
            if let index { colors[index] = color }
            else { colors.append(color) }
            save(colors)
        })
        if let index, palette.count > 1 {
            let delete = UIBarButtonItem(image: UIImage(systemName: "trash"), primaryAction: UIAction { _ in
                var colors = palette
                colors.remove(at: index)
                save(colors)
            })
            delete.accessibilityLabel = String(localized: "Delete Color")
            delete.tintColor = .systemRed
            picker.navigationItem.rightBarButtonItems?.append(delete)
        }
        navigation.pushViewController(picker, animated: true)
    }

    private func addCalendarSourceControls(to form: ReminderForm) {
        switch CalendarWallpaperStore.authorization {
        case .fullAccess:
            if calendarChoices.isEmpty {
                form.add(row: ReminderForm.label(String(localized: "No calendars are available from Apple Calendar.")))
            } else {
                let calendars = ReminderForm.MenuButton(String(localized: "Calendars"), id: "wallpaper-calendars",
                                                        symbol: "chevron.forward")
                calendars.showsMenuAsPrimaryAction = false
                updateCalendarSelectionLabel(calendars)
                calendars.addAction(UIAction { [weak self, weak calendars] _ in
                    guard let self, let navigation = panelController?.navigationController else { return }
                    let picker = CalendarWallpaperPicker(calendars: calendarChoices, selection: settings.calendar?.calendarIDs) {
                        [weak self, weak calendars] selection in
                        guard let self else { return }
                        changeCalendar { $0.calendarIDs = selection }
                        if let calendars { updateCalendarSelectionLabel(calendars) }
                    }
                    if calendarChoices.count > 3, let sheet = navigation.sheetPresentationController {
                        sheet.animateChanges { sheet.selectedDetentIdentifier = .large }
                    }
                    navigation.pushViewController(picker, animated: true)
                }, for: .touchUpInside)
                form.add(row: ReminderForm.selectorPanel(calendars))
            }
        case .notDetermined:
            form.add(row: button(String(localized: "Allow Calendar Access"), image: "calendar") { [weak self] in
                self?.requestCalendarAccess()
            })
        default:
            form.add(row: button(String(localized: "Open Settings"), image: "gear") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            })
        }
    }

    private func updateCalendarSelectionLabel(_ button: ReminderForm.MenuButton) {
        let selected = settings.calendar?.calendarIDs
        let allIDs = Set(calendarChoices.map(\.id))
        if let selected {
            let count = selected.intersection(allIDs).count
            button.value = count == 0 ? String(localized: "No Calendars")
                : String(localized: "\(count) Selected")
        } else {
            button.value = String(localized: "All Calendars")
        }
    }

    private func changeCalendar(_ update: (inout CalendarWallpaperSettings) -> Void) {
        var options = settings.calendar ?? .init()
        update(&options)
        change { $0.calendar = options }
        reloadCalendar()
    }

    private func requestCalendarAccess() {
        Task {
            do {
                try await CalendarWallpaperStore.shared.requestAccess()
                reloadCalendar(refreshControls: true)
                if ReminderChangeNotifications.isEnabled { ReminderChangeNotifications.wallpaperDidChange() }
            } catch {
                reloadCalendar(refreshControls: true)
                if CalendarWallpaperStore.authorization == .notDetermined { showError(error) }
            }
        }
    }

    private func addDailyBlurbControls(to form: ReminderForm) {
        let options = settings.dailyBlurb ?? .init()
        let sources = DailyWallpaperBlurb.Source.allCases.map { ($0, $0.label) }
        let source = menu(String(localized: "Source"), id: "wallpaper-daily-source", choices: sources,
                          selected: options.source) { [weak self] source in
            self?.updateDailySettings { $0.source = source }
        }
        form.add(row: source)

        switch options.source {
        case .wordOfDay:
            break
        case .facts:
            let tags = button(String(localized: "Fact Tags"), image: "tag") { [weak self] in
                guard let self else { return }
                let picker = DailyWallpaperTagsViewController(selected: settings.dailyBlurb?.tags ?? []) { [weak self] tags in
                    self?.updateDailySettings(debounce: true) { $0.tags = tags }
                }
                panelController?.navigationController?.pushViewController(picker, animated: true)
            }
            tags.accessibilityIdentifier = "wallpaper-daily-tags"
            tags.accessibilityValue = options.tags.isEmpty
                ? String(localized: "All tags") : String(localized: "\(options.tags.count) selected")
            form.add(row: tags)
        case .csv:
            let choose = button(String(localized: "Choose CSV"), image: "doc") { [weak self] in
                guard let self else { return }
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.commaSeparatedText], asCopy: true)
                picker.delegate = self
                panelController?.present(picker, animated: true)
            }
            form.add(row: choose)
            let detail = DailyWallpaperBlurb.csvName
                ?? String(localized: "One entry per row. Use quotes around entries with line breaks.")
            form.add(row: hint(detail))
        }
        addTextLayoutControls(to: form)
        addMidnightUpdateControl(to: form)
    }

    private func addMidnightUpdateControl(to form: ReminderForm) {
        guard !ReminderChangeNotifications.isEnabled else { return }
        let enable = button(String(localized: "Enable Midnight Updates"), image: "bell") { [weak self] in
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await ReminderChangeNotifications.setEnabled(true, requireExplicitPermission: true)
                    showControls()
                } catch {
                    showError(error)
                }
            }
        }
        form.add(row: enable)
    }

    private func updateDailySettings(debounce: Bool = false, _ update: (inout DailyWallpaperBlurb.Settings) -> Void) {
        var options = settings.dailyBlurb ?? .init()
        update(&options)
        guard options != settings.dailyBlurb else { return }
        change(notify: false) { $0.dailyBlurb = options }
        reloadDailyBlurb(debounce: debounce)
        showControls()
    }

    private func addNoteControls(to form: ReminderForm) {
        let note = UITextView()
        note.text = settings.noteText
        note.font = .preferredFont(forTextStyle: .body)
        note.adjustsFontForContentSizeCategory = true
        note.backgroundColor = .tertiarySystemFill
        note.layer.cornerRadius = 12
        note.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        note.heightAnchor.constraint(equalToConstant: 114).isActive = true
        note.accessibilityLabel = String(localized: "Note Text")
        note.accessibilityIdentifier = "wallpaper-note-text"
        note.delegate = self
        form.add(row: note)
        addTextLayoutControls(to: form)
    }

    private func addTextLayoutControls(to form: ReminderForm) {
        let title = String(localized: "Alignment")
        let alignment = segments("wallpaper-note-alignment", choices: Settings.NoteAlignment.allCases,
                                 selected: settings.noteAlignment ?? .left, label: { $0.label }) { [weak self] value in
            self?.panelController?.view.endEditing(true)
            self?.change { $0.noteAlignment = value }
        }
        alignment.accessibilityLabel = title
        form.add(title, alignment)
        addFrameControls(to: form, setting: \.noteFrame)
    }

    private func addScribbleControls(to form: ReminderForm) {
        var drawConfiguration = UIButton.Configuration.glass()
        drawConfiguration.title = String(localized: "Make New")
        drawConfiguration.image = UIImage(systemName: "scribble.variable")
        drawConfiguration.imagePadding = 8
        drawConfiguration.cornerStyle = .capsule
        let draw = UIButton(configuration: drawConfiguration, primaryAction: UIAction { [weak self] _ in
            self?.makeScribble()
        })
        draw.accessibilityIdentifier = "wallpaper-scribble-draw"
        draw.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        var photoConfiguration = UIButton.Configuration.glass()
        photoConfiguration.image = UIImage(systemName: "photo")
        photoConfiguration.cornerStyle = .capsule
        photoConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        photoConfiguration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17)
        let photo = UIButton(configuration: photoConfiguration, primaryAction: UIAction { [weak self] _ in
            self?.pickImage(.scribble)
        })
        photo.accessibilityLabel = String(localized: "Pick Image")
        photo.accessibilityIdentifier = "wallpaper-scribble-photo"
        photo.widthAnchor.constraint(equalToConstant: 44).isActive = true
        photo.heightAnchor.constraint(equalTo: photo.widthAnchor).isActive = true
        let thumbnail = UIImageView()
        thumbnail.backgroundColor = .tertiarySystemFill
        thumbnail.accessibilityIdentifier = "wallpaper-scribble-thumbnail"
        thumbnail.accessibilityLabel = String(localized: "Current Scribble")
        thumbnail.isAccessibilityElement = true
        thumbnail.layer.cornerRadius = 6
        thumbnail.layer.cornerCurve = .continuous
        thumbnail.clipsToBounds = true
        thumbnail.widthAnchor.constraint(equalToConstant: 30).isActive = true
        thumbnail.heightAnchor.constraint(equalTo: thumbnail.widthAnchor).isActive = true
        scribbleThumbnail = thumbnail
        updateScribbleThumbnail()

        let actions = UIStackView(arrangedSubviews: [thumbnail, draw, photo])
        actions.alignment = .center
        actions.spacing = 8
        form.add(row: centeredRow(actions))

        addOptionalColor(String(localized: "Scribble Color"), to: form, selected: { $0.scribbleInk }) { editor, color, finish in
            editor.setScribbleColor(color, finish: finish)
        }
        addFrameControls(to: form, setting: \.scribbleFrame)
    }

    private func setScribbleColor(_ color: UIColor?, finish: Bool = true) {
        change(finish: finish) {
            $0.scribbleColor = color.map(Settings.Color.init)
            $0.scribbleOpacity = nil
            $0.tintScribble = nil
        }
        updateScribbleThumbnail()
    }

    private func updateScribbleThumbnail() {
        guard let scribbleThumbnail else { return }
        guard let scribble else {
            scribbleThumbnail.image = nil
            return
        }
        let side: CGFloat = 30
        let background = sampledBackground(width: side).map { thumbnail($0, side: side) }
        let size = scribble.image.size
        let scale = (side - 4) / max(size.width, size.height)
        let width = size.width * scale
        let height = size.height * scale
        let frame = CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height)
        scribbleThumbnail.image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { renderer in
            background?.draw(at: .zero)
            scribble.draw(in: frame, ink: settings.scribbleInk, context: renderer.cgContext)
        }
    }

    private func makeScribble() {
        pendingImage = nil
        let background = sampledBackground(width: 640)
        let square = background?.cgImage.flatMap { image -> UIImage? in
            let frame = ReminderWallpaper.contentFrame(in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let side = min(frame.width, frame.height)
            let rect = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
            return image.cropping(to: rect).map { UIImage(cgImage: $0) }
        }
        let editor = WallpaperScribbleEditor(background: square, colors: WallpaperPalette.suggestions(over: background)) {
            [weak self] drawing in
            guard let self, let data = drawing.pngData(), let source = drawing.cgImage else { return }
            do {
                try saveScribble(WallpaperScribble(source), data: data)
            } catch { showError(error) }
        }
        panelController?.present(editor, animated: true)
    }

    private func saveScribble(_ artwork: WallpaperScribble, data: Data) throws {
        try WallpaperScribble.save(data)
        scribble = artwork
        change(fileChanged: true) { _ in }
        updateScribbleThumbnail()
    }

    private func addFrameControls(to form: ReminderForm, setting: WritableKeyPath<Settings, Settings.ContentFrame?>) {
        let choices: [(String, WritableKeyPath<Settings.ContentFrame, Settings.Color?>)] = [
            (String(localized: "Border Color"), \.borderColor),
            (String(localized: "Fill Color"), \.fillColor)
        ]
        for (title, key) in choices {
            addOptionalColor(title, to: form, supportsAlpha: true, selected: {
                $0[keyPath: setting]?[keyPath: key]?.uiColor
            }) { editor, color, finish in
                editor.change(finish: finish) {
                    var frame = $0[keyPath: setting] ?? .init()
                    frame[keyPath: key] = color.map { Settings.Color($0, preservesAlpha: true) }
                    $0[keyPath: setting] = frame
                }
            }
        }
    }

    private func addOptionalColor(_ title: String, to form: ReminderForm, supportsAlpha: Bool = false,
                                  selected: @escaping (Settings) -> UIColor?,
                                  apply: @escaping (ReminderWallpaperPreview, UIColor?, Bool) -> Void) {
        let row = WallpaperColorRow(title: title, colors: WallpaperPalette.suggestions(over: sampledBackground(width: 36)),
                                    selected: selected(settings), matchesAlpha: supportsAlpha, onNone: { [weak self] in
            if let self { apply(self, nil, true) }
        }, onSelect: { [weak self] color in
            if let self { apply(self, color, true) }
        })
        row.setCustomAction { [weak self, weak row] in
            guard let self else { return }
            presentColorPicker(selected: selected(settings) ?? .white, supportsAlpha: supportsAlpha) {
                [weak self, weak row] color in
                if let self { apply(self, color, false) }
                row?.select(color)
            }
        }
        form.add(title, row)
    }

    private func addListControls(to form: ReminderForm) {
        switch ReminderStore.authorization {
        case .fullAccess:
            let calendars = store.lists
            let listChoices = [(nil as String?, String(localized: "Default List"))]
                + calendars.map { (Optional($0.calendarIdentifier), $0.title) }
            let accounts = Dictionary(uniqueKeysWithValues: calendars.map { ($0.calendarIdentifier, $0.source.title) })
            let listMenu = menu(String(localized: "List"), id: "wallpaper-list", choices: listChoices, selected: settings.listID,
                                missingTitle: String(localized: "List Unavailable"), pickerFill: .tertiarySystemFill,
                                subtitle: { id in
                id.flatMap { accounts[$0] }
            }, image: { id in
                id.flatMap { ReminderListProfiles.profile(for: $0).iconImage }
            }) { [weak self] id in
                guard let self else { return }
                list = nil
                rows = []
                change { $0.listID = id }
                reloadList()
            }
            form.add(row: listMenu)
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

        let sortChoices: [(Settings.Order, String, String)] = [
            (.automatic, String(localized: "Default"), "line.3.horizontal.decrease"),
            (.due, ReminderOrder.due.label, "calendar"),
            (.priority, ReminderOrder.priority.label, "exclamationmark.2"),
            (.newest, String(localized: "Newest"), "clock.arrow.circlepath"),
            (.oldest, String(localized: "Oldest"), "clock"),
            (.title, ReminderOrder.title.label, "textformat.abc")
        ]
        form.add(String(localized: "Sort By"), choiceCards("wallpaper-order", choices: sortChoices,
                 selected: settings.sortOrder(fallback: store.reminderOrder)) { [weak self] order in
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
            self?.change(finish: !stepper.isTracking) { $0.rowLimit = count }
        }, for: .valueChanged)
        stepper.addAction(UIAction { [weak self] _ in self?.finishPendingEdits() },
                          for: [.touchUpInside, .touchUpOutside, .touchCancel])
        let row = UIStackView(arrangedSubviews: [value, stepper])
        row.alignment = .center
        row.spacing = 16
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        form.add(maximum, row)

        form.add(String(localized: "Bullet"), segments("wallpaper-bullet", choices: Settings.Bullet.allCases,
                 selected: settings.rowStyle, label: { $0.label }) { [weak self] value in
            self?.change { $0.rowStyle = value }
        })
        let listToggles = [
            toggle(String(localized: "Show List Name"), id: "wallpaper-heading", isOn: settings.showHeading) {
                [weak self] value in self?.change { $0.showHeading = value }
            },
            toggle(String(localized: "Show Dividers"), id: "wallpaper-dividers", isOn: settings.showDividers) {
                [weak self] value in self?.change { $0.showDividers = value }
            }
        ]

        let toggles = Settings.Metadata.allCases.map { field in
            toggle(field.toggleTitle, id: "wallpaper-\(field.rawValue)", isOn: settings.metadata.contains(field)) {
                [weak self] isOn in
                self?.change(updateRows: true) {
                    if isOn { $0.metadata.insert(field) }
                    else { $0.metadata.remove(field) }
                }
                self?.updateMetadataPlacement()
            }
        }
        form.add(row: dividedRows(listToggles + toggles))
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

        let title = String(localized: "Due Today Color")
        let palette = [(Settings.defaultDueTodayAccent.uiColor, String(localized: "Red"))]
            + WallpaperPalette.suggestions(over: sampledBackground(width: 36)).dropFirst()
        let colors = colorRow(title, setting: \.dueTodayAccentColor, colors: palette)
        let label = ReminderForm.label(title)
        label.accessibilityTraits.insert(.header)
        let colorGroup = UIStackView(arrangedSubviews: [label, colors])
        colorGroup.axis = .vertical
        colorGroup.spacing = 8
        colorGroup.isHidden = !settings.highlightDueToday

        form.add(row: toggle(String(localized: "Highlight Due Today"), id: "wallpaper-highlight-due-today",
                             isOn: settings.highlightDueToday) { [weak self, weak colorGroup] value in
            self?.change { $0.highlightDueToday = value }
            colorGroup?.isHidden = !value
        })
        form.add(row: colorGroup)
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
            self?.reloadChangedContent()
        }
    }

    private func addAppearanceControls(to form: ReminderForm, showColors: Bool) {
        form.add(String(localized: "Font"), choiceCards("wallpaper-font",
                 choices: Settings.Typeface.allCases.map { ($0, $0.label, "Aa") },
                 selected: settings.typeface, sampleFont: { $0.font(24, weight: .semibold, heading: true) }) {
            [weak self] value in self?.change { $0.typeface = value }
        })
        let size = String(localized: "Text Size")
        form.add(size, slider(size, range: Settings.fontSizeRange, initial: settings.fontSize, track: .size) {
            [weak self] value, finish in self?.change(finish: finish) { $0.fontSize = value }
        })
        let palette = WallpaperPalette.suggestions(over: sampledBackground(width: 36))
        let text = String(localized: "Text Color")
        let textOpacity = String(localized: "Text Opacity")
        let ink = slider(textOpacity, range: 0...1, initial: settings.textOpacity ?? 1,
                         track: .opacity(settings.textColor.uiColor)) { [weak self] value, finish in
            self?.change(finish: finish) { $0.textOpacity = value }
        }
        let textHeader = ReminderForm.label(text)
        textHeader.accessibilityTraits.insert(.header)
        if showColors { form.initialScrollTarget = textHeader }
        form.add(row: textHeader)
        let textColors = colorRow(text, setting: \.textColor, colors: palette, opacity: ink as? WallpaperSlider)
        textColorRow = textColors
        form.add(row: textColors)
        form.add(textOpacity, ink)

        let accent = String(localized: "Accent Color")
        let accentOpacity = String(localized: "Accent Opacity")
        let details = slider(accentOpacity, range: 0...1, initial: settings.accentOpacity ?? 1,
                             track: .opacity(settings.accentColor.uiColor)) { [weak self] value, finish in
            self?.change(finish: finish) { $0.accentOpacity = value }
        }
        let accentColors = colorRow(accent, setting: \.accentColor, colors: palette, opacity: details as? WallpaperSlider)
        accentColorRow = accentColors
        form.add(accent, accentColors)
        form.add(accentOpacity, details)
    }

    private func addBackgroundControls(to form: ReminderForm) {
        let background = segments("wallpaper-background", choices: Settings.Background.allCases,
                                  selected: settings.background, label: { $0.label }) { [weak self] value in
            guard let self else { return }
            if value == .photo, photo == nil {
                showControls()
                pickImage(.background)
                return
            }
            pendingImage = nil
            change { $0.background = value }
            showControls()
        }
        background.accessibilityLabel = String(localized: "Background Type")
        form.add(row: background)
        switch settings.background {
        case .solid:
            addBackgroundColor(String(localized: "Background Color"), setting: \.firstColor, to: form)
        case .gradient:
            addBackgroundColor(String(localized: "Start Color"), setting: \.firstColor, to: form)
            addBackgroundColor(String(localized: "End Color"), setting: \.secondColor, to: form)
            form.add(row: hint(String(localized: "Move two fingers on the preview to shape the gradient.")))
        case .photo:
            let title = photo == nil ? String(localized: "Choose Photo") : String(localized: "Change Photo")
            let changePhoto = button(title, image: "photo", thumbnail: photo) { [weak self] in
                self?.pickImage(.background)
            }
            guard photo != nil else {
                form.add(row: centeredRow(changePhoto))
                return
            }
            let reset = button(nil, image: "arrow.counterclockwise") { [weak self] in
                self?.change { $0.crop = Settings.Crop() }
            }
            reset.accessibilityLabel = String(localized: "Reset Crop")
            reset.widthAnchor.constraint(equalToConstant: 44).isActive = true
            form.add(row: centeredRow(changePhoto, trailing: reset))
            form.add(row: hint(String(localized: "Drag or pinch the preview to crop.")))
            let dim = String(localized: "Dim Photo")
            form.add(dim, slider(dim, range: 0...0.8, initial: settings.photoShade) { [weak self] value, finish in
                self?.change(finish: finish) { $0.photoShade = value }
            })
        }
    }

    private func addBackgroundColor(_ title: String, setting: WritableKeyPath<Settings, Settings.Color>, to form: ReminderForm) {
        form.add(title, colorRow(title, setting: setting, colors: WallpaperPalette.backgrounds))
    }

    private func hint(_ text: String) -> UILabel {
        let label = ReminderForm.label(text)
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        return label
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
            var configuration = UIButton.Configuration.filled()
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
                var configuration = button.configuration
                configuration?.baseBackgroundColor = button.isSelected ? RemindersStyle.accent : .tertiarySystemFill
                let selectedInk = UIColor { traits in
                    traits.userInterfaceStyle == .dark ? RemindersStyle.night : .white
                }
                configuration?.baseForegroundColor = button.isSelected ? selectedInk : .label
                button.configuration = configuration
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

    private func menu<Value: Equatable>(_ title: String, id: String, choices: [(Value, String)], selected: Value,
                                        missingTitle: String = "", pickerFill: UIColor? = nil,
                                        subtitle: ((Value) -> String?)? = nil,
                                        image: ((Value) -> UIImage?)? = nil,
                                        select: @escaping (Value) -> Void) -> ReminderForm.MenuButton {
        let button = ReminderForm.MenuButton(title, id: id, pickerFill: pickerFill)
        button.value = choices.first(where: { $0.0 == selected })?.1 ?? missingTitle
        button.menu = UIMenu(options: .singleSelection, children: choices.map { value, label in
            UIAction(title: label, subtitle: subtitle?(value), image: image?(value),
                     state: value == selected ? .on : .off) { [weak button] _ in
                button?.value = label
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
        let row = ReminderForm.toggle(label, control: control, id: id)
        let text = row.arrangedSubviews.first as? UILabel
        text?.font = .preferredFont(forTextStyle: .body)
        text?.textColor = .secondaryLabel
        return row
    }

    private func dividedRows(_ rows: [UIView]) -> UIStackView {
        let stack = UIStackView()
        stack.axis = .vertical
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let divider = UIView()
                divider.backgroundColor = .separator
                divider.heightAnchor.constraint(equalToConstant: 1 / max(traitCollection.displayScale, 1)).isActive = true
                stack.addArrangedSubview(divider)
            }
            stack.addArrangedSubview(row)
        }
        return stack
    }

    private func button(_ title: String?, image: String, thumbnail source: UIImage? = nil,
                        action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = title
        configuration.image = source.map { thumbnail($0, side: 28) } ?? UIImage(systemName: image)
        configuration.imagePadding = 8
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func centeredRow(_ control: UIView, trailing accessory: UIView? = nil) -> UIStackView {
        let container = UIStackView()
        container.axis = .vertical
        container.alignment = .center
        guard let accessory else {
            container.addArrangedSubview(control)
            return container
        }
        // Balance the accessory so the main control stays centered on the sheet.
        let spacer = UIView()
        let row = UIStackView(arrangedSubviews: [spacer, control, accessory])
        row.spacing = 8
        row.alignment = .center
        spacer.widthAnchor.constraint(equalTo: accessory.widthAnchor).isActive = true
        container.addArrangedSubview(row)
        return container
    }

    private func backgroundIcon(over background: UIImage?) -> UIImage? {
        let symbol = UIImage(systemName: "photo", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        guard let background, let symbol else { return symbol }
        let swatch = thumbnail(background, side: 25)
        let size = CGSize(width: 25, height: symbol.size.height + 3 + swatch.size.height)
        return UIGraphicsImageRenderer(size: size).image { _ in
            symbol.withTintColor(.label, renderingMode: .alwaysOriginal)
                .draw(at: CGPoint(x: (size.width - symbol.size.width) / 2, y: 0))
            swatch.draw(at: CGPoint(x: 0, y: symbol.size.height + 3))
        }.withRenderingMode(.alwaysOriginal)
    }

    private func thumbnail(_ image: UIImage, side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: side * 0.20)
            path.addClip()
            let scale = max(side / image.size.width, side / image.size.height)
            let width = image.size.width * scale
            let height = image.size.height * scale
            image.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
            UIColor.white.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 2
            path.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }

    private func slider(_ label: String, range: ClosedRange<CGFloat>, initial: CGFloat, track: WallpaperSlider.Track? = nil,
                        change: @escaping (CGFloat, Bool) -> Void) -> UISlider {
        let slider = track.map(WallpaperSlider.init) ?? UISlider()
        slider.accessibilityLabel = label
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(initial)
        slider.addAction(UIAction { [weak slider] _ in
            if let slider { change(CGFloat(slider.value), !slider.isTracking) }
        }, for: .valueChanged)
        slider.addAction(UIAction { [weak slider] _ in
            if let slider { change(CGFloat(slider.value), true) }
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return slider
    }

    private func colorRow(_ title: String, setting: WritableKeyPath<Settings, Settings.Color>, colors: [(UIColor, String)],
                          opacity: WallpaperSlider? = nil) -> WallpaperColorRow {
        let row = WallpaperColorRow(title: title, colors: colors, selected: settings[keyPath: setting].uiColor) {
            [weak self, weak opacity] color in
            self?.change { $0[keyPath: setting] = Settings.Color(color) }
            opacity?.setOpacityColor(color)
        }
        row.setCustomAction { [weak self, weak row, weak opacity] in
            guard let self else { return }
            presentColorPicker(selected: settings[keyPath: setting].uiColor) { [weak self, weak row, weak opacity] color in
                self?.change(finish: false) { $0[keyPath: setting] = Settings.Color(color) }
                row?.select(color)
                opacity?.setOpacityColor(color)
            }
        }
        return row
    }

    private func presentColorPicker(selected: UIColor, supportsAlpha: Bool = false, apply: @escaping (UIColor) -> Void) {
        applyPickedColor = apply
        let picker = UIColorPickerViewController()
        picker.delegate = self
        picker.supportsAlpha = supportsAlpha
        picker.selectedColor = selected
        picker.sheetPresentationController?.detents = [.medium(), .large()]
        picker.presentationController?.delegate = self
        panelController?.present(picker, animated: true)
    }

    private func pickImage(_ choice: ImageChoice) {
        pendingImage = nil
        imageChoice = choice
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
            finishBackgroundGesture()
        }
    }

    @objc private func zoomPhoto(_ recognizer: UIPinchGestureRecognizer) {
        guard let photo else { return }
        if recognizer.state == .changed {
            settings.crop.magnify(by: recognizer.scale, around: recognizer.location(in: imageView),
                                  image: photo.size, in: imageView.bounds)
            recognizer.scale = 1
            updatePreview()
        } else if recognizer.state == .ended || recognizer.state == .cancelled {
            finishBackgroundGesture()
        }
    }

    private func finishBackgroundGesture() {
        saveSettings()
        guard panel == .appearance else { return }
        let colors = WallpaperPalette.suggestions(over: sampledBackground(width: 36)).map(\.0)
        textColorRow?.updateColors(colors, selected: settings.textColor.uiColor)
        accentColorRow?.updateColors(colors, selected: settings.accentColor.uiColor)
    }

    private func zoomAction(_ name: String, factor: CGFloat) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: name) { [weak self] _ in
            guard let self else { return false }
            change { $0.crop.zoom = min(Settings.Crop.zoomRange.upperBound,
                                       max(Settings.Crop.zoomRange.lowerBound, $0.crop.zoom * factor)) }
            return true
        }
    }

    @objc private func editGradient(_ gesture: WallpaperGradientGesture) {
        guard settings.background == .gradient else { return }
        if gesture.state == .ended || gesture.state == .cancelled {
            gradientHandles.forEach { $0.isHidden = true }
            finishBackgroundGesture()
            return
        }
        guard let (first, second) = gesture.points, stage.bounds.width > 0, stage.bounds.height > 0 else { return }
        let dx = second.x - first.x
        let dy = second.y - first.y
        if gesture.state == .began {
            let endpoints = (settings.gradient ?? .init()).points(in: stage.bounds)
            let axis = CGPoint(x: endpoints.end.x - endpoints.start.x, y: endpoints.end.y - endpoints.start.y)
            gradientSwapsFingers = dx * axis.x + dy * axis.y < 0
            gradientHandles[0].backgroundColor = settings.firstColor.uiColor.withAlphaComponent(0.87)
            gradientHandles[1].backgroundColor = settings.secondColor.uiColor.withAlphaComponent(0.87)
        }
        let start = gradientSwapsFingers ? second : first
        let end = gradientSwapsFingers ? first : second
        for (handle, point) in zip(gradientHandles, [start, end]) {
            handle.center = point
            handle.isHidden = false
        }
        if gesture.state == .changed, hypot(dx, dy) >= 8 {
            func normalized(_ point: CGPoint) -> CGPoint {
                CGPoint(x: point.x / stage.bounds.width, y: point.y / stage.bounds.height)
            }
            settings.gradient = Settings.Gradient(start: normalized(start), end: normalized(end))
            updatePreview()
        }
    }
}

extension ReminderWallpaperPreview: UIColorPickerViewControllerDelegate, PHPickerViewControllerDelegate,
                                    UISheetPresentationControllerDelegate, UITextViewDelegate, UIGestureRecognizerDelegate,
                                    UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            try DailyWallpaperBlurb.importCSV(from: url)
            reloadDailyBlurb()
            showControls()
        } catch {
            showError(error)
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController is UIColorPickerViewController { finishColorEditing() }
        else { closePanel() }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        cropGestures.contains(gestureRecognizer) && cropGestures.contains(otherGestureRecognizer)
    }

    func textViewDidChange(_ textView: UITextView) {
        change(finish: false) { $0.noteText = textView.text }
    }

    func textViewDidEndEditing(_ textView: UITextView) { finishPendingEdits() }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        applyPickedColor?(color)
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) { finishColorEditing() }

    private func finishColorEditing() {
        applyPickedColor = nil
        finishPendingEdits()
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let choice = imageChoice
        imageChoice = nil
        picker.dismiss(animated: true) { [weak self] in
            guard let choice, let provider = results.first?.itemProvider else { return }
            self?.importImage(provider, as: choice)
        }
    }

    private func importImage(_ provider: NSItemProvider, as choice: ImageChoice) {
        let request = UUID()
        pendingImage = request
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, _ in
            let source = url.flatMap(ReminderWallpaperPhoto.downsample)
            let image = source.map { UIImage(cgImage: $0) }
            let data = choice == .background ? image?.jpegData(compressionQuality: 0.9) : image?.pngData()
            let scribble = choice == .scribble ? source.map(WallpaperScribble.init) : nil
            Task { @MainActor [weak self] in
                guard let self, pendingImage == request else { return }
                pendingImage = nil
                do {
                    guard let image, let data else {
                        throw choice == .scribble ? ReminderProblem.invalidNoteImage : .photoFailed
                    }
                    switch choice {
                    case .background:
                        try ReminderWallpaperPhoto.save(data)
                        photo = image
                        thumbnailSettings = nil
                        change(fileChanged: true) {
                            $0.background = .photo
                            $0.crop = Settings.Crop()
                        }
                        if panel == .background { showControls() }
                    case .scribble:
                        guard let scribble else { throw ReminderProblem.invalidNoteImage }
                        try saveScribble(scribble, data: data)
                    }
                } catch {
                    showError(error)
                }
            }
        }
    }
}
