import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication, .serialized) struct LayoutWheelGlassContentTests {

    enum CentreState: CaseIterable {
        case rest, name, tag, parent, child, unavailable, unavailableTag
    }

    enum LensAppearance: CaseIterable {
        case nativeDark, solidDark, solidLight
        var scheme: ColorScheme { self == .solidLight ? .light : .dark }
        var glass: Bool { self == .nativeDark }
    }

}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
