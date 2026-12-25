import AppKit
import BetterTileCore
import BetterTileTestSupport
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor private final class WeakResource<T: AnyObject> {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor
struct ResourceLifecycleTests {

    @Test func disconnectedDisplaysReleaseAutomaticResultPillsAfter100Connections() async throws {
        _ = NSApplication.shared
        let system = FakeAppWindowSystem()
        let model = makeModel(system: system)
        defer { model.shutdown() }
        var controllers: [WeakResource<ResultPillController>] = []
        var panels: [WeakResource<ResourcePillPanel>] = []
        model.resultPillFactory = {
            let panel = ResourcePillPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: true)
            let controller = ResultPillController(panel: panel)
            controllers.append(WeakResource(controller))
            panels.append(WeakResource(panel))
            return controller
        }
        let runtime = try #require(model.displayTriggerRuntime)
        for index in 0..<100 {
            let display = DisplaySnapshot(id: DisplayID(rawValue: "connection-\(index)"),
                frame: BTRect(x: 12000, y: 0, width: 1000, height: 800),
                visibleFrame: BTRect(x: 12000, y: 0, width: 1000, height: 800))
            system.availableDisplays = [system.mainDisplay, display]
            runtime.notice(.init(title: "Apply cancelled", kind: .warning, displayID: display.id, actions: []))
            system.availableDisplays = [system.mainDisplay]
            model.handleApplicationTopologyChange()
        }
        await Task.yield()
        let retained = controllers.filter { $0.value != nil }.count
        let presented = panels.filter { $0.value?.presented == true }.count
        print("PERF automatic pills after 100 disconnected displays: retained=\(retained) presented=\(presented)")
        #expect(retained == 0)
        #expect(presented == 0)
    }

    @Test func settingsPickerReleasesControllersAndContentAfter100Presentations() async {
        _ = NSApplication.shared
        let parent = OffscreenTestWindow(contentRect: NSRect(x: 12000, y: 0, width: 980, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: true)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        var controllers: [WeakResource<SettingsPickerController>] = []
        var contents: [WeakResource<NSView>] = []
        for _ in 0..<100 {
            autoreleasepool {
                let content = NSView()
                let controller = SettingsPickerController(content: content, size: NSSize(width: 430, height: 480),
                                                          appearance: .init(), onDismiss: {})
                controllers.append(WeakResource(controller))
                contents.append(WeakResource(content))
                controller.present(over: parent)
                controller.dismiss()
            }
        }
        await Task.yield()
        #expect(controllers.allSatisfy { $0.value == nil })
        #expect(contents.allSatisfy { $0.value == nil })
        #expect(parent.childWindows?.isEmpty != false)
        #expect(parent.contentView?.subviews.isEmpty == true)
    }

    @Test func aMenuPanelInUseStaysWhenTheIdleWaitRunsOut() async {
        let clock = ManualClock()
        let holder = MenuPanelHolder<Text>(idle: IdleRelease(clock: clock.clock))
        var finish: [@MainActor () -> Void] = []
        func show() {
            let controller = holder.panel ?? MenuPanelController(rootView: Text("Panel"), appearance: .init(),
                presentWindow: { _ in }, onDidClose: { _ in holder.didClose(canOpenAgain: true) },
                reduceMotion: { true }, animate: { finish.append($1) })
            holder.panel = controller
            controller.show(relativeTo: NSRect(x: 12500, y: 800, width: 24, height: 24),
                            visibleFrame: NSRect(x: 12000, y: 0, width: 1200, height: 800))
        }
        func animationEnds() { let ended = finish; finish = []; ended.forEach { $0() } }

        show()
        let first = holder.panel
        holder.releaseIfClosed()
        #expect(holder.panel?.phase == .opening)
        animationEnds()
        holder.releaseIfClosed()
        #expect(holder.panel?.phase == .shown)
        first?.dismiss()
        holder.releaseIfClosed()
        #expect(holder.panel?.phase == .closing)
        animationEnds()
        await clock.waitForSleepers(count: 1)

        // Open again before the minute ends. The old wait runs out while the panel shows.
        clock.advance(by: .seconds(59))
        show()
        animationEnds()
        clock.advance(by: .seconds(2))
        for _ in 0..<50 { await Task.yield() }
        #expect(holder.panel === first && first?.phase == .shown)
    }

    @Test(arguments: [true, false]) func aClosedMenuPanelLetsGoOfItsWindow(canOpenAgain: Bool) async {
        let clock = ManualClock()
        let holder = MenuPanelHolder<Text>(idle: IdleRelease(clock: clock.clock))
        weak var panel: NSPanel?
        autoreleasepool {
            let controller = MenuPanelController(rootView: Text("Panel"), appearance: .init(), presentWindow: { _ in },
                onDidClose: { _ in holder.didClose(canOpenAgain: canOpenAgain) }, reduceMotion: { true }, animate: { $1() })
            holder.panel = controller
            panel = controller.panel
            controller.show(relativeTo: NSRect(x: 12500, y: 800, width: 24, height: 24),
                            visibleFrame: NSRect(x: 12000, y: 0, width: 1200, height: 800))
            controller.dismiss()
        }
        #expect((holder.panel != nil) == canOpenAgain, "Without its icon the panel goes at once")
        if canOpenAgain {
            await clock.waitForSleepers(count: 1)
            clock.advance(by: .seconds(60))
        }
        #expect(await waitFor { holder.panel == nil && panel == nil })
        #expect(clock.pendingSleepCount == 0, "Nothing repeats at rest")
    }
}

/// Records presentation without ordering a window on the user's displays.
@MainActor private final class ResourcePillPanel: NSPanel {
    var presented = false
    override func orderFrontRegardless() { presented = true }
    override func orderOut(_ sender: Any?) { presented = false }
    override func setFrame(_ frameRect: NSRect, display flag: Bool) { super.setFrame(frameRect, display: false) }
}
