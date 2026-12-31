#if canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reads and draws pictures.
public enum PhotoImage {
    /// Enough for the largest one in the app, and for a contact.
    public static let side = 512

    /// A picture no larger than `side`, the right way up.
    public static func read(_ data: Data, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    static func prepare(_ data: Data, side: Int = side) -> PreparedPhoto? {
        // Twice the size, so that the middle of a wide one is still sharp.
        guard let image = read(data, side: side * 2) else { return nil }
        return prepare(image, in: PhotoFrame(CGSize(width: image.width, height: image.height)).square, side: side)
    }

    /// The part of a picture that is in `square`, counted from its top left.
    public static func prepare(_ image: CGImage, in square: CGRect, side: Int = side) -> PreparedPhoto? {
        guard let part = image.cropping(to: square.integral) else { return nil }
        let length = min(part.width, part.height)
        guard length > 0, let drawn = draw(part, min(length, side)), let look = look(drawn) else { return nil }
        let result = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, drawn, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(target) ? PreparedPhoto(data: result as Data, look: look) : nil
    }

    /// On white, where it's transparent.
    private static func draw(_ image: CGImage, _ side: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: side, height: side)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(all)
        context.interpolationQuality = .high
        context.draw(image, in: all)
        return context.makeImage()
    }

    /// Whether each of 8 by 8 places is brighter than the one to its right.
    private static func look(_ image: CGImage) -> String? {
        let (width, height) = (9, 8)
        var pixels = [UInt8](repeating: 0, count: width * height)
        let isDrawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        var bits: UInt64 = 0
        for row in 0..<height { for column in 0..<(width - 1) { bits = bits << 1 | (pixels[row * width + column] > pixels[row * width + column + 1] ? 1 : 0) } }
        return String(bits, radix: 16)
    }
}
#endif
