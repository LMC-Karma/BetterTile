import Foundation

/// Decides how much memory one picture of a motion may use.
///
/// A picture stays at full resolution within the soft limit. A larger one is
/// taken at half resolution, a quarter of the bytes. When even that passes the
/// hard limit, the caller moves its windows instantly.
public struct WindowPictureBudget: Equatable, Sendable {
    public enum Resolution: Equatable, Sendable {
        case full
        case half

        /// The scale applied to each side of the picture.
        public var scale: Double { self == .full ? 1 : 0.5 }
    }

    /// A picture's size in device pixels.
    public struct PixelSize: Equatable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }

        /// A point size at a backing scale, rounded up to whole pixels.
        public init(width: Double, height: Double, scale: Double) {
            self.init(width: Self.pixels(width * scale), height: Self.pixels(height * scale))
        }

        private static func pixels(_ value: Double) -> Int {
            value.isFinite && value > 0 ? Int(min(value.rounded(.up), Double(maximumSide) + 1)) : 0
        }
    }

    public static let mebibyte = 1 << 20
    /// Pictures are 32-bit BGRA.
    public static let bytesPerPixel = 4
    /// No display or window is larger than this on one side.
    public static let maximumSide = 32_768

    /// A picture above this size is taken at half resolution.
    public var softLimit: Int
    /// No picture may be larger than this.
    public var hardLimit: Int

    public init(softLimit: Int = 64 * mebibyte, hardLimit: Int = 96 * mebibyte) {
        self.softLimit = max(0, softLimit)
        self.hardLimit = max(self.softLimit, hardLimit)
    }

    /// Nil when the size is not valid or even half resolution is too large.
    public func resolution(for picture: PixelSize) -> Resolution? {
        guard let full = Self.bytes(for: picture, at: .full),
              let half = Self.bytes(for: picture, at: .half) else { return nil }
        return full <= softLimit ? .full : half <= hardLimit ? .half : nil
    }

    /// The size to capture. Half resolution rounds up, so no side becomes zero.
    public static func pixelSize(_ size: PixelSize, at resolution: Resolution) -> PixelSize {
        guard resolution == .half else { return size }
        return PixelSize(width: (size.width + 1) / 2, height: (size.height + 1) / 2)
    }

    /// Nil for an empty picture or one larger than `maximumSide`.
    public static func bytes(for size: PixelSize, at resolution: Resolution) -> Int? {
        guard size.width > 0, size.height > 0,
              size.width <= maximumSide, size.height <= maximumSide else { return nil }
        let scaled = pixelSize(size, at: resolution)
        return scaled.width * scaled.height * bytesPerPixel
    }
}
