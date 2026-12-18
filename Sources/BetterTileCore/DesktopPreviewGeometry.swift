import Foundation

/// Projects top-left logical window frames on one display into a small preview canvas.
///
/// The whole display is aspect-fitted and centered in a canvas whose origin is (0, 0).
/// Window frames are clipped to the display before projection. The caller owns any
/// stroke or inset. Invalid geometry gives `nil` instead of a partial result.
public struct DesktopPreviewGeometry: Equatable, Sendable {
    /// The display rectangle in top-left logical points.
    public let display: BTRect
    /// The display's projected rectangle in the canvas.
    public let displayFrame: BTRect
    /// Canvas points per display point.
    public let scale: Double

    public init?(display: BTRect, canvas: BTSize) {
        guard Self.isValid(display),
              canvas.width.isFinite, canvas.height.isFinite,
              canvas.width > 0, canvas.height > 0
        else { return nil }
        let scale = min(canvas.width / display.size.width, canvas.height / display.size.height)
        let width = display.size.width * scale
        let height = display.size.height * scale
        guard scale.isFinite, scale > 0, width > 0, height > 0 else { return nil }
        self.display = display
        self.scale = scale
        displayFrame = BTRect(
            x: (canvas.width - width) / 2,
            y: (canvas.height - height) / 2,
            width: width,
            height: height
        )
    }

    /// The window's visible part in canvas points, or `nil` when it does not overlap the display.
    public func frame(for window: BTRect) -> BTRect? {
        guard Self.isValid(window), let clipped = window.intersection(display) else { return nil }
        let minX = displayFrame.minX + (clipped.minX - display.minX) * scale
        let minY = displayFrame.minY + (clipped.minY - display.minY) * scale
        let maxX = displayFrame.minX + (clipped.maxX - display.minX) * scale
        let maxY = displayFrame.minY + (clipped.maxY - display.minY) * scale
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite,
              maxX > minX, maxY > minY
        else { return nil }
        return BTRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// A finite rectangle with a positive size whose far edges do not overflow.
    private static func isValid(_ rect: BTRect) -> Bool {
        rect.size.width > 0 && rect.size.height > 0
            && rect.minX.isFinite && rect.minY.isFinite
            && rect.maxX.isFinite && rect.maxY.isFinite
            && rect.size.width.isFinite && rect.size.height.isFinite
    }
}
