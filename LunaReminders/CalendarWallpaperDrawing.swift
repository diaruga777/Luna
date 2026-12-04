import UIKit

@MainActor
enum CalendarWallpaperDrawing {
    struct Label {
        let text: String
        let bounds: CGRect
        let font: UIFont
        let alignment: NSTextAlignment

        func draw(color: UIColor) {
            guard bounds.width > 0, bounds.height > 0 else { return }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.alignment = alignment
            (text as NSString).draw(with: bounds, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                    attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph],
                                    context: nil)
        }
    }

    struct Bar {
        let mark: CalendarWallpaper.Timeline.Mark
        let bounds: CGRect
        let label: Label?
    }

    struct Chart {
        let axisFont: UIFont
        let axisHeight: CGFloat
        let bounds: CGRect
        let bars: [Bar]
    }

    struct AgendaRow {
        let entry: CalendarWallpaper.Entry
        let bounds: CGRect
        let title: Label
        let time: Label
    }

    struct Layout {
        let chart: Chart?
        let agenda: [AgendaRow]
    }

    static func layout(_ calendar: CalendarWallpaper, in body: CGRect, settings: ReminderWallpaperSettings) -> Layout {
        let compact = body.height < 245
        let gap: CGFloat = compact ? 8 : 15
        var result = Layout(chart: nil, agenda: [])
        // Keep wrapped labels and drop the third event first when the chart needs the space.
        // Compact versions are for shorter wallpapers or the largest appearance sizes.
        for (barLines, agendaLines, fontScale) in [
            (2, 2, 1.0), (1, 2, 1.0), (2, 1, 1.0), (1, 1, 1.0), (1, 1, 0.82)
        ] {
            let chart = calendar.timeline.flatMap { timeline in
                timeline.marks.isEmpty ? nil : chartLayout(timeline, in: body, settings: settings,
                                                           lines: barLines, scale: fontScale)
            }
            let top = chart.map { $0.bounds.maxY + gap } ?? body.minY
            let bounds = CGRect(x: body.minX, y: top, width: body.width, height: max(0, body.maxY - top))
            let agenda = agendaLayout(calendar.agenda, in: bounds, settings: settings, lines: agendaLines, scale: fontScale)
            result = Layout(chart: chart, agenda: agenda)
            if agenda.count >= min(2, calendar.agenda.count) { break }
        }
        return result
    }

    static func draw(_ calendar: CalendarWallpaper, in body: CGRect, settings: ReminderWallpaperSettings,
                     context: CGContext) {
        context.saveGState()
        context.clip(to: body)
        defer { context.restoreGState() }

        let plan = layout(calendar, in: body, settings: settings)
        let opacity = settings.calendar?.eventOpacity ?? 1
        if let chart = plan.chart, let timeline = calendar.timeline {
            drawAxis(timeline, week: calendar.layout == .week, chart: chart, settings: settings, context: context)
            for bar in chart.bars {
                let ink = bar.mark.entry.color?.uiColor ?? settings.accentInk
                let fill: CGFloat
                let rail: CGFloat
                switch bar.mark.phase {
                case .upcoming: (fill, rail) = (0.49, 0.96)
                case .ongoing: (fill, rail) = (0.63, 1)
                case .ended: (fill, rail) = (0.32, 0.67)
                }
                ink.multipliedAlpha(fill * opacity).setFill()
                UIBezierPath(roundedRect: bar.bounds, cornerRadius: 5).fill()
                drawRail(in: bar.bounds, color: ink.multipliedAlpha(rail * opacity))
            }
            for bar in chart.bars { bar.label?.draw(color: settings.textInk) }
        }
        for row in plan.agenda {
            let color = row.entry.color?.uiColor ?? settings.accentInk
            drawRail(in: row.bounds, color: color.multipliedAlpha(opacity))
            row.title.draw(color: settings.textInk)
            row.time.draw(color: settings.textInk.multipliedAlpha(0.70))
        }
    }

    private static func chartLayout(_ timeline: CalendarWallpaper.Timeline, in body: CGRect,
                                    settings: ReminderWallpaperSettings, lines: Int, scale: CGFloat) -> Chart {
        let axisFont = settings.typeface.font(min(15, max(10, settings.fontSize * 0.68)) * scale, weight: .medium)
        let titleSize = min(17, max(12, settings.fontSize * 0.74)) * scale
        let axisHeight = ceil(axisFont.lineHeight) + 7
        let extend = settings.calendar?.prefersExtendedBarLabels ?? true
        let grouped = Dictionary(grouping: timeline.marks, by: \.lane)
        let spacing: CGFloat = 4
        var y = body.minY + axisHeight
        var bars: [Bar] = []
        for lane in grouped.keys.sorted() {
            let marks = grouped[lane, default: []].sorted { $0.start < $1.start }
            let footprints = marks.map { mark in
                CGRect(x: body.minX + body.width * mark.start + 1, y: 0,
                       width: max(1, body.width * (mark.end - mark.start) - 2), height: 0)
            }

            var occupiedUntil = body.minX
            var titles: [Label?] = []
            for (index, mark) in marks.enumerated() {
                let box = footprints[index]
                let priorEdge = index == 0 ? body.minX : footprints[index - 1].maxX + 3
                let nextEdge = index == marks.count - 1 ? body.maxX : footprints[index + 1].minX - 3
                let label = barLabel(mark.entry.title, in: box, typeface: settings.typeface, size: titleSize, lines: lines,
                                     leadingLimit: extend ? max(priorEdge, occupiedUntil, box.minX - 60) : box.minX,
                                     trailingLimit: extend ? max(box.maxX - 2, min(nextEdge, box.maxX + 60)) : box.maxX - 2)
                titles.append(label)
                occupiedUntil = max(box.maxX + 3, (label?.bounds.maxX ?? box.maxX) + 3)
            }

            let labelHeight = titles.compactMap { $0?.bounds.height }.max() ?? 0
            let height = max(22 * scale, labelHeight + 5)
            for (index, mark) in marks.enumerated() {
                let footprint = footprints[index]
                let tile = CGRect(x: footprint.minX, y: y, width: footprint.width, height: height)
                let title = titles[index].map { label in
                    Label(text: label.text, bounds: label.bounds.offsetBy(dx: 0, dy: tile.midY - label.bounds.height / 2),
                          font: label.font, alignment: label.alignment)
                }
                bars.append(Bar(mark: mark, bounds: tile, label: title))
            }
            y += height + spacing
        }
        let bounds = CGRect(x: body.minX, y: body.minY, width: body.width, height: y - body.minY - spacing)
        return Chart(axisFont: axisFont, axisHeight: axisHeight, bounds: bounds, bars: bars)
    }

    private static func barLabel(_ text: String, in bar: CGRect, typeface: ReminderWallpaperSettings.Typeface,
                                 size: CGFloat, lines: Int, leadingLimit: CGFloat, trailingLimit: CGFloat) -> Label? {
        let leading = bar.minX + 6
        let trailing = bar.maxX - 2
        let rightRoom = trailingLimit - leading
        let leftRoom = trailing - leadingLimit
        let titleFont = typeface.font(size, weight: .semibold)
        let titleWidth = textWidth(text, font: titleFont)
        let usesLeadingSpace = rightRoom < titleWidth && leadingLimit < bar.minX && leftRoom > rightRoom + 7
        let width = usesLeadingSpace ? leftRoom : rightRoom
        guard width >= 8 else { return nil }

        // Keep the first word legible in narrow columns before assigning the number of lines.
        let firstWord = String(text.prefix { !$0.isWhitespace })
        let firstWidth = textWidth(firstWord, font: titleFont)
        let wordRoom = max(1, width - 2)
        let scaledSize = floor(2 * size * wordRoom / firstWidth) / 2
        let preferredSize = firstWidth > wordRoom ? max(min(9.5, size), scaledSize) : size
        let font = typeface.font(preferredSize, weight: .semibold)
        let actualWidth = min(width, textWidth(text, font: font))
        let height = labelHeight(text, width: width, font: font, maxLines: lines)
        let x = usesLeadingSpace ? trailing - actualWidth : leading
        return Label(text: text, bounds: CGRect(x: x, y: 0, width: actualWidth, height: height), font: font,
                     alignment: usesLeadingSpace ? .right : .left)
    }

    private static func agendaLayout(_ entries: [CalendarWallpaper.Entry], in bounds: CGRect,
                                     settings: ReminderWallpaperSettings, lines: Int, scale: CGFloat) -> [AgendaRow] {
        let titleFont = settings.typeface.font(min(36, max(16, settings.fontSize + 5)) * scale, weight: .semibold)
        let timeFont = settings.typeface.font(min(19, max(12, settings.fontSize * 0.75)) * scale, weight: .medium)
        let timeHeight = ceil(timeFont.lineHeight)
        let width = max(1, bounds.width - 15)
        let x = bounds.minX + 12
        var y = bounds.minY
        var rows: [AgendaRow] = []
        for entry in entries {
            let titleHeight = labelHeight(entry.title, width: width, font: titleFont, maxLines: lines)
            let height = titleHeight + timeHeight + 4
            guard y + height <= bounds.maxY else { break }
            let row = CGRect(x: bounds.minX, y: y, width: bounds.width, height: height)
            let title = Label(text: entry.title, bounds: CGRect(x: x, y: y + 2, width: width, height: titleHeight),
                              font: titleFont, alignment: .natural)
            let time = Label(text: entry.time, bounds: CGRect(x: x, y: title.bounds.maxY, width: width, height: timeHeight),
                             font: timeFont, alignment: .natural)
            rows.append(AgendaRow(entry: entry, bounds: row, title: title, time: time))
            y += height + 6
        }
        return rows
    }

    private static func labelHeight(_ text: String, width: CGFloat, font: UIFont, maxLines: Int) -> CGFloat {
        let lineHeight = ceil(font.lineHeight)
        return textWidth(text, font: font) > width ? CGFloat(maxLines) * lineHeight : lineHeight
    }

    private static func textWidth(_ text: String, font: UIFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1
    }

    private static func drawAxis(_ timeline: CalendarWallpaper.Timeline, week: Bool, chart: Chart,
                                 settings: ReminderWallpaperSettings, context: CGContext) {
        guard !timeline.labels.isEmpty else { return }
        let bounds = chart.bounds
        let axisInk = settings.textInk.multipliedAlpha(0.72)
        let width = bounds.width / CGFloat(timeline.labels.count)
        let labelHeight = ceil(chart.axisFont.lineHeight)
        let y = bounds.minY + (chart.axisHeight - labelHeight) / 2

        for (index, text) in timeline.labels.enumerated() {
            let label = CGRect(x: bounds.minX + CGFloat(index) * width, y: y, width: width, height: labelHeight)
            let alignment: NSTextAlignment
            if week { alignment = .center }
            else { alignment = index == 0 ? .left : (index == timeline.labels.count - 1 ? .right : .center) }
            let isToday = index == timeline.todayColumn
            let font = isToday ? settings.typeface.font(chart.axisFont.pointSize, weight: .semibold) : chart.axisFont
            Label(text: text, bounds: label, font: font, alignment: alignment)
                .draw(color: isToday ? settings.textInk : axisInk)
        }

        let fractions: [CGFloat] = week
            ? (1..<timeline.labels.count).map { CGFloat($0) / CGFloat(timeline.labels.count) }
            : [0, 0.25, 0.5, 0.75, 1]
        context.setFillColor(axisInk.multipliedAlpha(0.30).cgColor)
        for fraction in fractions {
            let x = min(bounds.maxX - 1, bounds.minX + bounds.width * fraction)
            context.fill(CGRect(x: x, y: bounds.minY + chart.axisHeight, width: 1,
                                height: bounds.height - chart.axisHeight))
        }
    }

    private static func drawRail(in rect: CGRect, color: UIColor) {
        color.setFill()
        let stripe = CGRect(x: rect.minX + 1, y: rect.minY + 3, width: max(0, min(3.5, rect.width - 1)), height: rect.height - 6)
        UIBezierPath(rect: stripe).fill()
    }
}

private extension UIColor {
    func multipliedAlpha(_ multiplier: CGFloat) -> UIColor {
        withAlphaComponent(cgColor.alpha * multiplier)
    }
}
