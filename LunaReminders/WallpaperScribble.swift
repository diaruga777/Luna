import UIKit

/// Keeps the input framing so artwork made on a square canvas stays where it was drawn.
struct WallpaperScribble {
    let image: UIImage
    let hasInkMask: Bool

    init(_ source: CGImage) {
        let scale = min(1, 1536 / CGFloat(max(source.width, source.height)))
        let width = max(1, Int(CGFloat(source.width) * scale))
        let height = max(1, Int(CGFloat(source.height) * scale))
        let bytesPerRow = width * 4
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: info),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else {
            image = UIImage(cgImage: source)
            hasInkMask = false
            return
        }
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Use the prevailing edge color. Strokes crossing one edge or corner must not become paper.
        let edge = (0...12).flatMap { index -> [Int] in
            let x = index * (width - 1) / 12 * 4
            let y = index * (height - 1) / 12 * bytesPerRow
            return [x, x + (height - 1) * bytesPerRow, y, y + (width - 1) * 4]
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
        func paperContribution(_ paper: Int, alpha: Int) -> Int {
            (paper * (255 - alpha) + 127) / 255
        }
        func inkCoverage(_ delta: Int, paper: Int) -> Int {
            // Near the ends of the channel range, a few levels of compression noise
            // should not turn into a nearly opaque pixel.
            let range = max(16, delta < 0 ? paper : 255 - paper)
            return (abs(delta) * 255 + range - 1) / range
        }
        for offset in stride(from: 0, to: bytesPerRow * height, by: 4) {
            let sourceAlpha = Int(bytes[offset + 3])
            let red = Int(bytes[offset]) + paperContribution(background.0, alpha: sourceAlpha)
            let green = Int(bytes[offset + 1]) + paperContribution(background.1, alpha: sourceAlpha)
            let blue = Int(bytes[offset + 2]) + paperContribution(background.2, alpha: sourceAlpha)
            let delta = (red - background.0, green - background.1, blue - background.2)
            if max(abs(delta.0), abs(delta.1), abs(delta.2)) <= threshold {
                bytes[offset] = 0
                bytes[offset + 1] = 0
                bytes[offset + 2] = 0
                bytes[offset + 3] = 0
                continue
            }

            // Recover the minimum ink coverage that could produce the observed pixel
            // over the paper, then subtract the paper in premultiplied RGB.
            let alpha = min(sourceAlpha, max(inkCoverage(delta.0, paper: background.0),
                                             inkCoverage(delta.1, paper: background.1),
                                             inkCoverage(delta.2, paper: background.2)))
            bytes[offset] = UInt8(max(0, min(alpha, red - paperContribution(background.0, alpha: alpha))))
            bytes[offset + 1] = UInt8(max(0, min(alpha, green - paperContribution(background.1, alpha: alpha))))
            bytes[offset + 2] = UInt8(max(0, min(alpha, blue - paperContribution(background.2, alpha: alpha))))
            bytes[offset + 3] = UInt8(alpha)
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

    static func clear() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    private static var file: URL { ReminderWallpaperPhoto.folder.appending(path: "Scribble.png") }
}
