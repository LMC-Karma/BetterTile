import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication) struct SettingsStyleTokenTests {

}

@MainActor @Suite(.appTestApplication, .serialized) struct SettingsStyleBehaviorTests {

    /// Tabbing through an untouched field keeps the stored value, even when the field shows it rounded.
    @Test func anUntouchedNumberFieldCommitsNothing() {
        var edit = SettingsNumberFieldEdit()
        edit.show(12.4, fractionDigits: 0)
        #expect(edit.text == "12")
        #expect(edit.commit(current: 12.4, in: 0 ... 40, fractionDigits: 0) == nil)
        // Typing the text it already shows is not an edit either.
        edit.type("12")
        #expect(edit.commit(current: 12.4, in: 0 ... 40, fractionDigits: 0) == nil)
    }

    /// Return commits once; the focus loss that follows commits nothing more, so the clamped value is not
    /// rounded a second time.
    @Test func returnThenFocusLossCommitsOnce() {
        var edit = SettingsNumberFieldEdit()
        edit.show(5, fractionDigits: 0)
        edit.type("20")
        #expect(edit.commit(current: 5, in: 1 ... 13.6, fractionDigits: 0) == 13.6)
        #expect(edit.text == "14")
        #expect(!edit.isEdited)
        #expect(edit.commit(current: 13.6, in: 1 ... 13.6, fractionDigits: 0) == nil)
        // A new edit after the commit is committed again.
        edit.type("3")
        #expect(edit.commit(current: 13.6, in: 1 ... 13.6, fractionDigits: 0) == 3)
    }

    /// The owner can reject a committed value or keep another one. The field then shows the value the owner
    /// kept, even when nothing changed, so a rejected entry never stays on screen.
    @Test func aRejectedOrAdjustedCommitShowsTheKeptValue() {
        var edit = SettingsNumberFieldEdit()
        edit.show(40, fractionDigits: 0)
        edit.type("0")
        var stored = 40.0
        edit.commit(current: stored, in: 0 ... 100, fractionDigits: 0) { _ in stored }
        #expect(edit.text == "40")
        #expect(!edit.isEdited)
        edit.type("99")
        edit.commit(current: stored, in: 0 ... 100, fractionDigits: 0) { typed in stored = min(typed, 80); return stored }
        #expect(stored == 80)
        #expect(edit.text == "80")
    }

    @Test func typedNumbersAreClampedAndShownAsKept() {
        let range = 1.0 ... 40.0
        #expect(SettingsNumberField.commit("12", current: 5, in: range, fractionDigits: 0) == (12, "12"))
        // Out of range: the field shows the clamped value, not the typed text.
        #expect(SettingsNumberField.commit("500", current: 40, in: range, fractionDigits: 0) == (40, "40"))
        #expect(SettingsNumberField.commit("-3", current: 5, in: range, fractionDigits: 0) == (1, "1"))
        // Not a number: the value is kept and shown again.
        #expect(SettingsNumberField.commit("abc", current: 7, in: range, fractionDigits: 0) == (7, "7"))
        #expect(SettingsNumberField.commit("", current: 7, in: range, fractionDigits: 0) == (7, "7"))
        // The value is rounded to the digits the field shows.
        #expect(SettingsNumberField.commit("12.6", current: 5, in: range, fractionDigits: 0) == (13, "13"))
        #expect(SettingsNumberField.commit(" 0.125 ", current: 0.5, in: 0 ... 1, fractionDigits: 2).value == 0.13)
    }

}

@MainActor private final class FrameRecord {
    var frames: [String: CGRect] = [:]
}

private extension View {
    func recordFrame(_ name: String, in record: FrameRecord) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            MainActor.assumeIsolated { record.frames[name] = frame }
        }
    }
}

@MainActor private func accessibilityElements(_ root: NSObject) -> [NSObject] {
    var seen: Set<ObjectIdentifier> = []
    func walk(_ object: NSObject) -> [NSObject] {
        guard seen.insert(ObjectIdentifier(object)).inserted else { return [] }
        let children = [#selector(NSAccessibilityProtocol.accessibilityChildren),
                        #selector(NSAccessibilityProtocol.accessibilityChildrenInNavigationOrder)].flatMap { selector -> [NSObject] in
            guard object.responds(to: selector) else { return [] }
            return object.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? []
        }
        return [object] + children.flatMap(walk)
    }
    return walk(root)
}

@MainActor private func string(_ object: NSObject, _ selector: Selector) -> String? {
    guard object.responds(to: selector) else { return nil }
    return object.perform(selector)?.takeUnretainedValue() as? String
}

@MainActor private func role(_ object: NSObject) -> String? {
    string(object, #selector(NSAccessibilityProtocol.accessibilityRole))
}

/// Offline snapshots of the Settings design-system components and of each settings page.
///
/// A plain test run renders one component sample as a smoke test. Set `BT_SNAPSHOT_DIR` to write
/// PNGs for the full matrix: light and dark, the content width of a 980 pt window and of a wide window,
/// and, for Window Layout, Liquid Glass on and off.
@MainActor @Suite(.appTestApplication, .serialized) struct SettingsStyleSnapshotTests {
    nonisolated static let snapshotDirectory = ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"]
    /// Detail widths beside the 210 pt sidebar in a 980 pt window and in a 1280 pt window.
    nonisolated static let contentWidths: [Double] = [770, 1070]

    struct Variant: CustomTestStringConvertible {
        var dark: Bool, width: Double
        var testDescription: String { "\(dark ? "dark" : "light") \(Int(width))" }
    }

    nonisolated static let componentVariants: [Variant] = snapshotDirectory == nil
        ? [Variant(dark: false, width: 770)]
        : [false, true].flatMap { dark in contentWidths.map { Variant(dark: dark, width: $0) } }

    enum Page: String, CaseIterable {
        case general, windowLayout, snapZones, menuBar, layoutWheel, applicationRules
    }

    private func pageView(_ page: Page, model: BetterTileModel) -> AnyView {
        switch page {
        case .general:
            AnyView(SettingsTestFactory.makeGeneralSettingsPage(
                model: model, openSetup: {}, search: "", openShortcuts: {}, openSnapZones: {}
            ))
        case .windowLayout: AnyView(WindowLayoutSettings(model: model))
        case .snapZones: AnyView(ZoneSettings(model: model))
        case .menuBar: AnyView(MenuBarSettings(model: model))
        case .layoutWheel: AnyView(LayoutWheelSettings(model: model))
        case .applicationRules: AnyView(ApplicationRuleSettings(model: model))
        }
    }

    private func write(_ bitmap: NSBitmapImageRep, name: String) throws {
        guard let directory = Self.snapshotDirectory else { return }
        let folder = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    }
}

/// Hosts a SwiftUI view in a borderless window so it can render offline. Page snapshot tests share it.
@MainActor struct SettingsSnapshotHost {
    let view: NSHostingView<AnyView>
    let window: NSWindow

    /// - Parameter fitHeight: Shrinks the window to the view's fitting height (at least 200 pt).
    /// - Parameter settleFixedHeight: Set to false when the caller waits for the required controls to appear.
    init(_ content: some View, dark: Bool, width: Double, height: Double = 1600, fitHeight: Bool = true,
         settleFixedHeight: Bool = true) throws {
        _ = NSApplication.shared
        let rooted = content
            .frame(width: width)
            .frame(maxHeight: fitHeight ? nil : height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
        view = NSHostingView(rootView: AnyView(rooted))
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.appearance = appearance
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window = OffscreenTestWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.isReleasedWhenClosed = false
        window.contentView = view
        if fitHeight || settleFixedHeight { settle() }
        if fitHeight {
            let fitted = view.fittingSize.height
            if fitted > 0, fitted < height {
                window.setContentSize(NSSize(width: width, height: max(200, fitted)))
                view.frame = NSRect(origin: .zero, size: window.contentLayoutRect.size)
                settle()
            }
        }
    }

    /// Several layout passes with the run loop turning between them, so `.task` and geometry work land.
    func settle() {
        turnNativeRunLoop(layout: view)
    }

    func render() throws -> NSBitmapImageRep {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        let appearance = view.appearance ?? NSAppearance.currentDrawing()
        appearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        return bitmap
    }

    func close() {
        window.close()
    }
}

