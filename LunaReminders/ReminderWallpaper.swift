import EventKit
import UIKit

@MainActor
enum ReminderWallpaper {
    struct Row {
        let title: String
        var metadata: [String] = []

        init(title: String, metadata: [String] = []) {
            self.title = title
            self.metadata = metadata
        }

        init(_ reminder: EKReminder, showing fields: Set<ReminderWallpaperSettings.Metadata>) {
            title = reminder.title ?? ""
            let due = ReminderDue(reminder.dueDateComponents)
            metadata = ReminderWallpaperSettings.Metadata.allCases.filter(fields.contains).compactMap { field in
                switch field {
                case .dueDate:
                    guard let date = due?.label else { return nil }
                    return String(localized: "Due: \(date)")
                case .alerts:
                    let reference = due ?? ReminderDue(reminder.startDateComponents)
                    let dates = Set(ReminderOrder.scheduledAlerts(for: reminder, relativeTo: reference?.date)).sorted()
                    guard !dates.isEmpty else { return nil }
                    let labels = dates.map { $0.formatted(date: .abbreviated, time: .shortened) }.joined(separator: " · ")
                    return String(localized: "Alerts: \(labels)")
                case .location:
                    let places = (reminder.alarms ?? []).compactMap { alarm -> String? in
                        guard let name = alarm.structuredLocation?.title, !name.isEmpty else { return nil }
                        switch alarm.proximity {
                        case .enter: return String(localized: "Arriving at \(name)")
                        case .leave: return String(localized: "Leaving \(name)")
                        default: return name
                        }
                    }
                    return places.isEmpty ? nil : places.joined(separator: " · ")
                case .priority:
                    switch reminder.priority {
                    case 1...4: return String(localized: "High Priority")
                    case 5: return String(localized: "Medium Priority")
                    case 6...9: return String(localized: "Low Priority")
                    default: return nil
                    }
                case .notes:
                    let note = reminder.notes?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
                    return note.isEmpty ? nil : note
                }
            }
        }
    }

    struct List {
        let title: String
        let reminders: [EKReminder]

        func rows(using settings: ReminderWallpaperSettings, defaultOrder: ReminderOrder) -> [Row] {
            (settings.order ?? defaultOrder).sorted(reminders)
                .prefix(ReminderWallpaperSettings.rowRange.upperBound)
                .map { Row($0, showing: settings.metadata) }
        }
    }

    static var deviceScreen: UIScreen {
        // A background Shortcuts run may not have a window scene.
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.session.role == .windowApplication })?.screen ?? UIScreen.main
    }

    static func portraitPixels(for screen: UIScreen) -> CGSize {
        let size = screen.nativeBounds.size
        return CGSize(width: min(size.width, size.height), height: max(size.width, size.height))
    }

    static func make(listName: String?, store: ReminderStore) async throws -> Data {
        try await store.requireAccess()
        let saved = ReminderWallpaperSettings.load()
        let settings = saved ?? ReminderWallpaperSettings()
        // Shortcuts created before the wallpaper editor can still use their list name
        // until the user saves wallpaper settings in Luna.
        let calendar = try saved == nil ? store.list(named: listName) : store.list(id: settings.listID)
        let photo = settings.background == .photo ? ReminderWallpaperPhoto.load() : nil
        guard settings.background != .photo || photo != nil else { throw ReminderProblem.photoFailed }
        let list = try await load(calendar, from: store)
        let rows = list.rows(using: settings, defaultOrder: store.reminderOrder)
        return try png(listName: list.title, rows: rows, total: list.reminders.count,
                       pixels: portraitPixels(for: deviceScreen), settings: settings, photo: photo)
    }

    static func load(_ calendar: EKCalendar, from store: ReminderStore) async throws -> List {
        let reminders = try await store.reminders(in: calendar)
        return List(title: calendar.title, reminders: reminders.filter { !$0.isCompleted })
    }

    static func png(listName: String, rows: [Row], total: Int, pixels: CGSize,
                    settings: ReminderWallpaperSettings, photo: UIImage? = nil) throws -> Data {
        let image = render(listName: listName, rows: rows, total: total, pixels: pixels,
                           settings: settings, photo: photo)
        guard let data = image?.pngData() else { throw ReminderProblem.wallpaperFailed }
        return data
    }

    static func render(listName: String?, rows: [Row], total: Int, pixels: CGSize,
                       settings: ReminderWallpaperSettings, photo: UIImage? = nil,
                       lockScreen: Bool = false) -> UIImage? {
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: pixels, format: format).image { renderer in
            let context = renderer.cgContext
            let scale = pixels.width / 400
            let frame = CGRect(x: 0, y: 0, width: 400, height: pixels.height / scale)
            context.scaleBy(x: scale, y: scale)
            drawBackground(in: frame, context: context, settings: settings, photo: photo)
            if let listName {
                drawList(listName, rows: rows, total: total, in: frame, context: context, settings: settings)
            }
            if lockScreen { drawLockScreen(in: frame, context: context) }
        }
    }

    private static func drawBackground(in frame: CGRect, context: CGContext,
                                       settings: ReminderWallpaperSettings, photo: UIImage?) {
        context.setFillColor(settings.firstColor.uiColor.cgColor)
        context.fill(frame)
        switch settings.background {
        case .solid:
            break
        case .gradient:
            let first = settings.firstColor.uiColor.cgColor
            let second = settings.secondColor.uiColor.cgColor
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: [first, second] as CFArray, locations: nil) {
                context.drawLinearGradient(gradient, start: .zero,
                                           end: CGPoint(x: frame.width * 0.45, y: frame.height), options: [.drawsAfterEndLocation])
            }
        case .photo:
            if let photo {
                photo.draw(in: settings.crop.imageRect(for: photo.size, in: frame))
                context.setFillColor(UIColor.black.withAlphaComponent(settings.photoShade).cgColor)
                context.fill(frame)
            }
        }
    }

    private static func drawList(_ listName: String, rows: [Row], total: Int, in frame: CGRect,
                                 context: CGContext, settings: ReminderWallpaperSettings) {
        let top = frame.height * 0.34
        let bottom = frame.height * 0.74
        let margin: CGFloat = 31
        let width = frame.width - margin * 2
        let ink = settings.textColor.uiColor
        let accent = settings.accentColor.uiColor
        let divider = accent.withAlphaComponent(0.3)
        let typeface = settings.typeface
        let size = CGFloat(settings.textSize.rawValue)
        let titleFont = typeface.font(size, weight: .medium)
        let detailFont = typeface.font(max(13, size * 0.72), weight: .regular)
        let detailsHeight = ceil(detailFont.lineHeight) + 1
        var y = top

        if settings.showHeading {
            let font = typeface.font(size + 14, weight: .semibold, heading: true)
            let height = ceil(font.lineHeight)
            draw(listName, at: CGRect(x: margin, y: y, width: width, height: height), font: font, color: ink)
            y += height + 7
            if settings.showDividers {
                context.setFillColor(divider.cgColor)
                context.fill(CGRect(x: margin, y: y, width: width, height: 1))
            }
            y += 8
        }

        if total == 0 {
            draw(String(localized: "All caught up"), at: CGRect(x: margin, y: y + 8, width: width, height: 26),
                 font: detailFont, color: accent)
            return
        }

        let checkbox = settings.rowStyle == .checklist
        let markerSize = min(22, size)
        let indent = checkbox ? markerSize + 12 : 0
        let symbol = checkbox ? UIImage(systemName: RemindersStyle.completionSymbol(false),
                                         withConfiguration: UIImage.SymbolConfiguration(pointSize: markerSize))?
            .withTintColor(accent, renderingMode: .alwaysOriginal) : nil
        let rowLimit = min(settings.rowLimit, rows.count)
        let titleHeight = ceil(titleFont.lineHeight)
        let overflowHeight: CGFloat = 24
        var visibleCount = 0

        for row in rows.prefix(rowLimit) {
            let titleAndPadding = titleHeight + 14
            let reserve = visibleCount + 1 < total ? overflowHeight : 0
            let available = bottom - y - reserve - titleAndPadding
            guard available >= 0 else { break }
            let detailCapacity = Int(available / detailsHeight)
            guard visibleCount == 0 || row.metadata.count <= detailCapacity else { break }
            let details = row.metadata.prefix(detailCapacity)
            let rowHeight = titleAndPadding + CGFloat(details.count) * detailsHeight
            symbol?.draw(in: CGRect(x: margin, y: y + 7 + (titleHeight - markerSize) / 2,
                                    width: markerSize, height: markerSize))
            let x = margin + indent
            let textWidth = width - indent
            draw(row.title, at: CGRect(x: x, y: y + 7, width: textWidth, height: titleHeight),
                 font: titleFont, color: ink)
            for (index, detail) in details.enumerated() {
                let detailY = y + 7 + titleHeight + CGFloat(index) * detailsHeight
                draw(detail, at: CGRect(x: x, y: detailY, width: textWidth, height: detailsHeight),
                     font: detailFont, color: accent)
            }
            y += rowHeight
            if settings.showDividers {
                context.setFillColor(divider.cgColor)
                context.fill(CGRect(x: x, y: y - 0.5, width: textWidth, height: 0.5))
            }
            visibleCount += 1
        }

        if visibleCount < total {
            let count = total - visibleCount
            draw(String(localized: "+\(count) more"), at: CGRect(x: margin, y: y + 5, width: width, height: 19),
                 font: typeface.font(15, weight: .medium), color: accent)
        }
    }

    private static func drawLockScreen(in frame: CGRect, context: CGContext) {
        let ink = UIColor.white
        let height = frame.height
        let date = Date.now.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 1), blur: 6, color: UIColor.black.withAlphaComponent(0.85).cgColor)
        draw(date, at: CGRect(x: 20, y: height * 0.068, width: 360, height: 30),
             font: .systemFont(ofSize: 17, weight: .semibold), color: ink, alignment: .center)
        let clockFont = UIFont.systemFont(ofSize: min(83, height * 0.11), weight: .semibold)
        draw("9:41", at: CGRect(x: 20, y: height * 0.115, width: 360, height: ceil(clockFont.lineHeight)),
             font: clockFont, color: ink, alignment: .center)
        context.restoreGState()

        for x: CGFloat in [133, 182, 231] {
            fill(CGRect(x: x, y: height * 0.265, width: 36, height: 20), radius: 8,
                 color: ink.withAlphaComponent(0.24))
        }
        let notification = CGRect(x: 31, y: height * 0.765, width: 338, height: 48)
        fill(notification, radius: 18, color: ink.withAlphaComponent(0.19))
        fill(CGRect(x: 47, y: notification.minY + 12, width: 24, height: 24),
             radius: 7, color: ink.withAlphaComponent(0.32))
        fill(CGRect(x: 82, y: notification.minY + 15, width: 92, height: 6),
             radius: 3, color: ink.withAlphaComponent(0.4))
        fill(CGRect(x: 82, y: notification.minY + 27, width: 148, height: 5),
             radius: 2.5, color: ink.withAlphaComponent(0.25))

        for (name, x): (String, CGFloat) in [("flashlight.off.fill", 58), ("camera.fill", 342)] {
            let y = height * 0.923
            fill(CGRect(x: x - 21, y: y - 21, width: 42, height: 42), radius: 21,
                 color: UIColor.black.withAlphaComponent(0.4))
            UIImage(systemName: name)?.withTintColor(ink, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: x - 8, y: y - 8, width: 16, height: 16))
        }
        fill(CGRect(x: 145, y: height - 13, width: 110, height: 4), radius: 2, color: ink.withAlphaComponent(0.8))
    }

    private static func fill(_ rect: CGRect, radius: CGFloat, color: UIColor) {
        color.setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
    }

    private static func draw(_ string: String, at rect: CGRect, font: UIFont, color: UIColor,
                             alignment: NSTextAlignment = .natural) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        (string as NSString).draw(in: rect, withAttributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style
        ])
    }
}
