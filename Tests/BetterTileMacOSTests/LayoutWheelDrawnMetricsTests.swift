import AppKit
import Testing
import SwiftUI
@testable import BetterTileCore
@testable import BetterTileMacOS

@Suite(.macOSTestApplication) struct LayoutWheelDrawnMetricsTests {
    enum HoverCase: CaseIterable, Sendable {
        case customOne, customTwoInner, customTwoOuter, groupedTwoInner, groupedTwoOuter

        var configuration: LayoutWheelConfiguration {
            .init(style: self == .groupedTwoInner || self == .groupedTwoOuter ? .grouped : .custom,
                  levelCount: self == .customOne ? .one : .two)
        }
        var ring: LayoutWheelRing {
            self == .customTwoOuter || self == .groupedTwoOuter ? .outer : .inner
        }
        var bulge: Double { ring == .inner && self != .customOne ? 5 : 8 }
    }

    private func inputs() -> [LayoutWheelSceneInput] {
        [0.8, 1.0, 1.2].flatMap { scale in
            [(LayoutWheelStyle.custom, LayoutWheelLevelCount.one), (.custom, .two), (.grouped, .two)].map { style, level in
                var configuration = LayoutWheelConfiguration(style: style, levelCount: level)
                configuration.scale = scale
                return .init(configuration: configuration)
            }
        }
    }

    @Test func wellAndCancelCircleAgreeAtEverySize() {
        for input in inputs() {
            let drawn = LayoutWheelDrawnMetrics(input)
            let geometry = input.metrics.geometry(for: drawn.levelCount)
            #expect(abs(drawn.wellRadius - 32 * input.configuration.scale) < 0.0001)
            for sector in LayoutWheelSector.allCases {
                #expect(geometry.selection(for: drawn.point(radius: 31.9 * drawn.scale,
                    angle: sector.drawnCenterAngle.radians), levelCount: drawn.levelCount) == nil)
                #expect(geometry.selection(for: drawn.point(radius: 32.1 * drawn.scale,
                    angle: sector.drawnCenterAngle.radians), levelCount: drawn.levelCount)?.sector == sector)
            }
        }
    }

    /// Fills `path` with the nonzero rule into a 300-point bitmap and reads one pixel.
    private func filled(_ path: Path, x: Int, y: Int) -> Bool {
        guard let context = CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        context.setFillColor(gray: 1, alpha: 1)
        context.addPath(path.cgPath)
        context.fillPath(using: .winding)
        // Bitmap memory starts at the top row; user space starts at the bottom.
        let offset = (299 - y) * context.bytesPerRow + x
        return context.data.map { $0.load(fromByteOffset: offset, as: UInt8.self) > 127 } ?? false
    }
}
