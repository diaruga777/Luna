import Foundation

struct ReminderImport {
    struct Item: Equatable {
        let title: String
        var due: ReminderDue?
    }

    enum Problem: LocalizedError {
        case empty, missingSeparator, invalidRow(Int), invalidDue(Int)

        var errorDescription: String? {
            switch self {
            case .empty: return String(localized: "Include at least one reminder title.")
            case .missingSeparator: return String(localized: "Enter a separator, such as a comma.")
            case .invalidRow(let row):
                return String(localized: "Row \(row) needs a title and can have one due date. Put quotes around titles with commas.")
            case .invalidDue(let row):
                return String(localized: "Check the due date in row \(row). Use YYYY-MM-DD or YYYY-MM-DD HH:mm.")
            }
        }
    }

    let items: [Item]

    init(titles: [String]) throws {
        items = titles.compactMap {
            let title = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? nil : Item(title: title)
        }
        guard !items.isEmpty else { throw Problem.empty }
    }

    init(text: String, separator: String) throws {
        guard !separator.isEmpty else { throw Problem.missingSeparator }
        try self.init(titles: text.components(separatedBy: separator))
    }

    init(csv: String) throws {
        let rows = try WallpaperCSV.rows(csv)
        guard let first = rows.firstIndex(where: { $0.contains { !$0.isEmpty } }) else { throw Problem.empty }
        let header = rows[first].map { $0.lowercased() }
        // Only an explicit header gives dates meaning. Otherwise each cell is a title.
        guard header == ["title", "due"] else {
            let start = header == ["title"] ? first + 1 : first
            try self.init(titles: rows[start...].flatMap { $0 })
            return
        }

        let day = Self.formatter("yyyy-MM-dd")
        let time = Self.formatter("yyyy-MM-dd HH:mm")
        var entries: [Item] = []
        for index in rows.indices where index > first {
            let row = rows[index]
            if row.allSatisfy(\.isEmpty) { continue }
            guard row.count <= 2, !row[0].isEmpty else { throw Problem.invalidRow(index + 1) }
            var item = Item(title: row[0])
            if row.count == 2, !row[1].isEmpty {
                let value = row[1]
                let timed = value.contains(":")
                let formatter = timed ? time : day
                guard let date = formatter.date(from: value), formatter.string(from: date) == value else {
                    throw Problem.invalidDue(index + 1)
                }
                item.due = ReminderDue(date: date, includesTime: timed)
            }
            entries.append(item)
        }
        try self.init(items: entries)
    }

    private init(items: [Item]) throws {
        guard !items.isEmpty else { throw Problem.empty }
        self.items = items
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = format
        return formatter
    }
}
