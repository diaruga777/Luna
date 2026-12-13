import Foundation

enum WallpaperCSV {
    enum Problem: LocalizedError {
        case tooLarge, encoding, quotes(Int)

        var errorDescription: String? {
            switch self {
            case .tooLarge: return String(localized: "Choose a CSV file no larger than 1 MB.")
            case .encoding: return String(localized: "Save the CSV as UTF-8 and try again.")
            case .quotes(let row): return String(localized: "Check the quotation marks in row \(row).")
            }
        }
    }

    static func read(_ url: URL) throws -> String {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 1_000_000
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Problem.tooLarge }
        guard let input = String(data: data, encoding: .utf8) else { throw Problem.encoding }
        return input
    }

    static func rows(_ input: String) throws -> [[String]] {
        enum Field { case start, plain, quoted, afterQuote }
        var state = Field.start
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        func finishField() {
            row.append(field.trimmingCharacters(in: .whitespacesAndNewlines))
            field = ""
            state = .start
        }
        func finishRow() {
            finishField()
            rows.append(row)
            row = []
        }

        for character in input.drop(while: { $0 == "\u{FEFF}" }) {
            switch (state, character) {
            case (.start, "\""): state = .quoted
            case (.quoted, "\""): state = .afterQuote
            case (.afterQuote, "\""):
                field.append(character)
                state = .quoted
            case (.quoted, _): field.append(character.isNewline ? "\n" : character)
            case (_, _) where character.isNewline: finishRow()
            case (_, ","): finishField()
            case (.start, _) where character.isWhitespace: continue
            case (.afterQuote, _) where character.isWhitespace: continue
            case (_, "\""), (.afterQuote, _): throw Problem.quotes(rows.count + 1)
            default:
                field.append(character)
                state = .plain
            }
        }
        guard state != .quoted else { throw Problem.quotes(rows.count + 1) }
        if !row.isEmpty || state != .start { finishRow() }
        return rows
    }
}
