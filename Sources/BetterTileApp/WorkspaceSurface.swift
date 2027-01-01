// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

enum DesktopBarFinish: String, CaseIterable {
    case clear, regular, solid
}

/// Apply glass behind the controls and pictures. They keep full opacity
/// even when the user turns up transparency.
private struct WorkspaceGlass: ViewModifier {
    let appearance: OverlayAppearance
    let radius: CGFloat
    var bar: DesktopBarFinish?
    enum Surface { case panel, desktopBar, sampleDock }
    var surface: Surface = .panel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if !appearance.useLiquidGlass || reduceTransparency || contrast == .increased || bar == .solid {
            content.background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.65 : 0.2)).allowsHitTesting(false))
        } else if surface != .panel {
            publicBar(content, in: shape)
        } else {
            // Titles and search results need a neutral base even against
            // detailed wallpaper. Keep the foreground outside the material.
            let dark = scheme == .dark
            let tint = Color(nsColor: GlassShade.color(dark: dark))
            let opacity = (bar == .regular ? GlassShade.regularPanel : .panel).opacity(appearance, dark: dark)
            content.popupInk(appearance).background {
                shape.fill(tint.opacity(opacity))
                    .glassEffect(.regular, in: shape)
                    .allowsHitTesting(false)
            }
        }
    }

    private func publicBar(_ content: Content, in shape: RoundedRectangle) -> some View {
        // A full-strength floating glass panel obscures more wallpaper
        // than the adjacent Dock. Keep the controls outside the material
        // so their ink and selection stay at full contrast.
        let dark = scheme == .dark
        let clear = bar == .clear
        let base = dark ? Color.black : Color.white
        // The Desktop Bar has its own finish setting. Glass transparency does not change it.
        let backing = 0.11 * (clear ? (dark ? 0.8 : 1.3) : 1)
        return content.clipShape(shape)
            .background {
                ZStack {
                    Color.clear.glassEffect(clear ? .clear : .regular, in: shape)
                        .opacity(clear ? (dark ? 0.55 : 0.65) : 1)
                    shape.fill(base.opacity(backing))
                    if clear {
                        // Keep the soft reflection inside the panel. The
                        // system owns the tint, blur and refraction.
                        shape.stroke(.white.opacity(0.20), lineWidth: 1.7)
                            .blur(radius: 2).clipShape(shape)
                        shape.strokeBorder(
                            LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.08), .white.opacity(0.23)],
                                           startPoint: .top, endPoint: .bottom), lineWidth: 1.15)
                    }
                }
                .allowsHitTesting(false)
            }
    }
}

extension View {
    func workspaceGlass(_ appearance: OverlayAppearance = .init(), radius: CGFloat = 22) -> some View {
        modifier(WorkspaceGlass(appearance: appearance, radius: radius))
    }

    func dockGlass(_ appearance: OverlayAppearance = .init(), radius: CGFloat = DetachedSearchGeometry.radius,
                   finish: DesktopBarFinish = .clear) -> some View {
        modifier(WorkspaceGlass(appearance: appearance, radius: radius, bar: finish))
    }

    func desktopBarGlass(_ appearance: OverlayAppearance, bar: DesktopBarMetrics,
                         finish: DesktopBarFinish, foldedRadius: CGFloat? = nil) -> some View {
        modifier(WorkspaceGlass(appearance: appearance, radius: foldedRadius ?? bar.cornerRadius, bar: finish, surface: .desktopBar))
    }

    func sampleDockGlass(_ appearance: OverlayAppearance, thickness: CGFloat) -> some View {
        modifier(WorkspaceGlass(appearance: appearance, radius: (thickness * 0.32).rounded(), bar: .clear, surface: .sampleDock))
    }

    /// Extend just the glass behind the traffic lights. Text, controls and
    /// scrolling keep the safe area supplied by the native window.
    func guidedWindowBackground(_ appearance: OverlayAppearance) -> some View {
        background {
            Color.clear.workspaceGlass(appearance, radius: 16).ignoresSafeArea()
        }
    }
}

extension SettingsWindowChrome {
    @MainActor static func makeGuidedWindow(host: NSHostingController<some View>, title: String,
                                            minimum: NSSize, size: NSSize) -> NSWindow {
        host.sceneBridgingOptions = []
        let window = NSWindow(contentViewController: host)
        window.styleMask = styleMask
        hideTitle(of: window, host: host)
        window.title = title
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentMinSize = minimum
        window.setContentSize(size)
        ApplicationWindowPresentation.configure(window)
        return window
    }
}

/// Only explicit confirmations and forms use a modal panel.
@MainActor final class WorkspaceDialogPanel: NSPanel {
    override var canBecomeKey: Bool { answer == nil }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) {
        if answer == nil { finish(.cancel) }
    }
    func finish(_ response: NSApplication.ModalResponse) {
        if let answer {
            answer(response)
        } else if NSApp.modalWindow === self {
            NSApp.stopModal(withCode: response)
        }
    }

    let prompt: WorkspacePrompt
    private let answer: ((NSApplication.ModalResponse) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        // The hosting view is not always first responder in a nonactivating
        // panel. Handle plain arrows here and leave field editing to AppKit.
        if event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
           !(firstResponder is NSTextView), prompt.choices.count > 1 {
            switch event.specialKey {
            case .downArrow: prompt.selection = min(prompt.selection + 1, prompt.choices.count - 1); return
            case .upArrow: prompt.selection = max(prompt.selection - 1, 0); return
            default: break
            }
        }
        super.sendEvent(event)
    }

    init(prompt: WorkspacePrompt, answer: ((NSApplication.ModalResponse) -> Void)? = nil) {
        self.answer = answer
        self.prompt = prompt
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = prompt.title
        setAccessibilityLabel(prompt.title)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        isMovableByWindowBackground = true
        hasShadow = true
        level = answer == nil ? .modalPanel : .floating
        collectionBehavior = [.transient, .ignoresCycle]
        animationBehavior = .none
        if answer != nil { collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary]) }
        let host = NSHostingView(rootView: WorkspaceForm(prompt: prompt, modal: answer == nil)
            // The offer never becomes key. Its main button keeps its color.
            .environment(\.controlActiveState, .key)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 20)))
        let size = host.fittingSize
        host.sizingOptions = []
        host.frame = .init(origin: .zero, size: size)
        contentView = host
        setContentSize(size)
        center()
    }

    func present() -> NSApplication.ModalResponse {
        defer { orderOut(nil); contentView = nil }
        makeKeyAndOrderFront(nil)
        WorkspacePanelMotion.reveal(self)
        return NSApp.runModal(for: self)
    }
}

@MainActor @Observable final class WorkspacePrompt {
    let title: String
    let detail: String
    let icon: String
    let action: String
    var alternative: String?
    var dismissible = true
    var cancelLabel = "Cancel"
    var dontAskAgain = false
    var destructive = false
    var canSubmit = true
    var name: String?
    var nameOptional = false
    var existingNames: [String] = []
    var layouts: [SavedLayoutActionEntry] = []
    var defaultFile: String?
    var trimmedName: String { name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    var nameProblem: String? {
        name.flatMap { Self.nameProblem($0, existingNames: existingNames) }
    }

    static func nameProblem(_ name: String, existingNames: [String]) -> String? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if existingNames.contains(where: { $0.compare(trimmedName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
            return "That name is already in use."
        }
        if name.utf8.count > 256 { return "Choose a shorter name." }
        if name.rangeOfCharacter(from: .controlCharacters) != nil { return "Remove control characters." }
        return nil
    }
    struct Choice {
        let title: String
        let detail: String
    }
    var choices: [Choice] = []
    var selection = 0
    var accessory: AnyView?
    /// One line under the name field.
    var nameNote: String?
    weak var panel: WorkspaceDialogPanel?

    init(_ title: String, detail: String, icon: String, action: String) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.action = action
    }

    /// A list under the text. It scrolls when it is long.
    func list(_ rows: [String], rowHeight: CGFloat = 28) {
        accessory = AnyView(ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(rows.indices, id: \.self) { index in
                    Text(verbatim: rows[index]).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.frame(height: min(235, CGFloat(rows.count) * rowHeight + 8)))
    }

    static func creation(workspaceName: String?, displayNames: [String], preferredIndex: Int,
                         details: [String] = []) -> WorkspacePrompt {
        let prompt = WorkspacePrompt(workspaceName.map { "New desktop for “\($0)”" } ?? "New desktop",
            detail: "Mission Control will add one desktop and switch to it. Your windows stay where they are.",
            icon: AppCommand.action(.addDesktop).symbolName, action: "Create Desktop")
        prompt.choices = displayNames.enumerated().map { index, name in
            let extra = details.indices.contains(index) && !details[index].isEmpty ? "  ·  " + details[index] : ""
            return Choice(title: name, detail: "Display \(index + 1)" + extra)
        }
        prompt.selection = displayNames.indices.contains(preferredIndex) ? preferredIndex : 0
        if workspaceName == nil {
            prompt.name = ""
            prompt.nameOptional = true
        }
        prompt.canSubmit = !displayNames.isEmpty
        return prompt
    }

    var isValid: Bool {
        guard canSubmit, choices.isEmpty || choices.indices.contains(selection) else { return false }
        return name == nil || ((nameOptional || !trimmedName.isEmpty) && nameProblem == nil)
    }

    func makePanel(answer: ((NSApplication.ModalResponse) -> Void)? = nil) -> WorkspaceDialogPanel {
        let window = WorkspaceDialogPanel(prompt: self, answer: answer)
        panel = window
        return window
    }
}

private struct WorkspaceForm: View {
    @Bindable var prompt: WorkspacePrompt
    let modal: Bool
    @FocusState private var editing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 12) {
                Image(systemName: prompt.icon).font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.tint).frame(width: 42, height: 42)
                    .background(.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 13))
                    .accessibilityHidden(true)
                Text(prompt.title).font(.system(size: 20, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(prompt.detail).font(.body).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            if !prompt.choices.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(prompt.choices.indices, id: \.self) { index in
                                choiceRow(index).id(index)
                            }
                        }
                    }
                    .frame(height: CGFloat(min(4, prompt.choices.count) * 60 - 4))
                    .onChange(of: prompt.selection, initial: true) { _, index in
                        if prompt.choices.count > 4 { proxy.scrollTo(index) }
                    }
                }
            }
            if prompt.name != nil {
                VStack(alignment: .leading, spacing: 6) {
                    let label = prompt.nameOptional ? "Desktop name (optional)" : "Desktop name"
                    HStack {
                        Text(label).foregroundStyle(.primary.opacity(0.86))
                        Spacer()
                        if let problem = prompt.nameProblem {
                            Label(problem, systemImage: "exclamationmark.circle.fill").fontWeight(.medium)
                        }
                    }
                    .font(.callout)
                    TextField(label, text: Binding(get: { prompt.name ?? "" }, set: { prompt.name = $0 }),
                              prompt: Text("Writing"))
                        .textFieldStyle(.plain).font(.title3).focused($editing)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(.quaternary, in: .rect(cornerRadius: 12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(editing ? 0.4 : 0.16))
                                .allowsHitTesting(false)
                        }
                        .onAppear { editing = !prompt.nameOptional }
                    if let note = prompt.nameNote {
                        Text(note).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !prompt.layouts.isEmpty || prompt.defaultFile != nil {
                    Picker("Saved Layout", selection: $prompt.defaultFile) {
                        Text("None").tag(String?.none)
                        if let selected = prompt.defaultFile, !prompt.layouts.contains(where: { $0.file == selected }) {
                            Text("Unavailable layout").tag(Optional(selected))
                        }
                        ForEach(prompt.layouts) { layout in
                            Text(layout.name).tag(Optional(layout.file))
                        }
                    }
                    .disabled(prompt.trimmedName.isEmpty)
                }
            }
            prompt.accessory
            if !modal {
                Toggle("Don’t ask when BetterTile opens", isOn: $prompt.dontAskAgain)
                    .toggleStyle(.checkbox).allowsWindowActivationEvents(true)
            }
            HStack(spacing: 10) {
                if prompt.dismissible {
                    Button(prompt.cancelLabel) { prompt.panel?.finish(.cancel) }
                        .keyboardShortcut(modal ? .cancelAction : nil)
                }
                Spacer()
                if let alternative = prompt.alternative {
                    Button(alternative) { prompt.panel?.finish(.alertThirdButtonReturn) }
                }
                Button(prompt.action, role: prompt.destructive ? .destructive : nil) {
                    if prompt.isValid { prompt.panel?.finish(.alertFirstButtonReturn) }
                }
                .buttonStyle(.borderedProminent)
                .tint(prompt.destructive ? .red : .accentColor)
                // A delayed Return from the app that was in front must not
                // replace or remove a saved setup. Escape still cancels.
                .keyboardShortcut(modal && !prompt.destructive ? .defaultAction : nil)
                .disabled(!prompt.isValid)
            }.controlSize(.large).allowsWindowActivationEvents(true)
        }
        .padding(22)
        .frame(width: prompt.alternative == nil ? 430 : 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func choiceRow(_ index: Int) -> some View {
        let selected = prompt.selection == index
        let choice = prompt.choices[index]
        return Button {
            prompt.selection = index
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "display").font(.title2)
                    .frame(width: 28, height: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(choice.title).fontWeight(.medium).truncationMode(.middle)
                    Text(choice.detail).font(.callout).opacity(0.82).minimumScaleFactor(0.92)
                }
                .lineLimit(1)
                .help(choice.title + "\n" + choice.detail)
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? Color.accentColor : .primary.opacity(0.35))
            }
            .padding(.horizontal, 14).frame(height: 56)
            .background(selected ? Color.accentColor.opacity(0.16) : .primary.opacity(0.055),
                        in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
