import UIKit

/// Keeps the input framing so artwork made on a square canvas stays where it was drawn.
struct WallpaperScribble {
    let image: UIImage
    let hasInkMask: Bool

    init(_ source: CGImage) {
        let scale = min(1, 1536 / CGFloat(max(source.width, source.height)))
        let width = max(1, Int(CGFloat(source.width) * scale))
        let height = max(1, Int(CGFloat(source.height) * scale))
        let stride = width * 4
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: stride, space: colorSpace, bitmapInfo: info),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else {
            image = UIImage(cgImage: source)
            hasInkMask = false
            return
        }
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Use the prevailing edge color. Strokes crossing one edge or corner must not become paper.
        let edge = (0...12).flatMap { index -> [Int] in
            let x = index * (width - 1) / 12 * 4
            let y = index * (height - 1) / 12 * stride
            return [x, x + (height - 1) * stride, y, y + (width - 1) * 4]
        }
        if edge.filter({ bytes[$0 + 3] < 24 }).count >= edge.count * 3 / 4 {
            image = UIImage(cgImage: source)
            hasInkMask = true
            return
        }
        func distance(_ left: Int, _ right: Int) -> Int {
            max(abs(Int(bytes[left]) - Int(bytes[right])),
                abs(Int(bytes[left + 1]) - Int(bytes[right + 1])),
                abs(Int(bytes[left + 2]) - Int(bytes[right + 2])))
        }

        let opaque = edge.filter { bytes[$0 + 3] >= 245 }
        guard let paper = opaque.first(where: { candidate in
            opaque.filter { distance($0, candidate) <= 12 }.count >= edge.count * 3 / 4
        }) else {
            image = UIImage(cgImage: source)
            hasInkMask = false
            return
        }

        let background = (Int(bytes[paper]), Int(bytes[paper + 1]), Int(bytes[paper + 2]))
        let isUniform = opaque.filter { distance($0, paper) <= 2 }.count >= edge.count * 3 / 4
        let threshold = isUniform ? 2 : 8
        let feather = isUniform ? 7 : 30
        let channelValue: (Int, Int, Int) -> UInt8 = { source, paper, alpha in
            UInt8(max(0, min(alpha, source - (paper * (255 - alpha) + 127) / 255)))
        }
        for pixel in 0..<(width * height) {
            let offset = pixel * 4
            let red = Int(bytes[offset])
            let green = Int(bytes[offset + 1])
            let blue = Int(bytes[offset + 2])
            let difference = max(abs(red - background.0), abs(green - background.1), abs(blue - background.2))
            // Despeckle nearly flat paper and feather partially covered edge pixels.
            let alpha = min(255, max(0, (difference - threshold) * 255 / feather))
            if alpha < 255 {
                bytes[offset] = channelValue(red, background.0, alpha)
                bytes[offset + 1] = channelValue(green, background.1, alpha)
                bytes[offset + 2] = channelValue(blue, background.2, alpha)
                bytes[offset + 3] = UInt8(alpha)
            }
        }
        if let masked = context.makeImage() {
            image = UIImage(cgImage: masked)
            hasInkMask = true
        } else {
            image = UIImage(cgImage: source)
            hasInkMask = false
        }
    }

    func draw(in rect: CGRect, ink: UIColor?, context: CGContext) {
        guard let ink else {
            image.draw(in: rect)
            return
        }
        if hasInkMask {
            image.withTintColor(ink, renderingMode: .alwaysOriginal).draw(in: rect)
        } else {
            // Preserve tonal detail when an imported image has no separable paper background.
            context.saveGState()
            context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
            image.draw(in: rect)
            context.setBlendMode(.color)
            context.setFillColor(ink.cgColor)
            context.fill(rect)
            image.draw(in: rect, blendMode: .destinationIn, alpha: 1)
            context.endTransparencyLayer()
            context.restoreGState()
        }
    }

    static func load() -> Self? { ReminderWallpaperPhoto.downsample(file).map(Self.init) }

    static func save(_ data: Data) throws {
        try FileManager.default.createDirectory(at: ReminderWallpaperPhoto.folder, withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static var file: URL { ReminderWallpaperPhoto.folder.appending(path: "Scribble.png") }
}
