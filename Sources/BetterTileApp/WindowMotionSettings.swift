// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// The text of the Window motion row, its Glide confirmation and its Screen
/// Recording explanation.
enum WindowMotionText {
    static let title = "Window motion"
    static let caption = "Glide when snapping or rearranging windows."
    static let allowButton = "Allow Screen Recording…"

    /// Why windows move instantly although the setting is Glide. Nil when
    /// the row needs no second line.
    static func status(_ state: WindowMotionState) -> String? {
        switch state {
        case .spring: "Uses Screen Recording. If unavailable, windows move instantly."
        case .instant(.setting): nil
        case .instant(.reduceMotion): "Windows move instantly because Reduce Motion is on."
        case .instant(.screenRecordingNotAllowed): "Windows move instantly until you allow Screen Recording."
        case .instant(.identityChecksDisabled): "Windows move instantly because private window identity checks are off."
        case .instant(.springUnavailable): "Windows move instantly. This build has no Glide."
        }
    }

    /// The second line of the row. An earlier Glide setting that the user
    /// never confirmed shows Instant and says how to opt in.
    static func status(_ state: WindowMotionState, awaitsConfirmation: Bool) -> String? {
        awaitsConfirmation ? legacyAdvice : status(state)
    }

    /// True when the stored setting is Glide but the model uses Instant,
    /// because the user has not confirmed Glide.
    static func awaitsConfirmation(stored: WindowMotionMode, effective: WindowMotionMode) -> Bool {
        stored == .spring && effective == .instant
    }

    static let legacyAdvice = "Windows move instantly. To use Glide, choose Glide and confirm."

    /// Only a missing grant can be fixed from the row.
    static func offersAccess(_ state: WindowMotionState) -> Bool {
        state == .instant(.screenRecordingNotAllowed)
    }

    // MARK: Glide confirmation

    static let confirmTitle = "Use Glide?"
    /// What Glide captures. The row shows it every time the user chooses
    /// Glide, also when Screen Recording is already allowed.
    static let disclosure = "To show one moving window, Glide takes a temporary picture when a snap starts, "
        + "and more while the windows move to show their new content. The pictures cover the moving windows, "
        + "the wallpaper and visible parts of other apps in the motion area, which can include messages. When "
        + "windows trade places, one shows what is behind them. That area can look frozen for a moment."
    static let handling = "The pictures stay in memory and are gone when the window lands or the move is "
        + "cancelled. BetterTile never saves or sends them. Glide can look up your displays ahead of "
        + "time, but takes no picture before a move."
    static let useGlide = "Use Glide"
    static let cancel = "Cancel"
    static let saveFailed = "BetterTile could not change Window motion. Try again."

    // MARK: Screen Recording explanation

    static let sheetTitle = "Allow Screen Recording for Glide"
    static let why = "Glide animates snaps, Adaptive changes, Layout Wheel actions, Saved Layouts and Repair "
        + "Layout. It needs Screen Recording for its temporary pictures of the motion area."
    static let next = "Next, macOS asks you to allow Screen Recording. You can turn it off at any time in "
        + "System Settings > Privacy & Security > Screen & System Audio Recording. Without it, windows move "
        + "instantly. Window Previews uses the same access and has its own switch."
    static let settingsStep = "Turn on BetterTile in System Settings > Privacy & Security > Screen & System Audio "
        + "Recording. macOS may ask you to quit and reopen BetterTile."
}

/// What the row does when the user picks a mode. Choosing Glide only opens
/// the confirmation. Only Use Glide or Instant change the setting.
struct WindowMotionChoice: Equatable {
    /// The row shows the Glide confirmation.
    private(set) var confirmsGlide = false
    /// Why the last change failed. Nil when nothing failed.
    private(set) var error: String?

    /// The mode the picker shows: Glide while the confirmation is open.
    func shownMode(effective: WindowMotionMode) -> WindowMotionMode {
        confirmsGlide ? .spring : effective
    }

    /// - Parameters:
    ///   - effective: The mode the model uses now.
    ///   - apply: Saves a mode. It runs only for Instant.
    mutating func select(
        _ mode: WindowMotionMode,
        effective: WindowMotionMode,
        apply: (WindowMotionMode) -> Bool
    ) {
        error = nil
        switch mode {
        case .spring:
            confirmsGlide = effective != .spring
        case .instant:
            confirmsGlide = false
            guard effective != .instant else { return }
            if !apply(.instant) { error = WindowMotionText.saveFailed }
        }
    }

    /// Closes the confirmation. It saves nothing and asks for no access.
    mutating func cancel() {
        confirmsGlide = false
        error = nil
    }

    /// Saves Glide after the user confirms it.
    /// - Returns: True when the model saved Glide.
    mutating func useGlide(apply: (WindowMotionMode) -> Bool) -> Bool {
        guard confirmsGlide else { return false }
        confirmsGlide = false
        guard apply(.spring) else {
            error = WindowMotionText.saveFailed
            return false
        }
        error = nil
        return true
    }
}

/// The Window motion row: Glide or Instant, and why windows move instantly
/// when Glide cannot play. It reads the Screen Recording grant and Reduce
/// Motion only when it appears and after an event that can change them. It
/// takes no pictures and asks for access only after Use Glide or Allow.
struct WindowMotionRow: View {
    @Bindable var model: BetterTileModel
    @State private var state: WindowMotionState = .instant(.setting)
    @State private var choice = WindowMotionChoice()
    @State private var explainsAccess = false

    private var awaitsConfirmation: Bool {
        WindowMotionText.awaitsConfirmation(
            stored: model.configuration.windowMotion,
            effective: model.effectiveWindowMotion
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsRow(
                WindowMotionText.title,
                caption: WindowMotionText.caption,
                valueCaption: choice.confirmsGlide
                    ? nil : WindowMotionText.status(state, awaitsConfirmation: awaitsConfirmation),
                controlAlignment: .top
            ) {
                VStack(alignment: .trailing, spacing: SettingsSpacing.s2) {
                    Picker(WindowMotionText.title, selection: Binding(
                        get: { choice.shownMode(effective: model.effectiveWindowMotion) },
                        set: { select($0) }
                    )) {
                        ForEach(WindowMotionMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .settingsSegmented()
                    if !choice.confirmsGlide, WindowMotionText.offersAccess(state) {
                        Button(WindowMotionText.allowButton) { explainsAccess = true }
                            .controlSize(.small)
                            .buttonBorderShape(.capsule)
                            .fixedSize()
                    }
                }
            }
            if choice.confirmsGlide {
                WindowMotionGlideConfirmation(onUse: useGlide, onCancel: { choice.cancel() })
                    .padding(.horizontal, SettingsMetrics.rowInset)
                    .padding(.bottom, SettingsMetrics.rowVerticalPadding)
            }
            if let error = choice.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(SettingsFont.caption)
                    .foregroundStyle(SettingsColor.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SettingsMetrics.rowInset)
                    .padding(.bottom, SettingsMetrics.rowVerticalPadding)
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: model.configuration.windowMotion) { refresh() }
        .onChange(of: model.effectiveWindowMotion) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        )) { _ in refresh() }
        .sheet(isPresented: $explainsAccess, onDismiss: refresh) {
            WindowMotionAccessSheet()
        }
    }

    private func select(_ mode: WindowMotionMode) {
        choice.select(mode, effective: model.effectiveWindowMotion) { model.setWindowMotion($0) }
        refresh()
    }

    private func useGlide() {
        let saved = choice.useGlide { model.setWindowMotion($0) }
        refresh()
        // Use Glide is the direct action. The explanation opens only now,
        // and macOS asks only after Continue in it.
        if saved, WindowMotionText.offersAccess(state) { explainsAccess = true }
    }

    private func refresh() {
        state = model.windowMotionState
    }
}

/// The small confirmation under the Window motion row. It shows what Glide
/// captures before the setting changes. It asks for no access.
struct WindowMotionGlideConfirmation: View {
    let onUse: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            Text(WindowMotionText.confirmTitle)
                .font(SettingsFont.headline)
                .foregroundStyle(SettingsColor.text1)
            paragraph(WindowMotionText.disclosure)
            paragraph(WindowMotionText.handling)
            HStack(spacing: SettingsSpacing.s2) {
                Spacer()
                // No Return shortcut: only a click on Use Glide saves Glide.
                Button(WindowMotionText.cancel, action: onCancel)
                Button(WindowMotionText.useGlide, action: onUse)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .padding(SettingsSpacing.s3)
        .background(SettingsColor.fill, in: .rect(cornerRadius: SettingsRadius.inner))
        .accessibilityElement(children: .contain)
        .onExitCommand(perform: onCancel)
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(SettingsFont.caption)
            .foregroundStyle(SettingsColor.text2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Explains Screen Recording before macOS asks for it. The system request
/// runs only from Continue, never at launch or on a snap.
struct WindowMotionAccessSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showsSettingsStep = false
    private let request: @MainActor () -> Bool
    private let openSettings: @MainActor () -> Void

    /// - Parameter request: Asks macOS for access. It runs only from Continue.
    init(request: @escaping @MainActor () -> Bool = { SystemScreenCaptureAccess().request() },
         openSettings: @escaping @MainActor () -> Void = { WindowMotionAccessSheet.openScreenRecordingSettings() }) {
        self.request = request
        self.openSettings = openSettings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s3) {
            Text(WindowMotionText.sheetTitle)
                .font(SettingsFont.sheetTitle)
                .fixedSize(horizontal: false, vertical: true)
            if showsSettingsStep {
                paragraph(WindowMotionText.settingsStep)
            } else {
                paragraph(WindowMotionText.why)
                paragraph(WindowMotionText.handling)
                paragraph(WindowMotionText.next)
            }
            HStack(spacing: SettingsSpacing.s3) {
                Spacer()
                if showsSettingsStep {
                    Button("Done") { dismiss() }
                    Button("Open System Settings") {
                        openSettings()
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Not Now") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Continue") {
                        // macOS prompts only the first time. When it shows no
                        // prompt and the grant is still off, the user turns it
                        // on in System Settings.
                        if request() { dismiss() } else { showsSettingsStep = true }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.top, SettingsSpacing.s2)
        }
        .font(SettingsFont.body)
        .padding(SettingsSpacing.s6)
        .frame(width: 440)
        .background(Color(nsColor: .windowBackgroundColor))
        .onExitCommand { dismiss() }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(SettingsColor.text2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
