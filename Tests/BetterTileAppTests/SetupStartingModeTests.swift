import AppKit
import SwiftUI
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileCore

@Test(.appTestApplication) @MainActor
func setupTakesPriorityOverReconnectingDesktopsAtLaunch() {
    let version = SetupAssistantView.currentVersion
    for granted in [true, false] {
        #expect(SetupPage.atLaunch(completionVersion: 0, granted: granted) == .welcome)
    }
    #expect(SetupPage.atLaunch(completionVersion: version - 1, granted: true) == .whatsNew)
    #expect(SetupPage.atLaunch(completionVersion: version - 1, granted: false) == .accessibility)
    #expect(SetupPage.atLaunch(completionVersion: version, granted: false) == .accessibility)
    #expect(SetupPage.atLaunch(completionVersion: version, granted: true) == nil)
    #expect(SetupPage(diagnosticName: "whatsNew") == .whatsNew)
}

/// What’s New opens once for a user who updates. It never completes Setup for a new user.
@Test(.appTestApplication) @MainActor
func whatsNewOpensOnceAndLeavesAnUnfinishedSetupAlone() {
    _ = NSApplication.shared
    let model = makeModel(system: FakeAppWindowSystem())
    defer { model.shutdown() }
    SetupAssistantView.markWhatsNewSeen(model: model)
    #expect(model.configuration.setupCompletionVersion == 0)
    model.updateConfiguration { $0.setupCompletionVersion = 1 }
    SetupAssistantView.markWhatsNewSeen(model: model)
    #expect(SetupPage.atLaunch(completionVersion: model.configuration.setupCompletionVersion, granted: true) == nil)
}

/// The app delegate tells the holder about each close, also while the holder replaces a window.
@MainActor private final class SetupWindowCloser: NSObject, NSWindowDelegate {
    let holder = SetupWindowHolder()
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === holder.window { holder.windowWillClose() }
    }
}

/// Setup and What’s New share one window. A menu command shows the page that it names.
@Test(.appTestApplication) @MainActor
func setupAndWhatsNewReplaceEachOther() {
    _ = NSApplication.shared
    let model = makeModel(system: FakeAppWindowSystem())
    defer { model.shutdown() }
    model.updateConfiguration { $0.setupCompletionVersion = 1 }
    let delegate = SetupWindowCloser(), holder = delegate.holder
    let setup = holder.open(.accessibility, model: model, delegate: delegate)
    #expect(setup.created && setup.window.title.hasSuffix("Setup"))
    #expect(holder.open(.welcome, model: model, delegate: delegate).window === setup.window)
    #expect(model.configuration.setupCompletionVersion == 1)

    let news = holder.open(.whatsNew, model: model, delegate: delegate)
    #expect(news.created && news.window !== setup.window && news.window.title.hasPrefix("What’s New"))
    #expect(model.configuration.setupCompletionVersion == SetupAssistantView.currentVersion)
    #expect(!holder.open(.whatsNew, model: model, delegate: delegate).created)

    let again = holder.open(.welcome, model: model, delegate: delegate)
    #expect(again.created && again.window.title.hasSuffix("Setup"))
    #expect(holder.window === again.window)
    again.window.close()
    #expect(holder.window == nil)
}

/// The Setup Assistant's starting mode becomes the default and switches
/// every current desktop that still uses the old default.
@Test(.appTestApplication) @MainActor
func startingModeSwitchesEveryDesktopOnTheOldDefault() async throws {
    _ = NSApplication.shared
    let system = FakeAppWindowSystem()
    let second = DisplaySnapshot(id: DisplayID(rawValue: "second"), frame: BTRect(x: 1000, y: 0, width: 1200, height: 800),
                                 visibleFrame: BTRect(x: 1000, y: 0, width: 1200, height: 800), isMain: false)
    system.availableDisplays = [system.mainDisplay, second]
    system.windows.append(WindowSnapshot(
        id: WindowID(rawValue: "peer"), processIdentifier: 43,
        frame: BTRect(x: 100, y: 100, width: 500, height: 400), displayID: system.mainDisplay.id))
    system.windows.append(WindowSnapshot(
        id: WindowID(rawValue: "far"), processIdentifier: 44,
        frame: BTRect(x: 1100, y: 100, width: 500, height: 400), displayID: second.id))
    let model = makeModel(system: system)
    defer { model.shutdown() }
    #expect(model.configuration.defaultLayoutMode == .manual)

    model.applyStartingMode(.bento)

    #expect(model.configuration.defaultLayoutMode == .bento)
    #expect(model.activeMode(for: system.mainDisplay.id) == .bento)
    #expect(model.activeMode(for: second.id) == .bento)
    // Adaptive arranges the two main-display windows side by side.
    let arranged = await waitFor {
        let frames = system.windows.filter { $0.displayID == system.mainDisplay.id }.map(\.frame)
        return frames.count == 2 && frames[0].intersection(frames[1]) == nil
            && frames.allSatisfy { PlacementBounds.isContained($0, in: system.mainDisplay.visibleFrame) }
    }
    #expect(arranged, "\(system.windows.map { ($0.id, $0.frame) })")
}

/// A desktop the user already moved to another mode keeps that mode.
@Test(.appTestApplication) @MainActor
func startingModeKeepsADesktopTheUserAlreadyChanged() async throws {
    _ = NSApplication.shared
    let system = FakeAppWindowSystem()
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.setActiveMode(.tabbed)
    try #require(await waitFor { model.activeMode(for: system.mainDisplay.id) == .tabbed })

    model.applyStartingMode(.bento)

    #expect(model.configuration.defaultLayoutMode == .bento)
    #expect(model.activeMode(for: system.mainDisplay.id) == .tabbed)
}

@Test func setupTourGoesBackTheWayItCame() {
    for items in [SetupFeature.tour, SetupFeature.new] {
        #expect(items.compactMap { $0.next(in: items)?.previous(in: items) } == items.dropLast())
        #expect(items[0].previous(in: items) == nil)
    }
}

@Test func setupPermissionChangesRespectFeaturePreviews() {
    #expect(SetupPage.accessibility.afterPermissionChange(granted: true) == .mode)
    #expect(SetupPage.mode.afterPermissionChange(granted: false) == .accessibility)
    for granted in [true, false] {
        #expect(SetupPage.features.afterPermissionChange(granted: granted) == .features)
        #expect(SetupPage.welcome.afterPermissionChange(granted: granted) == .welcome)
    }
}

@Test(.appTestApplication) @MainActor
func setupRechecksPermissionBeforeStartingWithoutTheTour() {
    _ = NSApplication.shared
    let system = FakeAppWindowSystem()
    let model = makeModel(system: system)
    defer { model.shutdown() }
    let before = system.windows.map(\.frame)
    var closes = 0
    model.hasAccessibilityPermission = true
    system.permission = false
    SetupAssistantView.finish(model: model, mode: .bento) { closes += 1 }
    #expect(closes == 0)
    #expect(model.configuration.setupCompletionVersion == 0)
    #expect(model.configuration.defaultLayoutMode == .manual)
    #expect(!model.hasAccessibilityPermission)

    system.permission = true
    SetupAssistantView.finish(model: model, mode: .manual) { closes += 1 }
    #expect(closes == 1)
    #expect(model.configuration.setupCompletionVersion == SetupAssistantView.currentVersion)
    #expect(system.windows.map(\.frame) == before)
}

@Test(.appTestApplication) @MainActor
func setupTracksPermissionChangesAfterTheFastPollingWindow() async throws {
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    system.permission = false
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.requestAccessibilityPermission()
    try #require(model.isWaitingForAccessibilityPermission)
    try #require(await system.waitFor(timeout: .seconds(90)) { !model.isWaitingForAccessibilityPermission })
    #expect(model.accessibilityCheckMessage != nil)
    model.recheckAccessibilityPermission()
    #expect(model.accessibilityCheckMessage != nil)

    system.permission = true
    system.accessibilityScope = .selectedApplications
    model.recheckAccessibilityPermission()
    #expect(model.hasScopedAccess)
    #expect(model.accessibilityCheckMessage == nil)
    #expect(model.statusMessage == BetterTileModel.scopedAccessMessage)
    let before = system.applicationObservationRepairs
    #expect(model.refreshPermission())
    #expect(system.applicationObservationRepairs == before)
    // The set of allowed apps can change without a change in scope.
    model.recheckAccessibilityPermission()
    #expect(system.applicationObservationRepairs == before + 1)
    system.accessibilityScope = .allApplications
    #expect(model.refreshPermission())
    #expect(!model.hasScopedAccess)
    #expect(system.applicationObservationRepairs == before + 2)
    #expect(model.statusMessage == BetterTileModel.accessibilityGranted)
    model.statusMessage = "Unrelated command"
    system.accessibilityScope = .unknown
    #expect(model.refreshPermission())
    #expect(!model.hasScopedAccess)
    #expect(model.statusMessage == "Unrelated command")
    let unknown = system.applicationObservationRepairs
    model.recheckAccessibilityPermission()
    #expect(system.applicationObservationRepairs == unknown + 1)
    system.permission = false
    #expect(!model.refreshPermission())
    #expect(!model.hasScopedAccess)
}
