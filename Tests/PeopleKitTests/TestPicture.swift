import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

/// Made-up pictures that look different from each other.
enum TestPicture {
    static func data(_ number: UInt8, side: Int = 64, quality: Double = 1) -> Data {
        #if canImport(ImageIO)
        var random = SeededGenerator(seed: UInt64(number))
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for row in 0..<8 { for column in 0..<8 {
            context.setFillColor(CGColor(gray: .random(in: 0...1, using: &random), alpha: 1))
            context.fill(CGRect(x: column * side / 8, y: row * side / 8, width: side / 8, height: side / 8))
        } }
        let result = NSMutableData(), target = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(target)
        return result as Data
        #else
        return Data(repeating: number, count: 64)
        #endif
    }
}

#if canImport(ImageIO)
import Testing
@testable import PeopleKit

struct PhotoImageTests {
    @Test func keepsASmallSquare() throws {
        let photo = try #require(PreparedPhoto(TestPicture.data(1, side: 2000)))
        let image = try #require(PhotoImage.read(photo.data, side: 4000))
        #expect(image.width == 512 && image.height == 512)
        #expect(PreparedPhoto(Data("not a picture".utf8)) == nil)
    }

    @Test func knowsAPictureAgain() throws {
        func look(_ data: Data) throws -> String { try #require(PreparedPhoto(data)).look }
        for number in UInt8(0)..<20 {
            let original = try look(TestPicture.data(number, side: 800))
            #expect(Photo.isSame(original, try look(TestPicture.data(number, side: 320, quality: 0.5))))
            #expect(!Photo.isSame(original, try look(TestPicture.data(number + 100, side: 800))))
        }
    }
}
#endif
