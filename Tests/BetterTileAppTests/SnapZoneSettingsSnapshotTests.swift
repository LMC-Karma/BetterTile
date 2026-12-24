import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .serialized) struct SnapZoneSettingsSnapshotTests {
    nonisolated static let snapshotDirectory = ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"]

    enum State: String, CaseIterable {
        case standard, narrow, custom, reachLimit, maximumReach, minimum

        var activation: SnapZoneActivation {
            switch self {
            case .standard: SnapZonePreset.standard.activation
            case .narrow: SnapZonePreset.narrow.activation
            case .custom: .init(edge: 12, cornerExtension: 84)
            case .reachLimit: SnapZoneActivation(edge: 31, cornerExtension: 16).settingEdge(40)
            case .maximumReach: .init(edge: 40, cornerExtension: 160)
            case .minimum: .init(edge: 1, cornerExtension: 16)
            }
        }
    }

    struct Variant: CustomTestStringConvertible {
        var state: State
        var dark: Bool
        var width: Double
        var acknowledged: Bool
        var testDescription: String {
            "\(state.rawValue)-\(dark ? "dark" : "light")-\(Int(width))-\(acknowledged ? "acknowledged" : "notice")"
        }
    }

    nonisolated static var variants: [Variant] {
        guard snapshotDirectory != nil else {
            return [Variant(state: .standard, dark: false, width: 770, acknowledged: true)]
        }
        return State.allCases.flatMap { state in
            [false, true].flatMap { dark in
                [770.0, 980, 1280].flatMap { width in
                    [false, true].map { Variant(state: state, dark: dark, width: width, acknowledged: $0) }
                }
            }
        }
    }

    private func pageView(_ state: State, model: BetterTileModel) -> some View {
        ZoneSettings(model: model, showsCustomActivation: [.custom, .reachLimit, .maximumReach, .minimum].contains(state),
                     reachAdjustment: state == .reachLimit ? "Corner reach rose to 56 pt." : nil)
    }
}

struct SnapActivationScreenTests {

}

/// Lays out the real picture row and measures the drawn pictures, so a change in `PictureChoice`
/// padding cannot silently resize them.
@MainActor @Suite(.appTestApplication) struct SnapActivationChoicesLayoutTests {
    private final class Frames { var value: [CGRect] = [] }

}

/// Zone actions, the Activation area and the notices, on the real page.
@MainActor @Suite(.appTestApplication, .serialized) struct SnapZoneSettingsBehaviorTests {
    private final class Opened { var urls: [URL] = [] }

    @MainActor private struct Page {
        let model: BetterTileModel
        let host: SettingsSnapshotHost
        let opened: Opened

        init(_ configure: (inout BetterTileConfiguration) -> Void = { _ in }) throws {
            model = makeModel(system: FakeAppWindowSystem())
            model.updateConfiguration(configure)
            let opened = Opened()
            self.opened = opened
            // The page without its scroll view: an offscreen SwiftUI scroll view hides its buttons from
            // Accessibility on this SDK.
            let page = ZoneSettingsPage(model: model, showsCustomActivation: false, reachAdjustment: nil,
                                        openSystemSettings: { opened.urls.append($0) })
                .environment(\.accessibilityEnabled, true)
            host = try SettingsSnapshotHost(page, dark: false, width: 900, height: 1800, fitHeight: false)
        }

        func close() {
            host.close()
            model.shutdown()
        }

        func elements() -> [NSObject] { AXProbe.all(under: host.view) }

        func button(_ title: String) -> NSObject? {
            elements().first { AXProbe.role($0) == NSAccessibility.Role.button.rawValue && AXProbe.label($0) == title }
        }

        func shows(_ text: String) -> Bool {
            elements().contains { element in
                AXProbe.label(element) == text
                    || AXProbe.string(element, #selector(NSAccessibilityProtocol.accessibilityValue)) == text
            }
        }

        @discardableResult func press(_ title: String) throws -> Bool {
            let pressed = AXProbe.press(try #require(button(title), "No button “\(title)”"))
            host.settle()
            return pressed
        }
    }

    @Test func choosingAPresetStoresItsValuesAndCustomKeepsThem() throws {
        let page = try Page()
        defer { page.close() }
        #expect(page.button("Edge width") == nil, "Steppers stay hidden for a preset")
        #expect(try page.press("Narrow"))
        #expect(page.model.configuration.snapEdgeActivationDistance == 3)
        #expect(page.model.configuration.snapCornerActivationSize == 45)
        #expect(page.shows("Edge zones are 3 pt wide. Corner zones are 48 × 48 pt."))
        #expect(try page.press("Wide"))
        #expect(page.model.configuration.snapEdgeActivationDistance == 12)
        #expect(page.model.configuration.snapCornerActivationSize == 108)
        #expect(try page.press("Custom"))
        #expect(page.model.configuration.snapEdgeActivationDistance == 12)
        #expect(page.model.configuration.snapCornerActivationSize == 108)
        #expect(page.elements().contains { AXProbe.label($0) == "Edge width" })
        #expect(page.elements().contains { AXProbe.label($0) == "Corner reach" })
        #expect(page.shows("Side of each corner square. 28 to 172 pt at this edge width."))
        #expect(try page.press("Standard"))
        #expect(page.model.configuration.snapEdgeActivationDistance == 5)
        #expect(page.model.configuration.snapCornerActivationSize == 64)
        #expect(!page.elements().contains { AXProbe.label($0) == "Edge width" })
    }

    @Test func resetRestoresTheZoneActionsOnly() throws {
        let page = try Page {
            ZoneSettings.assign(.maximize, to: .bottom, in: &$0)
            ZoneSettings.assign(nil, to: .left, in: &$0)
            $0.snapEdgeActivationDistance = 12
            $0.snapCornerActivationSize = 108
            $0.snappingEnabled = false
        }
        defer { page.close() }
        #expect(!ZoneSettings.zoneActionsAreAtDefault(page.model.configuration))
        #expect(try page.press("Reset to Default"))
        #expect(ZoneSettings.zoneActionsAreAtDefault(page.model.configuration))
        #expect(page.model.configuration.snapAreaBindings == BetterTileConfiguration.defaultSnapAreaBindings)
        #expect(page.model.configuration.snapEdgeActivationDistance == 12)
        #expect(page.model.configuration.snapCornerActivationSize == 108)
        #expect(!page.model.configuration.snappingEnabled)
    }
}

@MainActor struct SnapZoneActionTests {
    @Test func assignSetsOneZoneAndNilDisablesIt() {
        var configuration = BetterTileConfiguration()
        ZoneSettings.assign(.leftThird, to: .left, in: &configuration)
        ZoneSettings.assign(nil, to: .topRight, in: &configuration)
        let actions = Dictionary(uniqueKeysWithValues: configuration.snapAreaBindings.map { ($0.area, $0.action) })
        #expect(actions[.left] == .leftThird)
        #expect(actions[.topRight] == .some(nil))
        #expect(actions[.topLeft] == .topLeftQuarter)
        #expect(configuration.snapAreaBindings.count == 8)
        #expect(!ZoneSettings.zoneActionsAreAtDefault(configuration))
        ZoneSettings.resetZoneActions(&configuration)
        #expect(ZoneSettings.zoneActionsAreAtDefault(configuration))
    }

}
