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
            let context = UIGraphicsGetCurrentContext()
            context?.saveGState()
            context?.clip(to: bounds)
            defer { context?.restoreGState() }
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
        let plot: CGRect
        let bounds: CGRect
        let bars: [Bar]
        let dayRows: [CGRect]
    }

    struct AgendaRow {
        let entry: CalendarWallpaper.Entry
        let bounds: CGRect
        let title: Label
        let time: Label
    }

    struct Layout {
        let chart: Chart?
        let heading: Label?
        let agenda: [AgendaRow]
        let tomorrow: [AgendaRow]
    }

    static func layout(_ calendar: CalendarWallpaper, in body: CGRect, settings: ReminderWallpaperSettings) -> Layout {
        let day = calendar.layout == .day
        let gap: CGFloat = body.height < 245 ? 8 : 15
        let agendaScale: CGFloat = day ? 1 : 0.68
        var result = Layout(chart: nil, heading: nil, agenda: [], tomorrow: [])
        // Prefer wrapped titles and keep room for at least two Day entries when available.
        for (barLines, agendaLines, fontScale) in [
            (2, 2, 1.0), (1, 2, 1.0), (2, 1, 1.0), (1, 1, 1.0), (1, 1, 0.82)
        ] {
            let agendaSize = agendaScale * fontScale
            let fonts = agendaFonts(settings, scale: agendaSize)
            let reserve = !day && !calendar.agenda.isEmpty
                ? agendaRowHeight(title: fonts.title, time: fonts.time) + gap : 0
            let chartBounds = CGRect(x: body.minX, y: body.minY, width: body.width,
                                     height: max(0, body.height - reserve))
            let chart = calendar.timeline.flatMap { timeline in
                timeline.marks.isEmpty ? nil : chartLayout(timeline, in: chartBounds, settings: settings,
                                                           lines: barLines, scale: fontScale)
            }
            let top = chart.map { $0.bounds.maxY + gap } ?? body.minY
            let bounds = CGRect(x: body.minX, y: top, width: body.width, height: max(0, body.maxY - top))
            let lines = day ? agendaLines : 1
            let minimumToday = min(day ? 2 : 1, calendar.agenda.count)
            var agenda = agendaLayout(calendar.agenda, in: bounds, fonts: fonts, lines: lines)
            var tomorrow: [AgendaRow] = []
            var heading: Label?
            if !calendar.tomorrow.isEmpty {
                let font = settings.typeface.font(min(17, settings.fontSize) * fontScale, weight: .semibold)
                let headingHeight = ceil(font.lineHeight)
                let spacing: CGFloat = 6
                let reserved = headingHeight + spacing + agendaRowHeight(title: fonts.title, time: fonts.time)
                let remaining = max(0, bounds.height - reserved - (agenda.isEmpty ? 0 : gap))
                let todayBounds = CGRect(origin: bounds.origin, size: CGSize(width: bounds.width, height: remaining))
                let today = agendaLayout(calendar.agenda, in: todayBounds, fonts: fonts, lines: lines)
                let start = today.last.map { $0.bounds.maxY + gap } ?? top
                let tomorrowTop = start + headingHeight + spacing
                let tomorrowBounds = CGRect(x: body.minX, y: tomorrowTop, width: body.width,
                                            height: max(0, body.maxY - tomorrowTop))
                tomorrow = agendaLayout(calendar.tomorrow, in: tomorrowBounds, fonts: fonts, lines: 1)
                if !tomorrow.isEmpty, today.count >= min(minimumToday, agenda.count) {
                    agenda = today
                    heading = Label(text: String(localized: "Tomorrow"),
                                    bounds: CGRect(x: body.minX + 8, y: start, width: body.width - 16, height: headingHeight),
                                    font: font, alignment: .natural)
                } else {
                    tomorrow = []
                }
            }
            let candidate = Layout(chart: chart, heading: heading, agenda: agenda, tomorrow: tomorrow)
            if agenda.count >= minimumToday, calendar.tomorrow.isEmpty || !tomorrow.isEmpty { return candidate }
            if agenda.count > result.agenda.count || (result.agenda.isEmpty && result.tomorrow.isEmpty) {
                result = candidate
            }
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
            drawAxis(timeline, day: calendar.layout == .day, chart: chart, settings: settings, context: context)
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
                let shape = UIBezierPath(roundedRect: bar.bounds, cornerRadius: 5)
                shape.fill()
                context.saveGState()
                shape.addClip()
                drawRail(in: bar.bounds, color: ink.multipliedAlpha(rail * opacity))
                bar.label?.draw(color: settings.textInk)
                context.restoreGState()
            }
        }
        plan.heading?.draw(color: settings.textInk.multipliedAlpha(0.85))
        for row in plan.agenda + plan.tomorrow {
            let color = row.entry.color?.uiColor ?? settings.accentInk
            drawRail(in: row.bounds, color: color.multipliedAlpha(opacity))
            row.title.draw(color: settings.textInk)
            row.time.draw(color: settings.textInk.multipliedAlpha(0.70))
        }
    }

    private static func chartLayout(_ timeline: CalendarWallpaper.Timeline, in body: CGRect,
                                    settings: ReminderWallpaperSettings, lines: Int, scale: CGFloat) -> Chart? {
        let axisFont = settings.typeface.font(min(15, max(10, settings.fontSize * 0.68)) * scale, weight: .medium)
        let titleSize = min(17, max(12, settings.fontSize * 0.74)) * scale
        let axisHeight = ceil(axisFont.lineHeight) + 7
        let spacing: CGFloat = 3
        let lanes = (timeline.marks.map(\.lane).max() ?? 0) + 1
        let plot: CGRect
        var bars: [Bar] = []

        var dayRows: [CGRect] = []
        if timeline.hourLabels != nil {
            let axisWidth = min(body.width * 0.22, (timeline.labels.map { textWidth($0, font: axisFont) }.max() ?? 0) + 10)
            let marksByDay = Dictionary(grouping: timeline.marks) { $0.dayRow ?? 0 }
            let lanesPerDay = timeline.labels.indices.map { (marksByDay[$0]?.map(\.lane).max() ?? 0) + 1 }
            let laneHeight = min(38, (body.height - axisHeight) / CGFloat(lanesPerDay.reduce(0, +)))
            let width = body.width - axisWidth
            guard width > 0, laneHeight > 4 else { return nil }
            var y = body.minY + axisHeight
            for (index, lanes) in lanesPerDay.enumerated() {
                let row = CGRect(x: body.minX + axisWidth, y: y, width: width, height: laneHeight * CGFloat(lanes))
                dayRows.append(row)
                for mark in marksByDay[index, default: []] {
                    let start = row.minX + row.width * mark.start
                    let end = row.minX + row.width * mark.end
                    let tile = CGRect(x: start + 1, y: y + laneHeight * CGFloat(mark.lane) + 1,
                                      width: max(1, end - start - 2), height: laneHeight - 2)
                    bars.append(Bar(mark: mark, bounds: tile, label: barLabel(mark.entry.title, in: tile,
                                    typeface: settings.typeface, size: titleSize, lines: lines)))
                }
                y = row.maxY
            }
            plot = CGRect(x: body.minX + axisWidth, y: body.minY + axisHeight, width: width,
                          height: y - body.minY - axisHeight)
        } else {
            let laneHeight = (body.height - axisHeight - spacing * CGFloat(lanes - 1)) / CGFloat(lanes)
            guard body.width > 0, laneHeight > 4 else { return nil }
            var y = body.minY + axisHeight
            let grouped = Dictionary(grouping: timeline.marks, by: \.lane)
            for lane in grouped.keys.sorted() {
                let marks = grouped[lane, default: []]
                let available = marks.map { mark in
                    CGRect(x: body.minX + body.width * mark.start + 1, y: y,
                           width: max(0, body.width * (mark.end - mark.start) - 2), height: laneHeight)
                }
                let labelHeight = zip(marks, available).compactMap { mark, tile -> CGFloat? in
                    let label = barLabel(mark.entry.title, in: tile, typeface: settings.typeface,
                                         size: titleSize, lines: lines)
                    return label?.bounds.height
                }.max() ?? 0
                let height = min(laneHeight, max(22 * scale, labelHeight + 5))
                for (mark, rect) in zip(marks, available) where rect.width > 0 {
                    let tile = CGRect(x: rect.minX, y: y, width: rect.width, height: height)
                    bars.append(Bar(mark: mark, bounds: tile, label: barLabel(mark.entry.title, in: tile,
                                    typeface: settings.typeface, size: titleSize, lines: lines)))
                }
                y += height + spacing
            }
            plot = CGRect(x: body.minX, y: body.minY + axisHeight, width: body.width,
                          height: y - body.minY - axisHeight - spacing)
        }
        let bounds = CGRect(x: body.minX, y: body.minY, width: body.width, height: plot.maxY - body.minY)
        return Chart(axisFont: axisFont, plot: plot, bounds: bounds, bars: bars, dayRows: dayRows)
    }

    private static func barLabel(_ text: String, in bar: CGRect, typeface: ReminderWallpaperSettings.Typeface,
                                 size: CGFloat, lines: Int) -> Label? {
        let width = bar.width - 8
        guard width >= 8 else { return nil }

        let firstWord = String(text.prefix { !$0.isWhitespace })
        let titleFont = typeface.font(size, weight: .semibold)
        let firstWidth = textWidth(firstWord, font: titleFont)
        let scaledSize = floor(2 * size * width / firstWidth) / 2
        let font = firstWidth > width ? typeface.font(max(min(9.5, size), scaledSize), weight: .semibold) : titleFont
        let lineHeight = ceil(font.lineHeight)
        let maxLines = min(lines, Int((bar.height - 4) / lineHeight))
        guard maxLines > 0 else { return nil }
        let height = labelHeight(text, width: width, font: font, maxLines: maxLines)
        return Label(text: text, bounds: CGRect(x: bar.minX + 6, y: bar.midY - height / 2,
                                                width: width, height: height), font: font, alignment: .natural)
    }

    private static func agendaFonts(_ settings: ReminderWallpaperSettings, scale: CGFloat) -> (title: UIFont, time: UIFont) {
        (settings.typeface.font(min(36, max(16, settings.fontSize + 5)) * scale, weight: .semibold),
         settings.typeface.font(min(19, max(12, settings.fontSize * 0.75)) * scale, weight: .medium))
    }

    private static func agendaRowHeight(title: UIFont, time: UIFont) -> CGFloat {
        ceil(title.lineHeight) + ceil(time.lineHeight) + 4
    }

    private static func agendaLayout(_ entries: [CalendarWallpaper.Entry], in bounds: CGRect,
                                     fonts: (title: UIFont, time: UIFont), lines: Int) -> [AgendaRow] {
        let (titleFont, timeFont) = fonts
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

    private static func drawAxis(_ timeline: CalendarWallpaper.Timeline, day: Bool, chart: Chart,
                                 settings: ReminderWallpaperSettings, context: CGContext) {
        guard !timeline.labels.isEmpty else { return }
        let bounds = chart.bounds
        let plot = chart.plot
        let axisInk = settings.textInk.multipliedAlpha(0.72)
        let width = bounds.width / CGFloat(timeline.labels.count)
        let labelHeight = ceil(chart.axisFont.lineHeight)

        for (index, text) in timeline.labels.enumerated() {
            let label: CGRect
            let alignment: NSTextAlignment
            if !chart.dayRows.isEmpty {
                let row = chart.dayRows[index]
                label = CGRect(x: bounds.minX, y: row.midY - min(row.height, labelHeight) / 2,
                               width: plot.minX - bounds.minX - 4, height: min(row.height, labelHeight))
                alignment = .left
            } else {
                let y = bounds.minY + (plot.minY - bounds.minY - labelHeight) / 2
                label = CGRect(x: bounds.minX + CGFloat(index) * width, y: y, width: width, height: labelHeight)
                alignment = day ? (index == 0 ? .left : (index == timeline.labels.count - 1 ? .right : .center)) : .center
            }
            let isToday = index == timeline.todayColumn
            let font = isToday ? settings.typeface.font(chart.axisFont.pointSize, weight: .semibold) : chart.axisFont
            Label(text: text, bounds: label, font: font, alignment: alignment)
                .draw(color: isToday ? settings.textInk : axisInk)
        }

        context.setFillColor(axisInk.multipliedAlpha(0.30).cgColor)
        if let labels = timeline.hourLabels {
            for row in chart.dayRows {
                context.fill(CGRect(x: plot.minX, y: row.minY, width: plot.width, height: 1))
            }
            for (index, text) in labels.enumerated() {
                let x = plot.minX + plot.width * CGFloat(index) / CGFloat(labels.count - 1)
                let width = textWidth(text, font: chart.axisFont) + 2
                let left = min(plot.maxX - width, max(plot.minX, x - width / 2))
                let y = bounds.minY + (plot.minY - bounds.minY - labelHeight) / 2
                Label(text: text, bounds: CGRect(x: left, y: y, width: width, height: labelHeight),
                      font: chart.axisFont, alignment: .center).draw(color: axisInk)
                context.fill(CGRect(x: min(x, plot.maxX - 1), y: plot.minY, width: 1, height: plot.height))
            }
        } else {
            let fractions: [CGFloat] = day ? [0, 0.25, 0.5, 0.75, 1]
                : (1..<timeline.labels.count).map { CGFloat($0) / CGFloat(timeline.labels.count) }
            for fraction in fractions {
                let x = min(plot.maxX - 1, plot.minX + plot.width * fraction)
                context.fill(CGRect(x: x, y: plot.minY, width: 1, height: plot.height))
            }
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
