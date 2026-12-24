import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor final class FakeLaunchAtLogin: LaunchAtLoginService {
    struct Refusal: LocalizedError {
        var errorDescription: String? { "The operation could not be completed." }
    }

    var state: LaunchAtLoginState
    var requests: [Bool] = []
    var openedLoginItems = 0
    /// When set, a request fails and macOS keeps its previous state.
    var failure: (any Error)?
    /// The state macOS reports after a successful registration.
    var registeredState: LaunchAtLoginState = .on

    init(_ state: LaunchAtLoginState) {
        self.state = state
    }

    func setEnabled(_ enabled: Bool) throws {
        requests.append(enabled)
        if let failure { throw failure }
        state = enabled ? registeredState : .off
    }

    func openLoginItemsSettings() {
        openedLoginItems += 1
    }
}

@MainActor @Suite(.appTestApplication, .serialized) struct GeneralSettingsTests {
    @Test func menuBarIconSettingReachesTheStatusItems() {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        var visibility: [MenuBarItemVisibility] = []
        model.setMenuBarItemsVisible = { visibility.append($0) }
        model.updateConfiguration { $0.showMenuBarIcon = false }
        model.updateConfiguration { $0.showDockIcon = false }
        model.updateConfiguration { $0.showMenuBarIcon = true }
        model.updateConfiguration { $0.showRepairMenuBarItem = false }
        model.updateConfiguration { $0.showMenuBarIcon = false }
        model.updateConfiguration { $0.showRepairMenuBarItem = true }
        model.updateConfiguration { $0.showMenuBarIcon = true }
        #expect(visibility.map(\.main) == [false, true, true, false, false, true])
        #expect(visibility.map(\.repair) == [false, true, false, false, false, true])
    }

    @Test func requestingAccessibilityRemembersThatMacOSShowedItsPrompt() {
        let system = FakeAppWindowSystem()
        system.permission = false
        let model = makeModel(system: system)
        defer { model.shutdown() }
        #expect(!model.configuration.accessibilityPromptRequested)
        model.requestAccessibilityPermission()
        #expect(model.configuration.accessibilityPromptRequested)
        // The request still explains where to enable access.
        #expect(model.statusMessage?.contains("Accessibility") == true)
    }

}

/// The Launch at login switch shows the state macOS reports, not the state the user asked for.
/// These tests drive the hosted switch with a fake service, so no real login item changes.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct LaunchAtLoginSettingsTests {
    @MainActor private struct Page {
        let model: BetterTileModel
        let host: SettingsSnapshotHost

        /// The first switch on the page, in the Startup group.
        var toggle: NSSwitch? {
            func switches(_ view: NSView) -> [NSSwitch] {
                ((view as? NSSwitch).map { [$0] } ?? []) + view.subviews.flatMap(switches)
            }
            return switches(host.view).max { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
        }

        func waitForToggle(_ description: String, _ ready: (NSSwitch) -> Bool) async throws {
            try await waitForSettingsUI(description, in: host.view) { toggle.map(ready) ?? false }
        }

        func close() {
            host.close()
            model.shutdown()
        }
    }

    private func makePage(_ service: FakeLaunchAtLogin) throws -> Page {
        let model = makeModel(system: FakeAppWindowSystem())
        let page = SettingsTestFactory.makeGeneralSettingsPage(
            model: model, openSetup: {}, search: "", openShortcuts: {}, openSnapZones: {}, launchAtLogin: service
        )
        let host = try SettingsSnapshotHost(page, dark: false, width: 770, height: 900, fitHeight: false)
        return Page(model: model, host: host)
    }

    @Test(arguments: [(LaunchAtLoginState.off, true), (.on, false)])
    func switchRegistersOrUnregistersAndShowsTheNewState(initial: LaunchAtLoginState, enabled: Bool) async throws {
        let service = FakeLaunchAtLogin(initial)
        let page = try makePage(service)
        defer { page.close() }
        try await page.waitForToggle("the initial state") { $0.state == (enabled ? .off : .on) }
        try #require(page.toggle).performClick(nil)
        try await page.waitForToggle("the changed state") { $0.state == (enabled ? .on : .off) }
        #expect(service.requests == [enabled])
        #expect(service.state == (enabled ? .on : .off))
        #expect(page.model.statusMessage == nil)
    }

    /// macOS can register BetterTile but wait for the user's approval in Login Items. The switch stays on.
    @Test func registrationThatNeedsApprovalKeepsTheSwitchOn() async throws {
        let service = FakeLaunchAtLogin(.off)
        service.registeredState = .needsApproval
        let page = try makePage(service)
        defer { page.close() }
        try await page.waitForToggle("the initial state") { $0.state == .off }
        try #require(page.toggle).performClick(nil)
        try await page.waitForToggle("the switch after registration") { $0.state == .on }
        #expect(service.requests == [true])
        #expect(service.state == .needsApproval)
        #expect(page.model.statusMessage == nil)
    }

    @Test(arguments: [(LaunchAtLoginState.off, true), (.on, false)])
    func aRefusedChangeKeepsTheReportedStateAndExplainsTheFailure(
        initial: LaunchAtLoginState, enabled: Bool
    ) async throws {
        let service = FakeLaunchAtLogin(initial)
        service.failure = FakeLaunchAtLogin.Refusal()
        let page = try makePage(service)
        defer { page.close() }
        let shown: NSControl.StateValue = initial == .on ? .on : .off
        try await page.waitForToggle("the initial state") { $0.state == shown }
        try #require(page.toggle).performClick(nil)
        try await waitForSettingsUI("the failure message", in: page.host.view) { page.model.statusMessage != nil }
        #expect(service.requests == [enabled])
        #expect(page.model.statusMessage
            == "Launch at login could not change: The operation could not be completed.")
        try await page.waitForToggle("the state macOS still reports") { $0.state == shown }
    }

}

/// Offline snapshots of General and of the Settings window. They write PNGs only when `BT_SNAPSHOT_DIR` is set.
@MainActor @Suite(.appTestApplication, .serialized) struct GeneralSettingsSnapshotTests {
    nonisolated static let snapshotDirectory = ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"]

    enum State: String, CaseIterable {
        case normal, accessibilityFirstRequest, accessibilityPromptDismissed, menuBarIconOff, loginNeedsApproval, overlayCaptureOn
    }

    struct Variant: CustomTestStringConvertible {
        var state: State, dark: Bool, width: Double
        var testDescription: String { "\(state.rawValue) \(dark ? "dark" : "light") \(Int(width))" }
    }

    nonisolated static let variants: [Variant] = snapshotDirectory == nil
        ? [Variant(state: .accessibilityFirstRequest, dark: false, width: 770)]
        : State.allCases.flatMap { state in
            [false, true].flatMap { dark in [770.0, 1070].map { Variant(state: state, dark: dark, width: $0) } }
        }

    private func write(_ bitmap: NSBitmapImageRep, name: String) throws {
        guard let directory = Self.snapshotDirectory else { return }
        let folder = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    }
}

@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct GeneralOverlayCaptureSettingsTests {
    @Test func captureToggleWritesConfigurationAndReflectsExternalChanges() async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let page = SettingsTestFactory.makeGeneralSettingsPage(
            model: model, openSetup: {}, search: "", openShortcuts: {}, openSnapZones: {},
            launchAtLogin: FakeLaunchAtLogin(.off)
        )
        let host = try SettingsSnapshotHost(page, dark: false, width: 770, height: 2400)
        defer { host.close() }
        func switches(_ view: NSView) -> [NSSwitch] {
            ((view as? NSSwitch).map { [$0] } ?? []) + view.subviews.flatMap(switches)
        }
        func captureToggle() -> NSSwitch? {
            // Startup orders Launch at login, Dock icon, then capture.
            // Like the Launch at login tests above, address the native switches by
            // their page position; SwiftUI owns the row's separate title element.
            let ordered = switches(host.view).sorted {
                $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY
            }
            return ordered.count >= 3 ? ordered[2] : nil
        }
        try await waitForSettingsUI("the capture toggle", in: host.view) { captureToggle() != nil }
        let toggle = try #require(captureToggle())
        #expect(toggle.state == .off)
        toggle.performClick(nil)
        try await waitForSettingsUI("capture enabled", in: host.view) {
            model.configuration.showsOverlaysInScreenRecordings && toggle.state == .on
        }
        toggle.performClick(nil)
        try await waitForSettingsUI("capture disabled", in: host.view) {
            !model.configuration.showsOverlaysInScreenRecordings && toggle.state == .off
        }
        model.updateConfiguration { $0.showsOverlaysInScreenRecordings = true }
        try await waitForSettingsUI("the external capture change", in: host.view) { toggle.state == .on }
    }

}

@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct GeneralResultPillsSettingsTests {

}
