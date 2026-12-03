import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication, .settingsUI) @MainActor struct SettingsFeedbackRowsTests {
    @Test(arguments: [false, true], [false, true])
    func twoLineRuleListRowsAre44Points(dark: Bool, reduceTransparency: Bool) async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        for index in 0..<6 {
            model.configuration.applicationRules.set(.excludeFromBento, for: "com.example.app-\(index)")
        }
        let host = try SettingsSnapshotHost(ApplicationRuleSettings(model: model)
                                                .environment(\._accessibilityReduceTransparency, reduceTransparency), dark: dark,
                                            width: 980, height: 640, fitHeight: false)
        defer { host.close() }
        func tables(in view: NSView) -> [NSTableView] {
            (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap { tables(in: $0) }
        }
        let table = try #require(tables(in: host.view).first { $0.numberOfRows == 6 })
        // The page looks up each rule's app after its first drawing. Until then a row is neutral and its summary is
        // the rule title, which can wrap. Measure the rows in their looked-up state.
        try await waitForSettingsUI("the looked-up rule rows", in: host.view) {
            (0..<table.numberOfRows).allSatisfy { table.rect(ofRow: $0).height == 44 }
        }
        for row in 0..<table.numberOfRows {
            #expect(table.rect(ofRow: row).height == 44)
        }
        // The rows hand the table its highlight style on the next main-queue turn.
        try await waitForSettingsUI("the native row highlight to be off", in: host.view) { table.selectionHighlightStyle == .none }
        let bitmap = try host.render()
        let selected = try #require(table.selectedRowIndexes.first)
        let other = selected == 0 ? 1 : 0
        let scale = CGFloat(bitmap.pixelsWide) / host.view.bounds.width
        func brightness(row index: Int, _ x: CGFloat) throws -> CGFloat {
            let row = table.convert(table.rect(ofRow: index), to: host.view)
            let point = x < 0 ? row.maxX + x : row.minX + x
            let color = try #require(bitmap.colorAt(x: Int(point * scale), y: Int(row.midY * scale))?.usingColorSpace(.deviceRGB))
            return (color.redComponent + color.greenComponent + color.blueComponent) / 3
        }
        // Native plain List selection would fill the whole row behind the inset glass pill, so the selected
        // row's edges must match an unselected row's.
        #expect(table.selectionHighlightStyle == .none)
        for x: CGFloat in [2, -2] {
            #expect(try abs(brightness(row: selected, x) - brightness(row: other, x)) < 0.02)
        }
        // The selected rule's pill must stand out from the list panel, light appearance included: inside the
        // pill, between its edge and the app icon, the selected row is brighter than an unselected row at the
        // same point. Comparing the same point keeps the panel's own shading across its width (its lit rim,
        // the table background) out of the measurement.
        let inside = SettingsSpacing.s2 + 6
        let pill = try brightness(row: selected, inside), panel = try brightness(row: other, inside)
        let contrast = pill - panel, edge = try brightness(row: selected, 2)
        #expect(contrast > 0.02, "The selection pill is \(contrast) brighter than the list panel (\(pill) against \(panel); row edge \(edge))")
    }
}
