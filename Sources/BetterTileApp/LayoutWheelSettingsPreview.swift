import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// Rehearsal only. Replacing the renderer later changes this view, not the editor.
struct LayoutWheelSettingsPreview: View {
    let configuration: LayoutWheelConfiguration
    let overlayAppearance: OverlayAppearance
    let currentMode: LayoutMode
    var compact = false
    var playback: LayoutWheelPreviewPlayback? = nil
    @State private var mode = LayoutWheelPreviewMode.liquid
    @State private var fan = LayoutWheelFanState()
    @State private var selection: LayoutWheelSelection?
    @State private var pointer: BTPoint?
    @State private var feedback = "No desktop windows will move."
    @State private var escape = LayoutWheelPreviewEscape()
    /// After Escape the rehearsal stays cancelled until the pointer leaves or clicks, as a real
    /// gesture ends on Escape.
    @State private var suspended = false

    private var content: LayoutWheelLiquidContent {
        LayoutWheelLiquidDefaults.content(configuration: configuration, currentMode: currentMode)
    }
    private var geometry: LayoutWheelPreviewGeometry { .init(configuration: configuration, mode: mode) }
    private var diameter: Double { geometry.diameter }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            HStack {
                Text(compact ? "Preview" : "Live preview").font(SettingsFont.headline).foregroundStyle(SettingsColor.text1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !compact { Text("Illustrated desktop").font(SettingsFont.caption).foregroundStyle(SettingsColor.text2) }
            }
            .padding(.horizontal, compact ? 0 : SettingsMetrics.groupEdgeInset)
            GeometryReader { proxy in
                let scale = min(1, min(proxy.size.width, proxy.size.height) / diameter)
                ZStack {
                    LayoutWheelDesk()
                    HStack(alignment: .top, spacing: compact ? 6 : -8) {
                        sampleWindow("Project notes", lines: [0.62, 0.9, 0.82, 0.58, 0, 0.88, 0.7])
                            .offset(y: compact ? -6 : -10)
                        sampleWindow("Reference", lines: [0.5, 0.86, 0.92, 0.46, 0, 0.8, 0.66])
                            .offset(y: compact ? 6 : 10).zIndex(-1)
                    }
                    .padding(.horizontal, compact ? 10 : 38)
                    .padding(.top, compact ? 12 : 24)
                    .padding(.bottom, compact ? 12 : 44)
                    LayoutWheelLiquidPreview(configuration: configuration, overlayAppearance: overlayAppearance,
                        selection: selection, fan: fan, pointer: pointer, currentMode: currentMode, playback: playback,
                        modeChanged: { mode = $0; cancel() })
                        .frame(width: diameter, height: diameter).scaleEffect(scale)
                        .allowsHitTesting(false)
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
                .overlay(alignment: .bottom) {
                    if !compact {
                        Text(feedback).settingsStageChip().padding(.bottom, SettingsSpacing.s3)
                    }
                }
                .clipShape(.settings(compact ? SettingsRadius.inner : SettingsRadius.group))
                .overlay(RoundedRectangle.settings(compact ? SettingsRadius.inner : SettingsRadius.group)
                    .strokeBorder(.black.opacity(0.1), lineWidth: 1))
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(location):
                        guard !suspended else { return }
                        escape.arm { cancelFromEscape() }
                        let vector = BTPoint(x: (location.x - proxy.size.width / 2) / scale, y: (location.y - proxy.size.height / 2) / scale)
                        pointer = vector
                        update(vector)
                    case .ended:
                        suspended = false
                        escape.disarm()
                        cancel()
                    }
                }
                .onTapGesture {
                    suspended = false
                    let command = configuration.style == .grouped ? fan.command
                        : selection.flatMap { configuration.command(at: $0) }
                    if let command { feedback = "\(LayoutWheelSlot(command: command).label) · rehearsal only" }
                    else { cancel() }
                }
                .onDisappear { escape.disarm() }
                .background(LayoutWheelPreviewWindowReader(escape: escape).frame(width: 0, height: 0))
                .onExitCommand { _ = cancelFromEscape() }
            }
            .frame(height: compact ? 230 : max(360, diameter + 24))
            HelpText(compact ? "Hover to rehearse. Escape cancels." : "Hover to preview a name. Click to rehearse a choice. Escape or the center cancels.")
            if compact { HelpText(feedback) }
        }
        .task(id: fan.deadline) {
            guard let deadline = fan.deadline else { return }
            do { try await Task.sleep(for: .seconds(max(0, deadline - ProcessInfo.processInfo.systemUptime))) }
            catch { return }
            guard !Task.isCancelled, let pointer else { return }
            update(pointer)
        }
        .onChange(of: configuration) { cancel() }
    }

    /// A sample window: a tinted title bar with its name on the left, then faint lines of content,
    /// so the light glass has something to show through it.
    private func sampleWindow(_ title: String, lines: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: compact ? 10 : 11, weight: .semibold))
                .foregroundStyle(SettingsColor.text1)
                .lineLimit(1)
                .padding(.horizontal, compact ? 8 : 10)
                .frame(maxWidth: .infinity, minHeight: compact ? 18 : 24, alignment: .leading)
                .background(SettingsColor.floatingGlass)
                .overlay(alignment: .bottom) { SettingsColor.separator.frame(height: 0.5) }
            VStack(alignment: .leading, spacing: compact ? 6 : 9) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, width in
                    GeometryReader { proxy in
                        Capsule().fill(SettingsColor.text3.opacity(index == 0 ? 0.55 : 0.35))
                            .frame(width: proxy.size.width * width, height: index == 0 ? 6 : 4)
                    }
                    .frame(height: width == 0 ? (compact ? 2 : 6) : (index == 0 ? 6 : 4))
                    .opacity(width == 0 ? 0 : 1)
                }
            }
            .padding(compact ? 8 : 12)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity).frame(height: compact ? 140 : 250)
        .background(SettingsColor.floatingGlass.opacity(0.75), in: .settings(SettingsRadius.thumbnail))
        .clipShape(.settings(SettingsRadius.thumbnail))
        .overlay(RoundedRectangle.settings(SettingsRadius.thumbnail).strokeBorder(SettingsColor.rimHairline, lineWidth: 0.5))
        .shadow(color: SettingsColor.floatingShadow, radius: 10, y: 6)
    }
    private func update(_ vector: BTPoint) {
        selection = geometry.update(vector: vector, at: ProcessInfo.processInfo.systemUptime, fan: &fan)
    }
    private func cancel() {
        fan.cancel(); selection = nil; pointer = nil
        feedback = "Cancelled. No desktop windows moved."
    }

    /// Escape cancels like the centre: the fan closes and the rehearsal ends. With nothing to cancel
    /// the key passes on, so Escape still closes the Fine-Tuning sheet.
    private func cancelFromEscape() -> Bool {
        guard selection != nil || pointer != nil || fan.openSector != nil || fan.deadline != nil else { return false }
        cancel()
        suspended = true
        return true
    }
}

/// Escape for the Live preview. The preview never takes keyboard focus, so while the pointer is over
/// it a local key monitor gives it Escape. The monitor exists only while armed, and only while the
/// preview is in a window: closing that window, or the preview leaving it, removes the monitor.
@MainActor final class LayoutWheelPreviewEscape {
    private var monitor: Any?
    private var handler: (() -> Bool)?
    private var closeObserver: NSObjectProtocol?
    var isArmed: Bool { monitor != nil }

    func arm(_ handler: @escaping () -> Bool) {
        self.handler = handler
        guard monitor == nil, window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode, windowNumber = event.windowNumber
            let consumed = MainActor.assumeIsolated { self?.consumes(keyCode: keyCode, windowNumber: windowNumber) ?? false }
            return consumed ? nil : event
        }
    }

    func disarm() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        handler = nil
    }

    /// The window that shows the preview. Escape pressed in any other window passes on. A new window,
    /// or none, removes the monitor; so does this window closing (Settings keeps its closed window).
    weak var window: NSWindow? {
        didSet {
            guard window !== oldValue else { return }
            disarm()
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            closeObserver = nil
            guard let window else { return }
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.disarm() } }
        }
    }

    /// True when Escape in the preview's window cancelled something, so the key goes no further.
    /// Every other key, and Escape elsewhere, passes on.
    func consumes(keyCode: UInt16, windowNumber: Int) -> Bool {
        guard keyCode == 53, let handler, let window, window.windowNumber == windowNumber else { return false }
        return handler()
    }

    isolated deinit {
        disarm()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }
}

/// Tells the Escape helper which window shows the preview.
private struct LayoutWheelPreviewWindowReader: NSViewRepresentable {
    let escape: LayoutWheelPreviewEscape
    func makeNSView(context: Context) -> Reader { Reader(escape: escape) }
    func updateNSView(_ view: Reader, context: Context) {}
    final class Reader: NSView {
        weak var escape: LayoutWheelPreviewEscape?
        init(escape: LayoutWheelPreviewEscape) { self.escape = escape; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); escape?.window = window }
    }
}
