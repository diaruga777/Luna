import UIKit

@MainActor
enum CalendarWallpaperDrawing {
    static func draw(_ calendar: CalendarWallpaper, in body: CGRect, settings: ReminderWallpaperSettings,
                     context: CGContext) {
        context.saveGState()
        context.clip(to: body)
        defer { context.restoreGState() }

        let opacity = settings.calendar?.eventOpacity ?? 1
        var agendaTop = body.minY
        if let timeline = calendar.timeline, !timeline.marks.isEmpty {
            agendaTop += drawTimeline(timeline, layout: calendar.layout, in: body, settings: settings,
                                      opacity: opacity, context: context) + 15
        }
        let agenda = CGRect(x: body.minX, y: agendaTop, width: body.width, height: max(0, body.maxY - agendaTop))
        drawAgenda(calendar.agenda, in: agenda, settings: settings, opacity: opacity)
    }

    private static func drawTimeline(_ timeline: CalendarWallpaper.Timeline, layout: CalendarWallpaperSettings.Layout,
                                     in body: CGRect, settings: ReminderWallpaperSettings, opacity: CGFloat,
                                     context: CGContext) -> CGFloat {
        let axisFont = settings.typeface.font(min(15, max(10, settings.fontSize * 0.68)), weight: .medium)
        let titleFont = settings.typeface.font(min(17, max(12, settings.fontSize * 0.77)), weight: .semibold)
        let axisHeight = ceil(axisFont.lineHeight) + 8
        let barHeight: CGFloat = max(23, ceil(titleFont.lineHeight) + 5)
        let laneStride = barHeight + 4
        let laneCount = (timeline.marks.map(\.lane).max() ?? 0) + 1
        let grid = CGRect(x: body.minX, y: body.minY + axisHeight, width: body.width,
                          height: CGFloat(laneCount) * laneStride + 4)
        let axisInk = settings.textInk.multipliedAlpha(0.72)
        rounded(grid, radius: 6, color: settings.textInk.multipliedAlpha(0.07))

        if layout == .week, !timeline.labels.isEmpty {
            let width = grid.width / CGFloat(timeline.labels.count)
            if let today = timeline.todayColumn {
                let highlight = CGRect(x: grid.minX + CGFloat(today) * width, y: body.minY,
                                       width: width, height: grid.maxY - body.minY)
                rounded(highlight, radius: 5, color: settings.textInk.multipliedAlpha(0.10))
            }
            for (column, label) in timeline.labels.enumerated() {
                let x = grid.minX + CGFloat(column) * width
                if column > 0 { drawGridLine(at: x, in: grid, ink: axisInk, context: context) }
                let box = CGRect(x: x, y: body.minY, width: width, height: axisHeight)
                drawText(label, in: box, font: axisFont,
                         color: column == timeline.todayColumn ? settings.textInk : axisInk, alignment: .center)
            }
        } else {
            for (index, label) in timeline.labels.enumerated() {
                let width = body.width / CGFloat(timeline.labels.count)
                let box = CGRect(x: body.minX + CGFloat(index) * width, y: body.minY, width: width, height: axisHeight)
                let alignment: NSTextAlignment = index == 0 ? .left : (index == timeline.labels.count - 1 ? .right : .center)
                drawText(label, in: box, font: axisFont, color: axisInk, alignment: alignment)
            }
            for fraction: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
                let x = min(grid.maxX - 1, grid.minX + grid.width * fraction)
                drawGridLine(at: x, in: grid, ink: axisInk, context: context)
            }
        }

        for mark in timeline.marks {
            let start = grid.minX + grid.width * mark.start
            let end = grid.minX + grid.width * mark.end
            let tile = CGRect(x: start + 1.5, y: grid.minY + 4 + CGFloat(mark.lane) * laneStride,
                              width: max(1, end - start - 3), height: barHeight)
            let color = mark.entry.color?.uiColor ?? settings.accentInk
            let railOpacity: CGFloat
            let fillOpacity: CGFloat
            switch mark.phase {
            case .upcoming: (railOpacity, fillOpacity) = (0.96, 0.34)
            case .ongoing: (railOpacity, fillOpacity) = (1.0, 0.56)
            case .ended: (railOpacity, fillOpacity) = (0.67, 0.22)
            }
            drawTile(tile, color: color, fill: fillOpacity * opacity, rail: railOpacity * opacity)
            if layout == .week || tile.width >= 63 {
                let label = CGRect(x: tile.minX + 9, y: tile.minY, width: tile.width - 12, height: tile.height)
                drawText(mark.entry.title, in: label, font: titleFont, color: settings.textInk)
            }
        }
        return grid.maxY - body.minY
    }

    private static func drawAgenda(_ entries: [CalendarWallpaper.Entry], in rect: CGRect,
                                   settings: ReminderWallpaperSettings, opacity: CGFloat) {
        let title = settings.typeface.font(min(36, max(16, settings.fontSize + 5)), weight: .semibold)
        let time = settings.typeface.font(min(19, max(12, settings.fontSize * 0.75)), weight: .medium)
        let titleHeight = ceil(title.lineHeight)
        let timeHeight = ceil(time.lineHeight)
        let height = titleHeight + timeHeight + 11
        let spacing: CGFloat = 7

        for (index, entry) in entries.enumerated() {
            let y = rect.minY + CGFloat(index) * (height + spacing)
            guard y + height <= rect.maxY else { break }
            let row = CGRect(x: rect.minX, y: y, width: rect.width, height: height)
            let color = entry.color?.uiColor ?? settings.accentInk
            drawTile(row, color: color, fill: 0.13 * opacity, rail: opacity)

            let x = row.minX + 15
            let titleBox = CGRect(x: x, y: row.minY + 4, width: row.width - 25, height: titleHeight)
            drawText(entry.title, in: titleBox, font: title, color: settings.textInk)
            let timeBox = CGRect(x: x, y: titleBox.maxY, width: row.width - 25, height: timeHeight)
            drawText(entry.time, in: timeBox, font: time, color: settings.textInk.multipliedAlpha(0.70))
        }
    }

    private static func drawGridLine(at x: CGFloat, in rect: CGRect, ink: UIColor, context: CGContext) {
        context.setFillColor(ink.multipliedAlpha(0.36).cgColor)
        context.fill(CGRect(x: x, y: rect.minY, width: 1, height: rect.height))
    }

    private static func drawTile(_ rect: CGRect, color: UIColor, fill: CGFloat, rail: CGFloat) {
        rounded(rect, radius: 5, color: color.multipliedAlpha(fill))
        color.multipliedAlpha(rail).setFill()
        let stripe = CGRect(x: rect.minX + 1, y: rect.minY + 3, width: min(3.5, rect.width - 1),
                            height: rect.height - 6)
        UIBezierPath(rect: stripe).fill()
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

    private static func rounded(_ rect: CGRect, radius: CGFloat, color: UIColor) {
        color.setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
    }
}

private extension UIColor {
    func multipliedAlpha(_ multiplier: CGFloat) -> UIColor {
        withAlphaComponent(cgColor.alpha * multiplier)
    }
}
