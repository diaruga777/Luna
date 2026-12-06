import SwiftUI
import WidgetKit

@main
struct LunaRemindersWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: ReminderWidgetInfo.kind, intent: ChooseWidgetReminderList.self,
                               provider: ReminderWidgetProvider()) { entry in
            ReminderWidgetView(entry: entry)
        }
        .configurationDisplayName("Reminder List")
        .description("See what’s left and check off reminders from your Home Screen.")
        .supportedFamilies(Self.families)
    }

    private static var families: [WidgetFamily] {
        var families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge]
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { families.append(.systemExtraLargePortrait) }
        #endif
        return families
    }
}

private struct ReminderWidgetView: View {
    let entry: ReminderWidgetEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let accent = Color(uiColor: RemindersStyle.accent)

    var body: some View {
        GeometryReader { geometry in
            if family == .systemMedium {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        icon
                        listSummary(titleLines: 2)
                    }
                    .frame(width: geometry.size.width * 0.29, alignment: .leading)
                    rows(availableHeight: geometry.size.height, limit: 4)
                }
            } else {
                let small = family == .systemSmall
                let headerHeight: CGFloat = small ? 28 : 55
                let headerSpacing: CGFloat = 7
                VStack(alignment: .leading, spacing: headerSpacing) {
                    header(small: small)
                        .frame(height: headerHeight)
                    rows(availableHeight: geometry.size.height - headerHeight - headerSpacing,
                         limit: small ? 3 : tall ? 11 : 7)
                }
            }
        }
        .widgetURL(ReminderWidgetInfo.url(listID: entry.listID))
        .containerBackground(for: .widget) {
            LinearGradient(colors: [Color(uiColor: RemindersStyle.surface), Color(uiColor: RemindersStyle.paper)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var tall: Bool {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return family == .systemExtraLargePortrait }
        #endif
        return false
    }

    private var icon: some View {
        Image(systemName: "checklist")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(accent)
            .frame(width: 31, height: 31)
            .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
            .widgetAccentable()
            .accessibilityHidden(true)
    }

    private func header(small: Bool) -> some View {
        HStack(spacing: 8) {
            if small {
                listTitle(lines: 1)
                Spacer(minLength: 0)
                count.fixedSize()
            } else {
                listSummary(titleLines: 1)
                Spacer(minLength: 0)
                icon
            }
        }
    }

    private func listSummary(titleLines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            count
            listTitle(lines: titleLines)
        }
    }

    private func listTitle(lines: Int) -> some View {
        Text(entry.title)
            .font(.system(family == .systemSmall ? .subheadline : .headline, design: .rounded, weight: .bold))
            .foregroundStyle(accent)
            .lineLimit(lines)
            .widgetAccentable()
            .privacySensitive()
            .accessibilityAddTraits(.isHeader)
    }

    private var count: some View {
        Text(entry.count, format: .number)
            .font(.system(size: family == .systemSmall ? 17 : 27, weight: .bold, design: .rounded))
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(entry.count)))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.30), value: entry.count)
            .foregroundStyle(.primary)
            .privacySensitive()
            .accessibilityLabel("\(entry.count) remaining")
    }

    @ViewBuilder
    private func rows(availableHeight: CGFloat, limit: Int) -> some View {
        if entry.rows.isEmpty {
            Text(entry.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            let height = max(20, min(38, floor(availableHeight / CGFloat(limit))))
            VStack(spacing: 0) {
                ForEach(Array(entry.rows.prefix(limit).enumerated()), id: \.element.id) { index, row in
                    reminder(row, at: index, height: height)
                        .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: Array(entry.rows.prefix(limit).map(\.id)))
        }
    }

    private func reminder(_ row: ReminderWidgetRow, at index: Int, height: CGFloat) -> some View {
        let completed = row.hold != nil
        return HStack(spacing: 3) {
            if let listID = entry.listID, entry.canComplete {
                Button(intent: SetWidgetReminderCompletion(reminderID: row.id, listID: listID, row: index,
                                                           dueDate: row.dueDate, completionDate: row.hold?.stamp)) {
                    marker(completed, height: height).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(completed ? "Mark Incomplete, \(row.title)" : "Mark Complete, \(row.title)")
            } else {
                marker(completed, height: height).accessibilityHidden(true)
            }
            Text(row.title)
                .font(family == .systemSmall ? .footnote : .subheadline)
                .foregroundStyle(completed ? .secondary : .primary)
                .lineLimit(tall && height >= 30 ? 2 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if row.repeats, family != .systemSmall {
                Image(systemName: "repeat").font(.caption2).foregroundStyle(.secondary)
                    .padding(.trailing, 4)
                    .accessibilityLabel("Repeats")
            }
        }
        .frame(height: height)
        .privacySensitive()
        .animation(reduceMotion ? nil : .easeInOut(duration: ReminderCompletionPresentation.animationDuration),
                   value: completed)
    }

    private func marker(_ completed: Bool, height: CGFloat) -> some View {
        let small = family == .systemSmall
        return Image(systemName: ReminderCompletionPresentation.symbol(completed))
            .font(.system(size: min(height - 2, small ? 21 : 25)))
            .foregroundStyle(completed ? accent : .secondary)
            .contentTransition(.opacity)
            .frame(width: small ? 36 : 44, height: height)
    }
}
