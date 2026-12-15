import EventKit
import UIKit

@MainActor
enum ReminderWallpaper {
    struct Row: Equatable {
        let reminderID: String?
        let title: String
        let isDueToday: Bool
        var metadata: [String] = []

        init(title: String, metadata: [String] = []) {
            reminderID = nil
            self.title = title
            isDueToday = false
            self.metadata = metadata
        }

        init(_ reminder: EKReminder, showing fields: Set<ReminderWallpaperSettings.Metadata>, now: Date, calendar: Calendar) {
            reminderID = reminder.calendarItemIdentifier
            title = reminder.title ?? ""
            let due = ReminderDue(reminder.dueDateComponents)
            isDueToday = due.map { calendar.isDate($0.date, inSameDayAs: now) } ?? false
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
        let heading: String
        let reminders: [EKReminder]

        func rows(using settings: ReminderWallpaperSettings, order: ReminderWallpaperSettings.Order, now: Date = .now) -> [Row] {
            let calendar = Calendar.current
            return orderedReminders(using: order, now: now)
                .prefix(ReminderWallpaperSettings.rowRange.upperBound)
                .map { Row($0, showing: settings.metadata, now: now, calendar: calendar) }
        }

        func orderedReminders(using order: ReminderWallpaperSettings.Order, now: Date = .now) -> [EKReminder] {
            order.sorted(reminders, now: now)
        }
    }

    enum Content {
        case reminders(String, [Row], total: Int)
        case text(String)
        case daily(String)
        case image(UIImage)
        case scribble(WallpaperScribble)
        case calendar(CalendarWallpaper)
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

    static func portraitWidth(for screen: UIScreen) -> CGFloat {
        min(screen.bounds.width, screen.bounds.height)
    }

    static func generateReminders(settings: ReminderWallpaperSettings, store: ReminderStore) async throws -> Data {
        try await store.requireAccess()
        let list = try await load(listID: settings.listID, from: store)
        let order = settings.sortOrder(fallback: store.reminderOrder)
        let rows = list.rows(using: settings, order: order)
        return try make(.reminders(list.heading, rows, total: list.reminders.count), settings: settings)
    }

    static func generateCalendar(settings: ReminderWallpaperSettings = .load() ?? .init()) throws -> Data {
        let calendar = try CalendarWallpaperStore.shared.load(settings: settings.calendar ?? .init())
        return try make(.calendar(calendar), settings: settings)
    }

    static func contentFrame(in frame: CGRect, horizontalInset: CGFloat = 31) -> CGRect {
        let margin = frame.width * horizontalInset / 400
        return CGRect(x: frame.minX + margin, y: frame.minY + frame.height * 0.34,
                      width: frame.width - 2 * margin, height: frame.height * 0.40)
    }

    static func scribbleCanvas(pixels: CGSize, color: UIColor) throws -> Data {
        let content = contentFrame(in: CGRect(origin: .zero, size: pixels))
        let side = floor(min(content.width, content.height))
        guard side > 0 else { throw ReminderProblem.wallpaperFailed }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { renderer in
            color.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    static func load(listID: String?, from store: ReminderStore) async throws -> List {
        let calendar = try store.list(id: listID)
        let heading = listID == nil ? String(localized: "Reminders") : calendar.title
        return List(heading: heading, reminders: try await store.incompleteReminders(in: calendar))
    }

    static func make(_ content: Content, settings: ReminderWallpaperSettings = .load() ?? .init()) throws -> Data {
        let photo = settings.background == .photo ? ReminderWallpaperPhoto.load() : nil
        let screen = deviceScreen
        return try png(content, pixels: portraitPixels(for: screen), settings: settings, photo: photo,
                       portraitWidth: portraitWidth(for: screen))
    }

    static func png(_ content: Content, pixels: CGSize, settings: ReminderWallpaperSettings,
                    photo: UIImage? = nil, portraitWidth: CGFloat = 400) throws -> Data {
        guard settings.background != .photo || photo != nil else { throw ReminderProblem.photoFailed }
        guard let rendered = try drawWallpaper(content, pixels: pixels, settings: settings, photo: photo,
                                               lockScreen: false, portraitWidth: portraitWidth), let data = rendered.pngData() else {
            throw ReminderProblem.wallpaperFailed
        }
        return data
    }

    static func render(_ content: Content?, pixels: CGSize, settings: ReminderWallpaperSettings,
                       photo: UIImage? = nil, lockScreen: Bool = false, portraitWidth: CGFloat = 400) -> UIImage? {
        try? drawWallpaper(content, pixels: pixels, settings: settings, photo: photo, lockScreen: lockScreen,
                           portraitWidth: portraitWidth)
    }

    static func calendarAccessibilitySummary(_ calendar: CalendarWallpaper, pixels: CGSize,
                                             settings: ReminderWallpaperSettings, portraitWidth: CGFloat) -> String {
        let frame = wallpaperFrame(for: pixels)
        return CalendarWallpaperDrawing.layout(calendar, in: contentFrame(in: frame, horizontalInset: 8),
                                               settings: settings, displayScale: portraitWidth / frame.width)
            .accessibilitySummary
    }

    private static func wallpaperFrame(for pixels: CGSize) -> CGRect {
        CGRect(x: 0, y: 0, width: 400, height: pixels.height / (pixels.width / 400))
    }

    private static func drawWallpaper(_ content: Content?, pixels: CGSize, settings: ReminderWallpaperSettings,
                                      photo: UIImage?, lockScreen: Bool, portraitWidth: CGFloat) throws -> UIImage? {
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let scale = pixels.width / 400
        let frame = wallpaperFrame(for: pixels)
        let body = contentFrame(in: frame)
        let noteFrame = settings.noteFrame ?? .init()
        let textBounds = body.insetBy(dx: 12, dy: 12)
        let text: NSAttributedString?
        if case .text(let note) = content { text = try fittedText(note, in: textBounds, settings: settings) }
        else { text = nil }
        let daily: DailyLayout?
        if case .daily(let entry) = content { daily = try DailyLayout(entry, in: textBounds, settings: settings) }
        else { daily = nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: pixels, format: format).image { renderer in
            let context = renderer.cgContext
            context.scaleBy(x: scale, y: scale)
            drawBackground(in: frame, context: context, settings: settings, photo: photo)
            switch content {
            case .reminders(let heading, let rows, let total):
                drawList(heading, rows: rows, total: total, in: body, context: context, settings: settings)
            case .daily:
                drawContentFrame(body, style: noteFrame, context: context) {
                    daily?.draw(in: textBounds, context: context, settings: settings)
                }
            case .text:
                drawContentFrame(body, style: noteFrame, context: context) {
                    text?.draw(with: textBounds, options: textDrawingOptions, context: nil)
                }
            case .image(let image):
                let style = settings.scribbleFrame ?? .init()
                drawContentFrame(body, style: style, context: context) {
                    image.draw(in: aspectFit(image.size, in: body, centeredVertically: false))
                }
            case .scribble(let scribble):
                let style = settings.scribbleFrame ?? .init()
                let rect = aspectFit(scribble.image.size, in: body)
                drawContentFrame(rect, style: style, context: context) {
                    scribble.draw(in: rect, ink: settings.scribbleInk, context: context)
                }
            case .calendar(let calendar):
                let calendarBody = contentFrame(in: frame, horizontalInset: 8)
                CalendarWallpaperDrawing.draw(calendar, in: calendarBody, settings: settings,
                                              displayScale: portraitWidth / frame.width, context: context)
            case nil:
                break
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
                let points = (settings.gradient ?? .init()).points(in: frame)
                context.drawLinearGradient(gradient, start: points.start, end: points.end,
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        case .photo:
            if let photo {
                photo.draw(in: settings.crop.imageRect(for: photo.size, in: frame))
                context.setFillColor(UIColor.black.withAlphaComponent(settings.photoShade).cgColor)
                context.fill(frame)
            }
        }
    }

    private static let textDrawingOptions: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    private static func fittedText(_ note: String, in body: CGRect,
                                   settings: ReminderWallpaperSettings) throws -> NSAttributedString {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { throw ReminderProblem.emptyText }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.alignment = settings.noteAlignment?.textAlignment ?? .natural
        let measurement = CGSize(width: body.width, height: .greatestFiniteMagnitude)

        // Find the largest size that fits all lines, in quarter-point steps.
        var lower = 4
        var upper = Int(settings.fontSize * 8)
        var best: NSAttributedString?
        while lower <= upper {
            let step = (lower + upper) / 2
            let text = NSAttributedString(string: note, attributes: [
                .font: settings.typeface.font(CGFloat(step) / 4, weight: .medium),
                .foregroundColor: settings.textInk, .paragraphStyle: style
            ])
            let bounds = text.boundingRect(with: measurement, options: textDrawingOptions, context: nil)
            if bounds.height <= body.height && bounds.width <= body.width {
                best = text
                lower = step + 1
            } else {
                upper = step - 1
            }
        }
        guard let best else { throw ReminderProblem.textTooLong }
        return best
    }

    private static func drawList(_ listName: String, rows: [Row], total: Int, in body: CGRect,
                                 context: CGContext, settings: ReminderWallpaperSettings) {
        let margin = body.minX
        let width = body.width
        let ink = settings.textInk
        let accent = settings.accentInk
        let dueTodayAccent = settings.dueTodayAccentColor.uiColor
        let divider = accent.withAlphaComponent(accent.cgColor.alpha * 0.3)
        let typeface = settings.typeface
        let size = settings.fontSize
        let titleFont = typeface.font(size, weight: .medium)
        let detailFont = typeface.font(max(13, size * 0.72), weight: .regular)
        let detailsHeight = ceil(detailFont.lineHeight) + 1
        var y = body.minY

        if settings.showHeading {
            let font = typeface.font(12, weight: .semibold, heading: true)
            let height = ceil(font.lineHeight)
            draw(listName, at: CGRect(x: margin, y: y, width: width, height: height), font: font, color: ink)
            y += height + 4
            if settings.showDividers {
                context.setFillColor(divider.cgColor)
                context.fill(CGRect(x: margin, y: y, width: width, height: 1))
            }
            y += 3
        }

        if total == 0 {
            draw(String(localized: "All caught up"), at: CGRect(x: margin, y: y + 8, width: width, height: 26),
                 font: detailFont, color: accent)
            return
        }

        let bullet = settings.rowStyle
        let markerFont = UIFont.systemFont(ofSize: 12, weight: .medium)
        let markerHeight = ceil(markerFont.lineHeight)
        let indent: CGFloat = bullet == .none ? 0 : 19
        let rowLimit = min(settings.rowLimit, rows.count)
        let titleHeight = ceil(titleFont.lineHeight)
        let overflowHeight: CGFloat = 24
        var visibleCount = 0

        for row in rows.prefix(rowLimit) {
            let titleAndPadding = titleHeight + 14
            let reserve = visibleCount + 1 < total ? overflowHeight : 0
            let available = body.maxY - y - reserve - titleAndPadding
            guard available >= 0 else { break }
            let inline = settings.metadataPlacement == .trailing
            let detailCapacity = Int(available / detailsHeight)
            guard inline || visibleCount == 0 || row.metadata.count <= detailCapacity else { break }
            let stackedDetails = inline ? [] : Array(row.metadata.prefix(detailCapacity))
            let rowHeight = titleAndPadding + CGFloat(stackedDetails.count) * detailsHeight
            let highlighted = settings.highlightDueToday && row.isDueToday
            if bullet != .none {
                let marker = CGRect(x: margin, y: y + 7 + (titleHeight - markerHeight) / 2,
                                    width: 11, height: markerHeight)
                draw(bullet.symbol, at: marker, font: markerFont,
                     color: highlighted ? dueTodayAccent : accent, alignment: .center)
            }
            let x = margin + indent
            let textWidth = width - indent
            let inlineDetail = inline ? row.metadata.joined(separator: " · ") : ""
            let detailGap: CGFloat = 10
            let detailWidth: CGFloat
            if inlineDetail.isEmpty {
                detailWidth = 0
            } else {
                let titleWidth = ceil((row.title as NSString).size(withAttributes: [.font: titleFont]).width)
                let available = max(textWidth * 0.48, textWidth - titleWidth - detailGap)
                let preferred = ceil((inlineDetail as NSString).size(withAttributes: [.font: detailFont]).width)
                detailWidth = min(available, preferred)
            }
            let titleWidth = detailWidth > 0 ? textWidth - detailWidth - detailGap : textWidth
            draw(row.title, at: CGRect(x: x, y: y + 7, width: titleWidth, height: titleHeight),
                 font: titleFont, color: highlighted ? dueTodayAccent : ink)
            if detailWidth > 0 {
                let detailY = y + 7 + (titleHeight - detailsHeight) / 2
                draw(inlineDetail, at: CGRect(x: body.maxX - detailWidth, y: detailY, width: detailWidth, height: detailsHeight),
                     font: detailFont, color: accent, alignment: .right)
            }
            for (index, detail) in stackedDetails.enumerated() {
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

        for (name, x): (String, CGFloat) in [("flashlight.off.fill", 58), ("camera.fill", 342)] {
            let y = height * 0.923
            fill(CGRect(x: x - 21, y: y - 21, width: 42, height: 42), radius: 21,
                 color: UIColor.black.withAlphaComponent(0.4))
            if let symbol = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)) {
                let box = CGRect(x: x - 9, y: y - 9, width: 18, height: 18)
                symbol.withTintColor(ink, renderingMode: .alwaysOriginal).draw(in: aspectFit(symbol.size, in: box))
            }
        }
        fill(CGRect(x: 145, y: height - 13, width: 110, height: 4), radius: 2, color: ink.withAlphaComponent(0.8))
    }

    private static func aspectFit(_ size: CGSize, in bounds: CGRect, centeredVertically: Bool = true) -> CGRect {
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: bounds.midX - width / 2, y: centeredVertically ? bounds.midY - height / 2 : bounds.minY,
                      width: width, height: height)
    }

    private static func drawContentFrame(_ rect: CGRect, style: ReminderWallpaperSettings.ContentFrame,
                                         context: CGContext, draw: () -> Void) {
        let radius: CGFloat = 26
        let path = UIBezierPath(roundedRect: rect, cornerRadius: radius)
        context.saveGState()
        path.addClip()
        if let fill = style.fillColor {
            fill.uiColor.setFill()
            path.fill()
        }
        draw()
        context.restoreGState()
        if let border = style.borderColor {
            border.uiColor.setStroke()
            let outline = UIBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: radius - 0.5)
            outline.lineWidth = 1
            outline.stroke()
        }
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

extension ReminderWallpaper {
    static func sample(_ mode: ReminderWallpaperSettings.ContentMode) -> UIImage? {
        var settings = ReminderWallpaperSettings()
        settings.contentMode = mode
        let content: Content
        switch mode {
        case .reminders:
            let rows = ["Water the plants", "Return library books", "Pick up groceries", "Call Alex"]
                .map { Row(title: $0) }
            content = .reminders(mode.label, rows, total: rows.count)
        case .calendar:
            let calendar = Calendar.current
            let day = calendar.startOfDay(for: .now)
            let events = ["Coffee with Sam", "Design review", "Yoga"].enumerated().map { index, title in
                let start = day.addingTimeInterval(Double(10 + index * 3) * 3600)
                return CalendarWallpaper.Event(title: title, start: start, end: start.addingTimeInterval(3600),
                                               isAllDay: false, color: .init([UIColor.systemBlue, .systemOrange, .systemGreen][index]))
            }
            content = .calendar(.init(events: events, settings: .init(), now: day.addingTimeInterval(34860), calendar: calendar))
        case .note, .scribble:
            content = .text("Check in is at 3pm confirmation code ABCDEFG")
        case .wordOfDay:
            content = .daily("Serendipity\n\nThe joy of finding something wonderful by chance")
        }
        return render(content, pixels: CGSize(width: 640, height: 1392), settings: settings, lockScreen: true)
    }
}
