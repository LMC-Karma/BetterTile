import Foundation
import Testing
@testable import BetterTileCore

private func near(_ lhs: BTRect?, _ rhs: BTRect) -> Bool {
    lhs?.approximatelyEquals(rhs, tolerance: 0.000_001) ?? false
}

@Test func aCommonDisplayFillsAMatchingCanvas() throws {
    let preview = try #require(DesktopPreviewGeometry(
        display: BTRect(x: 0, y: 0, width: 1920, height: 1080), canvas: BTSize(width: 192, height: 108)
    ))
    #expect(near(preview.displayFrame, BTRect(x: 0, y: 0, width: 192, height: 108)))
    #expect(near(preview.frame(for: BTRect(x: 0, y: 0, width: 960, height: 1080)),
                 BTRect(x: 0, y: 0, width: 96, height: 108)))
    #expect(near(preview.frame(for: BTRect(x: 960, y: 540, width: 960, height: 540)),
                 BTRect(x: 96, y: 54, width: 96, height: 54)))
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

@Test func aPortraitDisplayIsCenteredHorizontally() throws {
    let preview = try #require(DesktopPreviewGeometry(
        display: BTRect(x: 0, y: 0, width: 1200, height: 1600), canvas: BTSize(width: 200, height: 100)
    ))
    #expect(near(preview.displayFrame, BTRect(x: 62.5, y: 0, width: 75, height: 100)))
    #expect(near(preview.frame(for: BTRect(x: 0, y: 800, width: 1200, height: 800)),
                 BTRect(x: 62.5, y: 50, width: 75, height: 50)))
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

@Test func exactEdgesMapToTheFittedRectAndTouchingWindowsAreHidden() throws {
    let display = BTRect(x: 100, y: 50, width: 2048, height: 1280)
    let preview = try #require(DesktopPreviewGeometry(display: display, canvas: BTSize(width: 256, height: 160)))
    #expect(preview.frame(for: display) == BTRect(x: 0, y: 0, width: 256, height: 160))
    #expect(preview.frame(for: BTRect(x: 2148, y: 50, width: 100, height: 100)) == nil)
    #expect(preview.frame(for: BTRect(x: 0, y: 50, width: 100, height: 100)) == nil)
    #expect(preview.frame(for: BTRect(x: 100, y: 1330, width: 100, height: 100)) == nil)
    #expect(preview.frame(for: BTRect(x: 100, y: -50, width: 100, height: 100)) == nil)
    #expect(preview.frame(for: BTRect(x: 2140, y: 1322, width: 8, height: 8))
        == BTRect(x: 255, y: 159, width: 1, height: 1))
}

@Test func invalidDisplaysAndCanvasesHaveNoPreview() {
    let display = BTRect(x: 0, y: 0, width: 1920, height: 1080)
    let canvas = BTSize(width: 160, height: 100)
    let huge = Double.greatestFiniteMagnitude
    let invalidDisplays = [
        BTRect(x: 0, y: 0, width: 0, height: 1080),
        BTRect(x: 0, y: 0, width: 1920, height: -1),
        BTRect(x: .nan, y: 0, width: 1920, height: 1080),
        BTRect(x: 0, y: 0, width: .infinity, height: 1080),
        BTRect(x: 0, y: -.infinity, width: 1920, height: 1080),
        BTRect(x: huge, y: 0, width: huge, height: 1080),
    ]
    for invalid in invalidDisplays {
        #expect(DesktopPreviewGeometry(display: invalid, canvas: canvas) == nil)
    }
    let invalidCanvases = [
        BTSize.zero,
        BTSize(width: -160, height: 100),
        BTSize(width: 160, height: .nan),
        BTSize(width: .infinity, height: 100),
    ]
    for invalid in invalidCanvases {
        #expect(DesktopPreviewGeometry(display: display, canvas: invalid) == nil)
    }
    #expect(DesktopPreviewGeometry(
        display: BTRect(x: 0, y: 0, width: huge, height: 1), canvas: BTSize(width: .leastNonzeroMagnitude, height: 1)
    ) == nil)
}

@Test func invalidWindowsHaveNoPreviewFrame() throws {
    let preview = try #require(DesktopPreviewGeometry(
        display: BTRect(x: 0, y: 0, width: 1600, height: 1000), canvas: BTSize(width: 160, height: 100)
    ))
    let huge = Double.greatestFiniteMagnitude
    let invalidWindows = [
        BTRect(x: 10, y: 10, width: 0, height: 100),
        BTRect(x: 10, y: 10, width: 100, height: -100),
        BTRect(x: .nan, y: 10, width: 100, height: 100),
        BTRect(x: 10, y: 10, width: .infinity, height: 100),
        BTRect(x: 10, y: huge, width: 100, height: huge),
        BTRect(x: 5000, y: 5000, width: 100, height: 100),
    ]
    for invalid in invalidWindows {
        #expect(preview.frame(for: invalid) == nil)
    }
}
