import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication) struct GeneralSettingsIconTests {
    @Test(arguments: ["dark", "unknown-future-icon"])
    func defaultsAndUnknownChoicesSelectDark(rawValue: String) {
        let picker = AppIconPicker(selectedRawValue: .constant(rawValue), finderIconUpdateFailed: .constant(false))
        #expect(picker.selected == .dark)
        let configuration = BetterTileConfiguration()
        #expect(GeneralSettings.startupIsAtDefault(configuration: configuration, iconRawValue: rawValue))
        #expect(!GeneralSettings.startupIsAtDefault(configuration: configuration, iconRawValue: "classic"))
    }

    /// The caption tells a user with an older pin how to pin BetterTile again. Keep in Dock needs
    /// the running Dock icon, so with Show Dock icon off the caption points to that switch first.
    /// With Dark selected, it also says that Dark follows the macOS icon style.
    @Test(arguments: AppIconStyle.allCases)
    func appIconCaptionExplainsThePinnedDockIcon(selection: AppIconStyle) {
        let follows = selection == .dark ? "Dark follows the macOS Icon & widget style, including Clear and Tinted. " : ""
        #expect(GeneralSettings.appIconCaption(showDockIcon: true, selection: selection)
            == "Changes BetterTile’s icon in Finder and in the Dock. " + follows
            + "If a pinned Dock icon keeps an old image, "
            + "quit BetterTile and remove it from the Dock, then open BetterTile and choose Options › Keep in Dock.")
        #expect(GeneralSettings.appIconCaption(showDockIcon: false, selection: selection)
            == "Changes BetterTile’s icon in Finder and on a pinned Dock icon. " + follows
            + "If a pinned Dock icon keeps an old image, turn on Show Dock icon above to pin BetterTile again.")
    }

    /// While the saved Dark choice waits for a different Dock session, the caption says when a
    /// pinned Dock icon follows. Only Dark with the marker saved shows the sentence.
    @Test(arguments: AppIconStyle.allCases)
    func appIconCaptionSaysWhenAPinnedDockIconFollows(selection: AppIconStyle) {
        let sentence = "A pinned Dock icon follows after the Dock restarts, for example at the next login, "
            + "once BetterTile opens. "
        for showDockIcon in [false, true] {
            let waiting = GeneralSettings.appIconCaption(showDockIcon: showDockIcon, selection: selection,
                                                         darkWaitsForDock: true)
            let plain = GeneralSettings.appIconCaption(showDockIcon: showDockIcon, selection: selection)
            #expect(waiting.contains(sentence) == (selection == .dark))
            #expect(!plain.contains(sentence))
            if selection == .dark {
                #expect(waiting.contains("Clear and Tinted. " + sentence + "If a pinned Dock icon keeps an old image"))
            } else {
                #expect(waiting == plain)
            }
        }
    }

    /// Fable E1: the hosted General page passes the stored choice and the Dock-wait marker into the
    /// App icon caption. A constant in the view fails one of the cases. The row reports its caption
    /// through a frame probe, not through the Accessibility tree.
    @Test(.settingsUI, arguments: [
        (nil as String?, "S" as String?, true),
        (nil, nil, false),
        ("dark", AppIconStyle.pendingDockSession, true),
        ("ice", AppIconStyle.pendingDockSession, false),
    ])
    func hostedAppIconRowShowsTheStoredMarker(stored: String?, marker: String?, showsSentence: Bool) async throws {
        let model = makeOffscreenModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.hasAccessibilityPermission = true
        let defaults = MemoryDefaults()
        defaults.set(stored, forKey: AppIconStyle.defaultsKey)
        defaults.set(marker, forKey: AppIconStyle.darkWaitsForDockKey)
        let page = SettingsTestFactory.makeGeneralSettingsPage(
            model: model, openSetup: {}, search: "", openShortcuts: {}, openSnapZones: {},
            launchAtLogin: FakeLaunchAtLogin(.off)
        )
        let probe = SettingsFrameProbe()
        let host = try SettingsSnapshotHost(page.defaultAppStorage(defaults).environment(\.settingsFrameProbe, probe),
                                            dark: false, width: 850, height: 1600, fitHeight: false)
        defer { host.close() }
        let prefix = GeneralSettings.appIconCaptionProbePrefix
        func captions() -> [String] {
            probe.frames.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        }
        try await waitForSettingsUI("the App icon row", in: host.view) { !captions().isEmpty }
        let selection = AppIconStyle(rawValue: stored ?? "dark") ?? .defaultStyle
        #expect(captions() == [GeneralSettings.appIconCaption(showDockIcon: model.configuration.showDockIcon,
                                                              selection: selection, darkWaitsForDock: showsSentence)])
        #expect(captions().first?.contains("A pinned Dock icon follows after the Dock restarts") == showsSentence)
    }

    /// A Dark pick after Ice Blue keeps `"dark"` until a launch in another Dock session removes it.
    /// Like `@AppStorage`, the binding then reads its default, so the picker shows Dark throughout.
    @Test func pickerShowsDarkWhileAndAfterTheSavedChoiceWaits() {
        let defaults = MemoryDefaults()
        defaults.set("ice", forKey: AppIconStyle.defaultsKey)
        let finder = FakeFinderIcon()
        var failed = false
        let picker = AppIconPicker(
            selectedRawValue: Binding(
                get: { defaults.string(forKey: AppIconStyle.defaultsKey) ?? AppIconStyle.defaultStyle.rawValue },
                set: { defaults.set($0, forKey: AppIconStyle.defaultsKey) }
            ),
            finderIconUpdateFailed: Binding(get: { failed }, set: { failed = $0 }),
            applyAppIcon: { finder.apply($0, defaults: defaults) }
        )
        picker.select(.ice)
        #expect(picker.selected == .ice)
        picker.select(.dark)
        #expect(!failed)
        #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
        #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == "S")
        #expect(picker.selected == .dark)
        finder.dockSession = "T"
        finder.apply(defaults: defaults)
        #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
        #expect(picker.selected == .dark)
    }

    /// Reset only applies Dark. With `"dark"` and a marker saved, it keeps both in the same Dock
    /// session and removes both in another one.
    @Test(arguments: ["S", "T"])
    func startupResetReleasesTheSavedDarkOnlyInAnotherDockSession(session: String) {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let defaults = MemoryDefaults()
        defaults.set("dark", forKey: AppIconStyle.defaultsKey)
        defaults.set("S", forKey: AppIconStyle.darkWaitsForDockKey)
        let finder = FakeFinderIcon()
        finder.dockSession = session
        var rawValue = "dark"
        let result = GeneralSettings.resetStartup(
            model: model, iconRawValue: Binding(get: { rawValue }, set: { rawValue = $0 }), defaults: defaults,
            applyAppIcon: { finder.apply($0, defaults: defaults) }
        )
        #expect(result)
        let released = session != "S"
        #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == (released ? nil : "dark"))
        #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == (released ? nil : "S"))
    }

    /// Reset from a saved alternate clears BetterTile's icon. The Dock session may still hold the
    /// alternate, so `"dark"` and the marker stay.
    @Test func startupResetFromASavedAlternateKeepsDarkAndTheMarker() {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let defaults = MemoryDefaults()
        let finder = FakeFinderIcon()
        finder.pick(.classic, defaults: defaults)
        var rawValue = "classic"
        let result = GeneralSettings.resetStartup(
            model: model,
            iconRawValue: Binding(get: { rawValue }, set: { rawValue = $0; defaults.set($0, forKey: AppIconStyle.defaultsKey) }),
            defaults: defaults,
            applyAppIcon: { finder.apply($0, defaults: defaults) }
        )
        #expect(result)
        #expect(finder.writes == [.classic, .dark])
        #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
        #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == "S")
    }

    @Test(arguments: AppIconStyle.allCases)
    func selectionKeepsChoiceOnFinderFailureAndAllowsRetry(style: AppIconStyle) {
        var rawValue = "dark"
        var failed = false
        var succeeds = false
        var choices: [AppIconStyle] = []
        let picker = AppIconPicker(
            selectedRawValue: Binding(get: { rawValue }, set: { rawValue = $0 }),
            finderIconUpdateFailed: Binding(get: { failed }, set: { failed = $0 }),
            applyAppIcon: { choices.append($0); return succeeds }
        )
        picker.select(style)
        #expect(rawValue == style.rawValue)
        #expect(picker.selected == style)
        #expect(failed)
        succeeds = true
        picker.select(style)
        #expect(choices == [style, style])
        #expect(!failed)
    }

    @Test(arguments: [false, true])
    func startupResetSelectsDarkAndPropagatesFinderResult(succeeds: Bool) {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.configuration.showMenuBarIcon = false
        model.configuration.showDockIcon = true
        let original = model.configuration
        var rawValue = "classic"
        let defaults = MemoryDefaults()
        defaults.set(rawValue, forKey: AppIconStyle.defaultsKey)
        var choices: [AppIconStyle] = []
        let result = GeneralSettings.resetStartup(
            model: model, iconRawValue: Binding(get: { rawValue }, set: { rawValue = $0 }), defaults: defaults,
            applyAppIcon: { choices.append($0); return succeeds }
        )
        #expect(result == succeeds)
        #expect(rawValue == "dark")
        #expect(choices == [.dark])
        // Show menu bar icon lives on the Menu Bar page now, so General's reset leaves it off.
        var expected = original
        expected.showDockIcon = false
        #expect(model.configuration == expected)
        #expect(GeneralSettings.startupIsAtDefault(configuration: model.configuration, iconRawValue: rawValue))
    }

    /// Without a saved icon choice the app already shows the default icon. Reset must not replace a
    /// Finder icon the user set outside BetterTile, now or at the next launch.
    @Test func startupResetWithoutASavedIconChoiceLeavesTheFinderIconAlone() {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.configuration.showDockIcon = true
        let defaults = MemoryDefaults()
        var written: [String] = []
        let result = GeneralSettings.resetStartup(
            model: model, iconRawValue: Binding(get: { AppIconStyle.defaultStyle.rawValue }, set: { written.append($0) }),
            defaults: defaults,
            applyAppIcon: { _ in Issue.record("Reset must not write the Finder icon without a saved choice"); return false }
        )
        #expect(result)
        #expect(written.isEmpty)
        #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
        #expect(!model.configuration.showDockIcon)
        #expect(model.configuration.showMenuBarIcon)
    }
}
