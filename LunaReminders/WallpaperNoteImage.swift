import ImageIO
import UIKit

enum WallpaperNoteImage {
    static func load(fileURL: URL?, data: () -> Data) throws -> UIImage {
        let source = fileURL.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
            ?? CGImageSourceCreateWithData(data() as CFData, nil)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096
        ]
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ReminderProblem.invalidNoteImage
        }
        return UIImage(cgImage: try cropMargins(of: image))
    }

    private static func cropMargins(of image: CGImage) throws -> CGImage {
        // Sample at a bounded resolution. Keep the oriented source pixels for the final image.
        let scale = min(1, 640 / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * scale))
        let height = max(1, Int(CGFloat(image.height) * scale))
        let bytesPerRow = width * 4
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: bitmapInfo), let data = context.data else { return image }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)

        // Trim transparent margins or consistent paper color. Keep the original framing
        // when corners disagree, such as a photo of a page with a visible desk or shadows.
        let corners = [0, (width - 1) * 4, (height - 1) * bytesPerRow, height * bytesPerRow - 4]
        let isTransparent = corners.allSatisfy { pixels[$0 + 3] < 12 }
        let isFlat = corners.allSatisfy { offset in
            (0..<4).allSatisfy { channel in abs(Int(pixels[offset + channel]) - Int(pixels[channel])) < 12 }
        }
        guard isTransparent || isFlat else { return image }

        var left = width
        var top = height
        var right = -1
        var bottom = -1
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                let hasInk = isTransparent ? pixels[offset + 3] >= 12 : (0..<4).contains { channel in
                    abs(Int(pixels[offset + channel]) - Int(pixels[channel])) >= 18
                }
                if hasInk {
                    left = min(left, x)
                    top = min(top, y)
                    right = max(right, x)
                    bottom = max(bottom, y)
                }
            }
        }
        guard right >= left, bottom >= top else {
            if isTransparent { throw ReminderProblem.invalidNoteImage }
            return image
        }

        let xScale = CGFloat(image.width) / CGFloat(width)
        let yScale = CGFloat(image.height) / CGFloat(height)
        let padding = max(3, (max(right - left, bottom - top) + 19) / 20)
        let bounds = CGRect(x: CGFloat(left - padding) * xScale, y: CGFloat(top - padding) * yScale,
                            width: CGFloat(right - left + 1 + 2 * padding) * xScale,
                            height: CGFloat(bottom - top + 1 + 2 * padding) * yScale).integral
        let crop = bounds.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return image.cropping(to: crop) ?? image
    }
}
