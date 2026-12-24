import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

@Test func theGlideConfirmationSaysWhatThePictureHoldsAndWhereItGoes() {
    let text = WindowMotionText.disclosure + " " + WindowMotionText.handling
    for part in ["one moving window", "temporary picture", "when a snap starts", "moving windows",
                 "wallpaper", "visible parts of other apps", "motion area", "messages", "frozen",
                 "in memory", "when the window lands", "cancelled", "never saves or sends",
                 "look up your displays ahead of time", "no picture before a move",
                 "while the windows move", "what is behind them"] {
        #expect(text.contains(part), "missing: \(part)")
    }
    #expect(WindowMotionText.useGlide == "Use Glide")
    #expect(WindowMotionText.cancel == "Cancel")
    // The permission sheet stays short and repeats where the picture goes.
    #expect(WindowMotionText.why.contains("temporary picture"))
    #expect(WindowMotionText.next.contains("Window Previews"))
}

@Test func cancelSavesNothing() {
    var choice = WindowMotionChoice()
    var applied: [WindowMotionMode] = []
    choice.select(.spring, effective: .instant) { applied.append($0); return true }
    choice.cancel()
    #expect(!choice.confirmsGlide)
    #expect(choice.shownMode(effective: .instant) == .instant)
    #expect(choice.error == nil)
    #expect(applied.isEmpty)
    // Use Glide after Cancel saves nothing either.
    #expect(!choice.useGlide { applied.append($0); return true })
    #expect(applied.isEmpty)
}

@Test func useGlideSavesGlideOnce() {
    var choice = WindowMotionChoice()
    var applied: [WindowMotionMode] = []
    choice.select(.spring, effective: .instant) { applied.append($0); return true }
    #expect(choice.useGlide { applied.append($0); return true })
    #expect(applied == [.spring])
    #expect(!choice.confirmsGlide)
    #expect(choice.error == nil)
}

@Test func choosingInstantAppliesAtOnceAndClosesTheConfirmation() {
    var choice = WindowMotionChoice()
    var applied: [WindowMotionMode] = []
    choice.select(.instant, effective: .spring) { applied.append($0); return true }
    #expect(applied == [.instant])
    #expect(!choice.confirmsGlide)

    // Instant while the confirmation is open closes it. Instant is already in
    // use, so nothing is saved.
    applied = []
    choice.select(.spring, effective: .instant) { applied.append($0); return true }
    choice.select(.instant, effective: .instant) { applied.append($0); return true }
    #expect(!choice.confirmsGlide)
    #expect(applied.isEmpty)

    // Glide that is already in use needs no new confirmation.
    choice.select(.spring, effective: .spring) { applied.append($0); return true }
    #expect(!choice.confirmsGlide)
    #expect(applied.isEmpty)
}

extension WindowMotionState {
    static let allForTests: [WindowMotionState] = [
        .spring, .instant(.setting), .instant(.springUnavailable), .instant(.identityChecksDisabled),
        .instant(.reduceMotion), .instant(.screenRecordingNotAllowed),
    ]
}

@Test(.appTestApplication) @MainActor func glideNeedsApprovalOnThisMacAndInstantRevokesIt() throws {
    let name = "GlideChoice-" + UUID().uuidString
    let defaults = MemoryDefaults()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ConfigurationStore(fileURL: root.appendingPathComponent("configuration.json"))
    func launch() -> BetterTileModel {
        BetterTileModel(store: store, system: FakeAppWindowSystem(), startRuntime: false, motionDefaults: defaults)
    }
    let environment = DiagnosticsReport.Environment(
        appVersion: "1", appBuild: "1", macOSVersion: "26", macOSBuild: "test", architecture: "arm64",
        accessibilityGranted: true, privateAPIsDisabled: false, automaticUpdateChecks: nil)
    let first = launch()
    first.updateConfiguration { $0.windowMotion = .spring }
    first.flushConfiguration()
    #expect(first.effectiveWindowMotion == .instant)
    first.shutdown()
    let saved = try Data(contentsOf: store.fileURL)
    defaults.set("true", forKey: "BetterTileGlideVisibleSceneV2")
    // An approval of the earlier, smaller scope must be asked again.
    defaults.set(true, forKey: "BetterTileGlideVisibleSceneV1")
    let previous = launch()
    #expect(previous.configuration.windowMotion == .spring && previous.effectiveWindowMotion == .instant)
    #expect(previous.diagnosticsReport(environment: environment).text.contains("Window motion: Instant\n"))
    #expect(previous.setWindowMotion(.spring))
    #expect(previous.effectiveWindowMotion == .spring)
    previous.shutdown()
    let confirmed = launch()
    #expect(confirmed.effectiveWindowMotion == .spring)
    #expect(confirmed.diagnosticsReport(environment: environment).text.contains("Window motion: Glide\n"))
    confirmed.updateConfiguration { $0.windowMotion = .instant }
    #expect(confirmed.effectiveWindowMotion == .instant)
    #expect(defaults.object(forKey: "BetterTileGlideVisibleSceneV2") == nil)
    confirmed.shutdown()
    // Putting the same saved file back cannot renew a revoked approval.
    try saved.write(to: store.fileURL, options: .atomic)
    let imported = launch()
    defer { imported.shutdown() }
    #expect(imported.configuration.windowMotion == .spring)
    #expect(imported.effectiveWindowMotion == .instant)
    #expect(imported.setWindowMotion(.spring))
    #expect(imported.setWindowMotion(.instant))
    #expect(defaults.object(forKey: "BetterTileGlideVisibleSceneV2") == nil)
}
