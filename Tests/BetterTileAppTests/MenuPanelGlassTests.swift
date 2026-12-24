import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor private func menuGlassDescendant<T: NSView>(_ root: NSView, of type: T.Type) -> T? {
    if let match = root as? T { return match }
    let content = (root as? NSGlassEffectView)?.contentView.map { [$0] } ?? []
    for child in root.subviews + content {
        if let match = menuGlassDescendant(child, of: type) { return match }
    }
    return nil
}

@MainActor private func menuGlassViews<T: NSView>(_ root: NSView, of type: T.Type) -> [T] {
    let content = (root as? NSGlassEffectView)?.contentView.map { [$0] } ?? []
    return ((root as? T).map { [$0] } ?? []) + (root.subviews + content).flatMap { menuGlassViews($0, of: type) }
}

@MainActor private func menuPanelSettle(_ window: NSWindow) {
    turnNativeRunLoop(layout: window.contentView)
}

@MainActor private func menuPanelNextTurn() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor struct MenuPanelGlassTests {

    @Test(arguments: [false, true])
    func menuAndSettingsPopupsShareTheAppAppearanceFloor(dark: Bool) throws {
        _ = NSApplication.shared
        let previous = NSApp.appearance
        // Simulate the opposite system appearance, then apply the app appearance to each window.
        NSApp.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
        let menu = MenuPanelController(rootView: Color.clear.frame(width: 332, height: 100),
                                       appearance: .init(), presentWindow: { _ in })
        let settings = SettingsPickerController(content: NSView(), size: NSSize(width: 430, height: 520),
                                                appearance: .init(), onDismiss: {})
        defer {
            menu.dismiss(); menu.panel.close(); settings.panel.close()
            NSApp.appearance = previous
        }
        let appAppearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
        for window in [menu.panel, settings.panel] {
            window.appearance = appAppearance
        }
        for host in [menu.glass, settings.glass] {
            let backing = host.backing
            backing.popupLaunchArguments = { ["BetterTile", "-BetterTilePopupDarkPlateFloor", "0.47"] }
            backing.displayOptions = { (false, false) }
            for (strength, slider) in [(0.0, 0.0), (0.5, 0.11), (1.0, 0.22)] {
                host.overlayAppearance = .init(strength: strength)
#if DEBUG
                let expected = max(dark ? 0.47 : 0.20, slider)
#else
                let expected = max(dark ? 0.35 : 0.20, slider)
#endif
                #expect(backing.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == (dark ? .darkAqua : .aqua))
                #expect(backing.plateOpacity == expected)
                #expect(abs(Double(try #require(backing.plate.layer?.backgroundColor?.alpha)) - expected) < 0.001)
            }
            for options in [(true, false), (false, true)] {
                backing.displayOptions = { options }
                backing.refreshAppearance()
                #expect(backing.plateOpacity == 1 && !backing.showsGlass)
            }
            backing.displayOptions = { (false, false) }
            host.overlayAppearance = .init(useLiquidGlass: false)
            #expect(backing.plateOpacity == 1)
        }
    }

    @Test(arguments: [false, true])
    func appAppearanceOverridesTheOppositeSystemAppearance(appDark: Bool) throws {
        _ = NSApplication.shared
        let original = NSApp.appearance
        defer { NSApp.appearance = original }
        let app = try #require(NSAppearance(named: appDark ? .darkAqua : .aqua))
        let system = try #require(NSAppearance(named: appDark ? .aqua : .darkAqua))
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let content = MenuPanelContent(model: model) { MenuAppearanceProbe() } notice: { EmptyView() }
        let controller = MenuPanelController(rootView: content, appearance: .init(), presentWindow: { _ in })
        defer { controller.dismiss(); controller.panel.close() }
        // Simulate a menu-bar window retaining the opposite macOS appearance.
        controller.panel.appearance = system
        NSApp.appearance = app
        controller.show(relativeTo: NSRect(x: 600, y: 800, width: 24, height: 24),
                        visibleFrame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        menuPanelSettle(controller.panel)
        let backing = controller.glass.backing
        backing.displayOptions = { (false, false) }
        backing.refreshAppearance()
        let expected: NSAppearance.Name = appDark ? .darkAqua : .aqua
        #expect(controller.panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected)
        #expect(backing.glass.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected)
        let controls = try #require(backing.popupContent)
        let segment = try #require(menuGlassDescendant(controls, of: MenuPanelModeControl.self))
        #expect(segment.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected)
        let probe = try #require(menuGlassViews(controls, of: NSTextField.self).first { $0.identifier?.rawValue == "appearance-probe" })
        #expect(probe.stringValue == (appDark ? "dark" : "light"))
        #expect(probe.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected)
        var expectedPlate: CGColor?
        app.performAsCurrentDrawingAppearance {
            expectedPlate = NSColor.windowBackgroundColor.withAlphaComponent(appDark ? 0.35 : 0.20).cgColor
        }
        #expect(backing.plate.layer?.backgroundColor == expectedPlate)
        #expect(!controller.panel.isVisible && !controller.panel.isKeyWindow, Comment(rawValue: keyWindowDiagnostics(controller.panel)))
    }

    @Test func statusItemToggleOutsideClickAndEscapeCloseThePanelOffscreen() throws {
        _ = NSApplication.shared
        var presentations = 0, dismissals = 0
        let controller = MenuPanelController(rootView: Text("Menu").frame(width: 332, height: 300), appearance: .init(),
            presentWindow: { _ in presentations += 1 }, onDismiss: { dismissals += 1 })
        defer { controller.dismiss(); controller.panel.close() }
        let anchor = NSRect(x: 600, y: 800, width: 24, height: 24)
        let screen = NSRect(x: 0, y: 0, width: 1200, height: 800)
        controller.toggle(relativeTo: anchor, visibleFrame: screen)
        #expect(controller.isShown && presentations == 1)
        controller.toggle(relativeTo: anchor, visibleFrame: screen)
        #expect(!controller.isShown && dismissals == 1)
        controller.toggle(relativeTo: anchor, visibleFrame: screen)
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: controller.panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53))
        #expect(controller.route(escape) == nil)
        #expect(!controller.isShown && dismissals == 2)
        controller.show(relativeTo: anchor, visibleFrame: screen)
        controller.panel.cancelOperation(nil)
        #expect(!controller.isShown && dismissals == 3)
        controller.show(relativeTo: anchor, visibleFrame: screen)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        #expect(controller.route(click, isOverStatusItem: true) === click)
        #expect(controller.isShown)
        #expect(controller.route(click, isExcludedWindow: true) === click)
        #expect(controller.isShown)
        #expect(controller.route(click) === click)
        #expect(!controller.isShown && dismissals == 4)
        controller.dismiss()
        #expect(dismissals == 4)
        #expect(controller.panel.animationBehavior == .none)
        #expect(!controller.panel.isVisible && !controller.panel.isKeyWindow, Comment(rawValue: keyWindowDiagnostics(controller.panel)))
    }

    enum HighlightExit: CaseIterable { case outsideClick, escape, toggle, programmatic, cancel }

    @Test func nativeStatusButtonActionsToggleAndRestoreTheClosedState() async throws {
        _ = NSApplication.shared
        let item = NSStatusBar.system.statusItem(withLength: 0)
        item.autosaveName = nil
        item.isVisible = false
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try #require(item.button)
        MenuPanelStatusButton.configure(button)
        let anchor = NSRect(x: 600, y: 1056, width: 24, height: 24)
        let visible = NSRect(x: 0, y: 0, width: 1920, height: 1056)
        let controller = MenuPanelController(rootView: Text("Menu"), appearance: .init(), presentWindow: { _ in },
            onShow: { MenuPanelStatusButton.setPanelShown(true, on: button) },
            onDismiss: { MenuPanelStatusButton.setPanelShown(false, on: button) })
        defer { controller.dismiss(); controller.panel.close() }
        let target = MenuPanelStatusAction { controller.toggle(relativeTo: anchor, visibleFrame: visible) }
        button.target = target
        button.action = #selector(MenuPanelStatusAction.invoke)
        // Dispatch the real control's action without entering system menu-bar tracking.
        #expect(button.sendAction(button.action, to: target))
        await menuPanelNextTurn()
        #expect(controller.isShown && button.state == .on)
        // Dispatch the real control's action without entering system menu-bar tracking.
        #expect(button.sendAction(button.action, to: target))
        await menuPanelNextTurn()
        #expect(!controller.isShown && button.state == .off)
        // Also clear a native tracking state when a programmatic/context close finds no panel.
        button.state = .on
        MenuPanelStatusButton.setPanelShown(false, on: button)
        #expect(button.state == .off && !button.isHighlighted)
    }

    @Test func globalStatusMouseDownThenMouseUpClosesANonKeyPanelExactlyOnce() async throws {
        _ = NSApplication.shared
        var presentations = 0, dismissals = 0
        let controller = MenuPanelController(rootView: Text("Menu").frame(width: 332, height: 300), appearance: .init(),
            presentWindow: { _ in presentations += 1 }, onDismiss: { dismissals += 1 })
        defer { controller.dismiss(); controller.panel.close() }
        let anchor = NSRect(x: 600, y: 1056, width: 24, height: 24)
        let visible = NSRect(x: 0, y: 0, width: 1920, height: 1056)
        controller.show(relativeTo: anchor, visibleFrame: visible)
        #expect(controller.isShown && !controller.panel.isKeyWindow, Comment(rawValue: keyWindowDiagnostics(controller.panel)))
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        // A non-key status click can reach the global monitor before the button's mouse-up action.
        controller.routeGlobalMouseDown(down, isOverStatusItem: true)
        #expect(controller.isShown)
        controller.toggle(relativeTo: anchor, visibleFrame: visible) // Status button's mouse-up action.
        await menuPanelNextTurn()
        #expect(!controller.isShown && presentations == 1 && dismissals == 1)
        controller.show(relativeTo: anchor, visibleFrame: visible)
        controller.routeGlobalMouseDown(down, isOverStatusItem: false)
        #expect(!controller.isShown && dismissals == 2)
    }

    @Test func escapePassesThroughForSettingsOrSetupWithoutDismissingThePanel() throws {
        _ = NSApplication.shared
        let controller = MenuPanelController(rootView: Text("Menu").frame(width: 332, height: 300), appearance: .init(),
            presentWindow: { _ in })
        defer { controller.dismiss(); controller.panel.close() }
        controller.show(relativeTo: NSRect(x: 600, y: 1056, width: 24, height: 24),
                        visibleFrame: NSRect(x: 0, y: 0, width: 1920, height: 1056))
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(controller.route(event, isExcludedWindow: true) === event)
        #expect(controller.isShown)
        #expect(controller.route(event) == nil)
        #expect(!controller.isShown)
    }

    @Test func panelIsAnchoredAndClampedInsideTheVisibleFrame() {
        let screen = NSRect(x: -1440, y: 80, width: 1440, height: 900)
        for x in [-1430.0, -720.0, -20.0] {
            let anchor = NSRect(x: x, y: 1000, width: 24, height: 24)
            let frame = MenuPanelController<Text>.frame(height: 600, anchor: anchor, visibleFrame: screen)
            #expect(frame.width == 332 && frame.height == 600)
            #expect(frame.minX >= screen.minX + 8 && frame.maxX <= screen.maxX - 8)
            #expect(frame.minY >= screen.minY + 8 && frame.maxY <= screen.maxY - 4)
            #expect(frame.maxY <= anchor.minY - 4)
            if x == -720 { #expect(frame.midX == anchor.midX) }
        }
    }

}

private struct MenuAppearanceProbe: NSViewRepresentable {
    @Environment(\.colorScheme) private var scheme
    func makeNSView(context: Context) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.identifier = NSUserInterfaceItemIdentifier("appearance-probe")
        label.textColor = .labelColor
        return label
    }
    func updateNSView(_ view: NSTextField, context: Context) {
        view.stringValue = scheme == .dark ? "dark" : "light"
    }
}

@MainActor private final class MenuPanelStatusAction: NSObject {
    let action: () -> Void
    init(action: @escaping () -> Void) { self.action = action }
    @objc func invoke() { action() }
}
