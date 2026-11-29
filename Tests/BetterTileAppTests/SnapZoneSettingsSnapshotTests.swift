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

    @Test func picturesAreNinetySixBySixtyWithTwelvePointGaps() throws {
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
            #expect(abs(picture.width - 96) < 0.5, "\(picture)")
            #expect(abs(picture.height - 60) < 0.5, "\(picture)")
        }
        for (left, right) in zip(pictures, pictures.dropFirst()) {
            #expect(abs(right.minX - left.maxX - 12) < 0.5, "Gap \(right.minX - left.maxX)")
        }
    }
}
