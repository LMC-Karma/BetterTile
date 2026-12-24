import Foundation
import Testing
@testable import BetterTileCore

private func near(_ lhs: BTRect?, _ rhs: BTRect) -> Bool {
    lhs?.approximatelyEquals(rhs, tolerance: 0.000_001) ?? false
}

@Test func anUltrawideDisplayIsCenteredVertically() throws {
    let preview = try #require(DesktopPreviewGeometry(
        display: BTRect(x: 0, y: 0, width: 5120, height: 1440), canvas: BTSize(width: 160, height: 100)
    ))
    #expect(preview.scale == 0.031_25)
    #expect(near(preview.displayFrame, BTRect(x: 0, y: 27.5, width: 160, height: 45)))
    #expect(near(preview.frame(for: BTRect(x: 2560, y: 0, width: 2560, height: 1440)),
                 BTRect(x: 80, y: 27.5, width: 80, height: 45)))
}

@Test func aPartlyOffscreenWindowIsClippedToTheDisplay() throws {
    let preview = try #require(DesktopPreviewGeometry(
        display: BTRect(x: 0, y: 0, width: 1600, height: 1000), canvas: BTSize(width: 160, height: 100)
    ))
    #expect(near(preview.frame(for: BTRect(x: 1200, y: -300, width: 1000, height: 600)),
                 BTRect(x: 120, y: 0, width: 40, height: 30)))
    #expect(near(preview.frame(for: BTRect(x: -500, y: -500, width: 3000, height: 3000)),
                 preview.displayFrame))
}

@Test func aDisplayWithANegativeOriginProjectsRelativeToItsOrigin() throws {
    let preview = try #require(DesktopPreviewGeometry(
        display: BTRect(x: -1440, y: -200, width: 1440, height: 900), canvas: BTSize(width: 144, height: 90)
    ))
    #expect(near(preview.frame(for: BTRect(x: -1000, y: -100, width: 500, height: 400)),
                 BTRect(x: 44, y: 10, width: 50, height: 40)))
    #expect(preview.frame(for: BTRect(x: 0, y: 0, width: 800, height: 600)) == nil)
}

