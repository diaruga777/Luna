import UIKit
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderListIconTests: XCTestCase {
    func testListPickerOffersDistinctAvailableSymbols() {
        let symbols = ReminderListEditorViewController.symbols.map { $0.0 }
        XCTAssertEqual(symbols.count, Set(symbols).count)
        for symbol in symbols {
            XCTAssertNotNil(UIImage(systemName: symbol), symbol)
        }
    }

    func testSavedEmojiTakesPrecedenceOverSymbol() throws {
        let profile = ReminderListProfile(symbol: "cart", emoji: "🛒")
        let decoded = try JSONDecoder().decode(ReminderListProfile.self, from: JSONEncoder().encode(profile))
        let image = try XCTUnwrap(decoded.iconImage)
        XCTAssertFalse(image.isSymbolImage)
        XCTAssertEqual(image.renderingMode, .alwaysOriginal)
    }

    func testUnknownSavedSymbolUsesDefaultIcon() throws {
        let profile = ReminderListProfile(symbol: "missing.list.symbol")
        let image = try XCTUnwrap(profile.iconImage)
        XCTAssertEqual(image, UIImage(systemName: ReminderListProfile.defaultSymbol))
    }
}
