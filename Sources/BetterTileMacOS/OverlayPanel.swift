import AppKit
import Synchronization

/// A borderless panel that stays exactly where BetterTile puts it.
///
/// AppKit moves a panel at the normal or floating level down when its top
/// edge enters the menu bar. It does this as the panel is ordered in, after
/// `setFrame` reported the requested frame. An overlay that follows a window
/// at the top of the screen then draws below that window: a Focus halo by its
/// whole margin and a Glide scene by the menu bar's height. A divider's glass
/// would draw below its handle.
@MainActor
class OverlayPanel: NSPanel {
    init(frame: NSRect = .zero, defer flag: Bool = true) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: flag)
        register()
    }

    /// The open overlays. A Glide still tells them from BetterTile's ordinary
    /// windows with this, because both can be at the normal level. The first
    /// still reads the list away from the main thread.
    nonisolated static var openNumbers: Set<CGWindowID> { open.withLock { $0 } }
    private nonisolated static let open = Mutex<Set<CGWindowID>>([])

    /// A deferred panel gets its number when it is first ordered in.
    private func register() {
        guard let number = CGWindowID(exactly: windowNumber), number > 0 else { return }
        Self.open.withLock { _ = $0.insert(number) }
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        register()
    }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        if place != .out { register() }
    }

    override func close() {
        if let number = CGWindowID(exactly: windowNumber) { Self.open.withLock { _ = $0.remove(number) } }
        super.close()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
