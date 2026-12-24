import CoreGraphics
import SwiftUI

/// The outline that Resize Preview, the focus effects and Glide give a window.
public enum WindowCorners {
    /// One value for every window: no public API reports the real one. On
    /// macOS 27.0.1, titled windows measured 16 with every toolbar style.
    /// macOS 26 rounds a window with a toolbar more, but Accessibility
    /// reports only that a toolbar exists: not its style, nor whether the app
    /// was built for the new corners. A guess from it could move the outline
    /// away from a window that matches now.
    public static let radius = 16.0

    /// macOS draws window corners with Core Animation's continuous curve,
    /// which starts further out than a circle does.
    static func outline(of rect: CGRect, radius: CGFloat) -> CGPath {
        RoundedRectangle(cornerRadius: max(0, radius), style: .continuous).path(in: rect).cgPath
    }
}
