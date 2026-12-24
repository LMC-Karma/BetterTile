import AppKit
import Foundation
import SwiftUI
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

/// A missing symbol renders as a blank sector at runtime and never fails a
/// build, so the whole mapping is resolved against the installed SF Symbols.
@Test(.macOSTestApplication) func everyWheelSymbolResolvesOnThisSystem() {
    var names = WindowAction.allCases.map(\.layoutWheelSymbolName)
    names.append(LayoutWheelSlot.empty.symbolName)
    names.append(LayoutWheelSlot(command: .repairBento).symbolName)
    names.append(LayoutWheelSlot(command: .customZone(UUID())).symbolName)

    for name in names {
        let resolves = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        // This glyph is part of the macOS 26 design target but is absent from
        // older test hosts. LayoutWheelIcon supplies a deterministic diagram
        // fallback, so the app remains legible when the native glyph is absent.
        #expect(resolves || name == "inset.filled.center.rectangle",
                "SF Symbol \(name) is unavailable")
    }
}

/// Settings normalization already clears deleted zones, but the renderer can be
/// handed state mid-edit, so a stale identifier has to read as Empty too.
@Test(.macOSTestApplication) func legacyCustomZoneAndNoAssignmentBothRenderAsEmpty() {
    let deleted = LayoutWheelSlot(command: .customZone(UUID()))
    let unassigned = LayoutWheelSlot(command: nil)

    #expect(deleted == .empty)
    #expect(unassigned == .empty)
    #expect(deleted.isEmpty)
    #expect(!deleted.isAvailable)
}

/// Drawing and hit testing must not drift apart. Every drawn band midpoint has
/// to hit test to the ring it is drawn in, and the gaps must stay unselectable.
@Test(.macOSTestApplication) func drawnBandsAgreeWithHitTesting() {
    let metrics = LayoutWheelMetrics.standard
    let geometry = metrics.geometry

    for ring in LayoutWheelRing.allCases {
        let midpoint = (metrics.innerRadius(for: ring) + metrics.outerRadius(for: ring)) / 2
        let selection = geometry.selection(
            for: BTPoint(x: 0, y: -midpoint),
            levelCount: .two
        )
        #expect(selection == LayoutWheelSelection(ring: ring, sector: .top))
    }

    let deadBand = (geometry.innerRingOuterRadius + geometry.outerRingInnerRadius) / 2
    #expect(geometry.selection(for: BTPoint(x: 0, y: -deadBand), levelCount: .two) == nil)
    #expect(geometry.selection(
        for: BTPoint(x: 0, y: -geometry.hubRadius / 2),
        levelCount: .two
    ) == nil)
}

/// The drawn centre angles have to name the same sectors the pure geometry
/// picks, or a pointer would select a neighbour of the sector under it.
@Test(.macOSTestApplication) func drawnCenterAnglesMatchGeometrySectors() {
    let metrics = LayoutWheelMetrics.standard
    let radius = (metrics.geometry.hubRadius + metrics.geometry.innerRingOuterRadius) / 2

    for sector in LayoutWheelSector.allCases {
        let angle = sector.drawnCenterAngle.radians
        let vector = BTPoint(x: cos(angle) * radius, y: sin(angle) * radius)
        #expect(metrics.geometry.selection(for: vector, levelCount: .one)?.sector == sector)
    }
}

/// The wheel offers every placement action once. Show Tab Bar is a global
/// presentation command, available from shortcuts and the application menu.
@Test(.macOSTestApplication) func everyWindowPlacementActionStaysAssignableFromExactlyOneGroup() {
    let grouped = LayoutWheelActionGroup.groupedActions
    let placementActions = WindowAction.allCases.filter { $0 != .showTabBar }

    #expect(Set(grouped) == Set(placementActions))
    #expect(grouped.count == placementActions.count)
    #expect(!LayoutWheelActionGroup.all.contains { $0.actions.isEmpty })
}

/// Render the actual compact glyphs. Geometry-only checks miss blank Canvas
/// output and partitions whose strokes consume the selected cell at menu size.
@Test(.macOSTestApplication) @MainActor func compactActionGlyphsRemainVisibleAndDistinct() throws {
    for scale: CGFloat in [1, 2] {
        var sixthImages = Set<Data>()
        for action in WindowAction.allCases {
            let renderer = ImageRenderer(content:
                LayoutWheelActionGlyph(action: action, tint: .black, fontSize: 17)
                    .frame(width: 26, height: 22)
            )
            renderer.scale = scale
            let image = try #require(renderer.cgImage, "No rendered glyph for \(action)")
            let bitmap = NSBitmapImageRep(cgImage: image)
            var visiblePixels = 0
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { visiblePixels += 1 }
                }
            }
            #expect(visiblePixels > 12, "Glyph is blank or too faint: \(action)")
            if action.layoutWheelSymbolName == "square.grid.3x2.fill" {
                sixthImages.insert(try #require(bitmap.representation(using: .png, properties: [:])))
            }
        }
        #expect(sixthImages.count == 6, "Each sixth must identify a different selected cell")
    }
}

