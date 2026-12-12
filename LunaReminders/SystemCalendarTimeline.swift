import UIKit

final class SystemCalendarTimeline: UIView, UIGestureRecognizerDelegate {
    private let calendar = Calendar.current
    private let agenda: CalendarAgenda
    private let start: Date
    private let columns: Int
    private let header = UIView()
    private let allDay = UIScrollView()
    private let scroll = UIScrollView()
    private let clock = UIView()
    private let preview = UILabel.calendarText("", 15, .semibold, color: .white)
    private var hour: CGFloat
    private var lastSize = CGSize.zero
    private var pinchHour: CGFloat = 0
    private var timer: Timer?
    private let gutter: CGFloat = 76
    private let top: CGFloat = 26
    private var columnWidth: CGFloat { max(1, (bounds.width - gutter) / CGFloat(columns)) }
    private var adjacent: SystemCalendarTimeline?
    private var pageStep = 1
    private var moving: AgendaEntry?
    private var dragOffset: CGFloat = 0
    var select: ((Date, Int) -> Void)?
    var open: ((AgendaEntry) -> Void)?
    var create: ((Date, AgendaEntry?) -> Void)?
    var hourChanged: ((CGFloat) -> Void)?
    var scrollHour: CGFloat? { lastSize == .zero ? nil : scroll.contentOffset.y / hour }
    var initialHour: CGFloat?

    init(date: Date, multi: Bool, agenda: CalendarAgenda, hour: CGFloat) {
        self.agenda = agenda
        self.start = calendar.startOfDay(for: date)
        self.columns = multi ? 2 : 1
        self.hour = hour
        super.init(frame: .zero)
        addSubview(header)
        addSubview(allDay)
        addSubview(scroll)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        scroll.accessibilityIdentifier = "calendar-hours"
        allDay.contentInsetAdjustmentBehavior = .never
        scroll.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
        hold.minimumPressDuration = 0.42
        scroll.addGestureRecognizer(hold)
        let paging = UIPanGestureRecognizer(target: self, action: #selector(panned))
        paging.delegate = self
        paging.maximumNumberOfTouches = 1
        addGestureRecognizer(paging)
        scroll.panGestureRecognizer.require(toFail: paging)
        allDay.panGestureRecognizer.require(toFail: paging)
        preview.backgroundColor = .systemRed
        preview.layer.cornerRadius = 7
        preview.clipsToBounds = true
        preview.isUserInteractionEnabled = false
        clock.isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        if window != nil && isUserInteractionEnabled {
            timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateTime() }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize, bounds.width > gutter, bounds.height > 0 else { return }
        let first = lastSize == .zero
        lastSize = bounds.size
        refresh()
        if first {
            let focus: CGFloat = calendar.isDateInToday(start) ? calendar.hourPosition(.now, on: start) - 3 : 7.6
            setOffset((initialHour ?? focus) * hour)
        }
    }

    private func setOffset(_ y: CGFloat) {
        scroll.contentOffset.y = max(0, min(scroll.contentSize.height - scroll.bounds.height, y))
    }

    func refresh() {
        guard lastSize != .zero else { return }
        header.subviews.forEach { $0.removeFromSuperview() }
        allDay.subviews.forEach { $0.removeFromSuperview() }
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 106)
        let week = calendar.first(.weekOfYear, of: start)
        let width = bounds.width / 7
        for i in 0..<7 {
            let day = calendar.advancing(week, by: i)
            let color: UIColor = calendar.isDateInWeekend(day) ? .secondaryLabel : .label
            let x = CGFloat(i) * width
            let label = UILabel.calendarText(day.formatted(.dateTime.weekday(.narrow)), 13, .semibold, color: color)
            label.frame = CGRect(x: x, y: 0, width: width, height: 20)
            header.addSubview(label)
            let button = UIButton(type: .system)
            button.frame = CGRect(x: x, y: 18, width: width, height: 44)
            button.setTitle(day.formatted(.dateTime.day()), for: .normal)
            button.accessibilityLabel = day.formatted(date: .complete, time: .omitted)
            let selected = day == start
            button.titleLabel?.font = .systemFont(ofSize: 22, weight: selected ? .semibold : .regular)
            button.tintColor = selected ? (calendar.isDateInToday(day) ? .white : .systemBackground)
                : calendar.isDateInToday(day) ? .systemRed : color
            if selected || (columns > 1 && day == calendar.advancing(start, by: 1)) {
                let mark = UIView(frame: CGRect(x: button.frame.midX - 17, y: 23, width: 34, height: 33))
                mark.backgroundColor = selected ? (calendar.isDateInToday(day) ? .systemRed : .label) : .systemFill
                mark.layer.cornerRadius = 8
                header.addSubview(mark)
            }
            button.addAction(UIAction { [weak self] _ in self?.select?(day, day < (self?.start ?? day) ? -1 : 1) }, for: .touchUpInside)
            header.addSubview(button)
        }
        header.calendarLine(CGRect(x: 0, y: 65, width: bounds.width, height: 0.5))
        var count = 0
        for i in 0..<columns {
            let day = calendar.advancing(start, by: i)
            let single = columns == 1
            let title = day.formatted(.dateTime.weekday(single ? .wide : .abbreviated)) + " – " +
                (single ? day.formatted(.dateTime.month(.abbreviated).day().year()) : day.formatted(.dateTime.month(.abbreviated).day()))
            let label = UILabel.calendarText(title, 18, .semibold, color: single ? .label :
                (calendar.isDateInToday(day) ? .systemRed : calendar.isDateInWeekend(day) ? .secondaryLabel : .label))
            let left = gutter + CGFloat(i) * columnWidth
            label.frame = CGRect(x: single ? 0 : left, y: 66, width: single ? bounds.width : columnWidth, height: 39)
            header.addSubview(label)
            if !single { header.calendarLine(CGRect(x: left, y: 66, width: 0.5, height: 40)) }
            let items = agenda.items(on: day).filter(\.allDay)
            count = max(count, items.count)
            for (index, item) in items.enumerated() {
                let button = eventButton(item)
                button.frame = CGRect(x: left + 2, y: CGFloat(index) * 32, width: columnWidth - 4, height: 30)
                allDay.addSubview(button)
            }
        }
        let height = CGFloat(min(count, 3)) * 32
        allDay.frame = CGRect(x: 0, y: 106, width: bounds.width, height: height)
        allDay.contentSize = CGSize(width: bounds.width, height: CGFloat(count) * 32)
        if count > 0 {
            let label = UILabel.calendarText(String(localized: "all-day"), 16, color: .secondaryLabel, alignment: .right)
            label.frame = CGRect(x: 0, y: 0, width: gutter - 6, height: 30)
            allDay.addSubview(label)
        }
        scroll.frame = CGRect(x: 0, y: 106 + height, width: bounds.width, height: max(0, bounds.height - 106 - height))
        header.calendarLine(CGRect(x: 0, y: 105, width: bounds.width, height: 0.5))
        renderHours()
    }

    private func eventButton(_ item: AgendaEntry) -> UIButton {
        let button = UIButton(type: .custom)
        button.backgroundColor = item.color.withAlphaComponent(item.completed ? 0.10 : 0.24)
        button.layer.cornerRadius = item.isReminder ? 14 : 5
        button.clipsToBounds = true
        var config = UIButton.Configuration.plain()
        config.contentInsets = .init(top: 2, leading: 5, bottom: 2, trailing: 3)
        config.title = item.title
        config.subtitle = item.allDay ? nil : item.location
        config.baseForegroundColor = item.completed ? .tertiaryLabel : item.color
        config.titleLineBreakMode = .byTruncatingTail
        if item.isReminder { config.image = UIImage(systemName: item.completed ? "checkmark.circle.fill" : "circle") }
        config.imagePadding = 4
        button.configuration = config
        button.contentHorizontalAlignment = .leading
        button.contentVerticalAlignment = .top
        button.addAction(UIAction { [weak self] _ in self?.open?(item) }, for: .touchUpInside)
        return button
    }

    private var eventFrames: [(CGRect, AgendaEntry)] = []

    private func renderHours() {
        scroll.subviews.forEach { $0.removeFromSuperview() }
        eventFrames.removeAll()
        scroll.accessibilityValue = Double(hour / 66).formatted(.percent.precision(.fractionLength(0)))
        scroll.contentSize = CGSize(width: bounds.width, height: top + hour * 24 + 105)
        for index in 0...24 {
            let y = top + hour * CGFloat(index)
            // Format labels on an ordinary day so spring-forward still has a 2 AM gridline.
            let time = calendar.date(bySettingHour: index % 24, minute: 0, second: 0,
                                     of: Date(timeIntervalSinceReferenceDate: 0)) ?? start
            let text = index == 12 ? String(localized: "Noon") : time.formatted(.dateTime.hour())
            let label = UILabel.calendarText(text, 19, .medium, color: .secondaryLabel, alignment: .right)
            label.frame = CGRect(x: 1, y: y - 13, width: gutter - 7, height: 26)
            scroll.addSubview(label)
            scroll.calendarLine(CGRect(x: gutter, y: y, width: bounds.width - gutter, height: 0.5))
        }
        for i in 0..<columns {
            let left = gutter + CGFloat(i) * columnWidth
            let day = calendar.advancing(start, by: i)
            if columns > 1 { scroll.calendarLine(CGRect(x: left, y: 0, width: 0.5, height: top + hour * 24)) }
            let placements = AgendaEntry.placements(agenda.items(on: day), day: day, calendar: calendar, minimumHours: 28 / hour)
            for placement in placements {
                let width = columnWidth / CGFloat(placement.count)
                let button = eventButton(placement.entry)
                button.frame = CGRect(x: left + CGFloat(placement.lane) * width + 1, y: top + placement.top * hour,
                                      width: max(1, width - 2), height: (placement.bottom - placement.top) * hour - 1)
                scroll.addSubview(button)
                eventFrames.append((button.frame, placement.entry))
            }
        }
        updateTime()
    }

    private func updateTime() {
        clock.removeFromSuperview()
        clock.subviews.forEach { $0.removeFromSuperview() }
        let now = Date.now
        guard let index = (0..<columns).first(where: { calendar.isDateInToday(calendar.advancing(start, by: $0)) }) else { return }
        let y = top + hour * calendar.hourPosition(now, on: now)
        clock.frame = CGRect(x: 0, y: y - 12, width: bounds.width, height: 24)
        let label = UILabel.calendarText(now.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()), 16, .bold, color: .white)
        label.backgroundColor = .systemRed
        label.layer.cornerRadius = 12
        label.clipsToBounds = true
        label.frame = CGRect(x: 16, y: 0, width: gutter - 19, height: 24)
        clock.addSubview(label)
        let line = UIView(frame: CGRect(x: gutter + CGFloat(index) * columnWidth, y: 11, width: columnWidth, height: 2))
        line.backgroundColor = .systemRed
        clock.addSubview(line)
        scroll.addSubview(clock)
    }

    @objc private func pinched(_ sender: UIPinchGestureRecognizer) {
        if sender.state == .began { pinchHour = (sender.location(in: scroll).y - top) / hour }
        let y = sender.location(in: scroll).y - scroll.contentOffset.y
        hour = min(168, max(40, hour * sender.scale))
        sender.scale = 1
        renderHours()
        setOffset(top + pinchHour * hour - y)
        hourChanged?(hour)
    }

    @objc private func pressed(_ sender: UILongPressGestureRecognizer) {
        let point = sender.location(in: scroll)
        if sender.state == .began {
            let hit = eventFrames.first { $0.0.contains(point) }
            moving = hit?.1
            dragOffset = hit.map { point.y - $0.0.minY } ?? 0
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        if let moving, moving.isReminder || !moving.writable || moving.start < start { return }
        let column = min(columns - 1, max(0, Int((point.x - gutter) / columnWidth)))
        let minutes = min(1425, max(0, Int(((point.y - top - dragOffset) / hour * 4).rounded()) * 15))
        let day = calendar.advancing(start, by: column)
        guard let time = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) else { return }
        switch sender.state {
        case .began, .changed:
            preview.text = time.formatted(date: .omitted, time: .shortened) + " " + (moving?.title ?? String(localized: "New Event"))
            preview.frame = CGRect(x: gutter + CGFloat(column) * columnWidth + 1, y: top + CGFloat(minutes) / 60 * hour,
                                   width: columnWidth - 2, height: max(30, hour * (moving.map { $0.end.timeIntervalSince($0.start) / 3600 } ?? 1)))
            scroll.addSubview(preview)
        default:
            preview.removeFromSuperview()
            if sender.state == .ended { create?(time, moving) }
            moving = nil
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: self)
        return abs(v.x) > abs(v.y)
    }

    @objc private func panned(_ sender: UIPanGestureRecognizer) {
        guard let container = superview, bounds.width > 0 else { return }
        let x = max(-bounds.width, min(bounds.width, sender.translation(in: container).x))
        let velocity = sender.velocity(in: container).x
        if sender.state == .began {
            pageStep = sender.location(in: self).y < 65 ? 7 : columns
        }
        let step = x < 0 ? 1 : -1
        let target = calendar.advancing(start, by: step * pageStep)
        let finish = sender.state == .ended && (abs(x) > bounds.width * 0.32 || abs(velocity) > 420)
            && (x * velocity >= 0 || abs(velocity) < 180)
        if UIAccessibility.isReduceMotionEnabled {
            if finish { select?(target, 0) }
            return
        }
        if sender.state == .began || sender.state == .changed {
            if adjacent?.start != target {
                adjacent?.removeFromSuperview()
                let next = SystemCalendarTimeline(date: target, multi: columns > 1, agenda: agenda, hour: hour)
                next.initialHour = scrollHour
                next.isUserInteractionEnabled = false
                next.frame = bounds
                container.addSubview(next)
                next.layoutIfNeeded()
                adjacent = next
            }
            transform = CGAffineTransform(translationX: x, y: 0)
            adjacent?.transform = CGAffineTransform(translationX: x + CGFloat(step) * bounds.width, y: 0)
            return
        }
        guard let next = adjacent else { return }
        let commit = finish && next.start == target
        let width = bounds.width * (next.start > start ? 1 : -1)
        adjacent = nil
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.95,
                       initialSpringVelocity: min(5, abs(velocity) / bounds.width), options: .beginFromCurrentState) {
            self.transform = CGAffineTransform(translationX: commit ? -width : 0, y: 0)
            next.transform = CGAffineTransform(translationX: commit ? 0 : width, y: 0)
        } completion: { [weak self] _ in
            next.removeFromSuperview()
            if commit, self?.window != nil { self?.select?(target, 0) }
        }
    }
}
