import UIKit

final class ColorfulTimeline: UIView {
    private let calendar = Calendar.current
    private let start: Date
    private let columns: Int
    private let agenda: CalendarAgenda
    private let header = UIView()
    private let allDay = UIScrollView()
    private let scroll = UIScrollView()
    private let hours = UIView()
    private let nowLine = UIView()
    private let preview = UILabel.calendarText("", 14, .medium, color: Colorful.onAdd)
    private var lastSize = CGSize.zero
    private var timer: Timer?
    private var pinchHour: CGFloat = 0
    private let gutter = Colorful.gutter
    private var width: CGFloat { max(1, (bounds.width - gutter) / CGFloat(columns)) }
    private var eventFrames: [(CGRect, AgendaEntry)] = []
    private var moving: AgendaEntry?
    private var dragOffset: CGFloat = 0
    private(set) var hour: CGFloat
    var initialHour: CGFloat?
    var scrollHour: CGFloat? { lastSize == .zero ? nil : scroll.contentOffset.y / hour }
    var choose: ((Date) -> Void)?
    var create: ((Date, AgendaEntry?) -> Void)?
    var open: ((AgendaEntry) -> Void)?

    init(date: Date, mode: ColorfulMode, agenda: CalendarAgenda, hour: CGFloat) {
        self.agenda = agenda
        self.start = calendar.first(mode == .week ? .weekOfYear : .day, of: date)
        self.columns = mode.columns
        self.hour = hour
        super.init(frame: .zero)
        backgroundColor = Colorful.paper
        header.backgroundColor = Colorful.bar
        header.layer.shadowOpacity = 0.22
        header.layer.shadowOffset = CGSize(width: 0, height: 2)
        header.layer.shadowRadius = 2
        addSubview(scroll)
        addSubview(header)
        addSubview(allDay)
        for view in [scroll, allDay] { view.contentInsetAdjustmentBehavior = .never }
        scroll.addSubview(hours)
        scroll.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(zoom)))
        scroll.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(hold)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap))
        tap.cancelsTouchesInView = false
        scroll.addGestureRecognizer(tap)
        nowLine.isUserInteractionEnabled = false
        nowLine.backgroundColor = Colorful.ink
        let dot = UIView(frame: CGRect(x: -4, y: -3.5, width: 8, height: 8))
        dot.backgroundColor = Colorful.ink
        dot.layer.cornerRadius = 4
        nowLine.addSubview(dot)
        preview.backgroundColor = Colorful.add
        preview.layer.cornerRadius = 5
        preview.clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        if window != nil {
            timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateClock() }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize, bounds.width > gutter, bounds.height > 0 else { return }
        let first = lastSize == .zero
        lastSize = bounds.size
        UIView.performWithoutAnimation { refresh() }
        if first {
            let visibleToday = (0..<columns).contains { calendar.isDateInToday(calendar.advancing(start, by: $0)) }
            let focus: CGFloat = visibleToday ? calendar.hourPosition(.now, on: .now) - 3.3 : 7.6
            setOffset((initialHour ?? focus) * hour)
        }
    }

    private func setOffset(_ y: CGFloat) {
        scroll.contentOffset.y = max(0, min(scroll.contentSize.height - scroll.bounds.height, y))
    }

    func refresh() {
        guard !lastSize.equalTo(.zero) else { return }
        header.subviews.forEach { $0.removeFromSuperview() }
        allDay.subviews.forEach { $0.removeFromSuperview() }
        var rows = 0
        for i in 0..<columns {
            let day = calendar.advancing(start, by: i)
            let x = gutter + CGFloat(i) * width
            let single = columns == 1
            let dayButton = Colorful.button("") { [weak self] in
                self?.choose?(day)
            }
            dayButton.accessibilityLabel = day.formatted(date: .complete, time: .omitted)
            dayButton.frame = CGRect(x: single ? 0 : x, y: 0, width: single ? gutter : width, height: 64)
            let upper = day.formatted(.dateTime.weekday(columns == 7 ? .narrow : .abbreviated)).uppercased()
            let label = UILabel.calendarText(upper, 11, .medium, color: calendar.isDateInToday(day) ? Colorful.accent : Colorful.muted)
            label.frame = CGRect(x: 0, y: 6, width: dayButton.bounds.width, height: 17)
            dayButton.addSubview(label)
            let number = Colorful.dayLabel(day, size: 19, diameter: 36, muted: columns == 7)
            number.center = CGPoint(x: dayButton.bounds.midX, y: 39)
            dayButton.addSubview(number)
            header.addSubview(dayButton)
            let items = agenda.items(on: day).filter(\.allDay)
            rows = max(rows, items.count)
            for (row, item) in items.enumerated() {
                let card = ColorfulCard(item: item, scale: .small) { [weak self] in self?.open?($0) }
                card.frame = CGRect(x: x + 1, y: CGFloat(row * 21), width: width - 3, height: 19)
                allDay.addSubview(card)
            }
        }
        let content = CGFloat(rows * 21)
        let visible = min(63, content)
        let height = columns == 1 ? max(64, visible + 10) : 64 + visible
        allDay.frame = CGRect(x: 0, y: columns == 1 ? 6 : 61, width: bounds.width, height: visible)
        allDay.contentSize = CGSize(width: bounds.width, height: content)
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        scroll.frame = CGRect(x: 0, y: height, width: bounds.width, height: max(0, bounds.height - height))
        renderHours()
    }

    private func renderHours() {
        hours.subviews.forEach { $0.removeFromSuperview() }
        eventFrames.removeAll()
        hours.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 24 * hour + 90)
        scroll.contentSize = hours.bounds.size
        for index in 0...24 {
            let y = CGFloat(index) * hour
            if index > 0 {
                let time = calendar.date(bySettingHour: index % 24, minute: 0, second: 0, of: start) ?? start
                let label = UILabel.calendarText(time.formatted(.dateTime.hour()), 12, color: Colorful.muted, alignment: .right)
                label.frame = CGRect(x: 1, y: y - 11, width: gutter - 18, height: 22)
                hours.addSubview(label)
            }
            hours.calendarLine(CGRect(x: gutter - 7, y: y, width: bounds.width - gutter + 7, height: 0.6))
        }
        for i in 0..<columns {
            let left = gutter + width * CGFloat(i)
            let day = calendar.advancing(start, by: i)
            hours.calendarLine(CGRect(x: left, y: 0, width: 0.6, height: hours.bounds.height))
            let items = agenda.items(on: day)
            let placements = AgendaEntry.placements(items, day: day, calendar: calendar, minimumHours: max(0.5, 23 / hour))
            for placement in placements {
                let laneWidth = width / CGFloat(placement.count)
                let card = ColorfulCard(item: placement.entry, scale: .block) { [weak self] in self?.open?($0) }
                card.frame = CGRect(x: left + CGFloat(placement.lane) * laneWidth + 1, y: placement.top * hour,
                                    width: max(1, laneWidth - min(12, laneWidth * 0.08)),
                                    height: (placement.bottom - placement.top) * hour - 2)
                hours.addSubview(card)
                eventFrames.append((card.frame, placement.entry))
            }
        }
        updateClock()
    }

    private func updateClock() {
        nowLine.removeFromSuperview()
        guard let index = (0..<columns).first(where: { calendar.isDateInToday(calendar.advancing(start, by: $0)) }) else { return }
        nowLine.frame = CGRect(x: gutter + width * CGFloat(index), y: hour * calendar.hourPosition(.now, on: .now),
                               width: width, height: 1)
        hours.addSubview(nowLine)
    }

    @objc private func zoom(_ sender: UIPinchGestureRecognizer) {
        if sender.state == .began { pinchHour = sender.location(in: scroll).y / hour }
        let y = sender.location(in: scroll).y - scroll.contentOffset.y
        hour = max(50, min(205, hour * sender.scale))
        sender.scale = 1
        renderHours()
        setOffset(pinchHour * hour - y)
    }

    private func position(at point: CGPoint) -> (Date, CGRect) {
        let index = min(columns - 1, max(0, Int((point.x - gutter) / width)))
        let day = calendar.advancing(start, by: index)
        let minutes = min(1425, max(0, Int(((point.y - dragOffset) / hour * 4).rounded()) * 15))
        let time = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) ?? day
        let duration = moving.map { max(0.5, $0.end.timeIntervalSince($0.start) / 3600) } ?? 1
        return (time, CGRect(x: gutter + CGFloat(index) * width + 1, y: CGFloat(minutes) / 60 * hour,
                             width: width - 2, height: hour * duration))
    }

    @objc private func tap(_ sender: UITapGestureRecognizer) {
        let point = sender.location(in: hours)
        guard point.x >= gutter, point.y < 24 * hour, !eventFrames.contains(where: { $0.0.contains(point) }) else { return }
        create?(position(at: point).0, nil)
    }

    @objc private func hold(_ sender: UILongPressGestureRecognizer) {
        let point = sender.location(in: hours)
        if sender.state == .began {
            let hit = eventFrames.first { $0.0.contains(point) }
            moving = hit?.1
            dragOffset = hit.map { point.y - $0.0.minY } ?? 0
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        defer {
            if sender.state != .began && sender.state != .changed {
                preview.removeFromSuperview()
                moving = nil
                dragOffset = 0
            }
        }
        if let moving, moving.isReminder || !moving.writable { return }
        let (time, rect) = position(at: point)
        if sender.state == .began || sender.state == .changed {
            preview.frame = rect
            preview.text = time.formatted(date: .omitted, time: .shortened) + " " + (moving?.title ?? String(localized: "Event"))
            hours.addSubview(preview)
        } else if sender.state == .ended { create?(time, moving) }
    }
}
