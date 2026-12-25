// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

struct ShortcutsSettings: View {
    @Bindable var model: BetterTileModel
    @State private var recordingAction: WindowAction?
    @State private var shortcutError: (action: WindowAction, message: String)?
    @State private var shortcutSearch = ""
    @State private var expandedGroups: Set<WindowActionGroup> = [.halves, .thirds]

    init(model: BetterTileModel, shortcutError: (action: WindowAction, message: String)? = nil,
         expandedGroups: Set<WindowActionGroup> = [.halves, .thirds], search: String = "",
         recordingAction: WindowAction? = nil) {
        self.model = model
        _shortcutError = State(initialValue: shortcutError)
        _expandedGroups = State(initialValue: expandedGroups)
        _shortcutSearch = State(initialValue: search)
        _recordingAction = State(initialValue: recordingAction)
    }

    var keyboardShortcutsBinding: Binding<Bool> {
        Binding(get: { model.configuration.keyboardShortcutsEnabled },
                set: { value in model.updateConfiguration { $0.keyboardShortcutsEnabled = value } })
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
                    SettingsGroup("Keyboard") {
                        SettingsRow("BetterTile keyboard shortcuts", caption: "Turning this off keeps every shortcut you set. You can still edit shortcuts below.") {
                            Toggle("BetterTile keyboard shortcuts", isOn: keyboardShortcutsBinding)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }
                    }
                    if let error = shortcutError {
                        NoticeBanner(.problem, title: "Shortcut could not be changed", message: error.message,
                                     action: .init(title: "Show Conflict") {
                            shortcutSearch = ""
                            if let group = WindowActionGroup.allCases.first(where: { $0.actions.contains(error.action) }) {
                                expandedGroups.insert(group)
                            }
                            DispatchQueue.main.async { proxy.scrollTo(error.action, anchor: .center) }
                        })
                    }
                    shortcutsGroup
                    StatusMessage(model: model)
                }
                .padding(SettingsSpacing.s6)
            }
        }
        .font(SettingsFont.body)
        .settingsSearchOpens($expandedGroups) { reveals, current in
            let groups = reveals.compactMap { if case let .shortcutGroup(group) = $0 { group } else { nil } }
            return groups.isEmpty ? nil : current.union(groups)
        }
        .background {
            InlineKeyCaptureView(
                isRecording: Binding(
                    get: { recordingAction != nil },
                    set: { if !$0 { recordingAction = nil } }
                ),
                capture: { captured in
                    guard let recordingAction else { return }
                    model.assign(shortcut: captured, to: recordingAction)
                    if model.configuration.shortcuts.first(where: { $0.action == recordingAction })?.shortcut != captured,
                       let message = model.statusMessage {
                        shortcutError = (recordingAction, message)
                    }
                    self.recordingAction = nil
                    model.setShortcutCaptureActive(false)
                },
                cancel: {
                    recordingAction = nil
                    model.setShortcutCaptureActive(false)
                }
            )
            .frame(width: 1, height: 1)
            .opacity(0.001)
        }
        .onDisappear {
            if recordingAction != nil {
                recordingAction = nil
                model.setShortcutCaptureActive(false)
            }
        }
    }

    /// The group title with its aside, drawn outside `SettingsGroup` so the Accessibility note can sit
    /// between the title and the card.
    private var shortcutsHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: SettingsSpacing.s3) {
            SettingsSearchTitle("Shortcuts", kind: .group)
                .font(SettingsFont.headline)
                .foregroundStyle(SettingsColor.text1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: SettingsSpacing.s3)
            Text("\(WindowActionGroup.flattenedActions.count) actions in \(WindowActionGroup.allCases.count) groups")
                .font(SettingsFont.caption)
                .foregroundStyle(SettingsColor.text2)
        }
        .padding(.horizontal, SettingsMetrics.groupEdgeInset)
    }

    /// The note under the Shortcuts title while Accessibility is off. Nil when access is granted.
    static func accessibilityNote(hasAccessibilityPermission: Bool) -> String? {
        hasAccessibilityPermission ? nil
            : "Trying an action needs Accessibility access. You can still record and change shortcuts."
    }

    private var shortcutsGroup: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            shortcutsHeader
            if let note = Self.accessibilityNote(hasAccessibilityPermission: model.hasAccessibilityPermission) {
                Text(note)
                    .font(SettingsFont.caption)
                    .foregroundStyle(SettingsColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SettingsMetrics.groupEdgeInset)
                    .settingsRowTestHook(note)
            }
            SettingsGroup(searchTitle: "Shortcuts") {
                SettingsSearchField("Search actions", text: $shortcutSearch)
                    .padding(.horizontal, SettingsSpacing.s3)
                    .padding(.vertical, 10)
                if filteredGroups.isEmpty {
                    HelpText("No actions match “\(shortcutSearch)”. Try another action name.")
                        .padding(.vertical, SettingsSpacing.s3)
                }
                ForEach(filteredGroups) { group in
                    VStack(alignment: .leading, spacing: 0) {
                        ShortcutGroupRow(title: group.title, count: shortcutCount(group), isExpanded: isExpanded(group)) {
                            if expandedGroups.contains(group) { expandedGroups.remove(group) }
                            else { expandedGroups.insert(group) }
                        }
                        if isExpanded(group) {
                            ForEach(filteredActions(group)) { action in
                                ShortcutActionRow(model: model, action: action, isRecording: recordingAction == action) {
                                    shortcutError = nil
                                    model.setShortcutCaptureActive(true)
                                    recordingAction = action
                                }
                                .id(action)
                                if let problem = problem(for: action) {
                                    Label(problem, systemImage: "exclamationmark.circle")
                                        .font(SettingsFont.caption)
                                        .foregroundStyle(SettingsColor.problem)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.leading, ShortcutActionRow.leadingInset)
                                        .padding(.trailing, SettingsMetrics.rowInset)
                                        .padding(.bottom, SettingsSpacing.s2)
                                }
                            }
                        }
                    }
                }
            } footer: {
                GroupFooter(
                    help: "Click an action to try it. Select its shortcut to record a replacement; duplicate combinations are rejected. Changed shortcuts show Reset.",
                    isAtDefault: model.configuration.shortcuts == BetterTileConfiguration.defaultShortcuts,
                    resetTitle: "Reset All Shortcuts"
                ) {
                    model.updateConfiguration { $0.shortcuts = BetterTileConfiguration.defaultShortcuts }
                    shortcutError = nil
                }
            }
        }
        .settingsSearchGroup("Shortcuts")
    }

    /// A rejected recording, or a saved shortcut that macOS refused.
    private func problem(for action: WindowAction) -> String? {
        if let error = shortcutError, error.action == action { return error.message }
        return model.shortcutProblem(action)
    }

    var filteredGroups: [WindowActionGroup] {
        WindowActionGroup.allCases.filter { !filteredActions($0).isEmpty }
    }

    func filteredActions(_ group: WindowActionGroup) -> [WindowAction] {
        let query = shortcutSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return group.actions.filter { query.isEmpty || $0.title.localizedStandardContains(query) || group.title.localizedStandardContains(query) }
    }

    func isExpanded(_ group: WindowActionGroup) -> Bool {
        !shortcutSearch.isEmpty || expandedGroups.contains(group)
    }

    private func shortcutCount(_ group: WindowActionGroup) -> String {
        let set = group.actions.filter { action in
            model.configuration.shortcuts.contains { $0.action == action && $0.shortcut != nil }
        }.count
        return "\(set) of \(group.actions.count) set"
    }

}

/// A collapsible action group in the Shortcuts list: chevron, title, and how many of its actions have a shortcut.
private struct ShortcutGroupRow: View {
    let title: String
    let count: String
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: SettingsSpacing.s2) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SettingsColor.text2)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: ShortcutActionRow.chevronWidth)
                    .accessibilityHidden(true)
                Text(title)
                    .font(SettingsFont.headline)
                    .foregroundStyle(SettingsColor.text1)
                Spacer(minLength: SettingsSpacing.s3)
                Text(count)
                    .font(SettingsFont.caption)
                    .foregroundStyle(SettingsColor.text2)
            }
            .padding(.horizontal, SettingsMetrics.rowInset)
            .frame(minHeight: SettingsMetrics.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

private struct ShortcutActionRow: View {
    /// The width of a group row's chevron. Action rows start after it, under the group title.
    static let chevronWidth: CGFloat = 12
    static let leadingInset = SettingsMetrics.rowInset + chevronWidth + SettingsSpacing.s2
    /// The width of the shortcut button, so every keycap lines up in one column.
    static let shortcutWidth: CGFloat = 112

    @Bindable var model: BetterTileModel
    let action: WindowAction
    let isRecording: Bool
    let beginRecording: () -> Void

    private var shortcut: BetterTileCore.KeyboardShortcut? {
        model.configuration.shortcuts.first(where: { $0.action == action })?.shortcut
    }

    private var defaultShortcut: BetterTileCore.KeyboardShortcut? {
        BetterTileConfiguration.defaultShortcuts
            .first(where: { $0.action == action })?
            .shortcut
    }

    var body: some View {
        HStack(spacing: SettingsSpacing.s2) {
            Button {
                model.perform(action)
            } label: {
                HStack(spacing: 10) {
                    WindowActionGlyph(action: action)
                    SettingsSearchTitle(action.title)
                        .foregroundStyle(SettingsColor.text1)
                        .lineLimit(1)
                }
                .frame(minWidth: 145, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.hasAccessibilityPermission)
            .help("Try it on the focused window")

            if shortcut != defaultShortcut { SettingsPill("Modified") }
            Spacer(minLength: SettingsSpacing.s2)

            // Reset sits before the shortcut, so the shortcuts stay in one column.
            if shortcut != defaultShortcut {
                Button("Reset") { model.assign(shortcut: defaultShortcut, to: action) }
                    .controlSize(.small)
                    .fixedSize()
            }

            Button(action: beginRecording) {
                Group {
                    if isRecording {
                        Text("Press keys…")
                            .font(SettingsFont.control)
                            .foregroundStyle(Color.accentColor)
                    } else {
                        ShortcutLabel(shortcut: shortcut, emptyLabel: "None", size: 12)
                            .foregroundStyle(shortcut == nil ? SettingsColor.text2 : SettingsColor.text1)
                    }
                }
                .frame(width: Self.shortcutWidth - 16)
            }
            .overlay {
                if isRecording {
                    Capsule().strokeBorder(Color.accentColor, lineWidth: SettingsSelection.choiceRingWidth)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Shortcut for \(action.title)")

            Button {
                model.assign(shortcut: nil, to: action)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(SettingsColor.text2)
                    .opacity(shortcut == nil ? 0.35 : 1)
            }
            .buttonStyle(.plain)
            .disabled(shortcut == nil)
            .help("Clear shortcut")
            .accessibilityLabel("Clear shortcut")
        }
        .buttonBorderShape(.capsule)
        .padding(.leading, Self.leadingInset)
        .padding(.trailing, SettingsMetrics.rowInset)
        .padding(.vertical, SettingsSpacing.s1)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
        .settingsSearchRow(action.title)
    }
}

private struct InlineKeyCaptureView: NSViewRepresentable {
    @Binding var isRecording: Bool
    let capture: (BetterTileCore.KeyboardShortcut) -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> InlineKeyCaptureNSView {
        let view = InlineKeyCaptureNSView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: InlineKeyCaptureNSView, context: Context) {
        update(nsView)
        if isRecording {
            DispatchQueue.main.async {
                guard isRecording else { return }
                nsView.window?.makeFirstResponder(nsView)
            }
        } else if nsView.window?.firstResponder === nsView {
            nsView.window?.makeFirstResponder(nil)
        }
    }

    private func update(_ view: InlineKeyCaptureNSView) {
        view.capture = capture
        view.cancel = cancel
    }
}

final class InlineKeyCaptureNSView: NSView {
    var capture: ((BetterTileCore.KeyboardShortcut) -> Void)?
    var cancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            cancel?()
            return
        }
        var modifiers: ShortcutModifiers = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        let labels: [UInt16: String] = [
            36: "↩",
            48: "⇥",
            49: "Space",
            51: "⌫",
            117: "⌦",
            123: "←",
            124: "→",
            125: "↓",
            126: "↑",
        ]
        capture?(
            BetterTileCore.KeyboardShortcut(
                keyCode: UInt32(event.keyCode),
                modifiers: modifiers,
                keyLabel: labels[event.keyCode] ?? event.charactersIgnoringModifiers ?? "?"
            )
        )
    }
}
