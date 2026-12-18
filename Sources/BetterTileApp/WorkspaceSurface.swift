// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

enum DesktopBarFinish: String, CaseIterable { case clear, regular, solid }

/// Use one native material per window. Keep content inside the effect so the
/// system can adapt foreground contrast when the window crosses a backdrop.
private struct WorkspaceGlass: ViewModifier {
    let appearance: OverlayAppearance
    let radius: CGFloat
    var bar: DesktopBarFinish?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if !appearance.useLiquidGlass || reduceTransparency || contrast == .increased || bar == .solid {
            content.background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.65 : 0.2)).allowsHitTesting(false))
        } else if let bar {
            // Keep the native refraction visible through the lower edge. The
            // dark top gives the white controls contrast on bright wallpaper.
            let rim = LinearGradient(colors: [
                .white.opacity(0.58), .white.opacity(0.18), .white.opacity(0.08), .white.opacity(0.20), .white.opacity(0.62)
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            if bar == .clear {
                let backing = appearance.glassBackingOpacity
                let shade = LinearGradient(stops: [
                    .init(color: .black.opacity(0.61 + backing), location: 0),
                    .init(color: .black.opacity(0.23 + backing), location: 0.38),
                    .init(color: .black.opacity(0.04 + backing), location: 1)
                ], startPoint: .top, endPoint: .bottom)
                content
                    .environment(\.colorScheme, .dark)
                    .background {
                        Color.clear.glassEffect(.clear, in: shape).opacity(0.52 + backing)
                        shape.fill(shade)
                    }
                    .overlay(shape.strokeBorder(rim, lineWidth: 0.95).allowsHitTesting(false))
            } else {
                content.glassEffect(.regular, in: shape)
            }
        } else {
            let dark = scheme == .dark
            let tint = dark ? Color(red: 0.08, green: 0.085, blue: 0.12) : Color.white
            let opacity = (dark ? 0.17 : 0.23) + appearance.glassBackingOpacity
            content
                .background(tint.opacity(opacity), in: shape)
                .glassEffect(.clear, in: shape)
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: [
                        .white.opacity(dark ? 0.48 : 0.85), .white.opacity(0.10), .white.opacity(0.34)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8)
                    .allowsHitTesting(false)
                }
        }
    }
}

extension View {
    func workspaceGlass(_ appearance: OverlayAppearance = .init(), radius: CGFloat = 22) -> some View {
        modifier(WorkspaceGlass(appearance: appearance, radius: radius))
    }

    func dockGlass(_ appearance: OverlayAppearance = .init(), radius: CGFloat = 22,
                   finish: DesktopBarFinish = .clear) -> some View {
        modifier(WorkspaceGlass(appearance: appearance, radius: radius, bar: finish))
    }

    func desktopBarGlass(_ appearance: OverlayAppearance, bar: DesktopBarMetrics,
                         finish: DesktopBarFinish) -> some View {
        dockGlass(appearance, radius: bar.cornerRadius, finish: finish)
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
        let window = makeWindow(host: host)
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
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { finish(.cancel) }
    func finish(_ response: NSApplication.ModalResponse) {
        if NSApp.modalWindow === self {
            NSApp.stopModal(withCode: response)
        }
    }

    private weak var prompt: WorkspacePrompt?

    override func sendEvent(_ event: NSEvent) {
        // The hosting view is not always first responder in a nonactivating
        // panel. Handle plain arrows here and leave field editing to AppKit.
        if event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
           !(firstResponder is NSTextView), let prompt, prompt.choices.count > 1 {
            switch event.specialKey {
            case .downArrow: prompt.selection = min(prompt.selection + 1, prompt.choices.count - 1); return
            case .upArrow: prompt.selection = max(prompt.selection - 1, 0); return
            default: break
            }
        }
        super.sendEvent(event)
    }

    init(prompt: WorkspacePrompt) {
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
        level = .modalPanel
        collectionBehavior = [.transient, .ignoresCycle]
        animationBehavior = .none
        let host = NSHostingView(rootView: WorkspaceForm(prompt: prompt)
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
    weak var panel: WorkspaceDialogPanel?

    init(_ title: String, detail: String, icon: String, action: String) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.action = action
    }

    static func creation(workspaceName: String?, displayNames: [String], preferredIndex: Int,
                         details: [String] = []) -> WorkspacePrompt {
        let prompt = WorkspacePrompt(workspaceName.map { "New desktop for “\($0)”" } ?? "New desktop",
            detail: "Mission Control will add one desktop and switch to it. Your windows stay where they are.",
            icon: "plus.rectangle.on.rectangle", action: "Create Desktop")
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

    func makePanel() -> WorkspaceDialogPanel {
        let window = WorkspaceDialogPanel(prompt: self)
        panel = window
        return window
    }
}

private struct WorkspaceForm: View {
    @Bindable var prompt: WorkspacePrompt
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
                    let label = prompt.nameOptional ? "Workspace name (optional)" : "Workspace name"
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
                }
                if !prompt.layouts.isEmpty || prompt.defaultFile != nil {
                    Picker("Default layout", selection: $prompt.defaultFile) {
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
            HStack(spacing: 10) {
                if prompt.dismissible {
                    Button("Cancel") { prompt.panel?.finish(.cancel) }.keyboardShortcut(.cancelAction)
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
                .keyboardShortcut(.defaultAction)
                .disabled(!prompt.isValid)
            }.controlSize(.large)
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
