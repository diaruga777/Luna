import UIKit

enum CalendarDensity: Int, CaseIterable {
    case compact, stacked, details, list
    var title: String { ["Compact", "Stacked", "Details", "List"][rawValue] }
    var symbol: String { ["rectangle.split.3x1", "rectangle.grid.1x2", "rectangle.grid.1x2.fill", "list.bullet.below.rectangle"][rawValue] }
}

extension UILabel {
    static func calendarText(_ text: String, _ size: CGFloat, _ weight: UIFont.Weight = .regular,
                             color: UIColor = .label, alignment: NSTextAlignment = .center) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = color
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textAlignment = alignment
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.72
        return label
    }
}

extension UIView {
    func calendarLine(_ frame: CGRect) {
        let line = UIView(frame: frame)
        line.backgroundColor = .separator
        addSubview(line)
    }
}

final class SystemCalendarGrid: UIView, UITableViewDataSource, UITableViewDelegate {
    private let table = UITableView(frame: .zero, style: .plain)
    private let heading = UILabel.calendarText("", 31, .bold, alignment: .left)
    private let weekdays = UIView()
    private let calendar = Calendar.current
    private let middle = 6
    private var anchor: Date
    private let year: Bool
    private let density: CalendarDensity
    private let agenda: CalendarAgenda
    private var selection: Date
    private var layoutSize = CGSize.zero
    private var positioning = false
    private var weekHeight: CGFloat = 0
    private var expanded = false
    var choose: ((Date, CGPoint) -> Void)?
    var visibleMonth: ((Date) -> Void)?
    var add: ((Date) -> Void)?
    var zoom: ((Int) -> Void)?

    init(date: Date, year: Bool, density: CalendarDensity, agenda: CalendarAgenda) {
        self.year = year
        self.density = density
        self.agenda = agenda
        self.selection = date
        self.anchor = Self.anchor(for: date, year: year, calendar: calendar)
        super.init(frame: .zero)
        addSubview(table)
        if !year {
            addSubview(heading)
            addSubview(weekdays)
            for column in 0..<7 {
                let index = (calendar.firstWeekday - 1 + column) % 7
                let day = calendar.advancing(calendar.first(.weekOfYear, of: date), by: column)
                weekdays.addSubview(UILabel.calendarText(calendar.veryShortStandaloneWeekdaySymbols[index], 13, .semibold,
                                                          color: calendar.isDateInWeekend(day) ? .secondaryLabel : .label))
            }
        }
        table.dataSource = self
        table.delegate = self
        table.contentInsetAdjustmentBehavior = .never
        table.showsVerticalScrollIndicator = false
        table.separatorStyle = .none
        table.estimatedRowHeight = 0
        table.register(UITableViewCell.self, forCellReuseIdentifier: "grid")
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .ended, abs(gesture.scale - 1) > 0.12 else { return }
        if !year, density == .details, expanded != (gesture.scale > 1) {
            expanded.toggle()
            let old = weekHeight
            weekHeight = expanded ? 206 : 134
            let offset = table.contentOffset.y - table.rectForRow(at: row(for: selection)).minY
            let point = gesture.location(in: self).y - table.frame.minY
            let delta = (offset + point) * (weekHeight / old - 1)
            positioning = true
            UIView.animate(withDuration: 0.29) {
                self.table.reloadData()
                self.table.layoutIfNeeded()
                self.table.contentOffset.y = self.table.rectForRow(at: self.row(for: self.selection)).minY + offset + delta
            }
            positioning = false
        } else { zoom?(gesture.scale > 1 ? 1 : -1) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != layoutSize, bounds.width > 0, bounds.height > 0 else { return }
        layoutSize = bounds.size
        positioning = true
        let header: CGFloat = year ? 0 : 74
        heading.frame = CGRect(x: 19, y: 3, width: bounds.width - 38, height: 46)
        weekdays.frame = CGRect(x: 0, y: 51, width: bounds.width, height: 23)
        for (i, label) in weekdays.subviews.enumerated() {
            label.frame = CGRect(x: CGFloat(i) * bounds.width / 7, y: 0, width: bounds.width / 7, height: 22)
        }
        table.frame = CGRect(x: 0, y: header, width: bounds.width, height: max(0, bounds.height - header))
        switch density {
        case .compact: weekHeight = 58
        case .stacked: weekHeight = 85
        case .details: weekHeight = expanded ? 206 : 134
        case .list: weekHeight = max(34, min(58, table.bounds.height / 6))
        }
        table.isScrollEnabled = year || density != .list
        if !year && density == .list {
            let count = calendar.range(of: .day, in: .month, for: selection)?.count ?? 31
            table.frame.size.height = CGFloat((calendar.weekdayOffset(calendar.first(.month, of: selection)) + count + 6) / 7) * weekHeight
        }
        table.reloadData()
        jump(to: selection, animated: false)
        positioning = false
    }

    private static func anchor(for date: Date, year: Bool, calendar: Calendar) -> Date {
        let start = calendar.first(.month, of: date)
        if year, calendar.component(.month, from: start).isMultiple(of: 2) {
            return calendar.advancing(start, by: -1, .month)
        }
        return start
    }

    private func row(for date: Date) -> IndexPath {
        let months = calendar.dateComponents([.month], from: anchor, to: calendar.first(.month, of: date)).month ?? 0
        let index = year ? Int(floor(Double(months) / 2)) : months
        return IndexPath(row: min(2 * middle, max(0, middle + index)), section: 0)
    }

    private func month(_ index: Int) -> Date {
        calendar.advancing(anchor, by: (index - middle) * (year ? 2 : 1), .month)
    }

    func jump(to date: Date, animated: Bool) {
        selection = date
        heading.text = date.formatted(.dateTime.month(.wide))
        guard layoutSize != .zero else { return }
        if abs(row(for: date).row - middle) >= middle - 1 {
            positioning = true
            anchor = Self.anchor(for: date, year: year, calendar: calendar)
            table.reloadData()
            table.layoutIfNeeded()
            positioning = false
        }
        let path = row(for: date)
        let offset = table.rectForRow(at: path).minY + (year ? 0 : 54)
        table.setContentOffset(CGPoint(x: 0, y: offset), animated: animated && !UIAccessibility.isReduceMotionEnabled)
        refresh()
    }

    func refresh() {
        for path in table.indexPathsForVisibleRows ?? [] {
            if let cell = table.cellForRow(at: path) { render(cell, path) }
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !positioning, layoutSize != .zero, let index = table.indexPathForRow(at:
            CGPoint(x: 5, y: table.contentOffset.y + (year ? 80 : 12)))?.row else { return }
        let date = month(index)
        if !calendar.isDate(date, equalTo: selection, toGranularity: .month) &&
            !(year && row(for: selection).row == index) {
            selection = date
            heading.text = date.formatted(.dateTime.month(.wide))
            visibleMonth?(date)
        }
    }

    // A small moving window keeps accessibility traversal and initial layout
    // proportional to what is on screen, even after years of scrolling.
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { recenter() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { recenter() }
    }

    private func recenter() {
        let path = row(for: selection)
        guard abs(path.row - middle) >= 3 else { return }
        let offset = table.contentOffset.y - table.rectForRow(at: path).minY
        positioning = true
        anchor = month(path.row)
        table.reloadData()
        table.layoutIfNeeded()
        table.contentOffset.y = table.rectForRow(at: row(for: selection)).minY + offset
        positioning = false
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 2 * middle + 1 }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if year { return calendar.component(.month, from: month(indexPath.row)) == 1 ? 365 : 276 }
        let date = month(indexPath.row)
        let count = calendar.range(of: .day, in: .month, for: date)?.count ?? 31
        return 54 + CGFloat((calendar.weekdayOffset(date) + count + 6) / 7) * weekHeight
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "grid", for: indexPath)
        cell.selectionStyle = .none
        cell.isAccessibilityElement = false
        render(cell, indexPath)
        return cell
    }

    private func render(_ cell: UITableViewCell, _ path: IndexPath) {
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        let date = month(path.row)
        let width = bounds.width
        if year {
            let january = calendar.component(.month, from: date) == 1
            if january {
                let label = UILabel.calendarText(date.formatted(.dateTime.year()), 27, .semibold)
                label.frame = CGRect(x: 0, y: 30, width: width, height: 48)
                cell.contentView.addSubview(label)
            }
            for column in 0...1 {
                let month = calendar.advancing(date, by: column, .month)
                let tile = UIButton(type: .custom)
                tile.frame = CGRect(x: 12 + CGFloat(column) * (width / 2 - 6), y: january ? 89 : 0,
                                    width: width / 2 - 18, height: 270)
                tile.accessibilityLabel = month.formatted(.dateTime.month(.wide).year())
                tile.addAction(UIAction { [weak self, weak tile] _ in
                    guard let self, let tile else { return }
                    self.choose?(month, tile.convert(CGPoint(x: tile.bounds.midX, y: tile.bounds.midY), to: self))
                }, for: .touchUpInside)
                cell.contentView.addSubview(tile)
                drawMonth(month, in: tile, width: tile.bounds.width)
            }
        } else { drawMonth(date, in: cell.contentView, width: width) }
    }

    private func drawMonth(_ month: Date, in container: UIView, width: CGFloat) {
        let current = calendar.isDate(month, equalTo: .now, toGranularity: .month)
        let text = month.formatted(.dateTime.month(year ? .abbreviated : .wide))
        let title = UILabel.calendarText(text, year ? 19 : 24, .semibold,
                                         color: year && current ? .systemRed : .label, alignment: .left)
        let offset = calendar.weekdayOffset(month)
        let column = width / 7
        let x = year ? 4 : min(width - 150, column * CGFloat(offset) + 14)
        title.frame = CGRect(x: x, y: 4, width: width - x, height: 42)
        container.addSubview(title)
        let height = year ? 34.5 : weekHeight
        for i in 0..<(calendar.range(of: .day, in: .month, for: month)?.count ?? 0) {
            let day = calendar.advancing(month, by: i)
            let index = offset + i
            let y = (year ? 55 : 54) + CGFloat(index / 7) * height
            if !year, index % 7 == 0 || i == 0 {
                container.calendarLine(CGRect(x: 0, y: y, width: width, height: 0.5))
            }
            let tile = year ? UIView() : UIButton(type: .custom)
            tile.frame = CGRect(x: CGFloat(index % 7) * column, y: y, width: column, height: height)
            tile.isUserInteractionEnabled = !year
            container.addSubview(tile)
            let today = calendar.isDateInToday(day)
            let selected = !year && density == .list && calendar.isDate(day, inSameDayAs: selection)
            let color: UIColor = today ? .white : selected ? .systemBackground :
                (!year && calendar.isDateInWeekend(day) ? .secondaryLabel : .label)
            let number = UILabel.calendarText(String(i + 1), year ? 13 : (density == .list ? 18 : 23),
                                               year ? .medium : .semibold, color: color)
            let side: CGFloat = year ? 19 : min(38, height - (density == .list ? 14 : 9))
            number.frame = CGRect(x: (column - side) / 2, y: year ? 5 : (density == .list ? 2 : min(8, (height - side) / 2)),
                                  width: side, height: side)
            if today || selected {
                number.backgroundColor = today ? .systemRed : .label
                number.layer.cornerRadius = year ? 4 : side / 2
                number.clipsToBounds = true
            }
            tile.addSubview(number)
            guard let button = tile as? UIButton else { continue }
            let items = agenda.items(on: day)
            button.accessibilityLabel = day.formatted(date: .complete, time: .omitted)
            button.accessibilityIdentifier = today ? "calendar-today-cell" : "calendar-day-\(day.timeIntervalSince1970)"
            button.accessibilityValue = items.map(\.title).joined(separator: ", ")
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button else { return }
                self.choose?(day, button.convert(CGPoint(x: column / 2, y: 24), to: self))
            }, for: .touchUpInside)
            let press = UILongPressGestureRecognizer(target: self, action: #selector(held))
            button.tag = Int(day.timeIntervalSince1970)
            button.addGestureRecognizer(press)
            drawItems(items, in: button, top: number.frame.maxY + 5)
        }
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began, let tag = gesture.view?.tag { add?(Date(timeIntervalSince1970: Double(tag))) }
    }

    private func drawItems(_ items: [AgendaEntry], in tile: UIView, top: CGFloat) {
        let width = tile.bounds.width - 4
        var y = top
        for (index, item) in items.prefix(density == .stacked ? 4 : 3).enumerated() {
            if density != .details {
                let stacked = density == .stacked
                let bar = UIView()
                let count = CGFloat(min(3, items.count))
                let x = stacked ? 3 : tile.bounds.midX - count * 3.5 + CGFloat(index) * 7
                bar.frame = CGRect(x: x, y: y, width: stacked ? width - 2 : 6, height: stacked ? 5 : 4)
                bar.backgroundColor = item.color
                bar.layer.cornerRadius = 2
                bar.isUserInteractionEnabled = false
                tile.addSubview(bar)
                if stacked { y += 7 }
                continue
            }
            let rich = expanded && !item.allDay && !item.isReminder
            let height: CGFloat = rich ? 44 : 21
            if y + height > tile.bounds.height - 1 { break }
            let text = (item.isReminder ? (item.completed ? "◉ " : "○ ") : "") + item.title
            let label = UILabel.calendarText(" " + text + (rich ? "\n " + item.start.formatted(date: .omitted, time: .shortened) : ""),
                                              14, .semibold, color: item.completed ? .tertiaryLabel : item.color, alignment: .left)
            label.numberOfLines = rich ? 2 : 1
            label.adjustsFontSizeToFitWidth = false
            label.lineBreakMode = .byClipping
            label.frame = CGRect(x: 2, y: y, width: width, height: height)
            label.backgroundColor = item.isReminder ? .secondarySystemFill : item.color.withAlphaComponent(0.24)
            label.layer.cornerRadius = item.allDay ? 10 : 4
            label.clipsToBounds = true
            tile.addSubview(label)
            y += height + 3
            if index == 2 || y + 20 > tile.bounds.height {
                if items.count > index + 1 {
                    let more = UILabel.calendarText("+\(items.count - index - 1)", 12, color: .secondaryLabel)
                    more.frame = CGRect(x: 0, y: y, width: width, height: max(0, min(18, tile.bounds.height - y)))
                    tile.addSubview(more)
                }
                break
            }
        }
    }
}
