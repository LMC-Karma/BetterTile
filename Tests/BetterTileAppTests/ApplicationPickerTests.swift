import AppKit
import SwiftUI
import BetterTileMacOS
import Foundation
import Synchronization
import Testing
@testable import BetterTileApp

private func appChoice(_ id: String, _ name: String, path: String? = nil) -> ApplicationChoice {
    ApplicationChoice(bundleIdentifier: id, name: name, url: URL(filePath: path ?? "/Applications/\(name).app"))
}

@Test(.appTestApplication) func appCatalogEnumeratesUtilitiesAndSkipsMalformedAndNestedBundles() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    func bundle(_ path: String, metadata: [String: String]) throws {
        let contents = root.appending(path: path).appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var metadata = metadata
        metadata["CFBundleExecutable"] = "TestExecutable"
        let executable = contents.appending(path: "MacOS/TestExecutable")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let data = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
    }
    try bundle("Editor.app", metadata: ["CFBundleIdentifier": "test.editor", "CFBundleDisplayName": "Editor Display"])
    try bundle("Utilities/Helper.app", metadata: ["CFBundleIdentifier": "test.helper", "CFBundleName": "Utility"])
    try bundle("Editor.app/Contents/Helpers/Private.app", metadata: ["CFBundleIdentifier": "test.nested"])
    try bundle("MissingIdentifier.app", metadata: [:])
    try bundle("BlankIdentifier.app", metadata: ["CFBundleIdentifier": "  "])
    try bundle("Fallback.app", metadata: ["CFBundleIdentifier": "test.fallback"])
    try bundle(".Hidden.app", metadata: ["CFBundleIdentifier": "test.hidden"])
    try bundle("NotAnApp.bundle", metadata: ["CFBundleIdentifier": "test.notapp"])
    let malformed = root.appending(path: "Malformed.app/Contents")
    try FileManager.default.createDirectory(at: malformed, withIntermediateDirectories: true)
    try Data("not a plist".utf8).write(to: malformed.appending(path: "Info.plist"))

    let apps = ApplicationCatalog.enumerate(directories: [root, root, root.appending(path: "Absent")])
    #expect(apps.map(\.id) == ["test.editor", "test.fallback", "test.helper"])
    // Finder names follow the bundle folders for these unregistered fixtures.
    #expect(apps.map(\.name) == ["Editor", "Fallback", "Helper"])
    #expect(apps.last?.url.resolvingSymlinksInPath().path == root.appending(path: "Utilities/Helper.app").resolvingSymlinksInPath().path)
    #expect(ApplicationCatalog.application(at: root.appending(path: "NotAnApp.bundle")) == nil)
    #expect(ApplicationCatalog.application(at: root.appending(path: "Malformed.app")) == nil)
}

private struct CatalogFixture {
    enum Executable { case regular, missing, nonExecutable, directory, symlink }
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    func application(_ path: String, executable kind: Executable = .regular, wrapper: Bool = false) throws -> URL {
        let url = root.appending(path: path)
        let contents = wrapper ? url.appending(path: "Wrapper/Inner.app") : url.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let executable = contents.appending(path: wrapper ? "TestExecutable" : "MacOS/TestExecutable")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch kind {
        case .missing: break
        case .directory:
            try FileManager.default.createDirectory(at: executable, withIntermediateDirectories: true)
        case .regular, .nonExecutable, .symlink:
            let target = kind == .symlink ? contents.appending(path: "RealExecutable") : executable
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: target)
            try FileManager.default.setAttributes([.posixPermissions: kind == .nonExecutable ? 0o644 : 0o755],
                                                 ofItemAtPath: target.path)
            if kind == .symlink {
                try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: target)
            }
        }
        let metadata = ["CFBundleIdentifier": "test.fixture", "CFBundleName": "Fixture",
                        "CFBundleExecutable": "TestExecutable", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        if wrapper {
            try FileManager.default.createSymbolicLink(atPath: url.appending(path: "WrappedBundle").path,
                                                       withDestinationPath: "Wrapper/Inner.app")
        }
        return url
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test(.appTestApplication) func appCatalogAcceptsWrapperForEnumerationAndBrowse() throws {
    let fixture = CatalogFixture()
    defer { fixture.remove() }
    let url = try fixture.application("Student.app", wrapper: true)
    let bundle = try #require(Bundle(url: url))
    #expect(bundle.bundleIdentifier == "test.fixture")
    #expect(bundle.executableURL != nil)
    #expect(!FileManager.default.fileExists(atPath: url.appending(path: "Contents/Info.plist").path))
    let choice = ApplicationCatalog.application(at: url)
    #expect(choice?.id == "test.fixture")
    #expect(choice?.name == "Student")
    #expect(choice?.url == url)
    let enumerated = ApplicationCatalog.enumerate(directories: [fixture.root])
    #expect(enumerated.map(\.id) == ["test.fixture"])
    #expect(enumerated.map { $0.url.resolvingSymlinksInPath().path } == [url.resolvingSymlinksInPath().path])
}

@Test(.appTestApplication) func installedAppCatalogExpiresAtFiveMinutes() async {
    let clock = Mutex(Date(timeIntervalSince1970: 0))
    let scans = Mutex(0)
    let catalog = InstalledApplicationCatalog(now: { clock.withLock { $0 } }, load: {
        let count = scans.withLock { $0 += 1; return $0 }
        return [appChoice("test.scan.\(count)", "Scan \(count)")]
    })
    let first = await catalog.applications()
    #expect(first.map(\.id) == ["test.scan.1"])
    let gone = InstalledApplicationCatalog(load: { [appChoice("test.gone", "Gone")] }, isPresent: { _ in false })
    _ = await gone.applications()
    #expect(await gone.applications().isEmpty, "A removed app must not stay for five minutes")
    clock.withLock { $0 = Date(timeIntervalSince1970: 299.999) }
    #expect(await catalog.applications() == first)
    #expect(scans.withLock { $0 } == 1)
    clock.withLock { $0 = Date(timeIntervalSince1970: 300) }
    #expect(await catalog.applications().map(\.id) == ["test.scan.2"])
    #expect(scans.withLock { $0 } == 2)
    #expect(await catalog.applications().map(\.id) == ["test.scan.2"])
    #expect(scans.withLock { $0 } == 2)
}

private actor CatalogScanProbe {
    private(set) var calls = 0
    private var blocked = true
    private var waiters: [CheckedContinuation<Void, Never>] = []
    let started: AsyncStream<Void>.Continuation

    init(started: AsyncStream<Void>.Continuation) { self.started = started }

    func load() async -> [ApplicationChoice] {
        calls += 1
        let count = calls
        started.yield(())
        if blocked { await withCheckedContinuation { waiters.append($0) } }
        return [appChoice("test.scan.\(count)", "Scan \(count)")]
    }

    func release() {
        blocked = false
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

@Test(.appTestApplication) func aReleasedInstalledAppCatalogKeepsNothingAndReadsAgain() async {
    let (started, scanStarted) = AsyncStream<Void>.makeStream()
    let probe = CatalogScanProbe(started: scanStarted)
    let catalog = InstalledApplicationCatalog(now: { Date(timeIntervalSince1970: 0) }, load: { await probe.load() })
    let first = Task { await catalog.applications() }
    var starts = started.makeAsyncIterator()
    _ = await starts.next()
    await catalog.release()
    await probe.release()
    #expect(await first.value.map(\.id) == ["test.scan.1"], "A caller that waits still gets its answer")
    #expect(await catalog.applications().map(\.id) == ["test.scan.2"], "The released scan is not kept")
    #expect(await catalog.applications().map(\.id) == ["test.scan.2"])
    await catalog.release()
    #expect(await catalog.cached == nil, "The memory of the list goes too")
    #expect(await catalog.applications().map(\.id) == ["test.scan.3"])
}

// Native controls stay unordered. Events go only to this process's field editor.
@MainActor private final class PickerPanelProbe: NSOpenPanel {
    var owner: NSWindow?
    var beganWithoutOwner = false
    var completion: ((NSApplication.ModalResponse) -> Void)?
    var beginCount = 0
    var cancelCount = 0
    var chosenURL: URL?
    override var url: URL? { chosenURL }

    override func cancel(_ sender: Any?) {
        cancelCount += 1
        complete(.cancel)
    }

    func complete(_ response: NSApplication.ModalResponse) {
        let callback = completion
        completion = nil
        callback?(response)
    }

    override func begin(completionHandler handler: @escaping (NSApplication.ModalResponse) -> Void) {
        beginCount += 1
        beganWithoutOwner = true
        completion = handler
    }

    override func beginSheetModal(for window: NSWindow,
                                  completionHandler handler: @escaping (NSApplication.ModalResponse) -> Void) {
        beginCount += 1
        owner = window
        completion = handler
    }
}

@MainActor private func pickerSubviews<T: NSView>(_ view: NSView, of type: T.Type) -> [T] {
    (view as? T).map { [$0] } ?? view.subviews.flatMap { pickerSubviews($0, of: type) }
}

@MainActor private func pickerAccessibilityElements(_ root: NSObject) -> [NSObject] {
    var seen: Set<ObjectIdentifier> = []
    func visit(_ object: NSObject) -> [NSObject] {
        guard seen.insert(ObjectIdentifier(object)).inserted else { return [] }
        // Scroll views expose their rows as contents rather than children.
        let children = [#selector(NSAccessibilityProtocol.accessibilityChildren),
                        #selector(NSAccessibilityProtocol.accessibilityContents)].flatMap { selector -> [NSObject] in
            guard object.responds(to: selector) else { return [] }
            return object.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? []
        }
        let subviews = (object as? NSView)?.subviews ?? []
        return [object] + (children + subviews).flatMap(visit)
    }
    return visit(root)
}

@MainActor private func pickerElement(_ label: String, in view: NSView) throws -> NSObject {
    let selector = #selector(NSAccessibilityProtocol.accessibilityLabel)
    return try #require(pickerAccessibilityElements(view).first {
        $0.responds(to: selector)
            && $0.perform(selector)?.takeUnretainedValue() as? String == label
    })
}

@MainActor private func pickerContainsText(_ text: String, in view: NSView) -> Bool {
    pickerAccessibilityElements(view).contains { element in
        [#selector(NSAccessibilityProtocol.accessibilityLabel),
         #selector(NSAccessibilityProtocol.accessibilityValue)].contains { selector in
            element.responds(to: selector)
                && (element.perform(selector)?.takeUnretainedValue() as? String)?.contains(text) == true
        }
    }
}

@MainActor private final class NativePickerHarness {
    let window: NSWindow
    let host: NSHostingView<AnyView>
    let panel: PickerPanelProbe
    let recent: RecentApplications
    var chosen: ApplicationChoice?
    var choiceCount = 0
    var readiness: ApplicationPickerReadiness? { didSet { if first == nil { first = readiness } } }
    private(set) var first: ApplicationPickerReadiness?

    init(installed: [ApplicationChoice], running: [ApplicationChoice] = [],
         recent recentIdentifiers: [String] = [],
         resolve: @escaping @Sendable (String) -> ApplicationChoice? = { _ in nil }, shared: RecentApplications? = nil,
         exclusions: Set<String> = [],
         loadInstalled: (@MainActor () async -> [ApplicationChoice])? = nil,
         ruleModel: BetterTileModel? = nil,
         windows: ((ApplicationChoice) -> [ApplicationPickerWindow]?)? = nil,
         onChooseWindow: ((ApplicationChoice, ApplicationPickerWindow) -> Void)? = nil) {
        _ = NSApplication.shared
        recent = shared ?? RecentApplications(defaults: MemoryDefaults())
        for identifier in recentIdentifiers.reversed() { recent.record(identifier) }
        let recent = recent
        panel = PickerPanelProbe()
        let probe = panel
        window = OffscreenTestWindow(contentRect: NSRect(x: 12000, y: 0, width: 500, height: 480),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        var receive: ((ApplicationChoice) -> Void)?
        var observe: ((ApplicationPickerReadiness) -> Void)?
        let makePicker: (Set<String>, @escaping (ApplicationChoice) -> Void) -> ApplicationPicker = { excluded, choose in
            var picker = ApplicationPicker(exclusions: excluded, installedApplications: loadInstalled ?? { installed },
                              runningApplications: { running }, recentApplications: recent,
                              resolveApplication: resolve, makeOpenPanel: { probe },
                              windows: windows, onChooseWindow: onChooseWindow, onChoose: choose)
            picker.onPresentationChange = { observe?($0) }
            return picker
        }
        let content: AnyView
        if let ruleModel {
            content = AnyView(AddApplicationRuleSheet(makePicker: makePicker, model: ruleModel, onAdd: { _ in }))
        } else {
            content = AnyView(makePicker(exclusions) { receive?($0) })
        }
        host = NSHostingView(rootView: AnyView(content.environment(\.accessibilityEnabled, true)))
        receive = { [weak self] application in
            self?.chosen = application
            self?.choiceCount += 1
        }
        observe = { [weak self] in self?.readiness = $0 }
        window.contentView = PopupGlassHost(content: host)
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        do {
            try await waitForSettingsUI("the expected picker state", in: host, timeout: .seconds(5), until: condition)
        } catch {
            Issue.record("Picker did not reach expected state: \(String(describing: readiness))")
            throw error
        }
        #expect(!window.isVisible && !window.isKeyWindow && !panel.isVisible, Comment(rawValue: keyWindowDiagnostics(window)))
    }

    /// Waits until the picker's published rows, highlight and loading state stay the same for several
    /// layout opportunities in a row. Some tests hold the catalog loading on purpose.
    func settle() async throws {
        var previous: ApplicationPickerReadiness?
        var unchanged = 0
        try await waitForSettingsUI("the picker to finish updating", in: host) {
            unchanged = readiness != nil && readiness == previous ? unchanged + 1 : 0
            previous = readiness
            return unchanged >= 3
        }
        #expect(!window.isVisible)
        #expect(!window.isKeyWindow, Comment(rawValue: keyWindowDiagnostics(window)))
        #expect(!panel.isVisible)
    }

    func search(_ query: String) async throws -> NSTextView {
        let field = try #require(pickerSubviews(host, of: NSTextField.self).first { $0.isEditable })
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(query, replacementRange: editor.selectedRange())
        try await settle()
        return editor
    }

    func key(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code))
        try withNativeEventLoop { self.window.sendEvent(event) }
    }

    func press(_ label: String) throws {
        let element = try pickerElement(label, in: host)
        let selector = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        try #require(element.responds(to: selector))
        typealias Press = @convention(c) (NSObject, Selector) -> Bool
        let press = unsafeBitCast(element.method(for: selector), to: Press.self)
        #expect(press(element, selector))
    }

    func close() {
        panel.complete(.cancel)
        window.close()
    }
}

@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor struct ApplicationPickerNativeTests {
    @Test(arguments: [false, true]) func inlineWindowsUseReturnAndLeftReturnsToApp(useWindow: Bool) async throws {
        let app = appChoice("test.safari", "Safari")
        let window = ApplicationPickerWindow(id: "one", title: "Start Page")
        var used: ApplicationPickerWindow?
        let harness = NativePickerHarness(installed: [app], running: [app], windows: { _ in [window] },
            onChooseWindow: { _, window in used = window })
        defer { harness.close() }
        try await harness.settle()
        _ = try await harness.search("Safari")
        try harness.key("\u{F703}", code: 124)
        try await harness.settle()
        try harness.key("\u{F701}", code: 125)
        try await harness.settle()
        if !useWindow {
            try harness.key("\u{F702}", code: 123)
            try await harness.settle()
        }
        try harness.key("\r", code: 36)
        try await harness.settle()
        #expect(used == (useWindow ? window : nil))
        #expect(harness.chosen == (useWindow ? nil : app))
    }

    @Test func addRuleBodyInitiallyFocusesSearchAndAcceptsTyping() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        let harness = NativePickerHarness(installed: [appChoice("test.alpha", "Alpha")], ruleModel: model)
        defer { harness.close(); model.shutdown() }
        try await harness.settle()
        let field = try #require(pickerSubviews(harness.host, of: NSTextField.self).first { $0.isEditable })
        #expect(field is NSSearchField)
        #expect(field.accessibilityLabel() == "Search apps")
        try harness.press("Browse…")
        #expect(harness.panel.owner === harness.window)
        harness.panel.complete(.cancel)
        #expect(harness.window.firstResponder is NSTextView)
        #expect(harness.window.firstResponder === field.currentEditor())
        try harness.key("z", code: 6)
        try await harness.settle()
        #expect(field.stringValue == "z")
        try harness.key("\r", code: 36)
        try await harness.settle()
        #expect(pickerSubviews(harness.host, of: NSTextField.self).contains { $0 === field })
    }

    @Test(arguments: ["AirPort", "TextEdit"])
    func searchHighlightsFirstResultSoReturnChoosesIt(query: String) async throws {
        let airport = appChoice("test.airport", "AirPort Utility")
        let textEdit = appChoice("test.textedit", "TextEdit")
        let harness = NativePickerHarness(installed: [airport], running: [textEdit])
        defer { harness.close() }
        try await harness.settle()
        let editor = try await harness.search(query)
        #expect(harness.window.firstResponder === editor)
        try harness.key("\r", code: 36)
        try await harness.settle()
        #expect(harness.window.firstResponder === editor)
        #expect(harness.chosen?.id == (query == "AirPort" ? airport.id : textEdit.id))
        #expect(harness.choiceCount == 1)
    }

    /// Saved Layouts goes off. The next Tabbed picker must not open with an empty list.
    @Test func releasedListsArePreparedAgain() async {
        let recent = RecentApplications(defaults: MemoryDefaults())
        let catalog = InstalledApplicationCatalog(load: { [appChoice("test.notes", "Notes")] }, isPresent: { _ in true })
        func prepare() async {
            await recent.prepare(installed: { await catalog.applications() }, running: { [] }, resolve: { _ in nil })?.value
        }
        await prepare()
        #expect(recent.lastLoaded.installed.count == 1)
        #expect(await catalog.cached?.count == 1)
        await AppGroupsStore.releaseInstalledApplications(recent: recent, catalog: catalog).value
        #expect(recent.lastLoaded.installed.isEmpty && recent.lastLoaded.captions.isEmpty)
        #expect(await catalog.cached == nil)
        await prepare()
        #expect(recent.lastLoaded.installed.map(\.id) == ["test.notes"])
    }

    @Test func browseCancelCanReopenAndPickerRemovalCancelsPendingPanel() async throws {
        let fixture = CatalogFixture()
        defer { fixture.remove() }
        let valid = try fixture.application("Late.app")
        let harness = NativePickerHarness(installed: [])
        defer { harness.close() }
        try await harness.settle()
        try harness.press("Browse…")
        try await harness.settle()
        #expect(harness.panel.beginCount == 1)
        try harness.press("Browse…")
        try await harness.settle()
        #expect(harness.panel.beginCount == 1)
        harness.panel.complete(.cancel)
        try harness.press("Browse…")
        try await harness.settle()
        #expect(harness.panel.beginCount == 2)
        harness.panel.chosenURL = valid
        let staleCompletion = try #require(harness.panel.completion)
        harness.host.rootView = AnyView(EmptyView())
        try await harness.settle()
        #expect(harness.panel.cancelCount == 1)
        staleCompletion(.OK)
        #expect(harness.chosen == nil)
    }

    @Test func loadingSearchWaitsForResultsBeforeChoosing() async throws {
        let gate = PickerCatalogGate()
        let airport = appChoice("test.airport", "AirPort Utility")
        let harness = NativePickerHarness(installed: [], loadInstalled: { await gate.load() })
        defer { gate.release([]); harness.close() }
        try await harness.settle()
        try #require(gate.waiter != nil)
        let editor = try await harness.search("AirPort")
        #expect(!pickerContainsText("No apps match", in: harness.host))
        try harness.key("\u{F701}", code: 125)
        try harness.key("\r", code: 36)
        try await harness.settle()
        #expect(harness.window.firstResponder === editor)
        #expect(harness.chosen == nil)
        gate.release([airport])
        try await harness.settle()
        try harness.key("\r", code: 36)
        try await harness.settle()
        #expect(harness.chosen?.id == airport.id)
    }

    @Test func searchPreservesNativeEditingAndMarkedText() async throws {
        let harness = NativePickerHarness(installed: [appChoice("test.airport", "AirPort Utility")])
        defer { harness.close() }
        try await harness.settle()
        let editor = try await harness.search("AirPort")
        try harness.key("\u{F702}", code: 123)
        try harness.key("\u{7f}", code: 51)
        try harness.key("\u{F703}", code: 124)
        try harness.key("x", code: 7)
        try await harness.settle()
        #expect(editor.string == "AirPotx")
        #expect(harness.window.firstResponder === editor)
        #expect(harness.chosen == nil)
        editor.selectAll(nil)
        editor.setMarkedText("AirPort", selectedRange: NSRange(location: 7, length: 0),
                             replacementRange: editor.selectedRange())
        #expect(editor.hasMarkedText())
        try harness.key("\u{F701}", code: 125)
        try await harness.settle()
        #expect(harness.window.firstResponder === editor)
        #expect(harness.chosen == nil)
    }

}

@MainActor private final class PickerCatalogGate {
    var waiter: CheckedContinuation<[ApplicationChoice], Never>?
    func load() async -> [ApplicationChoice] {
        await withCheckedContinuation { waiter = $0 }
    }
    func release(_ apps: [ApplicationChoice]) {
        let pending = waiter
        waiter = nil
        pending?.resume(returning: apps)
    }
}
