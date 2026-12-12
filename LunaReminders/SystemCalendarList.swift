import UIKit

final class SystemCalendarList: UITableView, UITableViewDelegate, UITableViewDataSource {
    private let calendar = Calendar.current
    private var sections: [(Date, [AgendaEntry])] = []
    private var pendingDay: Date?
    private var query: String?
    var open: ((AgendaEntry) -> Void)?
    var toggle: ((AgendaEntry) -> Void)?
    var visibleDay: ((Date) -> Void)?

    init() {
        super.init(frame: .zero, style: .plain)
        delegate = self
        dataSource = self
        contentInsetAdjustmentBehavior = .never
        keyboardDismissMode = .interactive
        sectionHeaderTopPadding = 0
        separatorInset = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        contentInset.bottom = 100
        estimatedRowHeight = 68
        estimatedSectionHeaderHeight = 60
        estimatedSectionFooterHeight = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ agenda: CalendarAgenda, date: Date, oneDay: Bool = false, query: String? = nil, jump: Bool = true) {
        let day = calendar.startOfDay(for: date)
        self.query = query
        if let query {
            let matches = query.isEmpty ? [] : agenda.entries.filter { $0.matches(query) }
            sections = Dictionary(grouping: matches) { calendar.startOfDay(for: $0.start) }.sorted { $0.key < $1.key }
        } else if oneDay {
            sections = [(day, agenda.items(on: day))]
        } else {
            var groups = agenda.days
            if groups[day] == nil { groups[day] = [] }
            sections = groups.sorted { $0.key < $1.key }
        }
        backgroundView = sections.isEmpty && query?.isEmpty == false
            ? UILabel.calendarText(String(localized: "No Results"), 23, .semibold, color: .secondaryLabel) : nil
        if jump { pendingDay = query == nil ? day : sections.first?.0 }
        reloadData()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let pendingDay, bounds.height > 0, let section = sections.firstIndex(where: { $0.0 == pendingDay }) {
            self.pendingDay = nil
            setContentOffset(CGPoint(x: 0, y: rectForHeader(inSection: section).minY), animated: false)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isDragging || isDecelerating, let section = indexPathsForVisibleRows?.first?.section,
              sections.indices.contains(section) else { return }
        visibleDay?(sections[section].0)
    }

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].1.count }
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { section == 0 ? 48 : 66 }
    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat { 0.01 }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let day = sections[section].0
        let currentYear = calendar.isDate(day, equalTo: .now, toGranularity: .year)
        let text = day.formatted(.dateTime.weekday(.wide)) + " – " +
            (currentYear ? day.formatted(.dateTime.month(.abbreviated).day()) : day.formatted(date: .abbreviated, time: .omitted))
        let label = UILabel.calendarText(text, 23, .semibold,
                                         color: calendar.isDateInToday(day) ? .systemRed : .label, alignment: .left)
        let header = UIView()
        header.backgroundColor = .systemBackground
        label.frame = CGRect(x: 16, y: section == 0 ? 0 : 18, width: bounds.width - 32, height: 46)
        label.autoresizingMask = [.flexibleWidth]
        header.addSubview(label)
        header.calendarLine(CGRect(x: 12, y: label.frame.maxY, width: bounds.width - 24, height: 0.5))
        return header
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        sections[indexPath.section].1[indexPath.row].allDay ? 50 : 74
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item = sections[indexPath.section].1[indexPath.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.text = item.title
        content.textProperties.font = .preferredFont(forTextStyle: .headline)
        content.textProperties.color = item.completed ? .tertiaryLabel : .label
        content.textProperties.numberOfLines = 1
        content.secondaryText = item.location ?? item.url?.host
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 1
        content.directionalLayoutMargins.leading = item.isReminder ? 55 : 29
        cell.contentConfiguration = content
        if item.isReminder {
            let button = UIButton(type: .system)
            button.frame = CGRect(x: 10, y: 3, width: 42, height: 44)
            button.setImage(UIImage(systemName: item.completed ? "largecircle.fill.circle" : "circle",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 22)), for: .normal)
            button.tintColor = item.color
            button.accessibilityLabel = item.completed ? String(localized: "Reopen") : String(localized: "Complete")
            button.isEnabled = item.writable
            button.addAction(UIAction { [weak self] _ in self?.toggle?(item) }, for: .touchUpInside)
            cell.contentView.addSubview(button)
        } else {
            let bar = UIView(frame: CGRect(x: 19, y: 10, width: 4, height: item.allDay ? 30 : 53))
            bar.layer.cornerRadius = 2
            bar.backgroundColor = item.color
            cell.contentView.addSubview(bar)
        }
        let times = UIStackView()
        times.axis = .vertical
        times.spacing = 2
        let top = item.allDay ? String(localized: "all-day") : item.start.formatted(date: .omitted, time: .shortened)
        times.addArrangedSubview(UILabel.calendarText(top, 19, color: item.completed ? .secondaryLabel : .label, alignment: .right))
        if !item.allDay && !item.isReminder {
            times.addArrangedSubview(UILabel.calendarText(item.end.formatted(date: .omitted, time: .shortened), 19,
                                                          color: .secondaryLabel, alignment: .right))
        }
        times.frame.size = times.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        cell.accessoryView = times
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        deselectRow(at: indexPath, animated: true)
        open?(sections[indexPath.section].1[indexPath.row])
    }
}
