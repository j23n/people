import Foundation

/// Which part of a picture becomes someone's photo: a square that can be moved
/// and made smaller, but never leaves the picture.
public struct PhotoFrame: Equatable, Sendable {
    /// The picture's, in pixels.
    public let size: CGSize
    /// 1 shows as much as fits.
    public private(set) var zoom: CGFloat = 1
    private var center: CGPoint

    public static let most: CGFloat = 5

    /// Starts in the middle.
    public init(_ size: CGSize) {
        self.size = size
        center = CGPoint(x: size.width / 2, y: size.height / 2)
    }

    /// From the picture's top left.
    public var square: CGRect {
        let side = min(size.width, size.height) / zoom
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    /// Moves the square over the picture, by pixels of it.
    public mutating func move(x: CGFloat, y: CGFloat) {
        let half = min(size.width, size.height) / zoom / 2
        center = CGPoint(x: min(max(center.x + x, half), size.width - half), y: min(max(center.y + y, half), size.height - half))
    }

    public mutating func zoom(to new: CGFloat) {
        zoom = min(max(new, 1), Self.most)
        // Near the edge, it has to give way.
        move(x: 0, y: 0)
    }
}
