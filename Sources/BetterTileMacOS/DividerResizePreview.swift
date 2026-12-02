import AppKit
import BetterTileCore
import SwiftUI

/// A local illustration: uses the Bento engine and native grip renderer, with
/// sample windows only. It never acquires or mutates an application window.
public struct DividerResizePreview: View {
    public var thickness: Double
    public var feedback: ResizeFeedbackMode
    public var paneGap: Double
    public var overlayAppearance: OverlayAppearance
    /// The leading and trailing inset of the notes under the stage, so they line up with the text around it.
    public var notesInset: CGFloat

    /// The stage corner radius. It sits 6 pt inside an 18 pt Settings group, so 18 − 6 = 12.
    static let stageCornerRadius: CGFloat = 12
    /// The space between the stage edge and the sample windows, and their corner radius (12 − 8 = 4).
    static let windowInset: CGFloat = 8
    static let windowCornerRadius: CGFloat = 4
    /// The space between a chip and the stage's top corner.
    static let chipInset: CGFloat = 10

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var shape = DividerPreviewShape.plus
    @State private var position = CGPoint(x: 0.5, y: 0.5)
    @State private var committed = CGPoint(x: 0.5, y: 0.5)
    @State private var dragStart: CGPoint?
    @FocusState private var gripFocused: Bool

    public init(
        thickness: Double, feedback: ResizeFeedbackMode, paneGap: Double, overlayAppearance: OverlayAppearance = .init(),
        notesInset: CGFloat = 0
    ) {
        self.thickness = thickness
        self.feedback = feedback
        self.paneGap = paneGap
        self.overlayAppearance = overlayAppearance
        self.notesInset = notesInset
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                let inset = Self.windowInset
                let bounds = BTRect(x: inset, y: inset,
                                    width: max(1, proxy.size.width - inset * 2), height: max(1, proxy.size.height - inset * 2))
                let sample = shape.sample(in: bounds, position: position, paneGap: paneGap)
                let resting = shape.sample(in: bounds, position: committed, paneGap: paneGap)
                let ghosting = dragStart != nil && feedback == .ghost
                let labels = Self.readingOrderLabels(resting.placements)
                ZStack(alignment: .topLeading) {
                    SettingsStageBackdrop()
                    ForEach((ghosting ? resting : sample).placements, id: \.windowID) { placement in
                        sampleWindow(placement, label: labels[placement.windowID] ?? "", ghost: false)
                            .opacity(ghosting ? 0.45 : 1)
                    }
                    if ghosting {
                        ForEach(sample.placements, id: \.windowID) { placement in
                            sampleWindow(placement, label: "", ghost: true)
                        }
                    }
                    PreviewGrip(
                        mode: sample.mode(thickness: DividerHandleGeometry.renderedThickness(
                            thickness, useLiquidGlass: overlayAppearance.useLiquidGlass)), thickness: thickness, trackRoom: sample.trackRoom,
                        active: dragStart != nil, reduceMotion: reduceMotion, overlayAppearance: overlayAppearance
                    )
                    .frame(width: 180, height: 180)
                    .position(x: sample.center.x, y: sample.center.y)
                    .allowsHitTesting(false)

                    Color.clear
                        .frame(width: shape == .horizontal ? 56 : 32,
                               height: shape == .vertical ? 56 : 32)
                        .contentShape(Rectangle())
                        .position(x: sample.center.x, y: sample.center.y)
                        .focusable()
                        .focused($gripFocused)
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("divider-preview"))
                            .onChanged { value in
                                gripFocused = true
                                if dragStart == nil { dragStart = committed }
                                guard let start = dragStart else { return }
                                position = CGPoint(
                                    x: shape == .horizontal ? 0.5 : min(0.75, max(0.25, start.x + value.translation.width / bounds.size.width)),
                                    y: shape == .vertical ? 0.5 : min(0.75, max(0.25, start.y + value.translation.height / bounds.size.height))
                                )
                            }
                            .onEnded { _ in committed = position; dragStart = nil })
                        .accessibilityLabel("\(shape.rawValue) divider preview")
                        .accessibilityValue("\(Int(position.x * 100)) percent across, \(Int(position.y * 100)) percent down")
                        .accessibilityAdjustableAction { direction in
                            let delta = direction == .increment ? 0.05 : -0.05
                            if shape != .horizontal { position.x = min(0.75, max(0.25, position.x + delta)) }
                            if shape != .vertical { position.y = min(0.75, max(0.25, position.y + delta)) }
                            committed = position
                        }
                }
                .coordinateSpace(name: "divider-preview")
                .overlay(alignment: .topLeading) { shapeChip.padding(Self.chipInset) }
                .overlay(alignment: .topTrailing) { resetChip.padding(Self.chipInset) }
                .clipShape(RoundedRectangle(cornerRadius: Self.stageCornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Self.stageCornerRadius, style: .continuous)
                    .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08), lineWidth: 1))
            }
            .frame(height: 250)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(dragStart == nil ? "Grab the divider to stretch and resize." : "Release to keep the layout. Escape cancels.")
                    Spacer()
                    Text(feedback == .ghost ? "Resize Preview" : "Live Resize")
                }
                Text("Sample windows only. Plus and T dividers resize Adaptive intersections.")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, notesInset)
        }
        .onChange(of: shape) { reset() }
        .onChange(of: feedback) { reset() }
        .onChange(of: paneGap) { reset() }
        .onExitCommand { position = committed; dragStart = nil }
    }

    /// The divider shape as a glass chip in the stage's top-leading corner. It opens a checked menu.
    private var shapeChip: some View {
        Menu {
            Picker("Divider shape", selection: $shape) {
                ForEach(DividerPreviewShape.allCases, id: \.self) { shape in
                    Text(shape.rawValue).tag(shape)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(shape.rawValue)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .settingsStageChip()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Divider shape")
        .accessibilityValue(shape.rawValue)
    }

    private var resetChip: some View {
        Button(action: reset) {
            Text("Reset").settingsStageChip()
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func reset() {
        position = CGPoint(x: 0.5, y: 0.5)
        committed = position
        dragStart = nil
    }

    /// Letters for the sample windows in reading order (top row first, then left to right), so the labels
    /// stay put while the grip moves.
    static func readingOrderLabels(_ placements: [Placement]) -> [WindowID: String] {
        let ordered = placements.sorted {
            let top = ($0.frame.minY.rounded(), $1.frame.minY.rounded())
            return top.0 != top.1 ? top.0 < top.1 : $0.frame.minX < $1.frame.minX
        }
        return Dictionary(uniqueKeysWithValues: ordered.enumerated().map { index, placement in
            (placement.windowID, String(UnicodeScalar(UInt8(65 + index))))
        })
    }

    private func sampleWindow(_ placement: Placement, label: String, ghost: Bool) -> some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: Self.windowCornerRadius, style: .continuous)
        return Group {
            if ghost {
                Text("\(Int(placement.frame.size.width)) × \(Int(placement.frame.size.height))")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.tint)
            } else {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(dark ? Color.white : Color.black.opacity(0.8))
            }
        }
        .frame(width: placement.frame.size.width, height: placement.frame.size.height)
        .background(shape.fill(ghost ? Color.accentColor.opacity(0.13) : Color.white.opacity(dark ? 0.17 : 0.6)))
        .overlay(shape.strokeBorder(ghost ? Color.accentColor : Color.white.opacity(dark ? 0.48 : 0.96), lineWidth: 1))
        .position(x: placement.frame.midX, y: placement.frame.midY)
        .accessibilityHidden(true)
    }
}

/// A small frosted capsule over a `SettingsStageBackdrop` or another painted stage, for a caption or a
/// control on the stage: Try a divider's shape and Reset chips, and the Layout Wheel desk captions. The
/// material turns opaque with Reduce Transparency.
public struct SettingsStageChip: ViewModifier {
    public init() {}

    public func body(content: Content) -> some View {
        content
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 7, y: 4)
            .contentShape(Capsule())
    }
}

extension View {
    /// Draws this view as a `SettingsStageChip`.
    public func settingsStageChip() -> some View {
        modifier(SettingsStageChip())
    }
}

/// The painted stage picture shared by Settings previews (Try a divider, Saved Layouts stages and the display
/// binding card): a quiet sky-and-land picture in light appearance and a dusk picture in dark appearance,
/// following the environment's colour scheme. It is drawn, never read from the user's desktop picture.
public struct SettingsStageBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        if colorScheme == .dark {
            ZStack {
                LinearGradient(stops: [
                    .init(color: Color(red: 0x55 / 255, green: 0x63 / 255, blue: 0x6F / 255), location: 0),
                    .init(color: Color(red: 0x2B / 255, green: 0x3A / 255, blue: 0x41 / 255), location: 0.48),
                    .init(color: Color(red: 0x15 / 255, green: 0x20 / 255, blue: 0x27 / 255), location: 0.74),
                    .init(color: Color(red: 0x0D / 255, green: 0x14 / 255, blue: 0x18 / 255), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(red: 0x7D / 255, green: 0x8F / 255, blue: 0xA1 / 255), .clear],
                               center: UnitPoint(x: 0.18, y: 0), startRadius: 0, endRadius: 360)
                RadialGradient(colors: [Color(red: 0x1F / 255, green: 0x46 / 255, blue: 0x45 / 255), .clear],
                               center: UnitPoint(x: 1, y: 1), startRadius: 0, endRadius: 300)
            }
        } else {
            ZStack {
                LinearGradient(stops: [
                    .init(color: Color(red: 0x76 / 255, green: 0xA8 / 255, blue: 0xD8 / 255), location: 0),
                    .init(color: Color(red: 0xA9 / 255, green: 0xCB / 255, blue: 0xE8 / 255), location: 0.38),
                    .init(color: Color(red: 0xDD / 255, green: 0xE9 / 255, blue: 0xEF / 255), location: 0.56),
                    .init(color: Color(red: 0xA2 / 255, green: 0xBF / 255, blue: 0x8E / 255), location: 0.57),
                    .init(color: Color(red: 0x7A / 255, green: 0xA0 / 255, blue: 0x71 / 255), location: 0.7),
                    .init(color: Color(red: 0x9F / 255, green: 0xB8 / 255, blue: 0xC2 / 255), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color.white.opacity(0.9), .clear],
                               center: UnitPoint(x: 0.28, y: 0), startRadius: 0, endRadius: 320)
            }
        }
    }
}

enum DividerPreviewShape: String, CaseIterable {
    case vertical = "Vertical", horizontal = "Horizontal", plus = "Plus"
    case up = "T · up", down = "T · down", left = "T · left", right = "T · right"

    func sample(in bounds: BTRect, position: CGPoint, paneGap: Double) -> DividerPreviewSample {
        let leaves = ["A", "B", "C", "D"].map { BentoNode.leaf(WindowID(rawValue: $0)) }
        func split(_ axis: SplitAxis, _ first: BentoNode, _ second: BentoNode) -> BentoNode {
            .partition(BentoPartition(axis: axis, first: first, second: second))
        }
        let root: BentoNode = switch self {
        case .vertical: split(.vertical, leaves[0], leaves[1])
        case .horizontal: split(.horizontal, leaves[0], leaves[1])
        case .plus: split(.vertical, split(.horizontal, leaves[0], leaves[1]), split(.horizontal, leaves[2], leaves[3]))
        case .left: split(.vertical, split(.horizontal, leaves[0], leaves[1]), leaves[2])
        case .right: split(.vertical, leaves[0], split(.horizontal, leaves[1], leaves[2]))
        case .up: split(.horizontal, split(.vertical, leaves[0], leaves[1]), leaves[2])
        case .down: split(.horizontal, leaves[0], split(.vertical, leaves[1], leaves[2]))
        }
        let baseline = BentoLayoutState(root: root, metrics: BentoLayoutMetrics(paneGap: paneGap))
        let display = DisplayID(rawValue: "preview")
        let center = BTPoint(x: bounds.minX + bounds.size.width * position.x, y: bounds.minY + bounds.size.height * position.y)
        let coordinates = Dictionary(uniqueKeysWithValues: baseline.boundaries(in: bounds, displayID: display).compactMap { boundary in
            boundary.branchID.map { ($0, boundary.axis == .vertical ? center.x : center.y) }
        })
        let constraints = Dictionary(uniqueKeysWithValues: root.windowIDs.map {
            ($0, WindowConstraints(minimumSize: BTSize(width: 60, height: 40)))
        })
        let state = BentoResizeEngine().resize(
            state: baseline, branchCoordinates: coordinates, in: bounds, constraints: constraints
        )?.state ?? baseline
        let boundaries = state.boundaries(in: bounds, displayID: display)
        let acceptedCenter = BTPoint(
            x: boundaries.first(where: { $0.axis == .vertical })?.coordinate ?? bounds.midX,
            y: boundaries.first(where: { $0.axis == .horizontal })?.coordinate ?? bounds.midY
        )
        return DividerPreviewSample(
            shape: self, center: acceptedCenter,
            placements: state.placements(in: bounds, constraints: constraints), boundaries: boundaries
        )
    }
}

struct DividerPreviewSample {
    var shape: DividerPreviewShape
    var center: BTPoint
    var placements: [Placement]
    var boundaries: [BoundaryDescriptor]

    var trackRoom: [DividerHandleArm: Double] {
        if shape == .vertical, let boundary = boundaries.first {
            return [.up: center.y - (boundary.spanStart + 8), .down: boundary.spanEnd - 8 - center.y]
        }
        if shape == .horizontal, let boundary = boundaries.first {
            return [.left: center.x - (boundary.spanStart + 8), .right: boundary.spanEnd - 8 - center.x]
        }
        let room = DividerHandleGeometry.junctionTrackRoom(center: center, boundaries: boundaries)
        return Dictionary(uniqueKeysWithValues: DividerHandleArm.allCases.map { ($0, room[$0] ?? 0) })
    }

    func mode(thickness: Double) -> DividerHandleMode {
        if shape == .vertical || shape == .horizontal, let boundary = boundaries.first {
            let span = (boundary.spanStart + 8)...(boundary.spanEnd - 8)
            let resting = DividerHandleGeometry.straightLength(span: span, active: false)
            let active = DividerHandleGeometry.straightLength(span: span, active: true)
            return shape == .vertical ? .vertical(restingLength: resting, activeLength: active)
                : .horizontal(restingLength: resting, activeLength: active)
        }
        return .junction(
            center: CGPoint(x: 90, y: 90),
            resting: DividerHandleGeometry.junctionArmLengths(center: center, boundaries: boundaries, active: false, thickness: thickness),
            active: DividerHandleGeometry.junctionArmLengths(center: center, boundaries: boundaries, active: true, thickness: thickness)
        )
    }
}

private struct PreviewGrip: NSViewRepresentable {
    let mode: DividerHandleMode
    let thickness: Double
    let trackRoom: [DividerHandleArm: Double]
    let active: Bool
    let reduceMotion: Bool
    let overlayAppearance: OverlayAppearance

    func makeNSView(context: Context) -> DividerLensPreviewView {
        DividerLensPreviewView(frame: CGRect(x: 0, y: 0, width: 180, height: 180),
                               mode: mode, thickness: thickness, trackRoom: trackRoom)
    }

    func updateNSView(_ view: DividerLensPreviewView, context: Context) {
        view.handleView.overlayAppearance = overlayAppearance
        view.configure(mode: mode, thickness: thickness, trackRoom: trackRoom)
        view.handleView.setActive(active, animated: !reduceMotion)
    }
}

/// BetterTile's divider grip, drawn by the renderer that the Window Layout preview and the live overlay use.
/// For views outside the overlay, such as the Saved Layouts canvas. It ignores input; the caller owns the gesture.
public struct DividerGrip: View {
    /// Width of a vertical grip, or height of a horizontal one. The glass lens needs this much room.
    public static let crossExtent = 24.0

    public var axis: SplitAxis
    /// Length of the divider the grip sits on.
    public var length: Double
    public var thickness: Double
    public var active: Bool
    public var overlayAppearance: OverlayAppearance

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(axis: SplitAxis, length: Double, thickness: Double, active: Bool, overlayAppearance: OverlayAppearance = .init()) {
        self.axis = axis
        self.length = length
        self.thickness = thickness
        self.active = active
        self.overlayAppearance = overlayAppearance
    }

    public var body: some View {
        let vertical = axis == .vertical
        let span = 8...max(16, length - 8)
        let resting = DividerHandleGeometry.straightLength(span: span, active: false)
        let stretched = DividerHandleGeometry.straightLength(span: span, active: true)
        let room = max(0, length / 2 - 8)
        PreviewGrip(
            mode: vertical ? .vertical(restingLength: resting, activeLength: stretched)
                : .horizontal(restingLength: resting, activeLength: stretched),
            thickness: thickness,
            trackRoom: vertical ? [.up: room, .down: room] : [.left: room, .right: room],
            active: active, reduceMotion: reduceMotion, overlayAppearance: overlayAppearance
        )
        .frame(width: vertical ? Self.crossExtent : length, height: vertical ? length : Self.crossExtent)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
final class DividerLensPreviewView: NSView {
    let handleView: DividerHandleView
    let decorationView: DividerLensDecorationView
    private var margins: CGPoint

    init(frame: CGRect, mode: DividerHandleMode, thickness: Double, trackRoom: [DividerHandleArm: Double] = [:]) {
        margins = mode.decorationMargins
        handleView = DividerHandleView(frame: CGRect(origin: .zero, size: frame.size), mode: mode, thickness: thickness)
        decorationView = DividerLensDecorationView(
            frame: CGRect(origin: .zero, size: frame.size).insetBy(dx: -margins.x, dy: -margins.y),
            lensLayers: handleView.lensLayers
        )
        super.init(frame: frame)
        clipsToBounds = false
        addSubview(decorationView)
        addSubview(handleView)
        handleView.decorationView = decorationView
        handleView.configure(mode: mode, thickness: thickness, trackRoom: trackRoom)
    }

    required init?(coder: NSCoder) { nil }

    func configure(mode: DividerHandleMode, thickness: Double, trackRoom: [DividerHandleArm: Double] = [:]) {
        margins = mode.decorationMargins
        handleView.configure(mode: mode, thickness: thickness, trackRoom: trackRoom)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        decorationView.frame = bounds.insetBy(dx: -margins.x, dy: -margins.y)
        handleView.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
