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

    @Test(arguments: variants)
    func rendersEveryState(variant: Variant) throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.updateConfiguration {
            $0.snapEdgeActivationDistance = variant.state.activation.edge
            $0.snapCornerActivationSize = variant.state.activation.cornerExtension
            $0.macOSTilingRecommendationAcknowledged = variant.acknowledged
        }
        let host = try SettingsSnapshotHost(pageView(variant.state, model: model), dark: variant.dark,
                                            width: variant.width, height: 1400, fitHeight: false)
        defer { host.close() }
        let bitmap = try host.render()
        #expect(bitmap.pixelsWide >= Int(variant.width))
        #expect(bitmap.pixelsHigh >= 1400)
        #expect(model.configuration.snapEdgeActivationDistance == variant.state.activation.edge)
        #expect(model.configuration.snapCornerActivationSize == variant.state.activation.cornerExtension)
        guard let directory = Self.snapshotDirectory else { return }
        let folder = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent("snap-zones-\(variant.testDescription).png"))
    }

    private func pageView(_ state: State, model: BetterTileModel) -> some View {
        ZoneSettings(model: model, showsCustomActivation: [.custom, .reachLimit, .maximumReach, .minimum].contains(state),
                     reachAdjustment: state == .reachLimit ? "Corner reach rose to 56 pt." : nil)
    }
}

struct SnapActivationScreenTests {
    /// Each preset's picture draws larger edge bands and corner squares than the one before.
    @Test func presetPicturesGrowWithThePreset() {
        let bands = SnapZonePreset.allCases.map(SnapActivationScreen.bands(for:))
        for (smaller, larger) in zip(bands, bands.dropFirst()) {
            #expect(larger.edge > smaller.edge)
            #expect(larger.corner > smaller.corner)
        }
    }

    /// The note names a change only when the reach shown in whole points changed.
    @Test @MainActor func reachNoteFollowsTheShownNumber() {
        #expect(ZoneSettings.reachAdjustment(from: 19.6, to: 20) == nil)
        #expect(ZoneSettings.reachAdjustment(from: 20, to: 56) == "Corner reach rose to 56 pt.")
        #expect(ZoneSettings.reachAdjustment(from: 200, to: 172) == "Corner reach fell to 172 pt.")
    }

    /// The caption shows whole points, as the steppers do, even for a hand-edited fractional value.
    @Test @MainActor func captionNumbersMatchTheSteppers() {
        #expect(ZoneSettings.points(1.1) == "1")
        #expect(ZoneSettings.points(17.6) == "18")
        #expect(ZoneSettings.points(69) == "69")
    }
}

/// Lays out the real picture row and measures the drawn pictures, so a change in `PictureChoice`
/// padding cannot silently resize them.
@MainActor @Suite(.appTestApplication) struct SnapActivationChoicesLayoutTests {
    private final class Frames { var value: [CGRect] = [] }

    /// Each picture is 104 × 66 pt. Tiles are 8 pt apart, so with each tile's 4 pt padding the
    /// pictures are 16 pt apart.
    @Test func picturesAreOneHundredFourBySixtySixWithEightPointTileGaps() throws {
        let frames = Frames()
        let row = SnapActivationChoices(selectedPreset: .standard, choose: { _ in })
            .onPreferenceChange(SnapActivationPictureFrames.self) { frames.value = $0 }
        let host = NSHostingView(rootView: row)
        host.frame = CGRect(x: 0, y: 0, width: 600, height: 160)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        for _ in 0 ..< 20 where frames.value.count < 4 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01)) // real-time: lets AppKit run one layout pass so SwiftUI delivers the frame preference
        }
        let pictures = frames.value.sorted { $0.minX < $1.minX }
        try #require(pictures.count == 4, "Narrow, Standard, Wide and Custom")
        for picture in pictures {
            #expect(abs(picture.width - 104) < 0.5, "\(picture)")
            #expect(abs(picture.height - 66) < 0.5, "\(picture)")
        }
        for (left, right) in zip(pictures, pictures.dropFirst()) {
            #expect(abs(right.minX - left.maxX - 16) < 0.5, "Gap \(right.minX - left.maxX)")
        }
        #expect(SnapActivationScreen.rowWidth == CGFloat(472))
    }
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

    @Test func dismissHidesTheMacOSTilingNotice() throws {
        let page = try Page { $0.macOSTilingRecommendationAcknowledged = false }
        defer { page.close() }
        #expect(page.shows("macOS tiling also reacts to drags"))
        #expect(try page.press("Dismiss"))
        #expect(page.model.configuration.macOSTilingRecommendationAcknowledged)
        #expect(!page.shows("macOS tiling also reacts to drags"))
        #expect(page.opened.urls.isEmpty)
    }

    @Test func desktopAndDockOpensSystemSettingsAndKeepsTheNotice() throws {
        let page = try Page { $0.macOSTilingRecommendationAcknowledged = false }
        defer { page.close() }
        #expect(try page.press("Desktop & Dock…"))
        #expect(page.opened.urls == [ZoneSettings.desktopAndDockSettingsURL])
        #expect(ZoneSettings.desktopAndDockSettingsURL.absoluteString
            == "x-apple.systempreferences:com.apple.Desktop-Settings.extension")
        #expect(!page.model.configuration.macOSTilingRecommendationAcknowledged)
    }

    /// Both notices sit at the top of the page, above the Drag snapping row.
    @Test func noticesSitAboveDragSnapping() throws {
        let page = try Page {
            $0.macOSTilingRecommendationAcknowledged = false
            $0.snappingEnabled = false
        }
        defer { page.close() }
        let dismiss = AXProbe.frame(try #require(page.button("Dismiss")))
        let turnOn = AXProbe.frame(try #require(page.button("Turn On")))
        let firstZone = AXProbe.frame(try #require(page.button("Top Left Corner")))
        let dragSnapping = try #require(page.elements().first {
            AXProbe.label($0) == "Drag snapping" && AXProbe.role($0) != NSAccessibility.Role.staticText.rawValue
        })
        // Accessibility frames use screen coordinates, with y growing upward.
        #expect(dismiss.minY > turnOn.maxY)
        #expect(turnOn.minY > AXProbe.frame(dragSnapping).maxY)
        #expect(AXProbe.frame(dragSnapping).minY > firstZone.maxY)
    }

    @Test func turnOnEnablesDragSnappingAndHidesItsNotice() throws {
        let page = try Page {
            $0.macOSTilingRecommendationAcknowledged = true
            $0.snappingEnabled = false
        }
        defer { page.close() }
        #expect(page.shows("Drag snapping is off"))
        #expect(!page.shows("macOS tiling also reacts to drags"))
        #expect(try page.press("Turn On"))
        #expect(page.model.configuration.snappingEnabled)
        #expect(!page.shows("Drag snapping is off"))
    }

    /// Choosing a zone card shows that zone's title, placement and action pop-up.
    @Test func choosingAZoneShowsItsAction() throws {
        let page = try Page()
        defer { page.close() }
        #expect(page.shows("Window placement: Top Left Quarter"))
        #expect(try page.press("Top Edge"))
        #expect(page.shows("Top Edge"))
        #expect(page.shows("Window placement: Almost Maximize"))
        #expect(try page.press("Bottom Edge"))
        #expect(page.shows("Disabled"))
        #expect(!page.shows("Window placement: Almost Maximize"))
        // The monitor's own targets select too.
        #expect(try page.press("Select Right Edge"))
        #expect(page.shows("Window placement: Right Half"))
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

    /// Stored values that match no preset select Custom and show the steppers.
    @Test func valuesOutsideEveryPresetShowCustom() throws {
        let page = try Page {
            $0.snapEdgeActivationDistance = 8
            $0.snapCornerActivationSize = 70
        }
        defer { page.close() }
        #expect(page.elements().contains { AXProbe.label($0) == "Edge width" })
        #expect(page.shows("Edge zones are 8 pt wide. Corner zones are 78 × 78 pt."))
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

    /// Today's defaults: Bottom is Disabled, Top is Almost Maximize, corners are quarters.
    @Test func defaultsMatchToday() {
        let actions = Dictionary(uniqueKeysWithValues: BetterTileConfiguration.defaultSnapAreaBindings.map { ($0.area, $0.action) })
        let expected: [SnapArea: WindowAction?] = [
            .topLeft: .topLeftQuarter, .top: .almostMaximize, .topRight: .topRightQuarter,
            .left: .leftHalf, .right: .rightHalf, .bottomLeft: .bottomLeftQuarter,
            .bottom: nil, .bottomRight: .bottomRightQuarter,
        ]
        #expect(actions == expected)
    }

    /// The order of stored bindings does not make the zones look changed.
    @Test func defaultCheckIgnoresOrder() {
        var configuration = BetterTileConfiguration()
        configuration.snapAreaBindings.reverse()
        #expect(ZoneSettings.zoneActionsAreAtDefault(configuration))
    }

    /// An Edge width edit keeps corner reach inside its new range and says when it moved.
    @Test func edgeEditsMoveCornerReachWithANote() {
        let raised = ZoneSettings.editingEdge(40, from: SnapZoneActivation(edge: 31, cornerExtension: 16))
        #expect(raised.activation.edge == 40)
        #expect(raised.activation.reach == 56)
        #expect(raised.note == "Corner reach rose to 56 pt.")
        let kept = ZoneSettings.editingEdge(6, from: SnapZonePreset.standard.activation)
        #expect(kept.activation.edge == 6)
        #expect(kept.activation.reach == 69)
        #expect(kept.note == nil)
        #expect(SnapZoneDetector.edgeActivationRange == 1 ... 40)
        #expect(SnapZoneActivation(edge: 5, cornerExtension: 64).reachRange == 21 ... 165)
    }

    /// The monitor shows the selected zone in full accent and the others as a soft tint.
    @Test func selectedMarkerIsFullAccent() {
        #expect(SnapActivationBands.opacity(for: .top, selectedArea: .top, dark: true) == 1)
        #expect(SnapActivationBands.opacity(for: .left, selectedArea: .top, dark: true) == 0.28)
        #expect(SnapActivationBands.opacity(for: .topLeft, selectedArea: .top, dark: false) == 0.2)
    }

    /// A selected zone set to Disabled does not light its marker; one with an action does.
    @Test func disabledSelectedZoneKeepsTheSoftTint() {
        #expect(SnapActivationBands.litArea(selectedArea: .bottom, action: nil) == nil)
        #expect(SnapActivationBands.litArea(selectedArea: .top, action: .almostMaximize) == .top)
        #expect(SnapActivationBands.litArea(selectedArea: nil, action: .leftHalf) == nil)
        let lit = SnapActivationBands.litArea(selectedArea: .bottom, action: nil)
        for dark in [false, true] {
            #expect(SnapActivationBands.opacity(for: .bottom, selectedArea: lit, dark: dark)
                == SnapActivationBands.opacity(for: .left, selectedArea: lit, dark: dark))
        }
    }
}
