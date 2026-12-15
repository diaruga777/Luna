import EventKit
import UIKit
import XCTest
@testable import LunaReminders

@MainActor
final class ReminderWallpaperRenderingTests: XCTestCase {
    func testDailyLayoutKeepsParagraphsAndStylesIndependent() throws {
        var settings = solidSettings
        let entry = ReminderWallpaper.Content.daily("Petrichor\n\nThe scent of rain on dry ground.")
        func render() throws -> Data {
            try ReminderWallpaper.png(entry, pixels: CGSize(width: 400, height: 860), settings: settings)
        }

        let original = try render()
        settings.dailyHeaderColor = .init(.red)
        XCTAssertNotEqual(try render(), original)
        let word = try render()
        settings.textColor = .init(.blue)
        XCTAssertNotEqual(try render(), word)
        for source in [DailyWallpaperBlurb.Source.facts, .csv] {
            settings.dailyBlurb = .init(source: source)
            let single = try render()
            settings.fontSize += 1
            settings.textOpacity = 0
            XCTAssertEqual(try render(), single)
            settings.dailyHeaderSize = settings.headerSize - 3
            XCTAssertNotEqual(try render(), single)
            let styles = try ReminderWallpaperSettings.DailyDivider.allCases.map { style in
                settings.dailyDivider = style
                return try render()
            }
            XCTAssertEqual(Set(styles).count, styles.count)
        }
    }

    func testDailyShortcutIsBundled() {
        XCTAssertNotNil(Bundle.main.url(forResource: "Daily Wallpaper Update", withExtension: "shortcut"))
    }

    func testBulletSettingsMigrateWithoutResettingOtherChoices() throws {
        var settings = ReminderWallpaperSettings()
        settings.typeface = .rounded
        settings.rowLimit = 5
        let json = try JSONEncoder().encode(settings)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        for (old, new): (String, ReminderWallpaperSettings.Bullet) in [("checklist", .dot), ("plain", .none)] {
            legacy["rowStyle"] = old
            let migrated = try JSONDecoder().decode(ReminderWallpaperSettings.self,
                                                      from: JSONSerialization.data(withJSONObject: legacy))
            XCTAssertEqual(migrated.rowStyle, new)
            XCTAssertEqual(migrated.typeface, .rounded)
            XCTAssertEqual(migrated.rowLimit, 5)
        }
        for bullet in ReminderWallpaperSettings.Bullet.allCases {
            settings.rowStyle = bullet
            let reloaded = try JSONDecoder().decode(ReminderWallpaperSettings.self, from: JSONEncoder().encode(settings))
            XCTAssertEqual(reloaded.rowStyle, bullet)
        }
    }

    func testReminderHeadingUsesLessSpaceThanOneRowAndBulletStylesRenderDifferently() throws {
        var settings = solidSettings
        settings.showDividers = false
        let size = CGSize(width: 400, height: 850)
        let rows = [ReminderWallpaper.Row(title: "One item")]
        let content = ReminderWallpaper.Content.reminders("Weekend Plans", rows, total: 1)
        let image = try XCTUnwrap(ReminderWallpaper.render(content, pixels: size, settings: settings)?.cgImage)
        let heading = try bounds(of: image) { $0.red > 200 && $0.blue > 200 && $0.y < 312 }
        XCTAssertGreaterThan(heading.width, 45)
        XCTAssertLessThan(heading.height, 14)

        var rendered = Set<Data>()
        for bullet in ReminderWallpaperSettings.Bullet.allCases {
            settings.rowStyle = bullet
            rendered.insert(try ReminderWallpaper.png(content, pixels: size, settings: settings))
        }
        XCTAssertEqual(rendered.count, ReminderWallpaperSettings.Bullet.allCases.count)
    }

    func testOnlyRemindersDueOnTheCurrentDayUseTheHighlight() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let now = today.addingTimeInterval(12 * 3600)
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let store = EKEventStore()
        func reminder(_ title: String, due: Date?, includesTime: Bool = false) -> EKReminder {
            let item = EKReminder(eventStore: store)
            item.title = title
            item.dueDateComponents = due.map { ReminderDue(date: $0, includesTime: includesTime).components }
            return item
        }
        let alertOnly = reminder("Alert only", due: nil)
        alertOnly.addAlarm(EKAlarm(absoluteDate: now))
        let reminders = [
            reminder("All day", due: today),
            reminder("Earlier today", due: now.addingTimeInterval(-3600), includesTime: true),
            reminder("Later today", due: now.addingTimeInterval(3600), includesTime: true),
            reminder("Overdue", due: yesterday),
            reminder("Tomorrow", due: tomorrow),
            alertOnly
        ]
        var settings = solidSettings
        settings.showHeading = false
        settings.showDividers = false
        settings.rowStyle = .none
        settings.dueTodayAccentColor = .init(.red)
        let list = ReminderWallpaper.List(heading: "List", reminders: reminders)
        let rows = list.rows(using: settings, order: .title, now: now)
        XCTAssertEqual(rows.filter(\.isDueToday).map(\.title), ["All day", "Earlier today", "Later today"])
        XCTAssertTrue(rows.allSatisfy { $0.metadata.isEmpty })

        let size = CGSize(width: 400, height: 850)
        let content = ReminderWallpaper.Content.reminders(list.heading, rows, total: rows.count)
        let red: (Pixel) -> Bool = { $0.red > 180 && $0.green < 20 && $0.blue < 20 }
        let highlighted = try XCTUnwrap(ReminderWallpaper.render(content, pixels: size, settings: settings)?.cgImage)
        XCTAssertFalse(try bounds(of: highlighted, matching: red).isNull)

        settings.highlightDueToday = false
        let disabled = try XCTUnwrap(ReminderWallpaper.render(content, pixels: size, settings: settings)?.cgImage)
        XCTAssertTrue(try bounds(of: disabled, requireMatch: false, matching: red).isNull)
    }

    func testDueTodaySettingsDefaultOnAndPreserveCustomColorWhenDisabled() throws {
        var settings = ReminderWallpaperSettings()
        let previous = try JSONDecoder().decode(ReminderWallpaperSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(previous.highlightDueToday)
        XCTAssertEqual(previous.dueTodayAccentColor, ReminderWallpaperSettings.defaultDueTodayAccent)

        settings.highlightDueToday = false
        settings.dueTodayAccentColor = .init(.purple)
        var reloaded = try JSONDecoder().decode(ReminderWallpaperSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(reloaded.highlightDueToday)
        reloaded.highlightDueToday = true
        XCTAssertEqual(reloaded.dueTodayAccentColor, settings.dueTodayAccentColor)
    }

    func testTrailingDetailsShareTheTitleRowAndPreserveLegacyPlacement() throws {
        var settings = solidSettings
        settings.showHeading = false
        settings.showDividers = false
        settings.rowStyle = .none
        settings.accentColor = .init(.green)
        let size = CGSize(width: 400, height: 850)
        let rows = [
            ReminderWallpaper.Row(title: "Walk", metadata: ["Tomorrow", "High Priority"]),
            ReminderWallpaper.Row(title: "Read")
        ]
        let content = ReminderWallpaper.Content.reminders("List", rows, total: rows.count)
        let stacked = try XCTUnwrap(ReminderWallpaper.render(content, pixels: size, settings: settings)?.cgImage)
        let white: (Pixel) -> Bool = { $0.red > 220 && $0.green > 220 && $0.blue > 220 }
        let green: (Pixel) -> Bool = { $0.red < 20 && $0.green > 180 && $0.blue < 20 }
        let stackedTitles = try bounds(of: stacked, matching: white)
        let stackedDetails = try bounds(of: stacked, matching: green)
        XCTAssertLessThan(stackedDetails.minX, 50)

        settings.metadataPlacement = .trailing
        let inline = try XCTUnwrap(ReminderWallpaper.render(content, pixels: size, settings: settings)?.cgImage)
        let inlineTitles = try bounds(of: inline, matching: white)
        let inlineDetails = try bounds(of: inline, matching: green)
        XCTAssertGreaterThan(inlineDetails.minX, size.width / 2)
        XCTAssertLessThan(inlineDetails.height, stackedDetails.height)
        XCTAssertLessThan(inlineTitles.height, stackedTitles.height)

        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(ReminderWallpaperSettings.self, from: data).metadataPlacement, .trailing)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "metadataPlacement")
        let previous = try JSONDecoder().decode(ReminderWallpaperSettings.self,
                                                from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(previous.metadataPlacement)
    }

    func testTextFitsAcrossDeviceShapesAndDrawsTheFinalLine() throws {
        let note = Array(repeating: "Remember to bring the whole bag and notebook", count: 28)
            .joined(separator: "\n") + "\n🟥"
        for size in [CGSize(width: 400, height: 870), CGSize(width: 600, height: 800)] {
            let output = try XCTUnwrap(ReminderWallpaper.render(.text(note), pixels: size, settings: solidSettings)?.cgImage)
            let ink = try bounds(of: output) { max($0.red, $0.green, $0.blue) > 18 }
            let lastLine = try bounds(of: output) { $0.red > 150 && $0.green < 90 }
            XCTAssertGreaterThanOrEqual(ink.minX, 30 * size.width / 400)
            XCTAssertGreaterThanOrEqual(ink.minY, (size.height * 0.34).rounded(.down))
            XCTAssertLessThanOrEqual(ink.maxY, (size.height * 0.74).rounded(.up))
            XCTAssertGreaterThan(lastLine.minY, size.height * 0.60)
        }
    }

    func testNoteImageTrimsPaperAndTransparentMarginsWithoutLosingEdgeInk() throws {
        let size = CGSize(width: 400, height: 850)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for paper in [UIColor.white, .clear] {
            let note = UIGraphicsImageRenderer(size: CGSize(width: 360, height: 460), format: format).pngData { context in
                paper.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 360, height: 460))
                UIColor.red.setFill()
                context.fill(CGRect(x: 35, y: 23, width: 24, height: 14))
                UIColor.blue.setFill()
                context.fill(CGRect(x: 175, y: 154, width: 25, height: 30))
            }
            let cropped = try WallpaperNoteImage.load(fileURL: nil) { note }
            XCTAssertLessThan(cropped.size.width, 200)
            XCTAssertLessThan(cropped.size.height, 200)
            let output = try XCTUnwrap(ReminderWallpaper.render(.image(cropped), pixels: size,
                                                                settings: solidSettings)?.cgImage)
            let ink = try bounds(of: output) { max($0.red, $0.green, $0.blue) > 18 }
            let red = try bounds(of: output) { $0.red > 200 && $0.green < 50 && $0.blue < 50 }
            let blue = try bounds(of: output) { $0.blue > 200 && $0.green < 50 && $0.red < 50 }
            XCTAssertLessThan(red.maxY, blue.minY)
            XCTAssertGreaterThan(blue.minX - red.maxX, 160)
            XCTAssertGreaterThanOrEqual(ink.minY, (size.height * 0.34).rounded(.down))
            XCTAssertLessThanOrEqual(ink.maxY, (size.height * 0.74).rounded(.up))
        }
    }

    func testWallpaperCropScalesWithOutputAndClampsPanning() {
        let image = CGSize(width: 1000, height: 600)
        let preview = CGRect(x: 0, y: 0, width: 180, height: 390)
        let output = CGRect(x: 0, y: 0, width: 1080, height: 2340)
        var crop = ReminderWallpaperSettings.Crop()
        crop.zoom = 2
        crop.pan(by: CGPoint(x: 4000, y: -4000), image: image, in: preview)
        XCTAssertEqual(crop.x, 0)
        XCTAssertEqual(crop.y, 1)
        let rect = crop.imageRect(for: image, in: preview)
        XCTAssertTrue(rect.contains(preview))
        XCTAssertEqual(crop.imageRect(for: image, in: output), rect.applying(CGAffineTransform(scaleX: 6, y: 6)))
    }

    func testScribbleCanvasMatchesTheLargestSquareInTheWallpaperArea() throws {
        for pixels in [CGSize(width: 1206, height: 2622), CGSize(width: 1640, height: 2360)] {
            let body = ReminderWallpaper.contentFrame(in: CGRect(origin: .zero, size: pixels))
            let data = try ReminderWallpaper.scribbleCanvas(pixels: pixels, color: .blue)
            let image = try XCTUnwrap(UIImage(data: data)?.cgImage)
            XCTAssertEqual(CGFloat(image.width), floor(min(body.width, body.height)))
            XCTAssertEqual(image.width, image.height)
        }
    }

    func testScribblePreservesMulticolorArtworkAndRecolorsOnlyTheInk() throws {
        let size = CGSize(width: 400, height: 850)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for paper in [UIColor.white, .yellow, .clear] {
            let artwork = UIGraphicsImageRenderer(size: CGSize(width: 338, height: 338), format: format).image { context in
                paper.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 338, height: 338))
                UIColor.red.setFill()
                context.fill(CGRect(x: 0, y: 30, width: 60, height: 20))
                UIColor.blue.setFill()
                context.fill(CGRect(x: 245, y: 220, width: 20, height: 65))
            }
            let scribble = WallpaperScribble(try XCTUnwrap(artwork.cgImage))
            XCTAssertTrue(scribble.hasInkMask)
            var settings = solidSettings
            settings.textColor = .init(.systemPink)
            let original = try XCTUnwrap(ReminderWallpaper.render(.scribble(scribble), pixels: size, settings: settings)?.cgImage)
            let red = try bounds(of: original) { $0.red > 220 && $0.green < 30 }
            let blue = try bounds(of: original) { $0.blue > 220 && $0.green < 30 }
            XCTAssertLessThan(red.maxY, blue.minY)
            XCTAssertEqual(red.minX, 31)
            XCTAssertEqual(blue.minX, 276)
            settings.scribbleColor = .init(.green)
            let tinted = try XCTUnwrap(ReminderWallpaper.render(.scribble(scribble), pixels: size, settings: settings)?.cgImage)
            let ink = try bounds(of: tinted) { max($0.red, $0.green, $0.blue) > 20 }
            let green = try bounds(of: tinted) { $0.green > 220 && $0.red < 30 && $0.blue < 30 }
            XCTAssertEqual(ink, green)
            XCTAssertEqual(green, red.union(blue))
        }
    }

    func testScribbleRemovesWhitePaperFromAntialiasedBlackInk() throws {
        let size = CGSize(width: 400, height: 850)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let artwork = UIGraphicsImageRenderer(size: CGSize(width: 338, height: 338), format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 338, height: 338))
            UIColor.black.setStroke()
            let stroke = UIBezierPath()
            stroke.lineWidth = 5
            stroke.move(to: CGPoint(x: 32.5, y: 60))
            stroke.addLine(to: CGPoint(x: 298, y: 271.5))
            stroke.stroke()
        }
        let scribble = WallpaperScribble(try XCTUnwrap(artwork.cgImage))
        XCTAssertTrue(scribble.hasInkMask)
        var settings = solidSettings
        settings.firstColor = .init(.red)
        let wallpaper = try XCTUnwrap(ReminderWallpaper.render(.scribble(scribble), pixels: size, settings: settings)?.cgImage)
        XCTAssertFalse(try bounds(of: wallpaper) { $0.red < 15 }.isNull, "The stroke should retain its black core.")
        XCTAssertFalse(try bounds(of: wallpaper) { $0.red > 32 && $0.red < 224 }.isNull,
                       "The stroke should retain its antialiased edges.")
        XCTAssertTrue(try bounds(of: wallpaper, requireMatch: false) { $0.green > 2 || $0.blue > 2 }.isNull,
                      "White paper should contribute no color to the stroke edges.")
    }

    func testOldWallpaperSettingsKeepTheirFontSizeAndContentDefaults() throws {
        let data = try JSONEncoder().encode(ReminderWallpaperSettings())
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy["textSize"] = 23
        legacy["order"] = "priority"
        var settings = try JSONDecoder().decode(ReminderWallpaperSettings.self,
                                                from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(settings.fontSize, 23)
        XCTAssertEqual(settings.mode, .reminders)
        XCTAssertEqual(settings.order, .priority)
        XCTAssertEqual(settings.textInk.cgColor.alpha, 1)
        settings.fontSize = 24.5
        settings.contentMode = .note
        settings.noteText = "Take a raincoat"
        settings.noteAlignment = .right
        settings.noteFrame = .init(borderColor: .init(.green), fillColor: .init(.purple))
        settings.gradient = .init(start: CGPoint(x: 0.1, y: 0.5), end: CGPoint(x: 0.9, y: 0.5))
        XCTAssertEqual(try JSONDecoder().decode(ReminderWallpaperSettings.self, from: JSONEncoder().encode(settings)),
                       settings)
    }

    func testMigratingLegacyFrameColorsKeepsThemIndependentOfWallpaperColors() throws {
        let suite = "wallpaper-frames-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = ReminderWallpaperSettings()
        settings.accentColor = .init(.blue)
        settings.accentOpacity = 0.6
        settings.textColor = .init(.red)
        let data = try JSONEncoder().encode(settings)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy["noteFrame"] = ["border": true, "fill": false, "rounded": false]
        legacy["scribbleFrame"] = ["border": false, "fill": true, "rounded": true]
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "reminders.wallpaper")

        var migrated = try XCTUnwrap(ReminderWallpaperSettings.load(from: defaults))
        XCTAssertEqual(migrated.noteFrame?.borderColor, .init(.blue.withAlphaComponent(0.6), preservesAlpha: true))
        XCTAssertNil(migrated.noteFrame?.fillColor)
        XCTAssertNil(migrated.scribbleFrame?.borderColor)
        XCTAssertEqual(migrated.scribbleFrame?.fillColor, .init(.red.withAlphaComponent(0.15), preservesAlpha: true))
        migrated.accentColor = .init(.green)
        migrated.textColor = .init(.purple)
        try ReminderWallpaperSettings.save(migrated, to: defaults)
        XCTAssertEqual(ReminderWallpaperSettings.load(from: defaults), migrated)

        migrated.noteFrame?.borderColor = nil
        migrated.scribbleFrame?.fillColor = nil
        try ReminderWallpaperSettings.save(migrated, to: defaults)
        XCTAssertNil(ReminderWallpaperSettings.load(from: defaults)?.noteFrame?.borderColor)
        XCTAssertNil(ReminderWallpaperSettings.load(from: defaults)?.scribbleFrame?.fillColor)
    }

    func testMigratingLegacyScribbleTintKeepsItIndependentOfText() throws {
        let suite = "wallpaper-scribble-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var legacy = ReminderWallpaperSettings()
        legacy.tintScribble = true
        legacy.textColor = .init(.magenta)
        legacy.textOpacity = 0.6
        try ReminderWallpaperSettings.save(legacy, to: defaults)

        var settings = try XCTUnwrap(ReminderWallpaperSettings.load(from: defaults))
        XCTAssertEqual(settings.scribbleColor, legacy.textColor)
        XCTAssertEqual(settings.scribbleOpacity, 0.6)
        settings.textColor = .init(.cyan)
        settings.textOpacity = 0.2
        try ReminderWallpaperSettings.save(settings, to: defaults)
        XCTAssertEqual(ReminderWallpaperSettings.load(from: defaults)?.scribbleColor, legacy.textColor)
        XCTAssertEqual(ReminderWallpaperSettings.load(from: defaults)?.scribbleInk?.cgColor.alpha, 0.6)
    }

    private var solidSettings: ReminderWallpaperSettings {
        var settings = ReminderWallpaperSettings()
        settings.background = .solid
        settings.firstColor = .init(.black)
        return settings
    }

    private typealias Pixel = (red: UInt8, green: UInt8, blue: UInt8, y: Int)

    private func bounds(of image: CGImage, requireMatch: Bool = true, matching: (Pixel) -> Bool) throws -> CGRect {
        let stride = image.width * 4
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                                              bitsPerComponent: 8, bytesPerRow: stride,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var bounds = CGRect.null
        for y in 0..<image.height {
            for x in 0..<image.width {
                let index = y * stride + x * 4
                if matching((data[index], data[index + 1], data[index + 2], y)) {
                    bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        if requireMatch { XCTAssertFalse(bounds.isNull) }
        return bounds
    }
}
