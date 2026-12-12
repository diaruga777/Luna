import UIKit

final class SystemCalendarController: UIViewController, UISearchBarDelegate {
    private enum Level { case year, month, day }
    private enum DayStyle: Int, CaseIterable {
        case single, multi, list
        var title: String { ["Single Day", "Multi Day", "List"][rawValue] }
        var symbol: String { ["rectangle.split.1x2", "rectangle.split.2x2", "list.bullet"][rawValue] }
    }

    private weak var workspace: CalendarWorkspace?
    private var level: Level = .month
    private var density = CalendarDensity(rawValue: UserDefaults.standard.object(forKey: "calendar.density") as? Int ?? 2) ?? .details
    private var dayStyle = DayStyle(rawValue: UserDefaults.standard.integer(forKey: "calendar.dayStyle")) ?? .single
    private var hour: CGFloat = 66
    private var search: UISearchBar?
    private var grid: SystemCalendarGrid?
    private var timeline: SystemCalendarTimeline?
    private var list: SystemCalendarList?
    private var canvas = UIView()
    private let actions = UIToolbar()
    private var zoomPoint: CGPoint?
    private var monthPoint: CGPoint?
    private let calendar = Calendar.current

    init(workspace: CalendarWorkspace) {
        self.workspace = workspace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        workspace?.agenda.onChange = { [weak self] in self?.refresh() }
        let today = UIBarButtonItem(title: String(localized: "Today"), primaryAction: UIAction { [weak self] _ in
            guard let self, let workspace else { return }
            workspace.date = .now
            if let grid {
                grid.jump(to: .now, animated: true)
                workspace.agenda.load(around: .now)
                updateBar()
                refresh()
            } else { display(direction: 0, resetTime: true) }
        })
        today.accessibilityIdentifier = "calendar-today"
        let calendars = item("calendar", "Calendars") { [weak self] in self?.sheet(inbox: false) }
        let inbox = item("tray", "Inbox") { [weak self] in self?.sheet(inbox: true) }
        actions.tintColor = .label
        actions.items = [today, .flexibleSpace(), calendars, inbox]
        actions.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(actions)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            actions.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            actions.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -6)
        ])
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeSwipe))
        edge.edges = .left
        view.addGestureRecognizer(edge)
        display(animated: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = view.safeAreaInsets.top
        let bottom = search == nil ? actions.frame.minY : view.keyboardLayoutGuide.layoutFrame.minY
        canvas.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: max(0, bottom - top))
        let height = grid != nil && list != nil ? min(417, canvas.bounds.height * 0.55) : 0
        grid?.frame = height == 0 ? canvas.bounds : CGRect(x: 0, y: 0, width: canvas.bounds.width, height: height)
        timeline?.frame = canvas.bounds
        list?.frame = CGRect(x: 0, y: height, width: canvas.bounds.width, height: canvas.bounds.height - height)
    }

    private func item(_ symbol: String, _ title: String, action: @escaping () -> Void) -> UIBarButtonItem {
        let button = UIBarButtonItem(image: UIImage(systemName: symbol), primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = title
        return button
    }

    private func sheet(inbox: Bool) {
        guard let workspace else { return }
        let controller: UIViewController = inbox ? CalendarInvitations(workspace: workspace) : CalendarSources(workspace: workspace)
        let nav = UINavigationController(rootViewController: controller)
        nav.view.tintColor = .systemRed
        present(nav, animated: true)
    }

    private func updateBar() {
        guard let workspace else { return }
        navigationItem.titleView = search
        if let search {
            navigationItem.leftBarButtonItem = nil
            navigationItem.rightBarButtonItems = [item("xmark", "Close Search") { [weak self] in
                self?.search = nil
                self?.display()
            }]
            search.sizeToFit()
            return
        }
        navigationItem.leftBarButtonItem = nil
        let add = item("plus", "New Event") { [weak self] in
            if let workspace = self?.workspace { workspace.newEvent(on: workspace.date) }
        }
        let find = item("magnifyingglass", "Search") { [weak self] in
            guard let self else { return }
            let bar = UISearchBar()
            bar.delegate = self
            bar.placeholder = String(localized: "Search")
            bar.searchBarStyle = .minimal
            bar.autocapitalizationType = .none
            search = bar
            display()
            bar.becomeFirstResponder()
        }
        var buttons = [add, find]
        if level != .year {
            var config = UIButton.Configuration.plain()
            config.title = level == .month ? workspace.date.formatted(.dateTime.year()) : workspace.date.formatted(.dateTime.month(.wide))
            config.image = UIImage(systemName: "chevron.backward", withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))
            config.imagePadding = 6
            config.titleTextAttributesTransformer = .init { attributes in
                var result = attributes
                result.font = .systemFont(ofSize: 20, weight: .medium)
                return result
            }
            config.baseForegroundColor = .label
            config.contentInsets = .init(top: 0, leading: 7, bottom: 0, trailing: 10)
            let back = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.back() })
            back.accessibilityIdentifier = "calendar-back"
            navigationItem.leftBarButtonItem = UIBarButtonItem(customView: back)
            let symbol = level == .day ? dayStyle.symbol : density.symbol
            let mode = UIBarButtonItem(image: UIImage(systemName: symbol) ?? UIImage(systemName: "rectangle.grid.1x2"))
            mode.accessibilityLabel = String(localized: "View")
            mode.accessibilityIdentifier = "calendar-view"
            if level == .day {
                mode.menu = UIMenu(children: DayStyle.allCases.map { style in
                    UIAction(title: style.title, image: UIImage(systemName: style.symbol),
                             state: style == dayStyle ? .on : .off) { [weak self] _ in
                        self?.dayStyle = style
                        UserDefaults.standard.set(style.rawValue, forKey: "calendar.dayStyle")
                        self?.display()
                    }
                })
            } else {
                let actions = CalendarDensity.allCases.map { option in
                    UIAction(title: option.title, image: UIImage(systemName: option.symbol),
                             state: option == density ? .on : .off) { [weak self] _ in
                        self?.setDensity(option)
                    }
                }
                mode.menu = UIMenu(children: [UIMenu(options: .displayInline, children: Array(actions.prefix(3))), actions[3]])
            }
            buttons.append(mode)
        }
        navigationItem.rightBarButtonItems = buttons
    }

    private func setDensity(_ option: CalendarDensity) {
        density = option
        UserDefaults.standard.set(option.rawValue, forKey: "calendar.density")
        display()
    }

    @objc private func edgeSwipe(_ pan: UIScreenEdgePanGestureRecognizer) {
        if pan.state == .ended, pan.translation(in: view).x > 50 { back() }
    }

    private func back() {
        if search != nil { search = nil; display(); return }
        guard level != .year else { return }
        let origin = level == .day ? zoomPoint : monthPoint
        level = level == .day ? .month : .year
        display(origin: origin, reverse: true)
    }

    private func display(animated: Bool = true, origin: CGPoint? = nil, reverse: Bool = false,
                         direction: Int = 0, resetTime: Bool = false) {
        guard let workspace else { return }
        let previous = canvas
        previous.isUserInteractionEnabled = false
        let scrollHour = resetTime ? nil : timeline?.scrollHour
        canvas = UIView(frame: previous.frame)
        canvas.clipsToBounds = true
        canvas.backgroundColor = .systemBackground
        view.addSubview(canvas)
        timeline = nil
        grid = nil
        list = nil
        let date = workspace.date
        let agenda = workspace.agenda
        workspace.extended = search != nil || (level == .day && dayStyle == .list)
        actions.isHidden = search != nil
        updateBar()
        if search == nil && level != .day {
            let grid = SystemCalendarGrid(date: date, year: level == .year, density: density, agenda: agenda)
            grid.visibleMonth = { [weak self, weak workspace] month in
                guard let self, let workspace else { return }
                let differentYear = !calendar.isDate(month, equalTo: workspace.date, toGranularity: .year)
                workspace.date = month
                if differentYear { updateBar() }
                if level != .year { workspace.agenda.load(around: month) }
            }
            grid.choose = { [weak self, weak workspace] day, point in
                guard let self, let workspace else { return }
                if level == .month && density == .list && !calendar.isDate(workspace.date, inSameDayAs: day) {
                    workspace.date = day
                    self.grid?.jump(to: day, animated: false)
                    refresh()
                    return
                }
                workspace.date = day
                if level == .year { monthPoint = point; level = .month }
                else { zoomPoint = point; level = .day }
                display(origin: point)
            }
            grid.add = { [weak workspace] in workspace?.newEvent(on: $0, allDay: true) }
            grid.zoom = { [weak self] step in
                guard let self else { return }
                if level == .year {
                    if step > 0 { level = .month; display(origin: monthPoint) }
                } else if let next = CalendarDensity(rawValue: min(2, density.rawValue) + step), next != .list {
                    setDensity(next)
                } else if step < 0 { back() }
            }
            if density == .list && level == .month {
                for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
                    let swipe = UISwipeGestureRecognizer(target: self, action: #selector(changeMonth))
                    swipe.direction = direction
                    grid.addGestureRecognizer(swipe)
                }
            }
            canvas.addSubview(grid)
            self.grid = grid
        }
        if workspace.extended || (level == .month && density == .list) {
            let list = SystemCalendarList()
            list.open = { [weak workspace] in workspace?.open($0) }
            list.toggle = { [weak workspace] in workspace?.toggle($0) }
            if level == .day && search == nil {
                list.visibleDay = { [weak self, weak workspace] day in
                    guard let self, let workspace else { return }
                    let changed = !calendar.isDate(day, equalTo: workspace.date, toGranularity: .month)
                    workspace.date = day
                    if changed { updateBar() }
                }
            }
            canvas.addSubview(list)
            self.list = list
        } else if level == .day {
            let timeline = SystemCalendarTimeline(date: date, multi: dayStyle == .multi, agenda: agenda, hour: hour)
            timeline.initialHour = scrollHour
            timeline.hourChanged = { [weak self] in self?.hour = $0 }
            timeline.select = { [weak self, weak workspace] day, direction in
                workspace?.date = day
                self?.display(animated: direction != 0, direction: direction)
            }
            timeline.open = { [weak workspace] in workspace?.open($0) }
            timeline.create = { [weak workspace] time, item in
                guard let workspace else { return }
                guard let item else { workspace.newEvent(on: time, at: time); return }
                guard let event = workspace.agenda.event(for: item) else { return }
                event.startDate = time
                event.endDate = time.addingTimeInterval(item.end.timeIntervalSince(item.start))
                workspace.edit(event)
            }
            canvas.addSubview(timeline)
            self.timeline = timeline
        }
        view.setNeedsLayout()
        view.layoutIfNeeded()
        agenda.load(around: date, extended: workspace.extended)
        refresh()
        guard animated, !UIAccessibility.isReduceMotionEnabled else { previous.removeFromSuperview(); return }
        let current = canvas
        let center = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        let focus = origin ?? center
        let dx = focus.x - center.x
        let dy = focus.y - center.y
        let slide = CGFloat(direction) * canvas.bounds.width
        let small = CGAffineTransform(translationX: dx * 0.8, y: dy * 0.8).scaledBy(x: 0.2, y: 0.2)
        let large = CGAffineTransform(translationX: -dx, y: -dy).scaledBy(x: 2, y: 2)
        current.alpha = direction == 0 ? 0 : 1
        current.transform = direction != 0 ? CGAffineTransform(translationX: slide, y: 0)
            : origin != nil ? (reverse ? large : small) : CGAffineTransform(scaleX: 0.98, y: 0.98)
        UIView.animate(withDuration: origin != nil ? 0.42 : 0.32, delay: 0, usingSpringWithDamping: 0.92,
                       initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            current.transform = .identity
            current.alpha = 1
            previous.alpha = direction == 0 ? 0 : 1
            previous.transform = direction != 0 ? CGAffineTransform(translationX: -slide, y: 0)
                : origin != nil ? (reverse ? small : large) : .identity
        } completion: { _ in previous.removeFromSuperview() }
    }

    @objc private func changeMonth(_ sender: UISwipeGestureRecognizer) {
        guard let workspace else { return }
        let step = sender.direction == .left ? 1 : -1
        workspace.date = calendar.advancing(workspace.date, by: step, .month)
        display(direction: step)
    }

    private func refresh() {
        guard let workspace else { return }
        grid?.refresh()
        timeline?.refresh()
        list?.show(workspace.agenda, date: workspace.date, oneDay: level == .month, query: search?.text)
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { refresh() }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }
}
