// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .settingsUI) struct PickerMaterialTests {
    @Test func eitherDisplayOptionMakesSearchOpaque() {
        #expect(PickerMaterial.searchOpacity(reduceTransparency: false, increaseContrast: false) < 1)
        #expect(PickerMaterial.searchOpacity(reduceTransparency: true, increaseContrast: false) == 1)
        #expect(PickerMaterial.searchOpacity(reduceTransparency: false, increaseContrast: true) == 1)
    }

    @Test func reducedMotionKeepsRowsVisibleUntilTheyReachThePinnedTitle() {
        let edge: CGFloat = 24
        let halfway = edge - PickerHeaderFade.distance / 2
        #expect(PickerHeaderFade.opacity(rowTop: halfway, headerHeight: edge, reduceMotion: false) == 0.5)
        #expect(PickerHeaderFade.opacity(rowTop: halfway, headerHeight: edge, reduceMotion: true) == 1)
        #expect(PickerHeaderFade.opacity(rowTop: edge - PickerHeaderFade.distance, headerHeight: edge, reduceMotion: true) == 0)
    }

    @Test(arguments: [false, true])
    func compactRowKeepsItsIconCenteredAndInColor(selected: Bool) throws {
        let row = PickerMaterialRow(selected: selected, action: {}) {
            Color(.sRGB, red: 1, green: 0, blue: 0)
        } content: {
            Text("Window")
        }
        .frame(width: 240)
        let view = NSHostingView(rootView: row)
        view.setFrameSize(view.fittingSize)
        #expect(view.bounds.height == 32)
        let window = OffscreenTestWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = bitmap.pixelsWide / 240
        func pixel(_ x: Int, _ y: Int) throws -> NSColor {
            try #require(bitmap.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB))
        }
        // Allow for the display profile when converting the rendered red to sRGB.
        let icon = try pixel(8, 4)
        #expect(icon.redComponent > 0.9 && icon.greenComponent < 0.3 && icon.blueComponent < 0.3)
        #expect(try pixel(31, 27) == icon)
        #expect(try pixel(7, 4) != icon)
        #expect(try pixel(31, 28) != icon)
    }
}
