import AppKit
import SwiftUI
import Testing
@testable import BetterTileApp

// TEMPORARY diagnostics for the macOS 26 CI runner (dark selection contrast). Prints only; removed before hand-back.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct ZZCIDarkProbeTests {
    private func rgba(_ color: NSColor?) -> String {
        guard let c = color?.usingColorSpace(.sRGB) else { return "nil" }
        return String(format: "(%.3f %.3f %.3f a%.3f)", c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
    }

    private func resolved(_ color: Color, dark: Bool) -> String {
        var out = "?"
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            out = rgba(NSColor(color).usingColorSpace(.sRGB))
        }
        return out
    }

    @Test(arguments: [false, true]) func printDarkSelectionDiagnostics(dark: Bool) throws {
        let ws = NSWorkspace.shared
        print("CIPROBE os=\(ProcessInfo.processInfo.operatingSystemVersionString) dark=\(dark) rt=\(ws.accessibilityDisplayShouldReduceTransparency) contrast=\(ws.accessibilityDisplayShouldIncreaseContrast) app=\(NSApp.effectiveAppearance.name.rawValue) scroller=\(NSScroller.preferredScrollerStyle.rawValue)")
        for (name, color) in [("floatingGlass", SettingsColor.floatingGlass), ("floatingShadow", SettingsColor.floatingShadow),
                              ("listPanelTint", SettingsColor.listPanelTint), ("groupFill", SettingsColor.groupFill),
                              ("content", SettingsColor.content), ("group", SettingsColor.group),
                              ("window", Color(nsColor: .windowBackgroundColor)), ("controlBg", Color(nsColor: .controlBackgroundColor))] {
            print("CIPROBE token dark=\(dark) \(name)=\(resolved(color, dark: dark))")
        }
        let shape = RoundedRectangle.settings(SettingsRadius.tile)
        let swatches: [(String, AnyView)] = [
            ("panel", AnyView(Color.clear)),
            ("fill", AnyView(shape.fill(SettingsColor.floatingGlass))),
            ("fillShadow", AnyView(shape.fill(SettingsColor.floatingGlass).shadow(color: SettingsColor.floatingShadow, radius: 4, y: 2))),
            ("floatingGlass", AnyView(Color.clear.settingsFloatingGlass(shape))),
            ("navigation", AnyView(Color.clear.settingsSelection(.navigation, isSelected: true, in: shape))),
            ("whiteFill", AnyView(shape.fill(Color.white.opacity(0.13)))),
        ]
        let stack = VStack(spacing: 0) {
            ForEach(Array(swatches.enumerated()), id: \.offset) { _, item in
                item.1.frame(width: 80, height: 30).padding(10)
            }
        }
        .background(SettingsColor.listPanelTint)
        .settingsGroupSurface(Rectangle())
        let host = try SettingsSnapshotHost(stack, dark: dark, width: 100, height: 300, fitHeight: false)
        defer { host.close() }
        host.settle()
        let bitmap = try host.render()
        let scale = Double(bitmap.pixelsWide) / host.view.bounds.width
        let renderer = ImageRenderer(content: stack.frame(width: 100).background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 2
        let image = renderer.cgImage.map { NSBitmapImageRep(cgImage: $0) }
        for (index, item) in swatches.enumerated() {
            let y = 10.0 + 50.0 * Double(index) + 15
            let cached = bitmap.colorAt(x: Int(50 * scale), y: Int(y * scale))
            let rendered = image?.colorAt(x: 100, y: Int(y * 2))
            print("CIPROBE swatch dark=\(dark) \(item.0) cached=\(rgba(cached)) renderer=\(rgba(rendered))")
        }
    }
}
