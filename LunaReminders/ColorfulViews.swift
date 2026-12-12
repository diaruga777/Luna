import EventKit
import MapKit
import UIKit

enum ColorfulMode: String, CaseIterable {
    case schedule = "Schedule", day = "Day", three = "3 Day", week = "Week", month = "Month"

    var symbol: String {
        switch self {
        case .schedule: "rectangle.grid.1x2"
        case .day: "rectangle.center.inset.filled"
        case .three: "rectangle.split.3x1"
        case .week: "rectangle.split.3x1.fill"
        case .month: "square.grid.3x3"
        }
    }

    var columns: Int { self == .week ? 7 : self == .three ? 3 : 1 }

    static var current: Self {
        get { Self(rawValue: UserDefaults.standard.string(forKey: "calendar.colorfulMode") ?? "") ?? .month }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "calendar.colorfulMode") }
    }
}

enum Colorful {
    static func color(_ light: Int, _ dark: Int) -> UIColor {
        UIColor { trait in
            let hex = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }

    static let paper = color(0xffffff, 0x202124)
    static let bar = color(0xf3f6fc, 0x303134)
    static let drawer = color(0xffffff, 0x131315)
    static let ink = color(0x202124, 0xe8eaed)
    static let muted = color(0x5f6368, 0xa6a9af)
    static let accent = color(0x0b57d0, 0xa8c7fa)
    static let onAccent = color(0xffffff, 0x062e6f)
    static let add = color(0xc2e7ff, 0x0e4198)
    static let onAdd = color(0x001d35, 0xd3e3fd)
    static let highlight = color(0xc2e7ff, 0x004a77)
    static let selected = color(0x001d35, 0xc2e7ff)
    static let task = color(0xf29900, 0xeb8930)
    static let gutter: CGFloat = 63

    static var duration: TimeInterval { UIAccessibility.isReduceMotionEnabled ? 0 : 0.32 }

    @MainActor
    static func button(_ title: String, _ symbol: String? = nil, _ action: @escaping () -> Void) -> UIButton {
        let control = UIButton(type: .system)
        control.accessibilityLabel = title
        control.tintColor = ink
        if let symbol { control.setImage(UIImage(systemName: symbol), for: .normal) }
        else { control.setTitle(title, for: .normal) }
        control.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return control
    }

    @MainActor
    static func dayLabel(_ date: Date, size: CGFloat, diameter: CGFloat, muted: Bool = false) -> UILabel {
        let today = Calendar.current.isDateInToday(date)
        let label = UILabel.calendarText(date.formatted(.dateTime.day()), size, color: today ? onAccent : muted ? self.muted : ink)
        label.frame.size = CGSize(width: diameter, height: diameter)
        if today {
            label.backgroundColor = accent
            label.layer.cornerRadius = diameter / 2
            label.clipsToBounds = true
        }
        return label
    }

    @MainActor
    static func chip(_ title: String, selected: Bool, color: UIColor? = nil,
                     action: @escaping () -> Void) -> UIButton {
        let button = button(title, nil, action)
        button.layer.cornerRadius = 11
        button.layer.borderWidth = selected ? 0 : 0.7
        button.layer.borderColor = muted.cgColor
        button.backgroundColor = selected ? highlight : .clear
        button.tintColor = selected ? self.selected : ink
        button.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        if selected { button.accessibilityTraits.insert(.selected) }
        if let color {
            let dot = UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9))
            button.setImage(dot?.withTintColor(color, renderingMode: .alwaysOriginal), for: .normal)
            button.setTitle("  " + title, for: .normal)
        }
        return button
    }
}

extension AgendaEntry {
    var fill: UIColor { isReminder ? Colorful.task : color }

    var timeLabel: String {
        guard !allDay else { return String(localized: "All day") }
        guard end > start else { return start.formatted(date: .omitted, time: .shortened) }
        return (start..<end).formatted(.interval.hour().minute())
    }

    // Use a contrasting label even for unusually light/dark custom calendar colors.
    var foreground: UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
        fill.getRed(&r, green: &g, blue: &b, alpha: &alpha)
        func linear(_ c: CGFloat) -> CGFloat { c < 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b) > 0.2
            ? UIColor(white: 0.08, alpha: 1) : .white
    }
}

// The same color, completion mark and invitation state follow an occurrence
// through every scale of the calendar.
final class ColorfulCard: UIControl {
    enum Scale { case small, block, schedule }
    private let text = UILabel()
    private let scale: Scale

    init(item: AgendaEntry, scale: Scale, open: @escaping (AgendaEntry) -> Void) {
        self.scale = scale
        super.init(frame: .zero)
        let outlined = item.reply == .pending || item.reply == .tentative || item.reply == .declined
        backgroundColor = outlined ? .clear : item.fill
        layer.cornerRadius = scale == .small ? 2 : 4
        layer.borderColor = item.fill.cgColor
        layer.borderWidth = outlined ? 1 : 0
        clipsToBounds = true
        let ink = outlined ? item.fill : item.foreground
        let size: CGFloat = scale == .small ? 10 : 14
        let title = NSMutableAttributedString()
        if item.isReminder {
            let attachment = NSTextAttachment()
            attachment.image = UIImage(systemName: item.completed ? "checkmark.circle.fill" : "checkmark.circle",
                                       withConfiguration: UIImage.SymbolConfiguration(pointSize: size - 1))?
                .withTintColor(ink, renderingMode: .alwaysOriginal)
            title.append(NSAttributedString(attachment: attachment))
            title.append(NSAttributedString(string: " "))
        }
        title.append(NSAttributedString(string: item.title, attributes: [.font: UIFont.systemFont(ofSize: size, weight: .semibold)]))
        if scale == .schedule && !item.allDay { title.append(NSAttributedString(string: "\n" + item.timeLabel)) }
        if scale != .small, let location = item.location, !location.isEmpty {
            title.append(NSAttributedString(string: "\n" + location))
        }
        if item.completed || item.reply == .declined {
            title.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: title.length))
            alpha = 0.65
        }
        text.font = .systemFont(ofSize: size)
        text.attributedText = title
        text.textColor = ink
        text.numberOfLines = scale == .small ? 1 : 0
        text.lineBreakMode = scale == .small ? .byClipping : .byWordWrapping
        addSubview(text)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = [item.title, item.timeLabel, item.location].compactMap { $0 }.joined(separator: ", ")
        addAction(UIAction { _ in open(item) }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var snapshotter: MKMapSnapshotter?
    private var mapped = false

    func showMap(_ coordinate: CLLocationCoordinate2D) {
        guard CLLocationCoordinate2DIsValid(coordinate), bounds.width > 0 else { return }
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 450, longitudinalMeters: 900)
        options.preferredConfiguration = MKImageryMapConfiguration()
        options.size = bounds.size
        let snapshot = MKMapSnapshotter(options: options)
        snapshotter = snapshot
        snapshot.start { [weak self] result, _ in
            guard let self, let image = result?.image else { return }
            let photo = UIImageView(image: image)
            photo.frame = bounds.insetBy(dx: 0, dy: 1)
            photo.backgroundColor = .black
            photo.alpha = 0.52
            photo.contentMode = .scaleAspectFill
            photo.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            let shade = UIView(frame: bounds)
            shade.backgroundColor = .black
            shade.frame.size.height -= 2
            shade.clipsToBounds = true
            shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            shade.addSubview(photo)
            insertSubview(shade, at: 0)
            text.textColor = .white
            mapped = true
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = scale == .schedule ? 9 : scale == .block && bounds.width > 90 ? 10 : 3
        let width = max(1, bounds.width - inset - 1)
        let height = text.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let y = scale == .block ? min(4, max(0, (bounds.height - height) / 2)) : max(0, (bounds.height - height) / 2)
        text.frame = CGRect(x: inset, y: mapped ? max(0, bounds.height - height - 9) : y, width: width, height: ceil(height))
    }

    override var isHighlighted: Bool {
        didSet { text.alpha = isHighlighted ? 0.55 : 1 }
    }
}
