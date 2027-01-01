import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// The menu panel's raised surfaces: colour tokens, the controls plate, action tiles and the
/// Settings, Help and Quit row.
@MainActor @Suite(.appTestApplication, .serialized) struct MenuChromeTests {

    @Test func theSettingsHelpAndQuitButtonsEachRunTheirCallbackOnce() throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        var settings = 0
        var quits = 0
        var helps: [NSView] = []
        let panel = try HostedPanel(MenuPanelContent(
            model: model, openSetup: {}, openSettings: { settings += 1 }, openHelp: { helps.append($0) }, quit: { quits += 1 }
        ) { EmptyView() } notice: { EmptyView() })
        defer { panel.close() }
        #expect(AXProbe.press(try #require(panel.button(labelled: "Settings"))))
        #expect(settings == 1 && helps.isEmpty && quits == 0)
        let help = try #require(panel.button(labelled: "Help"))
        #expect(AXProbe.press(help))
        // The menu opens below the button itself.
        let anchor = try #require(helps.first), frame = anchor.convert(anchor.bounds, to: nil)
        #expect(helps.count == 1 && anchor.window === panel.window && panel.window.convertToScreen(frame) == AXProbe.frame(help))
        #expect(AXProbe.press(try #require(panel.button(labelled: "Quit"))))
        #expect(settings == 1 && helps.count == 1 && quits == 1)
    }

    // MARK: Rendering helpers

    private func appearance(dark: Bool) throws -> NSAppearance {
        try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
    }

    private func bitmap(dark: Bool, increased: Bool = false, @ViewBuilder _ content: () -> some View) throws -> NSBitmapImageRep {
        _ = NSApplication.shared
        let previous = NSApp.appearance
        let appearance = try appearance(dark: dark)
        NSApp.appearance = appearance
        defer { NSApp.appearance = previous }
        let view = content()
            .padding(6)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\._colorSchemeContrast, increased ? .increased : .standard)
        var result: NSBitmapImageRep?
        appearance.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            result = renderer.cgImage.map(NSBitmapImageRep.init(cgImage:))
        }
        return try #require(result)
    }

}

/// `MenuPanelContent` in an offscreen window, for accessibility and geometry reads.
@MainActor private struct HostedPanel {
    let view: NSHostingView<AnyView>
    let window: NSWindow

    init(_ content: some View) throws {
        _ = NSApplication.shared
        view = NSHostingView(rootView: AnyView(content
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.accessibilityEnabled, true)))
        let size = view.fittingSize
        view.frame = NSRect(origin: .zero, size: size)
        window = OffscreenTestWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        turnNativeRunLoop(layout: view)
    }

    func close() { window.close() }

    func button(labelled title: String) -> NSObject? {
        AXProbe.all(under: view).first {
            AXProbe.role($0) == NSAccessibility.Role.button.rawValue && AXProbe.label($0) == title
        }
    }
}

/// SwiftUI's accessibility nodes answer the informal accessibility methods without conforming to
/// `NSAccessibilityProtocol` in Swift, so tests call those methods by selector.
@MainActor enum AXProbe {
    static func children(of object: NSObject) -> [NSObject] {
        [#selector(NSAccessibilityProtocol.accessibilityChildren),
         #selector(NSAccessibilityProtocol.accessibilityChildrenInNavigationOrder)].flatMap { selector -> [NSObject] in
            guard object.responds(to: selector) else { return [] }
            return object.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? []
        }
    }

    static func all(under root: NSObject) -> [NSObject] {
        var seen: Set<ObjectIdentifier> = []
        func collect(_ object: NSObject) -> [NSObject] {
            guard seen.insert(ObjectIdentifier(object)).inserted else { return [] }
            return [object] + children(of: object).flatMap(collect)
        }
        return collect(root)
    }

    static func string(_ object: NSObject, _ selector: Selector) -> String? {
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? String
    }

    static func label(_ object: NSObject) -> String { string(object, #selector(NSAccessibilityProtocol.accessibilityLabel)) ?? "" }
    static func role(_ object: NSObject) -> String? { string(object, #selector(NSAccessibilityProtocol.accessibilityRole)) }

    static func frame(_ object: NSObject) -> NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Call = @convention(c) (NSObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Call.self)(object, selector)
    }

    static func isEnabled(_ object: NSObject) -> Bool {
        let selector = #selector(NSAccessibilityProtocol.isAccessibilityEnabled)
        guard object.responds(to: selector) else { return false }
        typealias Call = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Call.self)(object, selector)
    }

    @discardableResult static func press(_ object: NSObject) -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Call = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Call.self)(object, selector)
    }
}
