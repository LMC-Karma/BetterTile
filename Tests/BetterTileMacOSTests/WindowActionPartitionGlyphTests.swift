import AppKit
import SwiftUI
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication, .serialized) struct WindowActionPartitionGlyphTests {

    @Test func templateRenderingKeepsTopAndBottomInTheRightRows() throws {
        for (action, glyph) in WindowActionPartitionGlyph.actions where glyph.rows == 2 {
            let size: CGFloat = 24, scale: CGFloat = 2
            let canvas = WindowActionPartitionGlyph.canvasSize(pointSize: size, weight: .regular)
            let drawing = glyph.drawing(pointSize: size, weight: .regular, displayScale: scale)
            let renderer = ImageRenderer(content: LayoutWheelActionGlyph(action: action, tint: .black, fontSize: size, weight: .regular)
                .frame(width: canvas.width, height: canvas.height))
            renderer.scale = scale
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            for (index, cell) in drawing.cells.enumerated() {
                let alpha = try #require(bitmap.colorAt(x: Int(cell.midX * scale), y: Int(cell.midY * scale))).alphaComponent
                let target = index == glyph.row * 3 + glyph.firstColumn
                #expect(target ? alpha > 0.99 : alpha < 0.01, "\(action), cell \(index), alpha \(alpha)")
            }
        }
    }

}
