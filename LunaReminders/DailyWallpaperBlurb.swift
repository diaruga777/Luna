import Foundation

@MainActor
enum DailyWallpaperBlurb {
    enum Source: String, CaseIterable, Codable {
        case wordOfDay, facts, csv

        var label: String {
            switch self {
            case .wordOfDay: return String(localized: "Word of the Day")
            case .facts: return String(localized: "Facts")
            case .csv: return String(localized: "CSV File")
            }
        }
    }

    struct Settings: Codable, Hashable {
        var source: Source = .wordOfDay
        var tags: Set<String> = []
    }

    enum Problem: LocalizedError {
        case unavailable, missingCSV, invalidCSV, csvTooLarge

        var errorDescription: String? {
            switch self {
            case .unavailable: return String(localized: "Couldn’t load today’s wallpaper text. Try again later.")
            case .missingCSV: return String(localized: "Choose a CSV file in the wallpaper editor.")
            case .invalidCSV: return String(localized: "Choose a UTF-8 CSV with one text entry per row. Put quotes around entries with commas or line breaks.")
            case .csvTooLarge: return String(localized: "Choose a CSV file smaller than 1 MB.")
            }
        }
    }

    private struct Lookup: Codable, Hashable {
        let source: Source
        let tags: Set<String>
        let day: String
    }

    private struct CachedBlurb: Codable {
        let lookup: Lookup
        let text: String
    }

    private struct Word: Decodable {
        let word: String
        let definition: String
    }

    private struct FactResponse: Decodable {
        struct Fact: Decodable { let text: String }
        let fact: Fact?
        let availableCategories: [String]?
    }

    private struct CSV: Codable {
        let name: String
        let rows: [String]
        let firstDay: Int
    }

    static let factWebsite = URL(string: "https://factfacts.com")!
    private static let factsAPI = factWebsite.appending(path: "api.php")
    private static let wordAPI = URL(string: "https://api.wotd.site/query")!
    private static let cacheKey = "reminders.dailyWallpaperBlurb"
    private static var inFlight: [Lookup: Task<String, Error>] = [:]
    private static var csvFile: URL { ReminderWallpaperPhoto.folder.appending(path: "DailyBlurbs.json") }
    private static var csv: CSV? {
        guard let data = try? Data(contentsOf: csvFile) else { return nil }
        return try? JSONDecoder().decode(CSV.self, from: data)
    }
    static var csvName: String? { csv?.name }

    private static var cached: CachedBlurb? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        return try? JSONDecoder().decode(CachedBlurb.self, from: data)
    }

    static func previousText(for settings: Settings) -> String? {
        let key = lookup(for: settings, now: .now)
        guard let cached, cached.lookup.source == key.source, cached.lookup.tags == key.tags else { return nil }
        return cached.text
    }

    static func text(for settings: Settings, now: Date = .now) async throws -> String {
        if settings.source == .csv {
            guard let csv, !csv.rows.isEmpty else { throw Problem.missingCSV }
            let elapsed = max(0, civilDay(now) - csv.firstDay)
            return csv.rows[elapsed % csv.rows.count]
        }

        let key = lookup(for: settings, now: now)
        if let cached, cached.lookup == key { return cached.text }
        if let pending = inFlight[key] { return try await pending.value }

        let task = Task {
            let text: String
            do {
                switch key.source {
                case .wordOfDay:
                    let url = wordAPI.appending(queryItems: [URLQueryItem(name: "date", value: key.day)])
                    let word: Word = try await fetch(url)
                    text = word.word + "\n\n" + word.definition
                case .facts:
                    let items = key.tags.randomElement().map { [URLQueryItem(name: "cat", value: $0)] } ?? []
                    let response: FactResponse = try await fetch(factsAPI.appending(queryItems: items))
                    guard let fact = response.fact else { throw Problem.unavailable }
                    text = fact.text
                case .csv:
                    throw Problem.missingCSV
                }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Problem.unavailable }
            } catch {
                throw Problem.unavailable
            }
            let current = ReminderWallpaperSettings.load()?.dailyBlurb ?? .init()
            if lookup(for: current, now: .now) == key,
               let encoded = try? JSONEncoder().encode(CachedBlurb(lookup: key, text: text)) {
                UserDefaults.standard.set(encoded, forKey: cacheKey)
            }
            return text
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }

    static func fetchTags() async throws -> [String] {
        // FactFacts returns its live category list in the documented unknown-category response.
        let url = factsAPI.appending(queryItems: [URLQueryItem(name: "cat", value: "__wallpaper_tags__")])
        let response: FactResponse = try await fetch(url, acceptingNotFound: true)
        guard let tags = response.availableCategories, !tags.isEmpty else { throw Problem.unavailable }
        return tags
    }

    private static func fetch<Value: Decodable>(_ url: URL, acceptingNotFound: Bool = false) async throws -> Value {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode,
              (200..<300).contains(status) || (acceptingNotFound && status == 404) else { throw Problem.unavailable }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Value.self, from: data)
    }

    private static func lookup(for settings: Settings, now: Date) -> Lookup {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return Lookup(source: settings.source, tags: settings.source == .facts ? settings.tags : [],
                      day: formatter.string(from: now))
    }

    private static func civilDay(_ date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        components.timeZone = .gmt
        return Int(floor((calendar.date(from: components) ?? date).timeIntervalSince1970 / 86_400))
    }

    static func importCSV(from url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 1_000_000
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Problem.csvTooLarge }
        guard let input = String(data: data, encoding: .utf8) else { throw Problem.invalidCSV }
        let entries = try parseCSV(input)
        let saved = CSV(name: url.lastPathComponent, rows: entries, firstDay: civilDay(.now))
        try FileManager.default.createDirectory(at: ReminderWallpaperPhoto.folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: csvFile, options: .atomic)
    }

    nonisolated static func parseCSV(_ input: String) throws -> [String] {
        enum Field { case start, plain, quoted, afterQuote }
        var state = Field.start
        var rows: [String] = []
        var field = ""
        func finishRow() {
            let entry = field.trimmingCharacters(in: .whitespacesAndNewlines)
            if !entry.isEmpty { rows.append(entry) }
            field = ""
            state = .start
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
            case (_, ","), (_, "\""), (.afterQuote, _): throw Problem.invalidCSV
            default:
                field.append(character)
                state = .plain
            }
        }
        guard state != .quoted else { throw Problem.invalidCSV }
        finishRow()
        guard !rows.isEmpty else { throw Problem.invalidCSV }
        return rows
    }
}
