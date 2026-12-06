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
        var times: [Label] = []
        var clock: CGRect?
    }

    struct HourTick {
        let x: CGFloat
        let label: String?
    }

    struct Chart {
        let axisFont: UIFont
        let plot: CGRect
        let bounds: CGRect
        let bars: [Bar]
        var dayRows: [CGRect] = []
        var hourTicks: [HourTick] = []
    }

    struct AgendaRow {
        let entry: CalendarWallpaper.Entry
        let bounds: CGRect
        let title: Label
        let time: Label?
    }

    struct Layout {
        let chart: Chart?
        let heading: Label?
        let agenda: [AgendaRow]
        let tomorrow: [AgendaRow]
    }

    static func layout(_ calendar: CalendarWallpaper, in body: CGRect, settings: ReminderWallpaperSettings,
                       displayScale: CGFloat = 1) -> Layout {
        let day = calendar.layout == .day
        let gap: CGFloat = body.height < 245 ? 8 : 15
        if !day, let legend = calendar.legend, !legend.isEmpty, let timeline = calendar.timeline {
            return barsLayout(timeline, legend: legend, in: body, settings: settings, gap: gap, displayScale: displayScale)
        }
        let agendaScale: CGFloat = day ? 1 : 0.68
        var result = Layout(chart: nil, heading: nil, agenda: [], tomorrow: [])
        // Prefer wrapped titles and keep room for at least two Day entries when available.
        for (barLines, agendaLines, fontScale) in [
            (2, 2, 1.0), (1, 2, 1.0), (2, 1, 1.0), (1, 1, 1.0), (1, 1, 0.82)
        ] {
            let agendaSize = agendaScale * fontScale
            let fonts = agendaFonts(settings, scale: agendaSize)
            let upNextFont = settings.typeface.font(min(13, settings.fontSize * 0.7) * fontScale, weight: .semibold)
            let upNextHeight = calendar.legend == nil && !day ? ceil(upNextFont.lineHeight) + 3 : 0
            let reserve = !day && !calendar.agenda.isEmpty
                ? upNextHeight + agendaRowHeight(title: fonts.title, time: fonts.time) + gap : 0
            let chartBounds = CGRect(x: body.minX, y: body.minY, width: body.width,
                                     height: max(0, body.height - reserve))
            let chart = calendar.timeline.flatMap { timeline in
                timeline.marks.isEmpty ? nil : chartLayout(timeline, in: chartBounds, settings: settings,
                                                           lines: barLines, scale: fontScale)
            }
            let top = chart.map { $0.bounds.maxY + gap } ?? body.minY
            let agendaTop = top + (calendar.agenda.isEmpty ? 0 : upNextHeight)
            let bounds = CGRect(x: body.minX, y: agendaTop, width: body.width, height: max(0, body.maxY - agendaTop))
            let lines = day ? agendaLines : 1
            let minimumToday = min(day ? 2 : 1, calendar.agenda.count)
            var agenda = agendaLayout(calendar.agenda, in: bounds, fonts: fonts, lines: lines)
            var tomorrow: [AgendaRow] = []
            var heading: Label?
            if upNextHeight > 0, !agenda.isEmpty {
                heading = Label(text: String(localized: "Up next"),
                                bounds: CGRect(x: body.minX + 8, y: top, width: body.width - 16, height: upNextHeight - 3),
                                font: upNextFont, alignment: .natural)
            }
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
                     displayScale: CGFloat, context: CGContext) {
        context.saveGState()
        context.clip(to: body)
        defer { context.restoreGState() }

        let plan = layout(calendar, in: body, settings: settings, displayScale: displayScale)
        let opacity = settings.calendar?.eventOpacity ?? 1
        if let chart = plan.chart, let timeline = calendar.timeline {
            drawAxis(timeline, day: calendar.layout == .day, chart: chart, settings: settings, context: context)
            let compactBars = !chart.dayRows.isEmpty
            for bar in chart.bars {
                let ink = bar.mark.entry.color?.uiColor ?? settings.accentInk
                ink.multipliedAlpha(barOpacity(bar.mark.phase).fill * opacity).setFill()
                UIBezierPath(roundedRect: bar.bounds, cornerRadius: compactBars ? 2 : 5).fill()
            }
            // Keep every leading edge above any overlapping translucent fill.
            for bar in chart.bars {
                let ink = bar.mark.entry.color?.uiColor ?? settings.accentInk
                let color = ink.multipliedAlpha(barOpacity(bar.mark.phase).rail * opacity)
                if compactBars {
                    color.setFill()
                    UIBezierPath(rect: CGRect(x: bar.bounds.minX, y: bar.bounds.minY,
                                              width: min(2, bar.bounds.width), height: bar.bounds.height)).fill()
                } else {
                    context.saveGState()
                    UIBezierPath(roundedRect: bar.bounds, cornerRadius: 5).addClip()
                    drawRail(in: bar.bounds, color: color)
                    bar.label?.draw(color: settings.textInk)
                    for time in bar.times { time.draw(color: settings.textInk) }
                    if let clock = bar.clock, let range = bar.mark.entry.clockRange {
                        drawClock(range, in: clock, face: settings.textInk, event: ink.multipliedAlpha(opacity),
                                  context: context)
                    }
                    context.restoreGState()
                }
            }
        }
        plan.heading?.draw(color: settings.textInk.multipliedAlpha(0.85))
        for row in plan.agenda + plan.tomorrow {
            let color = row.entry.color?.uiColor ?? settings.accentInk
            drawRail(in: row.bounds, color: color.multipliedAlpha(opacity))
            row.title.draw(color: settings.textInk)
            row.time?.draw(color: settings.textInk.multipliedAlpha(0.70))
        }
    }

    private static func barOpacity(_ phase: CalendarWallpaper.Phase) -> (fill: CGFloat, rail: CGFloat) {
        switch phase {
        case .upcoming: return (0.49, 0.96)
        case .ongoing: return (0.63, 1)
        case .ended: return (0.32, 0.67)
        }
    }

    private static let legendSpacing: CGFloat = 3
    private static let legendColumnGap: CGFloat = 8

    private static func barsLayout(_ timeline: CalendarWallpaper.Timeline, legend: [CalendarWallpaper.Entry],
                                   in body: CGRect, settings: ReminderWallpaperSettings, gap: CGFloat,
                                   displayScale: CGFloat) -> Layout {
        let axisFont = settings.typeface.font(min(13, settings.fontSize * 0.7), weight: .medium)
        let axisHeight = ceil(axisFont.lineHeight) + 5
        let axisWidth = min(body.width * 0.22, (timeline.labels.map { textWidth($0, font: axisFont) }.max() ?? 0) + 8)
        let fonts = agendaFonts(settings, scale: 0.60)
        let columnTextWidth = (body.width - legendColumnGap) / 2 - 15
        let columns = legend.count > 1 && columnTextWidth * displayScale >= fonts.title.pointSize * 11.5 ? 2 : 1
        let rowsNeeded = CGFloat((legend.count + columns - 1) / columns)
        let compactHeight = rowsNeeded * (ceil(fonts.title.lineHeight) + 4 + legendSpacing) - legendSpacing
        let rowHeight = agendaRowHeight(title: fonts.title, time: fonts.time)
        let available = body.height - axisHeight - gap
        let daysCount = CGFloat(timeline.labels.count)
        // Shorten the chart for a busy calendar to leave room for more legend entries.
        let idealDayHeight = max(8, (available - compactHeight) / daysCount)
        let dayHeight = min(17, idealDayHeight, (available - rowHeight) / daysCount)
        let width = body.width - axisWidth
        guard let hours = timeline.hourLabels, hours.count > 1, width > 1, dayHeight >= 5 else {
            let rows = legendLayout(legend, in: body, fonts: fonts, columns: columns)
            return Layout(chart: nil, heading: nil, agenda: rows, tomorrow: [])
        }

        let plotTop = body.minY + axisHeight
        let plot = CGRect(x: body.minX + axisWidth, y: plotTop, width: width,
                          height: dayHeight * CGFloat(timeline.labels.count))
        let days = timeline.labels.indices.map { index in
            CGRect(x: plot.minX, y: plotTop + CGFloat(index) * dayHeight, width: width, height: dayHeight)
        }
        let bars = timeline.marks.compactMap { mark -> Bar? in
            guard let index = mark.dayRow, days.indices.contains(index) else { return nil }
            let row = days[index]
            let start = min(row.maxX - 1, row.minX + row.width * mark.start)
            let end = row.minX + row.width * mark.end
            let tile = CGRect(x: start, y: row.minY + 3, width: max(1, end - start), height: row.height - 5)
            return Bar(mark: mark, bounds: tile, label: nil)
        }
        let interval = CalendarWallpaper.barHourLabelInterval
        let hourCount = (hours.count - 1) * interval
        let ticks = (0...hourCount).map { index in
            HourTick(x: plot.minX + plot.width * CGFloat(index) / CGFloat(hourCount),
                     label: index.isMultiple(of: interval) ? hours[index / interval] : nil)
        }
        let bounds = CGRect(x: body.minX, y: body.minY, width: body.width, height: plot.maxY - body.minY)
        let chart = Chart(axisFont: axisFont, plot: plot, bounds: bounds, bars: bars, dayRows: days, hourTicks: ticks)
        let rowsTop = bounds.maxY + gap
        let rowsBounds = CGRect(x: body.minX, y: rowsTop, width: body.width, height: body.maxY - rowsTop)
        let rows = legendLayout(legend, in: rowsBounds, fonts: fonts, columns: columns)
        return Layout(chart: chart, heading: nil, agenda: rows, tomorrow: [])
    }

    private static func legendLayout(_ entries: [CalendarWallpaper.Entry], in bounds: CGRect,
                                     fonts: (title: UIFont, time: UIFont), columns: Int) -> [AgendaRow] {
        let detailedHeight = agendaRowHeight(title: fonts.title, time: fonts.time)
        let showTime = entries.count <= Int((bounds.height + legendSpacing) / (detailedHeight + legendSpacing)) * columns
        let rowHeight = showTime ? detailedHeight : ceil(fonts.title.lineHeight) + 4
        let capacity = max(0, Int((bounds.height + legendSpacing) / (rowHeight + legendSpacing)))
        let rows = min(capacity, (entries.count + columns - 1) / columns)
        let columnWidth = (bounds.width - CGFloat(columns - 1) * legendColumnGap) / CGFloat(columns)
        return (0..<columns).flatMap { column in
            let columnEntries = entries.dropFirst(column * rows).prefix(rows)
            let columnBounds = CGRect(x: bounds.minX + CGFloat(column) * (columnWidth + legendColumnGap),
                                      y: bounds.minY, width: columnWidth, height: bounds.height)
            return agendaLayout(columnEntries, in: columnBounds, fonts: fonts, lines: 1,
                                spacing: legendSpacing, showTime: showTime)
        }
    }

    private static func chartLayout(_ timeline: CalendarWallpaper.Timeline, in body: CGRect,
                                    settings: ReminderWallpaperSettings, lines: Int, scale: CGFloat) -> Chart? {
        let axisFont = settings.typeface.font(min(15, max(10, settings.fontSize * 0.68)) * scale, weight: .medium)
        let titleSize = min(17, max(12, settings.fontSize * 0.74)) * scale
        let axisHeight = ceil(axisFont.lineHeight) + 7
        let spacing: CGFloat = 3
        let lanes = (timeline.marks.map(\.lane).max() ?? 0) + 1
        let laneHeight = (body.height - axisHeight - spacing * CGFloat(lanes - 1)) / CGFloat(lanes)
        guard body.width > 0, laneHeight > 4 else { return nil }

        let timeSize = min(12, titleSize * 0.76)
        let timeFont = settings.typeface.font(timeSize, weight: .medium)
        var y = body.minY + axisHeight
        var bars: [Bar] = []
        let grouped = Dictionary(grouping: timeline.marks, by: \.lane)
        for lane in grouped.keys.sorted() {
            let marks = grouped[lane, default: []]
            func tiles(height: CGFloat) -> [Bar] {
                marks.compactMap { mark in
                    let tile = CGRect(x: body.minX + body.width * mark.start + 1, y: y,
                                      width: max(0, body.width * (mark.end - mark.start) - 2), height: height)
                    guard tile.width > 0 else { return nil }
                    let times = timeLabels(mark.entry.times, in: tile, font: timeFont, typeface: settings.typeface)
                    let clock = mark.entry.clockRange == nil ? nil : clockBounds(in: tile, size: timeSize * 1.65)
                    let timeWidth = clock.map { $0.width + 7 } ?? times.first.map { $0.bounds.width + 6 } ?? 0
                    let titleBounds = CGRect(x: tile.minX, y: tile.minY,
                                             width: max(0, tile.width - timeWidth), height: tile.height)
                    let title = barLabel(mark.entry.title, in: titleBounds, typeface: settings.typeface,
                                         size: titleSize, lines: lines)
                    return Bar(mark: mark, bounds: tile, label: title, times: times, clock: clock)
                }
            }
            let contentHeight = tiles(height: laneHeight).map { bar in
                let titleHeight = (bar.label?.bounds.height ?? 0) + 5
                let timesHeight = bar.times.reduce(4) { $0 + $1.bounds.height }
                return max(titleHeight, timesHeight, (bar.clock?.height ?? 0) + 6)
            }.max() ?? 0
            let height = min(laneHeight, max(22 * scale, contentHeight))
            bars.append(contentsOf: tiles(height: height))
            y += height + spacing
        }
        let plot = CGRect(x: body.minX, y: body.minY + axisHeight, width: body.width,
                          height: y - body.minY - axisHeight - spacing)
        let bounds = CGRect(x: body.minX, y: body.minY, width: body.width, height: plot.maxY - body.minY)
        return Chart(axisFont: axisFont, plot: plot, bounds: bounds, bars: bars)
    }

    private static func timeLabels(_ times: CalendarWallpaper.Times?, in tile: CGRect, font: UIFont,
                                   typeface: ReminderWallpaperSettings.Typeface) -> [Label] {
        guard let times else { return [] }
        let connector = String(localized: "to", comment: "Between the two times in a calendar wallpaper event")
        func lines(_ font: UIFont) -> [(text: String, font: UIFont)] {
            guard !times.end.isEmpty else { return [(times.start, font)] }
            return [(times.start, font), (connector, typeface.font(font.pointSize * 0.62, weight: .medium)),
                    (times.end, font)]
        }
        func dimensions(_ labels: [(text: String, font: UIFont)]) -> (width: CGFloat, height: CGFloat) {
            (labels.map { textWidth($0.text, font: $0.font) }.max() ?? 0,
             labels.reduce(0) { $0 + ceil($1.font.lineHeight) })
        }

        let availableWidth = tile.width - 5
        let availableHeight = tile.height - 4
        guard availableWidth > 0, availableHeight > 0 else { return [] }
        let preferred = dimensions(lines(font))
        let scale = min(1, availableWidth / preferred.width, availableHeight / preferred.height)
        let size = scale == 1 ? font.pointSize : floor(font.pointSize * scale)
        guard size >= 7 else { return [] }
        let fitted = lines(scale == 1 ? font : typeface.font(size, weight: .medium))
        let measured = dimensions(fitted)
        guard measured.width <= availableWidth, measured.height <= availableHeight else { return [] }
        var y = tile.minY + 2
        return fitted.map { text, font in
            let height = ceil(font.lineHeight)
            defer { y += height }
            let bounds = CGRect(x: tile.maxX - measured.width - 3, y: y, width: measured.width, height: height)
            return Label(text: text, bounds: bounds, font: font, alignment: .right)
        }
    }

    private static func clockBounds(in tile: CGRect, size: CGFloat) -> CGRect? {
        let side = min(size, tile.height - 6, tile.width - 7)
        guard side >= 10 else { return nil }
        return CGRect(x: tile.maxX - side - 3, y: tile.minY + 3, width: side, height: side)
    }

    private static func drawClock(_ range: CalendarWallpaper.ClockRange, in bounds: CGRect, face: UIColor,
                                  event: UIColor, context: CGContext) {
        let pixel = 1 / abs(context.convertToDeviceSpace(CGSize(width: 1, height: 0)).width)
        let dial = UIBezierPath(ovalIn: bounds.insetBy(dx: pixel / 2, dy: pixel / 2))
        face.setFill()
        dial.fill()

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = bounds.width / 2 - pixel
        let turn = CGFloat.pi * 2
        let start = CGFloat(range.start) * turn - .pi / 2
        if range.duration > 0, radius > 0 {
            let arc = range.duration >= 1
                ? UIBezierPath(ovalIn: bounds.insetBy(dx: pixel, dy: pixel))
                : UIBezierPath(arcCenter: center, radius: radius, startAngle: start,
                               endAngle: start + CGFloat(range.duration) * turn, clockwise: true)
            if range.duration < 1 {
                arc.addLine(to: center)
                arc.close()
            }
            event.setFill()
            arc.fill()
        }

        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        face.getRed(&red, green: &green, blue: &blue, alpha: nil)
        let markerColor: UIColor = red * 0.299 + green * 0.587 + blue * 0.114 > 0.55 ? .black : .white
        markerColor.setFill()
        for hour in 0..<12 {
            let angle = CGFloat(hour) * turn / 12 - .pi / 2
            let distance = radius * 0.77
            let diameter = max(pixel, bounds.width * (hour.isMultiple(of: 3) ? 0.078 : 0.046))
            let x = center.x + cos(angle) * distance - diameter / 2
            let y = center.y + sin(angle) * distance - diameter / 2
            UIBezierPath(ovalIn: CGRect(x: x, y: y, width: diameter, height: diameter)).fill()
        }
        UIColor.white.setStroke()
        dial.lineWidth = pixel
        dial.stroke()
    }

    private static func barLabel(_ text: String, in bar: CGRect, typeface: ReminderWallpaperSettings.Typeface,
                                 size: CGFloat, lines: Int) -> Label? {
        let width = bar.width - 8
        guard width >= 8, !text.isEmpty else { return nil }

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

    private static func agendaLayout(_ entries: some Collection<CalendarWallpaper.Entry>, in bounds: CGRect,
                                     fonts: (title: UIFont, time: UIFont), lines: Int, spacing: CGFloat = 6,
                                     showTime: Bool = true) -> [AgendaRow] {
        let (titleFont, timeFont) = fonts
        let timeHeight = showTime ? ceil(timeFont.lineHeight) : 0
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
            let time = showTime ? Label(text: entry.time,
                                        bounds: CGRect(x: x, y: title.bounds.maxY, width: width, height: timeHeight),
                                        font: timeFont, alignment: .natural) : nil
            rows.append(AgendaRow(entry: entry, bounds: row, title: title, time: time))
            y += height + spacing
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
        if !chart.hourTicks.isEmpty {
            for row in chart.dayRows {
                context.fill(CGRect(x: plot.minX, y: row.minY, width: plot.width, height: 1))
            }
            for tick in chart.hourTicks {
                let x = min(tick.x, plot.maxX - 1)
                let alpha: CGFloat = tick.label == nil ? 0.15 : 0.30
                context.setFillColor(axisInk.multipliedAlpha(alpha).cgColor)
                context.fill(CGRect(x: x, y: plot.minY, width: 1, height: plot.height))
                if let text = tick.label {
                    let width = textWidth(text, font: chart.axisFont) + 2
                    let left = min(plot.maxX - width, max(plot.minX, tick.x - width / 2))
                    let y = plot.minY - labelHeight - 2
                    Label(text: text, bounds: CGRect(x: left, y: y, width: width, height: labelHeight),
                          font: chart.axisFont, alignment: .center).draw(color: axisInk)
                }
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
