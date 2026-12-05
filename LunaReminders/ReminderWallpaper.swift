import EventKit
import UIKit

@MainActor
enum ReminderWallpaper {
    struct GeneratedReminder: Codable {
        let id: String
        let title: String
        var generationID: String?
        var completion: Completion?
    }

    struct Completion: Codable {
        let token: String
        let undo: ReminderEventKit.CompletionUndo
        let expires: Date
    }

    private static let lastGeneratedRemindersKey = "reminders.lastGeneratedWallpaperReminders"
    private static let snippetReminderLimit = 50

    private struct Snapshot: Codable {
        var reminders: [GeneratedReminder]
        let visibleCount: Int
    }

    private static var lastSnapshot: Snapshot {
        guard let data = UserDefaults.standard.data(forKey: lastGeneratedRemindersKey) else {
            return Snapshot(reminders: [], visibleCount: 0)
        }
        let decoder = JSONDecoder()
        if let snapshot = try? decoder.decode(Snapshot.self, from: data) { return snapshot }
        // Earlier builds saved only the visible reminders as a bare array.
        let visible = (try? decoder.decode([GeneratedReminder].self, from: data)) ?? []
        return Snapshot(reminders: visible, visibleCount: visible.count)
    }

    static var lastGeneratedReminders: [GeneratedReminder] {
        let snapshot = lastSnapshot
        return Array(snapshot.reminders.prefix(max(0, snapshot.visibleCount)))
    }

    static var lastSnippetReminders: [GeneratedReminder] {
        Array(lastSnapshot.reminders.prefix(snippetReminderLimit))
    }

    static func recordCompletion(_ completion: Completion?, for id: String, generationID: String?) throws {
        var snapshot = lastSnapshot
        guard let index = snapshot.reminders.firstIndex(where: { $0.id == id && $0.generationID == generationID }) else { return }
        snapshot.reminders[index].completion = completion
        try saveSnapshot(snapshot)
    }

    private static func saveSnapshot(_ snapshot: Snapshot) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(snapshot), forKey: lastGeneratedRemindersKey)
    }

    struct Row: Equatable {
        let reminderID: String?
        let title: String
        var metadata: [String] = []

        init(title: String, metadata: [String] = []) {
            reminderID = nil
            self.title = title
            self.metadata = metadata
        }

        init(_ reminder: EKReminder, showing fields: Set<ReminderWallpaperSettings.Metadata>) {
            reminderID = reminder.calendarItemIdentifier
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
        let heading: String
        let reminders: [EKReminder]

        func rows(using settings: ReminderWallpaperSettings, order: ReminderWallpaperSettings.Order, now: Date = .now) -> [Row] {
            orderedReminders(using: order, now: now)
                .prefix(ReminderWallpaperSettings.rowRange.upperBound)
                .map { Row($0, showing: settings.metadata) }
        }

        func orderedReminders(using order: ReminderWallpaperSettings.Order, now: Date = .now) -> [EKReminder] {
            order.sorted(reminders, now: now)
        }
    }

    enum Content {
        case reminders(String, [Row], total: Int)
        case text(String)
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

    static func generate(listName: String?, store: ReminderStore) async throws -> Data {
        let saved = ReminderWallpaperSettings.load()
        // Shortcuts created before the editor can use their list name until wallpaper settings are saved.
        return try await generateReminders(listName: saved == nil ? listName : nil,
                                           settings: saved ?? .init(), store: store)
    }

    private static func generateReminders(listName: String?, settings: ReminderWallpaperSettings,
                                          store: ReminderStore) async throws -> Data {
        try await store.requireAccess()
        let list = try await load(listID: settings.listID, listName: listName, from: store)
        let ordered = list.orderedReminders(using: settings.sortOrder(fallback: store.reminderOrder))
        let rows = ordered.prefix(ReminderWallpaperSettings.rowRange.upperBound).map { Row($0, showing: settings.metadata) }
        let photo = settings.background == .photo ? ReminderWallpaperPhoto.load() : nil
        let (data, visibleCount) = try renderPNG(.reminders(list.heading, rows, total: list.reminders.count),
                                                 pixels: portraitPixels(for: deviceScreen), settings: settings, photo: photo)
        let generationID = UUID().uuidString
        let reminders = ordered.prefix(snippetReminderLimit).map { reminder in
            GeneratedReminder(id: reminder.calendarItemIdentifier, title: reminder.title ?? "", generationID: generationID)
        }
        try saveSnapshot(Snapshot(reminders: reminders, visibleCount: visibleCount))
        return data
    }

    static func generateConfigured(store: ReminderStore) async throws -> Data {
        let settings = ReminderWallpaperSettings.load() ?? .init()
        switch settings.mode {
        case .reminders:
            return try await generateReminders(listName: nil, settings: settings, store: store)
        case .note:
            return try make(.text(settings.noteText ?? ""), settings: settings)
        case .scribble:
            guard let scribble = WallpaperScribble.load() else { throw ReminderProblem.invalidNoteImage }
            return try make(.scribble(scribble), settings: settings)
        case .calendar:
            return try generateCalendar(settings: settings)
        }
    }

    static func generateCalendar(settings: ReminderWallpaperSettings = .load() ?? .init()) throws -> Data {
        let calendar = try CalendarWallpaperStore.shared.load(settings: settings.calendar ?? .init())
        return try make(.calendar(calendar), settings: settings)
    }

    static func contentFrame(in frame: CGRect) -> CGRect {
        let margin = frame.width * 31 / 400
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

    static func load(listID: String?, listName: String? = nil, from store: ReminderStore) async throws -> List {
        let hasNamedList = listName.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let calendar = try hasNamedList ? store.list(named: listName) : store.list(id: listID)
        let heading = listID != nil || hasNamedList ? calendar.title : String(localized: "Reminders")
        return List(heading: heading, reminders: try await store.incompleteReminders(in: calendar))
    }

    static func make(_ content: Content, settings: ReminderWallpaperSettings = .load() ?? .init()) throws -> Data {
        let photo = settings.background == .photo ? ReminderWallpaperPhoto.load() : nil
        return try png(content, pixels: portraitPixels(for: deviceScreen), settings: settings, photo: photo)
    }

    static func png(_ content: Content, pixels: CGSize, settings: ReminderWallpaperSettings,
                    photo: UIImage? = nil) throws -> Data {
        try renderPNG(content, pixels: pixels, settings: settings, photo: photo).data
    }

    private static func renderPNG(_ content: Content, pixels: CGSize, settings: ReminderWallpaperSettings,
                                  photo: UIImage?) throws -> (data: Data, visibleCount: Int) {
        guard settings.background != .photo || photo != nil else { throw ReminderProblem.photoFailed }
        guard let rendered = try drawWallpaper(content, pixels: pixels, settings: settings, photo: photo,
                                               lockScreen: false), let data = rendered.image.pngData() else {
            throw ReminderProblem.wallpaperFailed
        }
        return (data, rendered.visibleCount)
    }

    static func render(_ content: Content?, pixels: CGSize, settings: ReminderWallpaperSettings,
                       photo: UIImage? = nil, lockScreen: Bool = false) -> UIImage? {
        try? drawWallpaper(content, pixels: pixels, settings: settings, photo: photo, lockScreen: lockScreen)?.image
    }

    private static func drawWallpaper(_ content: Content?, pixels: CGSize, settings: ReminderWallpaperSettings,
                                      photo: UIImage?, lockScreen: Bool) throws -> (image: UIImage, visibleCount: Int)? {
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let scale = pixels.width / 400
        let frame = CGRect(x: 0, y: 0, width: 400, height: pixels.height / scale)
        let body = contentFrame(in: frame)
        let noteFrame = settings.noteFrame ?? .init()
        let textBounds = noteFrame.border || noteFrame.fill || noteFrame.rounded ? body.insetBy(dx: 12, dy: 12) : body
        let text: NSAttributedString?
        if case .text(let note) = content { text = try fittedText(note, in: textBounds, settings: settings) }
        else { text = nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        var visibleCount = 0
        let image = UIGraphicsImageRenderer(size: pixels, format: format).image { renderer in
            let context = renderer.cgContext
            context.scaleBy(x: scale, y: scale)
            drawBackground(in: frame, context: context, settings: settings, photo: photo)
            switch content {
            case .reminders(let heading, let rows, let total):
                visibleCount = drawList(heading, rows: rows, total: total, in: body, context: context, settings: settings)
            case .text:
                drawContentFrame(body, style: noteFrame, settings: settings, context: context) {
                    text?.draw(with: textBounds, options: textDrawingOptions, context: nil)
                }
            case .image(let image):
                let style = settings.scribbleFrame ?? .init()
                drawContentFrame(body, style: style, settings: settings, context: context) {
                    image.draw(in: aspectFit(image.size, in: body, centeredVertically: false))
                }
            case .scribble(let scribble):
                let style = settings.scribbleFrame ?? .init()
                let rect = aspectFit(scribble.image.size, in: body)
                drawContentFrame(rect, style: style, settings: settings, context: context) {
                    scribble.draw(in: rect, ink: settings.scribbleInk, context: context)
                }
            case .calendar(let calendar):
                CalendarWallpaperDrawing.draw(calendar, in: body, settings: settings, context: context)
            case nil:
                break
            }
            if lockScreen { drawLockScreen(in: frame, context: context) }
        }
        return (image, visibleCount)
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
                                 context: CGContext, settings: ReminderWallpaperSettings) -> Int {
        let margin = body.minX
        let width = body.width
        let ink = settings.textInk
        let accent = settings.accentInk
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
            return 0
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
            if bullet != .none {
                let marker = CGRect(x: margin, y: y + 7 + (titleHeight - markerHeight) / 2,
                                    width: 11, height: markerHeight)
                draw(bullet.symbol, at: marker, font: markerFont, color: accent, alignment: .center)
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
                 font: titleFont, color: ink)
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
        return visibleCount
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
                                         settings: ReminderWallpaperSettings, context: CGContext, draw: () -> Void) {
        let path = UIBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: style.rounded ? 22 : 0)
        context.saveGState()
        if style.rounded { path.addClip() }
        if style.fill {
            settings.textColor.uiColor.withAlphaComponent(0.15).setFill()
            path.fill()
        }
        draw()
        context.restoreGState()
        if style.border {
            settings.accentInk.setStroke()
            path.lineWidth = 1
            path.stroke()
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
