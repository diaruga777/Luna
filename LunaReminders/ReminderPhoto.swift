import ImageIO
import UIKit

enum ReminderPhoto {
    static func jpeg(at url: URL) -> Data? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(jpeg)
    }

    static func jpeg(from data: Data) -> Data? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(jpeg)
    }

    private static func jpeg(_ source: CGImageSource) -> Data? {
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_920
        ] as CFDictionary) else { return nil }
        return UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.85)
    }
}
