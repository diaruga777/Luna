import MapKit
import UIKit

final class ColorfulSchedule: UITableView, UITableViewDataSource, UITableViewDelegate {
    private struct Row {
        let date: Date
        let item: AgendaEntry?
        let first: Bool
        let heading: String?
        var height: CGFloat {
            let card: CGFloat = item?.coordinate != nil ? 104 : item?.location?.isEmpty == false ? 75 : 53
            return card + (first ? 27 : 8) + (heading == nil ? 0 : 32)
        }
    }

    private var rows: [Row] = []
    private let calendar = Calendar.current
    private var searching = false
    private var loading = false
    var open: ((AgendaEntry) -> Void)?
    var choose: ((Date) -> Void)?
    var visible: ((Date) -> Void)?

    init() {
        super.init(frame: .zero, style: .plain)
        backgroundColor = Colorful.paper
        separatorStyle = .none
        dataSource = self
        delegate = self
        estimatedRowHeight = 0
        keyboardDismissMode = .onDrag
        contentInsetAdjustmentBehavior = .never
        contentInset.bottom = 100
        register(ScheduleCell.self, forCellReuseIdentifier: "item")
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ agenda: CalendarAgenda, date: Date, query: String?, reset: Bool) {
        loading = true
        defer { loading = false }
        let oldPosition = contentOffset
        searching = query != nil
        rows.removeAll(keepingCapacity: true)
        let target = calendar.startOfDay(for: date)
        let term = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var days = agenda.days
        if searching {
            let matches = term.isEmpty ? [] : agenda.entries.filter { $0.matches(term) }
            days = Dictionary(grouping: matches) { calendar.startOfDay(for: $0.start) }
        } else {
            if days[target] == nil { days[target] = [] }
            let today = calendar.startOfDay(for: .now)
            if days[today] == nil { days[today] = [] }
        }
        var previous: Date?
        for day in days.keys.sorted() {
            let week = calendar.first(.weekOfYear, of: day)
            var heading: String?
            if searching {
                if previous.map({ !calendar.isDate(day, equalTo: $0, toGranularity: .year) }) ??
                    !calendar.isDate(day, equalTo: .now, toGranularity: .year) {
                    heading = day.formatted(.dateTime.year())
                }
            } else if let previous, !calendar.isDate(previous, equalTo: day, toGranularity: .weekOfYear) {
                heading = (week..<calendar.advancing(week, by: 6)).formatted(.interval.month(.wide).day()).uppercased()
            }
            let items = days[day] ?? []
            if items.isEmpty { rows.append(Row(date: day, item: nil, first: true, heading: heading)) }
            for (index, item) in items.enumerated() {
                rows.append(Row(date: day, item: item, first: index == 0, heading: index == 0 ? heading : nil))
            }
            previous = day
        }
        backgroundView = rows.isEmpty && !term.isEmpty ? UILabel.calendarText(String(localized: "No results"), 19, color: Colorful.muted) : nil
        reloadData()
        layoutIfNeeded()
        if reset, !searching, let index = rows.firstIndex(where: { $0.date >= target }) {
            let y = rectForRow(at: IndexPath(row: index, section: 0)).minY
            contentInset.bottom = max(100, bounds.height - contentSize.height + y)
            setContentOffset(CGPoint(x: 0, y: y), animated: false)
        } else if reset {
            contentOffset = .zero
        } else {
            contentOffset.y = min(oldPosition.y, max(0, contentSize.height - bounds.height + contentInset.bottom))
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }
    func tableView(_ tableView: UITableView, heightForRowAt path: IndexPath) -> CGFloat { rows[path.row].height }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let row = rows[path.row]
        let cell = dequeueReusableCell(withIdentifier: "item", for: path) as! ScheduleCell
        cell.show(row, width: bounds.width, search: searching) { [weak self] in self?.open?($0) }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        choose?(rows[path.row].date)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !loading, !searching, isDragging || isDecelerating,
              let first = indexPathsForVisibleRows?.first, rows.indices.contains(first.row) else { return }
        visible?(rows[first.row].date)
    }

    private final class ScheduleCell: UITableViewCell {
        func show(_ row: Row, width: CGFloat, search: Bool, open: @escaping (AgendaEntry) -> Void) {
            backgroundColor = .clear
            selectionStyle = .none
            contentView.subviews.forEach { $0.removeFromSuperview() }
            let left = Colorful.gutter
            let top: CGFloat = row.heading == nil ? 0 : 32
            let y = top + (row.first ? 18 : 7)
            if let heading = row.heading {
                let label = UILabel.calendarText(heading, 11, .medium, color: Colorful.muted, alignment: .left)
                label.frame = CGRect(x: left, y: 11, width: width - left, height: 30)
                contentView.addSubview(label)
            }
            if row.first {
                let day = search ? row.date.formatted(.dateTime.month(.abbreviated)) : row.date.formatted(.dateTime.weekday(.abbreviated)).uppercased()
                let label = UILabel.calendarText(day, 11, .medium, color: Colorful.muted)
                label.frame = CGRect(x: 0, y: y - 3, width: left, height: 17)
                contentView.addSubview(label)
                let date = Colorful.dayLabel(row.date, size: 19, diameter: 36)
                date.center = CGPoint(x: left / 2, y: y + 29)
                contentView.addSubview(date)
            }
            if let item = row.item {
                let card = ColorfulCard(item: item, scale: .schedule, open: open)
                card.frame = CGRect(x: left, y: y, width: width - left - 12, height: row.height - y - (row.first ? 9 : 1))
                card.autoresizingMask = .flexibleWidth
                contentView.addSubview(card)
                if let point = item.coordinate { card.showMap(point) }
            } else {
                let empty = UILabel.calendarText(String(localized: "Nothing planned"), 14, color: Colorful.muted, alignment: .left)
                empty.frame = CGRect(x: left, y: y, width: width - left, height: 48)
                contentView.addSubview(empty)
            }
        }
    }
}
