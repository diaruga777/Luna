import XCTest
@testable import LunaReminders

final class DailyWallpaperBlurbTests: XCTestCase {
    func testCSVPreservesMultilineEntriesEscapedQuotesAndCommas() throws {
        let csv = "\u{FEFF}\"First line, with a comma\r\n— Author\"\r\n\r\n\"A \"\"quoted\"\" word\"\r\nPlain entry"
        XCTAssertEqual(try DailyWallpaperBlurb.parseCSV(csv),
                       ["First line, with a comma\n— Author", "A \"quoted\" word", "Plain entry"])
    }

    func testCSVRejectsEmptyAndMalformedEntries() {
        for csv in ["\n", "one,two", "\"Unclosed", "\"Closed\"x"] {
            XCTAssertThrowsError(try DailyWallpaperBlurb.parseCSV(csv))
        }
    }

    func testLegacyScribbleAppearsUnderNoteAndNewNotesDefaultToText() {
        var settings = ReminderWallpaperSettings()
        XCTAssertEqual(settings.resolvedNoteKind, .text)
        settings.contentMode = .scribble
        XCTAssertEqual(settings.mode, .note)
        XCTAssertEqual(settings.resolvedNoteKind, .scribble)
    }
}
