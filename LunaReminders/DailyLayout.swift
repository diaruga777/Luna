import UIKit

/// Daily entries share a single scale so long definitions preserve the chosen size ratio.
@MainActor
struct DailyLayout {
    private typealias Settings = ReminderWallpaperSettings
    private static let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    private struct Block {
        let text: NSAttributedString
        let height: CGFloat
    }

    private let heading: Block?
    private let body: Block
    private let gap: CGFloat

    init(_ entry: String, in bounds: CGRect, settings: ReminderWallpaperSettings) throws {
        let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ReminderProblem.emptyText }
        let isWord = (settings.dailyBlurb?.source ?? .wordOfDay) == .wordOfDay
        // Only the word feed uses a blank line as a separator. Custom entries can contain paragraphs.
        let separator = isWord ? text.range(of: "\n\n") : nil
        let title = separator.map { String(text[..<$0.lowerBound]) }
        let content = separator.map { String(text[$0.upperBound...]) } ?? text
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = settings.noteAlignment?.textAlignment ?? .center
        func block(_ string: String, header: Bool, scale: CGFloat) -> Block {
            let size = (header ? settings.headerSize : settings.fontSize * 1.25) * scale
            let font = settings.typeface.font(size, weight: header ? .semibold : .medium, heading: header)
            let value = NSAttributedString(string: string, attributes: [
                .font: font, .foregroundColor: header ? settings.dailyHeaderColor.uiColor : settings.textInk,
                .paragraphStyle: paragraph
            ])
            let rect = value.boundingRect(with: CGSize(width: bounds.width, height: .greatestFiniteMagnitude),
                                          options: Self.options, context: nil)
            return Block(text: value, height: ceil(rect.height))
        }
        var low = 1
        var high = 100
        var best: (Block?, Block, CGFloat)?
        while low <= high {
            let step = (low + high) / 2
            let scale = CGFloat(step) / 100
            let top = title.map { block($0, header: true, scale: scale) }
            let main = block(content, header: title == nil, scale: scale)
            let spacing = max(8, 16 * scale)
            if (top?.height ?? 0) + main.height + spacing * 4 <= bounds.height {
                best = (top, main, spacing)
                low = step + 1
            } else {
                high = step - 1
            }
        }
        guard let best else { throw ReminderProblem.textTooLong }
        (heading, body, gap) = best
    }

    func draw(in bounds: CGRect, context: CGContext, settings: ReminderWallpaperSettings) {
        let height = (heading?.height ?? 0) + 2 * gap + body.height + (heading == nil ? 0 : gap)
        var y = bounds.midY - height / 2
        if settings.background == .photo {
            context.setShadow(offset: CGSize(width: 0, height: 1), blur: 5,
                              color: UIColor.black.withAlphaComponent(0.75).cgColor)
        }
        func drawText(_ block: Block) {
            let rect = CGRect(x: bounds.minX, y: y, width: bounds.width, height: block.height)
            block.text.draw(with: rect, options: Self.options, context: nil)
            y += block.height + gap
        }
        if let heading { drawText(heading) }
        drawDivider(at: y, in: bounds, context: context, settings: settings)
        y += gap
        drawText(body)
        drawDivider(at: y, in: bounds, context: context, settings: settings)
    }

    private func drawDivider(at y: CGFloat, in rect: CGRect, context: CGContext, settings: Settings) {
        let style = settings.dailyDivider ?? .diamond
        let x = rect.midX
        context.setFillColor(settings.accentColor.uiColor.cgColor)
        let inset = style == .straight ? CGFloat.zero : 14
        let length = rect.width / 2 - inset
        context.fill(CGRect(x: rect.minX, y: y - 0.6, width: length, height: 1.2))
        context.fill(CGRect(x: x + inset, y: y - 0.6, width: length, height: 1.2))
        switch style {
        case .straight: break
        case .diamond:
            context.move(to: CGPoint(x: x, y: y - 5))
            context.addLine(to: CGPoint(x: x + 4, y: y))
            context.addLine(to: CGPoint(x: x, y: y + 5))
            context.addLine(to: CGPoint(x: x - 4, y: y))
            context.fillPath()
        case .dots:
            for offset: CGFloat in [-7, 0, 7] {
                let radius: CGFloat = offset == 0 ? 2.5 : 1.5
                context.fillEllipse(in: CGRect(x: x + offset - radius, y: y - radius,
                                               width: 2 * radius, height: 2 * radius))
            }
        }
    }
}
