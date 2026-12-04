import AppIntents
import UIKit

enum ReminderListKind: String, Codable, AppEnum {
    case standard, groceries

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder List Type"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .standard: "Standard", .groceries: "Groceries"
    ]

    var label: String {
        switch self {
        case .standard: String(localized: "Standard")
        case .groceries: String(localized: "Groceries")
        }
    }
}

struct ReminderListProfile: Codable, Equatable {
    var kind: ReminderListKind = .standard
    static let defaultSymbol = "list.bullet"

    var symbol = Self.defaultSymbol
    var emoji: String?

    var symbolImage: UIImage? {
        UIImage(systemName: symbol) ?? UIImage(systemName: Self.defaultSymbol)
    }

    var iconImage: UIImage? {
        guard let emoji, !emoji.isEmpty else { return symbolImage }
        let text = NSAttributedString(string: emoji, attributes: [.font: UIFont.systemFont(ofSize: 18)])
        let size = text.size()
        guard size.width > 0, size.height > 0 else { return symbolImage }
        return UIGraphicsImageRenderer(size: CGSize(width: ceil(size.width), height: ceil(size.height))).image { _ in
            text.draw(at: .zero)
        }.withRenderingMode(.alwaysOriginal)
    }
}

@MainActor
enum ReminderListProfiles {
    private static let key = "reminders.listProfiles"

    static func profile(for id: String) -> ReminderListProfile {
        (try? load()[id]) ?? ReminderListProfile()
    }

    static func save(_ profile: ReminderListProfile, id: String) throws {
        var profiles = try load()
        profiles[id] = profile == ReminderListProfile() ? nil : profile
        try write(profiles)
    }

    static func remove(_ id: String) throws {
        var profiles = try load()
        guard profiles.removeValue(forKey: id) != nil else { return }
        try write(profiles)
    }

    private static func load() throws -> [String: ReminderListProfile] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return try JSONDecoder().decode([String: ReminderListProfile].self, from: data)
    }

    private static func write(_ profiles: [String: ReminderListProfile]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(profiles), forKey: key)
    }
}

enum ReminderGroceryAisle: Int, CaseIterable {
    case produce, bakery, dairy, protein, pantry, frozen, drinks, household, other

    var title: String {
        switch self {
        case .produce: String(localized: "Produce")
        case .bakery: String(localized: "Bakery")
        case .dairy: String(localized: "Dairy & Eggs")
        case .protein: String(localized: "Meat & Seafood")
        case .pantry: String(localized: "Pantry")
        case .frozen: String(localized: "Frozen")
        case .drinks: String(localized: "Drinks")
        case .household: String(localized: "Household")
        case .other: String(localized: "Other")
        }
    }

    private static let keywords: [Self: Set<String>] = [
        .produce: ["apple", "banana", "broccoli", "avocado", "tomato", "potato", "lettuce", "spinach", "onion",
                   "garlic", "carrot", "lime", "lemon", "cucumber", "orange", "celery", "mushroom", "pear",
                   "coriander", "basil", "pepper", "capsicum", "pumpkin"],
        .bakery: ["bread", "toast", "bagel", "croissant", "baguette", "roll", "bun", "tortilla"],
        .dairy: ["milk", "cheese", "yogurt", "yoghurt", "butter", "egg", "cream", "mozzarella", "feta"],
        .protein: ["chicken", "beef", "pork", "fish", "salmon", "tuna", "steak", "sausage", "shrimp", "prawn",
                   "lamb", "bacon", "tofu", "mince"],
        .pantry: ["rice", "pasta", "flour", "sugar", "salt", "oil", "cereal", "oat", "sauce", "bean", "lentil",
                  "chickpea", "spice", "cracker", "nut", "dressing"],
        .frozen: ["frozen", "gelato"],
        .drinks: ["juice", "tea", "coffee", "water", "soda", "beer", "wine"],
        .household: ["detergent", "soap", "tissue", "toilet", "bleach", "shampoo", "sponge"]
    ]

    static func category(for title: String) -> Self {
        let words = Set(title.lowercased().split { !$0.isLetter }.map { word in
            word.hasSuffix("s") ? String(word.dropLast()) : String(word)
        })
        if title.localizedStandardContains("ice cream") || words.contains("frozen") { return .frozen }
        return allCases.first { Self.keywords[$0]?.isDisjoint(with: words) == false } ?? .other
    }
}
