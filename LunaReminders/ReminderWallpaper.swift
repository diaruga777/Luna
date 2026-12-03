import EventKit
import UIKit

@MainActor
enum ReminderWallpaper {
    static var deviceScreen: UIScreen {
        // A background Shortcuts run may have no window scene. In that case the
        // app process’s main screen is the only available built-in display.
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.screen.traitCollection.userInterfaceIdiom == UIDevice.current.userInterfaceIdiom })?.screen
            ?? UIScreen.main
    }

    static func make(listName: String?, store: ReminderStore) async throws -> Data {
        try await store.requireAccess()
        return try await make(list: store.list(named: listName), store: store, screen: deviceScreen)
    }

    static func make(list: EKCalendar, store: ReminderStore, screen: UIScreen) async throws -> Data {
        let name = list.title
        let reminders = try await store.reminders(in: list)
        let titles = reminders.filter { !$0.isCompleted }.sorted(by: ReminderOrder.due).compactMap(\.title)
        let pixelSize = screen.nativeBounds.size
        let portraitPixels = CGSize(width: min(pixelSize.width, pixelSize.height),
                                    height: max(pixelSize.width, pixelSize.height))
        return try render(listName: name, titles: titles, pixels: portraitPixels)
    }

    static func render(listName: String, titles: [String], pixels: CGSize) throws -> Data {
        guard pixels.width > 0, pixels.height > 0 else { throw ReminderProblem.wallpaperFailed }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: pixels, format: format).image { renderer in
            let context = renderer.cgContext
            let baseWidth: CGFloat = 400
            let scale = pixels.width / baseWidth
            let height = pixels.height / scale
            context.scaleBy(x: scale, y: scale)
            let frame = CGRect(x: 0, y: 0, width: baseWidth, height: height)
            context.setFillColor(RemindersStyle.night.cgColor)
            context.fill(frame)
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: [RemindersStyle.night.cgColor, RemindersStyle.deepTeal.cgColor,
                                                  RemindersStyle.night.cgColor] as CFArray,
                                         locations: [0, 0.68, 1]) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: baseWidth * 0.7, y: height), options: [])
            }

            // Leave room for the Lock Screen clock/widgets above and controls
            // below. Notifications and custom clock layouts can use that space.
            let top = height * 0.34
            let bottom = height * 0.85
            let margin: CGFloat = 31
            let width = baseWidth - margin * 2
            let ink = UIColor(white: 0.96, alpha: 1)
            let secondary = RemindersStyle.mint
            draw(listName, in: CGRect(x: margin, y: top, width: width, height: 40),
                 font: RemindersStyle.heading(33), color: ink)
            let divider = secondary.withAlphaComponent(0.25)
            divider.setFill()
            context.fill(CGRect(x: margin, y: top + 48, width: width, height: 1))

            var y = top + 58
            if titles.isEmpty {
                draw(String(localized: "All caught up"), in: CGRect(x: margin, y: y + 10, width: width, height: 26),
                     font: .systemFont(ofSize: 17), color: secondary)
                return
            }
            let rowHeight: CGFloat = 42
            let capacity = max(0, Int((bottom - y) / rowHeight))
            let visibleCount = titles.count > capacity ? max(0, capacity - 1) : titles.count
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
            let symbol = UIImage(systemName: RemindersStyle.completionSymbol(false), withConfiguration: symbolConfig)?
                .withTintColor(secondary, renderingMode: .alwaysOriginal)
            for title in titles.prefix(visibleCount) {
                symbol?.draw(in: CGRect(x: margin, y: y + 9, width: 19, height: 19))
                draw(title, in: CGRect(x: margin + 31, y: y + 8, width: width - 31, height: 26),
                     font: .systemFont(ofSize: 19, weight: .medium), color: ink)
                context.setFillColor(divider.cgColor)
                context.fill(CGRect(x: margin + 31, y: y + rowHeight - 1, width: width - 31, height: 0.5))
                y += rowHeight
            }
            if visibleCount < titles.count {
                let count = titles.count - visibleCount
                draw(String(localized: "+\(count) more"), in: CGRect(x: margin, y: y + 8, width: width, height: 24),
                     font: .systemFont(ofSize: 15, weight: .medium), color: secondary)
            }
        }
        guard let data = image.pngData() else { throw ReminderProblem.wallpaperFailed }
        return data
    }

    private static func draw(_ string: String, in rect: CGRect, font: UIFont, color: UIColor) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (string as NSString).draw(in: rect, withAttributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style
        ])
    }
}
