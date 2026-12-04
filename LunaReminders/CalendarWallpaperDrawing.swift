import UIKit

@MainActor
enum CalendarWallpaperDrawing {
    static func draw(_ calendar: CalendarWallpaper, in body: CGRect, settings: ReminderWallpaperSettings,
                     context: CGContext) {
        context.saveGState()
        context.clip(to: body)
        defer { context.restoreGState() }

        let textSize = min(29, max(13, settings.fontSize))
        let detailFont = settings.typeface.font(12, weight: .semibold)
        let headingFont = settings.typeface.font(textSize + 12, weight: .semibold, heading: true)
        let detailHeight = ceil(detailFont.lineHeight)
        let headingHeight = ceil(headingFont.lineHeight)
        let detail = CGRect(x: body.minX, y: body.minY, width: body.width, height: detailHeight)
        let heading = CGRect(x: body.minX, y: detail.maxY + 1, width: body.width, height: headingHeight)
        let caption = calendar.isSample ? String(localized: "\(calendar.detail) · Sample Events") : calendar.detail
        drawText(caption, in: detail, font: detailFont, color: settings.textInk.withMultipliedAlpha(0.72))
        drawText(calendar.heading, in: heading, font: headingFont, color: settings.textInk)
        let contentY = heading.maxY + 9
        let content = CGRect(x: body.minX, y: contentY, width: body.width, height: max(0, body.maxY - contentY))

        switch calendar.layout {
        case .day:
            guard let day = calendar.days.first else { return }
            drawDay(day, timeline: calendar.timeline, in: content, settings: settings, textSize: textSize, context: context)
        case .week:
            drawWeek(calendar.days, in: content, settings: settings, textSize: textSize, context: context)
        }
    }

    private static func drawDay(_ day: CalendarWallpaper.Day, timeline: CalendarWallpaper.Timeline?, in rect: CGRect,
                                settings: ReminderWallpaperSettings, textSize: CGFloat, context: CGContext) {
        let title = settings.typeface.font(textSize, weight: .medium)
        let time = settings.typeface.font(min(13, textSize * 0.76), weight: .medium)
        let secondary = settings.textInk.withMultipliedAlpha(0.72)
        let rowHeight = ceil(title.lineHeight) + 9
        var y = rect.minY
        if let timeline {
            y += drawTimeline(timeline, at: y, in: rect, font: time, settings: settings, context: context) + 10
        }

        if day.entries.isEmpty {
            drawText(String(localized: "No events today"), in: CGRect(x: rect.minX, y: y, width: rect.width,
                                                                     height: rowHeight),
                     font: title, color: secondary)
            return
        }

        let available = max(0, rect.maxY - y)
        let fullRows = Int(available / rowHeight)
        let needsOverflow = day.eventCount > min(fullRows, day.entries.count)
        let visible = min(day.entries.count, needsOverflow ? Int(max(0, available - time.lineHeight) / rowHeight) : fullRows)
        for entry in day.entries.prefix(visible) {
            let row = CGRect(x: rect.minX, y: y, width: rect.width, height: rowHeight)
            line(at: y, in: rect, ink: settings.textInk.withMultipliedAlpha(0.16), context: context)
            let color = entry.color?.uiColor ?? settings.accentInk
            rounded(CGRect(x: row.minX, y: row.midY - 6, width: 4, height: 12), radius: 2, color: color)
            drawText(entry.title, in: CGRect(x: row.minX + 13, y: row.minY, width: row.width - 113, height: row.height),
                     font: title, color: settings.textInk)
            drawText(entry.time, in: CGRect(x: row.maxX - 94, y: row.minY, width: 94, height: row.height),
                     font: time, color: secondary, alignment: .right)
            y += rowHeight
        }
        if needsOverflow {
            let count = day.eventCount - visible
            drawText(String(localized: "+\(count) more"), in: CGRect(x: rect.minX + 13, y: y,
                                                                      width: rect.width - 13, height: time.lineHeight),
                     font: time, color: secondary)
        }
    }

    private static func drawTimeline(_ timeline: CalendarWallpaper.Timeline, at y: CGFloat, in rect: CGRect,
                                     font: UIFont, settings: ReminderWallpaperSettings, context: CGContext) -> CGFloat {
        let labelHeight = ceil(font.lineHeight)
        let labelsWidth = rect.width / 3
        let axes: [NSTextAlignment] = [.left, .center, .right]
        for (index, label) in timeline.labels.enumerated() {
            let box = CGRect(x: rect.minX + CGFloat(index) * labelsWidth, y: y, width: labelsWidth, height: labelHeight)
            drawText(label, in: box, font: font, color: settings.textInk.withMultipliedAlpha(0.68), alignment: axes[index])
        }
        let trackY = y + labelHeight + 6
        let laneCount = (timeline.marks.map(\.lane).max() ?? 0) + 1
        for lane in 0..<laneCount {
            let y = trackY + CGFloat(lane) * 11
            rounded(CGRect(x: rect.minX, y: y, width: rect.width, height: 7), radius: 3.5,
                    color: settings.textInk.withMultipliedAlpha(0.10))
        }
        for mark in timeline.marks {
            let box = CGRect(x: rect.minX + rect.width * mark.start, y: trackY + CGFloat(mark.lane) * 11,
                             width: rect.width * (mark.end - mark.start), height: 7)
            rounded(box, radius: 3.5, color: mark.color?.uiColor ?? settings.accentInk)
        }
        return labelHeight + 6 + CGFloat(laneCount) * 11 - 4
    }

    private static func drawWeek(_ days: [CalendarWallpaper.Day], in rect: CGRect, settings: ReminderWallpaperSettings,
                                 textSize: CGFloat, context: CGContext) {
        guard !days.isEmpty else { return }
        let rowHeight = min(40, floor(rect.height / CGFloat(days.count)))
        let date = settings.typeface.font(min(14, max(9, rowHeight - 5)), weight: .semibold)
        let time = settings.typeface.font(min(12, max(8, rowHeight - 6)), weight: .medium)
        let secondary = settings.textInk.withMultipliedAlpha(0.72)
        for (index, day) in days.enumerated() {
            let row = CGRect(x: rect.minX, y: rect.minY + rowHeight * CGFloat(index), width: rect.width, height: rowHeight)
            if day.isToday {
                rounded(row.insetBy(dx: 0, dy: 1), radius: 7, color: settings.accentInk.withMultipliedAlpha(0.13))
            } else {
                line(at: row.minY, in: rect, ink: settings.textInk.withMultipliedAlpha(0.14), context: context)
            }
            let dateBox = CGRect(x: row.minX + 7, y: row.minY, width: 64, height: row.height)
            drawText("\(day.weekday) \(day.number)", in: dateBox, font: date,
                     color: day.isToday ? settings.accentInk : secondary)
            let entryX = row.minX + 88
            if day.entries.isEmpty {
                drawText("–", in: CGRect(x: entryX, y: row.minY, width: 24, height: row.height),
                         font: time, color: secondary)
                continue
            }
            let canFitTwo = rowHeight >= 33 && textSize <= 22
            let entries = day.entries.prefix(canFitTwo ? 2 : 1)
            let more = day.eventCount - entries.count
            let countWidth: CGFloat = more > 0 ? 27 : 0
            let timeWidth: CGFloat = 80
            let rightEdge = row.maxX - 7
            let timeX = rightEdge - countWidth - timeWidth
            let entryHeight = row.height / CGFloat(entries.count)
            let title = settings.typeface.font(min(textSize, max(9, entryHeight - 4)), weight: .medium)
            let entryTime = settings.typeface.font(min(time.pointSize, max(8, entryHeight - 4)), weight: .medium)
            for (index, entry) in entries.enumerated() {
                let y = row.minY + entryHeight * CGFloat(index)
                let color = entry.color?.uiColor ?? settings.accentInk
                rounded(CGRect(x: entryX - 11, y: y + entryHeight / 2 - 2.5, width: 5, height: 5), radius: 2.5, color: color)
                drawText(entry.title, in: CGRect(x: entryX, y: y, width: timeX - entryX - 5, height: entryHeight),
                         font: title, color: settings.textInk)
                drawText(entry.time, in: CGRect(x: timeX, y: y, width: timeWidth, height: entryHeight),
                         font: entryTime, color: secondary, alignment: .right)
            }
            if more > 0 {
                drawText("+\(more)", in: CGRect(x: rightEdge - countWidth, y: row.minY, width: countWidth, height: row.height),
                         font: time, color: settings.textInk, alignment: .right)
            }
        }
    }

    private static func drawText(_ text: String, in rect: CGRect, font: UIFont, color: UIColor,
                                 alignment: NSTextAlignment = .natural) {
        guard rect.width > 0, rect.height > 0 else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = alignment
        let height = ceil(font.lineHeight)
        let textBounds = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        (text as NSString).draw(with: textBounds, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph], context: nil)
    }

    private static func line(at y: CGFloat, in rect: CGRect, ink: UIColor, context: CGContext) {
        context.setFillColor(ink.cgColor)
        context.fill(CGRect(x: rect.minX, y: y, width: rect.width, height: 0.5))
    }

    private static func rounded(_ rect: CGRect, radius: CGFloat, color: UIColor) {
        color.setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
    }
}

private extension UIColor {
    func withMultipliedAlpha(_ multiplier: CGFloat) -> UIColor {
        withAlphaComponent(cgColor.alpha * multiplier)
    }
}
