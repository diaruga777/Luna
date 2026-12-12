import EventKit
import UIKit

final class ColorfulCalendarController: UIViewController, UITextFieldDelegate {
    private weak var workspace: CalendarWorkspace?
    private let calendar = Calendar.current
    private var mode = ColorfulMode.current
    private let bar = UIView()
    private let content = UIView()
    private let tools = UIView()
    private let add = ColorfulAddMenu()
    private let query = UITextField()
    private lazy var menuButton = Colorful.button(String(localized: "Menu"), "line.3.horizontal") { [weak self] in
        if self?.searching == true { self?.search(false) } else { self?.showDrawer() }
    }
    private lazy var titleButton = Colorful.button("") { [weak self] in self?.togglePicker() }
    private lazy var find = Colorful.button(String(localized: "Search"), "magnifyingglass") { [weak self] in self?.search(true) }
    private lazy var today = Colorful.button(String(localized: "Today"), "square") { [weak self] in self?.go(.now, reset: true) }
    private lazy var profile = Colorful.button(String(localized: "Calendar Settings"), "person.crop.circle.fill") { [weak self] in self?.settings() }
    private var picker: ColorfulMonth?
    private var page = UIView()
    private var searching = false
    private var hour: CGFloat = 127
    private var drawer: ColorfulDrawer?
    private var pendingPosition = false
    private var todayNumber = UILabel.calendarText("", 10, .bold, color: Colorful.ink)

    init(workspace: CalendarWorkspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colorful.paper
        content.clipsToBounds = true
        view.addSubview(content)
        view.addSubview(bar)
        view.addSubview(add)
        bar.backgroundColor = Colorful.bar
        bar.clipsToBounds = true
        for item in [menuButton, tools] {
            item.layer.cornerRadius = 22
            item.backgroundColor = Colorful.color(0xe7ecf4, 0x48494d)
        }
        for item in [menuButton, titleButton, tools, profile, query] { bar.addSubview(item) }
        tools.addSubview(find)
        tools.addSubview(today)
        today.addSubview(todayNumber)
        for item in [menuButton, find, today, profile] {
            item.setPreferredSymbolConfiguration(.init(pointSize: item === profile ? 29 : 19, weight: .medium), forImageIn: .normal)
        }
        profile.tintColor = Colorful.accent
        titleButton.semanticContentAttribute = .forceRightToLeft
        titleButton.titleLabel?.font = .systemFont(ofSize: 18)
        titleButton.titleLabel?.adjustsFontSizeToFitWidth = true
        titleButton.contentHorizontalAlignment = .left
        query.placeholder = String(localized: "Search")
        query.textColor = Colorful.ink
        query.font = .systemFont(ofSize: 20)
        query.returnKeyType = .search
        query.clearButtonMode = .whileEditing
        query.delegate = self
        query.isHidden = true
        query.addAction(UIAction { [weak self] _ in self?.refresh(reset: true) }, for: .editingChanged)
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeSwipe))
        edge.edges = .left
        view.addGestureRecognizer(edge)
        let close = UISwipeGestureRecognizer(target: self, action: #selector(dismissOverlay))
        close.direction = .down
        bar.addGestureRecognizer(close)
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(pageSwipe))
            swipe.direction = direction
            swipe.require(toFail: edge)
            content.addGestureRecognizer(swipe)
        }
        add.create = { [weak self] kind in self?.compose(kind) }
        workspace?.agenda.onChange = { [weak self] in self?.refresh() }
        display(animated: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let inset = view.safeAreaInsets
        let w = view.bounds.width
        let usable = w - inset.left - inset.right
        let top = inset.top + 5
        let base = top + 54
        let height = min(picker?.preferredHeight ?? 0, max(0, view.bounds.height - base - 110))
        bar.frame = CGRect(x: 0, y: 0, width: w, height: base + height)
        menuButton.frame = CGRect(x: inset.left + 16, y: top, width: 44, height: 44)
        profile.frame = CGRect(x: w - inset.right - 62, y: top, width: 44, height: 44)
        tools.frame = CGRect(x: profile.frame.minX - 112, y: top, width: 100, height: 44)
        find.frame = CGRect(x: 0, y: 0, width: 48, height: 44)
        today.frame = CGRect(x: 52, y: 0, width: 48, height: 44)
        todayNumber.frame = today.bounds.offsetBy(dx: 0, dy: -1)
        titleButton.frame = CGRect(x: menuButton.frame.maxX + 12, y: top, width: usable - 250, height: 44)
        query.frame = CGRect(x: menuButton.frame.maxX + 12, y: top, width: usable - 88, height: 44)
        picker?.frame = CGRect(x: inset.left, y: base, width: usable, height: height)
        let bottom = searching ? view.keyboardLayoutGuide.layoutFrame.minY : view.bounds.height
        content.frame = CGRect(x: inset.left, y: bar.frame.maxY, width: usable, height: max(0, bottom - bar.frame.maxY))
        page.frame = content.bounds
        add.frame = view.bounds
        if pendingPosition && content.bounds.height > 0 && view.window != nil {
            pendingPosition = false
            refresh(reset: true)
        }
    }

    private func updateTitle() {
        guard let date = workspace?.date else { return }
        let title = calendar.isDate(date, equalTo: .now, toGranularity: .year)
            ? date.formatted(.dateTime.month(.wide)) : date.formatted(.dateTime.month(.abbreviated).year())
        titleButton.setTitle(title + "  ", for: .normal)
        titleButton.accessibilityLabel = date.formatted(.dateTime.month(.wide).year())
        titleButton.setImage(UIImage(systemName: picker == nil ? "arrowtriangle.down.fill" : "arrowtriangle.up.fill",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 7)), for: .normal)
        todayNumber.text = Date.now.formatted(.dateTime.day())
    }

    private func togglePicker() {
        guard let workspace else { return }
        let old = picker
        if old == nil {
            let grid = ColorfulMonth(agenda: workspace.agenda, date: workspace.date, compact: true)
            grid.choose = { [weak self] day in self?.togglePicker(); self?.go(day) }
            grid.changeMonth = { [weak self] date in self?.go(date, keepPicker: true) }
            grid.create = { [weak self] date in self?.compose(.event, day: date) }
            picker = grid
            bar.addSubview(grid)
            grid.alpha = 0
        } else { picker = nil }
        updateTitle()
        view.setNeedsLayout()
        UIView.animate(withDuration: Colorful.duration, delay: 0, usingSpringWithDamping: 0.94, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            old?.alpha = 0
            self.picker?.alpha = 1
            self.view.layoutIfNeeded()
        } completion: { _ in old?.removeFromSuperview() }
    }

    private func go(_ day: Date, mode next: ColorfulMode? = nil, reset: Bool = false, keepPicker: Bool = false, slide: Int = 0) {
        guard let workspace else { return }
        workspace.date = day
        if let next { mode = next; ColorfulMode.current = next }
        if picker != nil {
            togglePicker()
            if keepPicker { togglePicker() }
        }
        if searching { search(false); return }
        display(direction: slide, reset: reset)
    }

    private func search(_ entering: Bool) {
        if picker != nil { togglePicker() }
        searching = entering
        query.text = ""
        query.isHidden = !entering
        menuButton.setImage(UIImage(systemName: entering ? "chevron.left" : "line.3.horizontal"), for: .normal)
        menuButton.accessibilityLabel = entering ? String(localized: "Back") : String(localized: "Menu")
        for view in [titleButton, tools, profile, add] { view.isHidden = entering }
        display()
        if entering { query.becomeFirstResponder() } else { query.resignFirstResponder() }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    private func display(animated: Bool = true, direction: Int = 0, reset: Bool = false) {
        guard let workspace else { return }
        let agenda = workspace.agenda
        let date = workspace.date
        let previous = page
        let timeline = previous as? ColorfulTimeline
        if let timeline { hour = timeline.hour }
        let open: (AgendaEntry) -> Void = { [weak self] in self?.show($0) }
        let day: (Date) -> Void = { [weak self] date in self?.go(date, mode: .day) }
        workspace.extended = searching || mode == .schedule
        if workspace.extended {
            let list = ColorfulSchedule()
            list.choose = day
            list.open = open
            list.visible = { [weak self, weak workspace] date in
                guard let self, let workspace else { return }
                workspace.date = date
                updateTitle()
            }
            page = list
        } else if mode == .month {
            let grid = ColorfulMonth(agenda: agenda, date: date, compact: false)
            grid.choose = day
            grid.open = open
            grid.create = { [weak self] in self?.compose(.event, day: $0) }
            page = grid
        } else {
            let grid = ColorfulTimeline(date: date, mode: mode, agenda: agenda, hour: hour)
            grid.initialHour = reset ? nil : timeline?.scrollHour
            grid.choose = day
            grid.open = open
            grid.create = { [weak self, weak workspace] time, item in
                guard let item else { self?.compose(.event, time: time); return }
                guard let workspace, let event = workspace.agenda.event(for: item) else { return }
                event.startDate = time
                event.endDate = time.addingTimeInterval(item.end.timeIntervalSince(item.start))
                workspace.edit(event)
            }
            page = grid
        }
        content.addSubview(page)
        updateTitle()
        pendingPosition = page is ColorfulSchedule
        view.setNeedsLayout()
        view.layoutIfNeeded()
        agenda.load(around: date, extended: workspace.extended)
        guard animated, Colorful.duration > 0 else { previous.removeFromSuperview(); return }
        let current = page
        let x = CGFloat(direction) * content.bounds.width
        current.alpha = direction == 0 ? 0 : 1
        current.transform = direction == 0 ? CGAffineTransform(scaleX: 0.97, y: 0.97) : CGAffineTransform(translationX: x, y: 0)
        UIView.animate(withDuration: Colorful.duration, delay: 0, usingSpringWithDamping: 0.94,
                       initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            current.alpha = 1
            current.transform = .identity
            previous.alpha = direction == 0 ? 0 : 1
            previous.transform = CGAffineTransform(translationX: -x, y: 0)
        } completion: { _ in previous.removeFromSuperview() }
    }

    private func refresh(reset: Bool = false) {
        guard let workspace else { return }
        updateTitle()
        picker?.refresh()
        (page as? ColorfulMonth)?.refresh()
        (page as? ColorfulTimeline)?.refresh()
        (page as? ColorfulSchedule)?.show(workspace.agenda, date: workspace.date, query: searching ? query.text : nil, reset: reset || !searching)
    }

    @objc private func pageSwipe(_ swipe: UISwipeGestureRecognizer) {
        guard let workspace, !searching && mode != .schedule else { return }
        let step = swipe.direction == .left ? 1 : -1
        let next = calendar.advancing(workspace.date, by: mode.columns * step, mode == .month ? .month : .day)
        go(next, slide: step)
    }

    @objc private func dismissOverlay() {
        if searching { search(false) } else if picker != nil { togglePicker() }
    }

    override func accessibilityPerformEscape() -> Bool {
        guard searching || picker != nil else { return false }
        dismissOverlay()
        return true
    }

    @objc private func edgeSwipe(_ gesture: UIScreenEdgePanGestureRecognizer) {
        if searching {
            if gesture.state == .ended { search(false) }
            return
        }
        if gesture.state == .began { showDrawer(tracking: true) }
        drawer?.drag(gesture)
    }

    private func showDrawer(tracking: Bool = false) {
        guard let workspace, drawer?.superview == nil else { return }
        let drawer = ColorfulDrawer(workspace: workspace, mode: mode)
        drawer.select = { [weak self, weak workspace] option in
            guard let workspace else { return }
            self?.go(workspace.date, mode: option)
        }
        drawer.settings = { [weak self] in self?.settings() }
        drawer.show(in: view, tracking: tracking)
        self.drawer = drawer
    }

    private func settings() {
        guard let workspace else { return }
        let nav = UINavigationController(rootViewController: CalendarSources(workspace: workspace))
        nav.view.tintColor = Colorful.accent
        present(nav, animated: true)
    }

    private func show(_ item: AgendaEntry) {
        guard let workspace else { return }
        query.resignFirstResponder()
        if item.isReminder { workspace.open(item); return }
        guard let event = workspace.agenda.event(for: item) else { workspace.open(item); return }
        let detail = ColorfulEventDetails(workspace: workspace, event: event, item: item)
        let nav = UINavigationController(rootViewController: detail)
        nav.modalPresentationStyle = .fullScreen
        nav.view.tintColor = Colorful.ink
        present(nav, animated: true)
    }

    private func compose(_ kind: ColorfulCreation, day: Date? = nil, time: Date? = nil) {
        guard let workspace else { return }
        let hour = min(23, calendar.component(.hour, from: .now) + 1)
        let date = day ?? workspace.date
        let start = time ?? calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) ?? date
        if kind == .task {
            workspace.newColorfulTask(start: start, includesTime: time != nil)
            return
        }
        let composer = ColorfulComposer(workspace: workspace, kind: kind, start: start, allDay: day != nil)
        let nav = UINavigationController(rootViewController: composer)
        nav.view.tintColor = Colorful.accent
        nav.sheetPresentationController?.prefersGrabberVisible = true
        present(nav, animated: true)
    }
}
