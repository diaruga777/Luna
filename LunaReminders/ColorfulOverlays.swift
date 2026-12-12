import EventKit
import UIKit

enum ColorfulCreation: String, CaseIterable {
    case event = "Event", task = "Task", away = "Out of office", birthday = "Birthday"
    var symbol: String {
        switch self {
        case .event: "calendar"
        case .task: "checkmark.circle"
        case .away: "calendar.badge.minus"
        case .birthday: "birthday.cake"
        }
    }
}

final class ColorfulAddMenu: UIView {
    private let back = UIControl()
    private let plus = Colorful.button(String(localized: "Add"), "plus") {}
    private var actions: [UIButton] = []
    private var expanded = false
    var create: ((ColorfulCreation) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        back.backgroundColor = Colorful.paper.withAlphaComponent(0.96)
        back.alpha = 0
        back.addAction(UIAction { [weak self] _ in self?.toggle() }, for: .touchUpInside)
        addSubview(back)
        for option in ColorfulCreation.allCases {
            let button = Colorful.button(option.rawValue, option.symbol) { [weak self] in
                self?.toggle()
                self?.create?(option)
            }
            button.setTitle("  " + option.rawValue, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 20, weight: .medium)
            button.tintColor = Colorful.onAdd
            button.backgroundColor = Colorful.add
            button.layer.cornerRadius = 30
            button.alpha = 0
            actions.append(button)
            addSubview(button)
        }
        plus.setPreferredSymbolConfiguration(.init(pointSize: 23, weight: .medium), forImageIn: .normal)
        plus.backgroundColor = Colorful.add
        plus.tintColor = Colorful.onAdd
        plus.layer.cornerRadius = 16
        plus.layer.shadowRadius = 6
        plus.layer.shadowOpacity = 0.22
        plus.layer.shadowOffset = CGSize(width: 0, height: 3)
        plus.addAction(UIAction { [weak self] _ in self?.toggle() }, for: .touchUpInside)
        addSubview(plus)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let result = super.hitTest(point, with: event)
        return result === self ? nil : result
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        back.frame = bounds
        let right = bounds.width - safeAreaInsets.right - 16
        let bottom = bounds.height - max(24, safeAreaInsets.bottom + 6)
        plus.frame = CGRect(x: right - 60, y: bottom - 60, width: 60, height: 60)
        let step = min(65, (bottom - 65 - safeAreaInsets.top) / 4)
        for (index, button) in actions.enumerated() {
            let width = button.intrinsicContentSize.width + 48
            let height = min(step - 3, 60)
            button.bounds.size = CGSize(width: width, height: height)
            button.layer.cornerRadius = height / 2
            button.center = CGPoint(x: right - width / 2, y: bottom - 65 - CGFloat(index) * step - height / 2)
        }
    }

    private func toggle() {
        expanded.toggle()
        accessibilityViewIsModal = expanded
        plus.accessibilityLabel = expanded ? String(localized: "Close") : String(localized: "Add")
        UISelectionFeedbackGenerator().selectionChanged()
        let duration = Colorful.duration
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.back.alpha = self.expanded ? 1 : 0
            self.plus.imageView?.transform = self.expanded ? CGAffineTransform(rotationAngle: .pi / 4) : .identity
            self.plus.layer.cornerRadius = self.expanded ? 30 : 16
            self.plus.backgroundColor = self.expanded ? Colorful.accent : Colorful.add
            self.plus.tintColor = self.expanded ? Colorful.onAccent : Colorful.onAdd
        }
        for (index, action) in actions.enumerated() {
            let small = CGAffineTransform(translationX: 12, y: 35).scaledBy(x: 0.7, y: 0.7)
            if expanded { action.transform = small }
            UIView.animate(withDuration: duration * 0.84, delay: expanded ? Double(index) * duration / 10 : 0,
                           usingSpringWithDamping: 0.87, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                action.transform = self.expanded ? .identity : small
                action.alpha = self.expanded ? 1 : 0
            }
        }
        UIAccessibility.post(notification: .layoutChanged, argument: expanded ? actions.first : plus)
    }

    override func accessibilityPerformEscape() -> Bool {
        guard expanded else { return false }
        toggle()
        return true
    }
}

final class ColorfulDrawer: UIView {
    private let panel = UIScrollView()
    private let dim = UIControl()
    private weak var workspace: CalendarWorkspace?
    private var expanded: Set<String> = []
    private var lastSize = CGSize.zero
    private var width: CGFloat { min(390, bounds.width * 0.80) }
    private let mode: ColorfulMode
    var select: ((ColorfulMode) -> Void)?
    var settings: (() -> Void)?

    init(workspace: CalendarWorkspace, mode: ColorfulMode) {
        self.workspace = workspace
        self.mode = mode
        super.init(frame: .zero)
        accessibilityViewIsModal = true
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.42)
        dim.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        addSubview(dim)
        panel.contentInsetAdjustmentBehavior = .never
        panel.backgroundColor = Colorful.drawer
        panel.showsVerticalScrollIndicator = false
        addSubview(panel)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard lastSize != bounds.size else { return }
        lastSize = bounds.size
        dim.frame = bounds
        panel.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        populate()
    }

    func show(in parent: UIView, tracking: Bool = false) {
        frame = parent.bounds
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.addSubview(self)
        layoutIfNeeded()
        position(0)
        if !tracking { finish(true) }
    }

    private func populate() {
        guard let workspace else { return }
        let agenda = workspace.agenda
        panel.subviews.forEach { $0.removeFromSuperview() }
        var y = safeAreaInsets.top + 6
        let left: CGFloat = max(0, safeAreaInsets.left)
        let title = UILabel.calendarText(String(localized: "Calendar"), 23, .medium, color: Colorful.ink, alignment: .left)
        title.frame = CGRect(x: left + 16, y: y, width: width - left - 20, height: 51)
        panel.addSubview(title)
        y += 56
        func divider() {
            panel.calendarLine(CGRect(x: left, y: y + 7, width: width - left - 15, height: 0.7))
            y += 15
        }
        func row(_ text: String, _ symbol: String, selected: Bool = false, color: UIColor = Colorful.ink,
                 header: Bool = false, action: @escaping () -> Void) {
            let button = Colorful.button("", nil, action)
            button.accessibilityLabel = text
            button.frame = CGRect(x: 0, y: y, width: width - 16, height: 48)
            if selected {
                button.backgroundColor = Colorful.highlight
                button.layer.cornerRadius = 24
                button.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
                button.accessibilityTraits.insert(.selected)
            }
            let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: header ? 24 : 19)))
            icon.tintColor = selected ? Colorful.selected : color
            icon.contentMode = .center
            icon.frame = CGRect(x: left + 20, y: 4, width: 40, height: 40)
            button.addSubview(icon)
            let label = UILabel.calendarText(text, header ? 15 : 20, header ? .medium : .regular,
                                             color: selected ? Colorful.selected : Colorful.ink, alignment: .left)
            label.frame = CGRect(x: left + 78, y: 0, width: width - left - 98, height: 48)
            button.addSubview(label)
            panel.addSubview(button)
            y += 48
        }
        for option in ColorfulMode.allCases {
            row(option.rawValue, option.symbol, selected: option == mode) { [weak self] in
                self?.select?(option)
                self?.close()
            }
        }
        divider()
        let calendars = agenda.calendars
        for source in agenda.store.sources {
            let id = source.sourceIdentifier
            let items = calendars.filter { $0.source.sourceIdentifier == id }
            guard !items.isEmpty else { continue }
            row(source.title, "person.crop.circle.fill", color: Colorful.accent, header: true) { [weak self] in self?.openSettings() }
            for item in items.prefix(expanded.contains(id) ? items.count : 3) {
                let key = item.calendarIdentifier
                let visible = !agenda.hidden.contains(key)
                let color = item.cgColor.map(UIColor.init(cgColor:)) ?? .systemBlue
                row(item.title, visible ? "checkmark.square.fill" : "square", color: color) { [weak self, weak workspace] in
                    if !agenda.hidden.insert(key).inserted { agenda.hidden.remove(key) }
                    workspace?.reload()
                    self?.populate()
                }
            }
            if items.count > 3 {
                row(expanded.contains(id) ? String(localized: "Show less") : String(localized: "Show more"), "ellipsis") { [weak self] in
                    guard let self else { return }
                    if !expanded.insert(id).inserted { expanded.remove(id) }
                    populate()
                }
            }
            divider()
        }
        let enabled = agenda.showReminders && ReminderStore.authorization == .fullAccess
        row(String(localized: "Tasks"), enabled ? "checkmark.square.fill" : "square", color: Colorful.task) { [weak self, weak workspace] in
            Task {
                do {
                    try await ReminderStore.shared.requireAccess()
                    agenda.showReminders = !enabled
                    workspace?.reload()
                    self?.populate()
                } catch { workspace?.presentReminderError(error) }
            }
        }
        divider()
        row(String(localized: "Settings"), "gearshape") { [weak self] in self?.openSettings() }
        row(String(localized: "Close Calendar"), "chevron.down") { [weak workspace] in workspace?.closeCalendar() }
        panel.contentSize = CGSize(width: width, height: y + safeAreaInsets.bottom + 20)
    }

    private func openSettings() { close(); settings?() }
    override func accessibilityPerformEscape() -> Bool { close(); return true }
    private func close() { finish(false) }

    private func position(_ fraction: CGFloat) {
        let fraction = min(1, max(0, fraction))
        dim.alpha = fraction
        panel.transform = CGAffineTransform(translationX: (fraction - 1) * width, y: 0)
    }

    private func finish(_ opened: Bool) {
        UIView.animate(withDuration: Colorful.duration, delay: 0, usingSpringWithDamping: 0.95,
                       initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.position(opened ? 1 : 0)
        } completion: { done in
            if done && !opened { self.removeFromSuperview() }
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    @objc func drag(_ pan: UIPanGestureRecognizer) {
        let offset = pan is UIScreenEdgePanGestureRecognizer ? 0.0 : 1.0
        let fraction = offset + pan.translation(in: self).x / width
        if pan.state == .began || pan.state == .changed { position(fraction) }
        else { finish(fraction + pan.velocity(in: self).x * 0.15 / width > 0.5) }
    }
}
