import EventKit
import UIKit

class ColorfulForm: UIViewController {
    let scroll = UIScrollView()
    let stack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        scroll.keyboardDismissMode = .interactive
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)
        stack.axis = .vertical
        scroll.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frame = view.safeAreaLayoutGuide.layoutFrame
        scroll.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width,
                              height: max(0, view.keyboardLayoutGuide.layoutFrame.minY - frame.minY))
    }

    @discardableResult
    func row(_ symbol: String?, _ control: UIView, height: CGFloat = 50, color: UIColor = Colorful.muted,
             trailing: CGFloat = 20) -> UIView {
        let container = UIView()
        let icon = UIImageView(image: symbol.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19)) })
        icon.contentMode = .center
        icon.tintColor = color
        for item in [icon, control] { container.addSubview(item); item.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(greaterThanOrEqualToConstant: height),
            icon.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.centerYAnchor.constraint(equalTo: container.topAnchor, constant: min(27, height / 2)),
            control.leadingAnchor.constraint(equalTo: icon.trailingAnchor),
            control.topAnchor.constraint(equalTo: container.topAnchor, constant: 5),
            control.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -5),
            control.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -trailing)
        ])
        stack.addArrangedSubview(container)
        return container
    }

    func line() {
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.heightAnchor.constraint(equalToConstant: 0.65).isActive = true
        stack.addArrangedSubview(separator)
    }

    func label(_ text: String, size: CGFloat = 18, color: UIColor = Colorful.ink) -> UILabel {
        let label = UILabel.calendarText(text, size, color: color, alignment: .left)
        label.numberOfLines = 0
        label.adjustsFontSizeToFitWidth = false
        return label
    }
}

final class ColorfulEventDetails: ColorfulForm {
    private weak var workspace: CalendarWorkspace?
    private let event: EKEvent
    private let item: AgendaEntry

    init(workspace: CalendarWorkspace, event: EKEvent, item: AgendaEntry) {
        self.workspace = workspace
        self.event = event
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"))
        more.accessibilityLabel = String(localized: "More")
        var options = [
            UIAction(title: String(localized: "Share"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.share()
            },
            UIAction(title: String(localized: "Event Details"), image: UIImage(systemName: "info.circle")) { [weak self] _ in
                guard let self else { return }
                workspace?.open(item, from: self)
            }
        ]
        if item.writable {
            let edit = UIBarButtonItem(image: UIImage(systemName: "pencil"), primaryAction: UIAction { [weak self] _ in
                guard let self, let workspace else { return }
                dismiss(animated: true) { workspace.edit(self.event) }
            })
            edit.accessibilityLabel = String(localized: "Edit")
            navigationItem.rightBarButtonItems = [more, edit]
            options.append(UIAction(title: String(localized: "Delete"), image: UIImage(systemName: "trash"),
                                    attributes: .destructive) { [weak self] _ in self?.confirmDelete() })
        } else { navigationItem.rightBarButtonItem = more }
        more.menu = UIMenu(children: options)
        row("square.fill", label(item.title, size: 27), height: 43, color: item.fill)
        let date = item.start.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        let last = item.allDay ? item.end.addingTimeInterval(-1) : item.end
        let sameDay = Calendar.current.isDate(item.start, inSameDayAs: last)
        let when = sameDay ? date + " · " + item.timeLabel
            : (item.start..<max(item.start, last)).formatted(item.allDay ? .interval.year().month().day() : .interval.year().month().day().hour().minute())
        row(nil, label(when, size: 19), height: 30)
        if item.recurring {
            row(nil, label(String(localized: "Repeats") + " · " + ReminderRepeat(rules: event.recurrenceRules).title), height: 30)
        }
        let share = Colorful.chip(String(localized: "Share event"), selected: false) { [weak self] in self?.share() }
        share.setImage(UIImage(systemName: "square.and.arrow.up"), for: .normal)
        share.setTitle("  " + String(localized: "Share event"), for: .normal)
        share.layer.cornerRadius = 22
        let actions = UIStackView(arrangedSubviews: [share, UIView()])
        share.widthAnchor.constraint(equalToConstant: 158).isActive = true
        row(nil, actions, height: 54)
        if let place = item.location, !place.isEmpty { row("mappin.and.ellipse", label(place)) }
        for alarm in event.alarms ?? [] {
            let text: String
            if let absolute = alarm.absoluteDate { text = absolute.formatted() }
            else if alarm.relativeOffset == 0 { text = String(localized: "At time of event") }
            else {
                let duration = Duration.seconds(abs(alarm.relativeOffset)).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide))
                text = alarm.relativeOffset < 0 ? String(localized: "\(duration) before") : String(localized: "\(duration) after")
            }
            row("bell", label(text))
        }
        let source = UIStackView(arrangedSubviews: [label(event.calendar.title), label(event.calendar.source.title, size: 16, color: Colorful.muted)])
        source.axis = .vertical
        source.spacing = 3
        row("calendar", source, height: 65)
        if let people = event.attendees, !people.isEmpty {
            row("person.2", label(people.map { $0.name ?? $0.url.absoluteString }.joined(separator: "\n")))
        }
        if let notes = item.notes, !notes.isEmpty { row("text.alignleft", label(notes)) }
        if let url = item.url {
            let button = Colorful.button(url.absoluteString) { UIApplication.shared.open(url) }
            button.contentHorizontalAlignment = .left
            button.tintColor = Colorful.accent
            row("link", button)
        }
    }

    private func share() {
        let when = item.start.formatted() + " – " + item.end.formatted()
        let value = [item.title, when, item.location, item.url?.absoluteString].compactMap { $0 }.joined(separator: "\n")
        let controller = UIActivityViewController(activityItems: [value], applicationActivities: nil)
        controller.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.first
        present(controller, animated: true)
    }

    private func confirmDelete() {
        let alert = UIAlertController(title: String(localized: "Delete event?"), message: item.title, preferredStyle: .alert)
        let title = item.recurring ? String(localized: "Delete This Event") : String(localized: "Delete")
        alert.addAction(UIAlertAction(title: title, style: .destructive) { [weak self] _ in
            guard let self, let workspace else { return }
            do {
                try workspace.agenda.store.remove(event, span: .thisEvent, commit: true)
                workspace.didEdit()
                dismiss(animated: true)
            } catch { presentReminderError(error) }
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }
}
