import UIKit

final class ColorfulMonth: UIView {
    private let agenda: CalendarAgenda
    private let date: Date
    private let calendar = Calendar.current
    private let compact: Bool
    private var priorSize = CGSize.zero
    private let first: Date
    var choose: ((Date) -> Void)?
    var create: ((Date) -> Void)?
    var open: ((AgendaEntry) -> Void)?
    var changeMonth: ((Date) -> Void)?
    private var rowCount: Int {
        let count = calendar.range(of: .day, in: .month, for: first)?.count ?? 31
        return compact ? (calendar.weekdayOffset(first) + count + 6) / 7 : 6
    }
    var preferredHeight: CGFloat { CGFloat(rowCount * 40 + 90) }

    init(agenda: CalendarAgenda, date: Date, compact: Bool) {
        self.agenda = agenda
        self.date = date
        self.compact = compact
        self.first = calendar.first(.month, of: date)
        super.init(frame: .zero)
        backgroundColor = compact ? Colorful.bar : Colorful.paper
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != priorSize, bounds.width > 0, bounds.height > 0 else { return }
        priorSize = bounds.size
        UIView.performWithoutAnimation { refresh() }
    }

    func refresh() {
        guard !bounds.isEmpty else { return }
        subviews.forEach { $0.removeFromSuperview() }
        let top: CGFloat = compact ? 38 : 32
        let column = bounds.width / 7
        let height = max(1, (bounds.height - top - (compact ? 52 : 0)) / CGFloat(rowCount))
        let anchor = calendar.advancing(first, by: -calendar.weekdayOffset(first))
        for i in 0..<7 {
            let start = calendar.advancing(anchor, by: i)
            let active = calendar.component(.weekday, from: .now) == calendar.component(.weekday, from: start)
            let label = UILabel.calendarText(start.formatted(.dateTime.weekday(.narrow)), compact ? 13 : 11, .medium,
                                             color: active && !compact ? Colorful.accent : Colorful.muted)
            label.frame = CGRect(x: column * CGFloat(i), y: 2, width: column, height: compact ? 29 : 24)
            addSubview(label)
            if !compact {
                calendarLine(CGRect(x: column * CGFloat(i), y: top - 7, width: 0.6, height: bounds.height))
            }
        }
        for i in 0..<(rowCount * 7) {
            let day = calendar.advancing(anchor, by: i)
            let outside = !calendar.isDate(day, equalTo: first, toGranularity: .month)
            if compact && outside { continue }
            let items = agenda.items(on: day)
            let x = CGFloat(i % 7) * column, y = CGFloat(i / 7) * height + top
            if !compact && i % 7 == 0 { calendarLine(CGRect(x: 0, y: y, width: bounds.width, height: 0.6)) }
            let cell = UIControl(frame: CGRect(x: x, y: y, width: column, height: height))
            cell.isAccessibilityElement = true
            cell.accessibilityTraits = .button
            cell.accessibilityLabel = day.formatted(date: .complete, time: .omitted)
            cell.accessibilityValue = String(localized: "\(items.count) items")
            cell.addAction(UIAction { [weak self] _ in self?.choose?(day) }, for: .touchUpInside)
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
            cell.tag = i - calendar.weekdayOffset(first)
            cell.addGestureRecognizer(hold)
            addSubview(cell)
            let number = Colorful.dayLabel(day, size: compact ? 13 : 11, diameter: compact ? 28 : 20, muted: outside)
            number.center = CGPoint(x: column / 2, y: compact ? height / 2 - 3 : 11)
            if compact && calendar.isDate(day, inSameDayAs: date) && !calendar.isDateInToday(day) {
                number.backgroundColor = Colorful.highlight
                number.layer.cornerRadius = 14
                number.clipsToBounds = true
                number.textColor = Colorful.selected
            }
            cell.addSubview(number)
            if compact {
                let dots = items.prefix(3)
                for (i, item) in dots.enumerated() {
                    let dot = UIView(frame: CGRect(x: column / 2 - CGFloat(dots.count) * 3 + CGFloat(i * 6),
                                                   y: height - 8, width: 4, height: 4))
                    dot.isUserInteractionEnabled = false
                    dot.layer.cornerRadius = 2
                    dot.backgroundColor = item.fill
                    cell.addSubview(dot)
                }
            } else {
                let capacity = max(0, Int((height - 24) / 16))
                let visible = items.count > capacity ? max(0, capacity - 1) : items.count
                for (index, item) in items.prefix(visible).enumerated() {
                    let card = ColorfulCard(item: item, scale: .small) { [weak self] in self?.open?($0) }
                    card.frame = CGRect(x: x + 1, y: y + 23 + CGFloat(index * 16), width: column - 3, height: 14)
                    addSubview(card)
                }
                if visible < items.count && capacity > 0 {
                    let label = UILabel.calendarText("+\(items.count - visible)", 11, .medium, color: Colorful.muted)
                    label.frame = CGRect(x: 0, y: 22 + CGFloat(visible * 16), width: column, height: 15)
                    cell.addSubview(label)
                }
            }
        }
        if compact { addMonths() }
    }

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        if recognizer.state == .began, let offset = recognizer.view?.tag {
            create?(calendar.advancing(first, by: offset))
        }
    }

    private func addMonths() {
        let strip = UIScrollView(frame: CGRect(x: 0, y: bounds.height - 47, width: bounds.width, height: 47))
        strip.showsHorizontalScrollIndicator = false
        var x: CGFloat = 10, origin: CGFloat = 0
        for index in -12...24 {
            let month = calendar.advancing(first, by: index, .month)
            if calendar.component(.month, from: month) == 1 {
                let year = UILabel.calendarText(month.formatted(.dateTime.year()), 16, .medium, color: Colorful.ink)
                year.frame = CGRect(x: x, y: 6, width: 45, height: 32)
                strip.addSubview(year)
                x += 55
            }
            if index == 0 { origin = x - 10 }
            let button = Colorful.chip(month.formatted(.dateTime.month(.abbreviated)), selected: index == 0) { [weak self] in
                self?.changeMonth?(month)
            }
            button.frame = CGRect(x: x, y: 6, width: max(64, button.intrinsicContentSize.width + 24), height: 32)
            button.layer.cornerRadius = 16
            button.accessibilityLabel = month.formatted(.dateTime.month(.wide).year())
            strip.addSubview(button)
            x = button.frame.maxX + 10
        }
        strip.contentSize = CGSize(width: x, height: strip.bounds.height)
        strip.contentOffset.x = origin
        addSubview(strip)
    }
}
