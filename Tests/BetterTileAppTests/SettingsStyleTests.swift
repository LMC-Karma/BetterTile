import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication) struct SettingsStyleTokenTests {
    @Test func theRadiusFamilyStepsDownFromTheWindowCorner() {
        let family = [SettingsRadius.window, SettingsRadius.group, SettingsRadius.tile,
                      SettingsRadius.thumbnail, SettingsRadius.pane]
        #expect(family == [26, 18, 12, 8, 4])
        // Each step is the outer radius minus the inset it sits at: 8, 6, 4, 4.
        #expect(zip(family, family.dropFirst()).map { $0 - $1 } == [8, 6, 4, 4])
    }

    @Test func pageRadiiFromBeforeTheRevampStayUnchanged() {
        #expect(SettingsRadius.panel == 12)
        #expect(SettingsRadius.inner == 8)
        #expect(SettingsRadius.control == 6)
        #expect(SettingsRadius.mini == 4)
    }

    @Test func theTypeScaleMatchesTheDirection() {
        #expect(SettingsFont.pageTitle == .system(size: 20, weight: .bold))
        #expect(SettingsFont.pageSubtitle == .system(size: 12))
        #expect(SettingsFont.sheetTitle == .system(size: 18, weight: .bold))
        #expect(SettingsFont.itemTitle == .system(size: 15, weight: .semibold))
        #expect(SettingsFont.headline == .system(size: 13, weight: .semibold))
        #expect(SettingsFont.body == .system(size: 13))
        #expect(SettingsFont.control == .system(size: 12))
        #expect(SettingsFont.caption == .system(size: 11))
    }

    /// Reduce Transparency swaps every translucent layer for an opaque colour, in both appearances.
    @Test(arguments: [false, true])
    func reduceTransparencyColorsAreOpaque(dark: Bool) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        func alpha(_ color: Color) -> CGFloat {
            var value: CGFloat = -1
            appearance.performAsCurrentDrawingAppearance {
                value = NSColor(color).usingColorSpace(.sRGB)?.alphaComponent ?? -1
            }
            return value
        }
        for opaque in [SettingsColor.contentOpaque, SettingsColor.groupFillOpaque, SettingsColor.floatingGlassOpaque] {
            #expect(alpha(opaque) == 1)
        }
        for translucent in [SettingsColor.content, SettingsColor.floatingGlass] {
            #expect(alpha(translucent) < 1)
        }
        // The dense content layer stays near-opaque so captions keep their contrast.
        #expect(alpha(SettingsColor.content) >= 0.95)
    }

    @Test func spacingIsOnTheFourPointGrid() {
        let steps = [SettingsSpacing.s1, SettingsSpacing.s2, SettingsSpacing.s3, SettingsSpacing.s4,
                     SettingsSpacing.s5, SettingsSpacing.s6, SettingsSpacing.s8]
        #expect(steps == [4, 8, 12, 16, 20, 24, 32])
    }

    @Test func stepperValuesStayInsideTheirRange() {
        #expect(StepperRow.clamped(5, to: 0 ... 12) == 5)
        #expect(StepperRow.clamped(-3, to: 0 ... 12) == 0)
        #expect(StepperRow.clamped(40, to: 0 ... 12) == 12)
        #expect(StepperRow.clamped(.nan, to: 2 ... 12) == 2)
        #expect(StepperRow.clamped(.infinity, to: 2 ... 12) == 2)
    }
}

@MainActor @Suite(.appTestApplication, .serialized) struct SettingsStyleBehaviorTests {
    @Test func stepperValuesAreSpokenWithTheirUnit() {
        #expect(StepperRow.spokenValue(5, unit: "pt") == "5 points")
        #expect(StepperRow.spokenValue(1, unit: "pt") == "1 point")
        #expect(StepperRow.spokenValue(0.12, unit: "s", fractionDigits: 2) == "0.12 seconds")
        #expect(StepperRow.spokenValue(80, unit: "%") == "80 percent")
        #expect(StepperRow.spokenValue(3, unit: "") == "3")
    }

    @Test func rowControlsAreNamedByTheRowTitle() throws {
        let content = SettingsGroup {
            SettingsRow("Launch at login") {
                Toggle("", isOn: .constant(true)).labelsHidden().toggleStyle(.switch)
            }
            SettingsRow("New window side", caption: "Where a new window joins the layout.") {
                Picker("New window side", selection: .constant(0)) { Text("Automatic").tag(0) }.labelsHidden()
            }
            StepperRow("Pane gap", value: .constant(5), in: 0 ... 12, unit: "pt")
        }
        let host = try SettingsSnapshotHost(content.environment(\.accessibilityEnabled, true), dark: false, width: 500)
        defer { host.close() }
        let elements = accessibilityElements(host.view)
        let toggle = try #require(elements.first { role($0) == NSAccessibility.Role.checkBox.rawValue })
        #expect(titleElementValue(toggle) == "Launch at login")
        let popUp = try #require(elements.first { role($0) == NSAccessibility.Role.popUpButton.rawValue })
        // Built with the macOS 26 SDK, SwiftUI exposes a pop-up with a hidden label with neither a title link nor a
        // label. Only that exact case is a known issue: any name the pop-up exposes must be the row title.
        if accessibleName(popUp) == nil {
            withKnownIssue("SwiftUI does not name a pop-up with a hidden label when built with this SDK") {
                #expect(accessibleName(popUp) == "New window side")
            }
        } else {
            #expect(accessibleName(popUp) == "New window side")
        }
        // The number field and stepper reach VoiceOver as one adjustable element.
        let stepper = try #require(elements.first { role($0) == NSAccessibility.Role.slider.rawValue })
        #expect(string(stepper, #selector(NSAccessibilityProtocol.accessibilityLabel)) == "Pane gap")
        #expect(string(stepper, #selector(NSAccessibilityProtocol.accessibilityValueDescription)) == "5 points")

        // Negative case: a pop-up outside a row has no name, and a pop-up in another row is named by that row.
        // Neither may count as named by "New window side".
        let others = SettingsGroup {
            Picker("", selection: .constant(0)) { Text("Automatic").tag(0) }.labelsHidden()
            SettingsRow("Another title") {
                Picker("Another title", selection: .constant(0)) { Text("Automatic").tag(0) }.labelsHidden()
            }
        }
        let other = try SettingsSnapshotHost(others.environment(\.accessibilityEnabled, true), dark: false, width: 500)
        defer { other.close() }
        let popUps = accessibilityElements(other.view).filter { role($0) == NSAccessibility.Role.popUpButton.rawValue }
        try #require(popUps.count == 2)
        for control in popUps {
            #expect(accessibleName(control) != "New window side")
            #expect(accessibleName(control) == nil || accessibleName(control) == "Another title")
        }
    }

    @Test(arguments: [true, false])
    func resetIsDisabledAtDefaults(isAtDefault: Bool) throws {
        let footer = GroupFooter(help: "Help text.", isAtDefault: isAtDefault, reset: {})
        let host = try SettingsSnapshotHost(footer.environment(\.accessibilityEnabled, true), dark: false, width: 500)
        defer { host.close() }
        let button = try #require(accessibilityElements(host.view).first {
            string($0, #selector(NSAccessibilityProtocol.accessibilityLabel)) == "Reset to Default"
        })
        let selector = #selector(NSAccessibilityProtocol.isAccessibilityEnabled)
        typealias Call = @convention(c) (NSObject, Selector) -> Bool
        let enabled = unsafeBitCast(button.method(for: selector), to: Call.self)(button, selector)
        #expect(enabled == !isAtDefault)
    }

    @Test func noticesInsideAGroupUseTheTileRadius() throws {
        #expect(NoticeBanner.cornerRadius(insideGroup: false) == SettingsRadius.group)
        #expect(NoticeBanner.cornerRadius(insideGroup: true) == SettingsRadius.tile)
        let recorded = InsideGroupRecord()
        let content = VStack {
            InsideGroupProbe(name: "outside", record: recorded)
            SettingsGroup { InsideGroupProbe(name: "inside", record: recorded) }
        }
        let host = try SettingsSnapshotHost(content, dark: false, width: 300)
        defer { host.close() }
        #expect(recorded.values == ["outside": false, "inside": true])
    }

    @Test func componentsUseTheRadiusFamily() {
        // A picture sits inside its tile at the concentric radius: tile 12 - padding 4 = thumbnail 8.
        #expect(PictureChoiceMetrics.pictureRadius == SettingsRadius.thumbnail)
        #expect(SettingsMetrics.rowMinHeight == 44)
        #expect(SettingsMetrics.rowInset == SettingsSpacing.s4)
    }

    /// A centred row centres its control on the text. A top-aligned row keeps the control level with the
    /// title while a value caption makes the text taller.
    @Test(arguments: [false, true])
    func rowControlAlignment(topAligned: Bool) throws {
        let record = FrameRecord()
        let row = SettingsRow(
            "Result pills",
            caption: "Short messages after a window action or Saved Layout, such as “Layout applied”.",
            valueCaption: "Shows a pill only when an action fails or needs your attention. Undo stays in Settings.",
            controlAlignment: topAligned ? .top : .center
        ) {
            Color.red.frame(width: 120, height: 20).recordFrame("control", in: record)
        }
        .recordFrame("row", in: record)
        let host = try SettingsSnapshotHost(row.frame(width: 380), dark: false, width: 380)
        defer { host.close() }
        let rowFrame = try #require(record.frames["row"])
        let control = try #require(record.frames["control"])
        // Three lines of text make the row taller than the control plus its padding.
        #expect(rowFrame.height > 20 + 2 * SettingsMetrics.rowVerticalPadding + 10)
        if topAligned {
            #expect(abs(control.minY - rowFrame.minY - SettingsMetrics.rowVerticalPadding) < 1)
        } else {
            #expect(abs(control.midY - rowFrame.midY) < 1)
        }
        #expect(abs(rowFrame.maxX - control.maxX - SettingsMetrics.rowInset) < 1)
    }

    /// A one-line row is 44 pt high; with the unrestyled density, today's 36 pt.
    @Test(arguments: [false, true])
    func rowDensitySetsTheRowHeight(unrestyled: Bool) throws {
        let record = FrameRecord()
        let row = SettingsRow("Launch at login") { Color.red.frame(width: 40, height: 20) }
            .recordFrame("row", in: record)
            .environment(\.settingsRowDensity, unrestyled ? .unrestyled : .standard)
        let host = try SettingsSnapshotHost(row, dark: false, width: 300)
        defer { host.close() }
        let frame = try #require(record.frames["row"])
        #expect(abs(frame.height - (unrestyled ? 36 : 44)) < 0.5, "\(frame.height)")
    }

    @Test func thereAreExactlyTwoSelectionTreatments() {
        #expect(SettingsSelection.allCases == [.navigation, .choice])
        // Navigation: no fill at rest, floating glass when selected, opaque glass with Reduce Transparency on.
        #expect(SettingsSelection.navigation.fill(isSelected: false) == nil)
        #expect(SettingsSelection.navigation.fill(isSelected: true) == SettingsColor.floatingGlass)
        #expect(SettingsSelection.navigation.fill(isSelected: true, reduceTransparency: true) == SettingsColor.floatingGlassOpaque)
        #expect(SettingsSelection.navigation.fill(isSelected: false, reduceTransparency: true) == nil)
        // Choice: neutral fill at rest, the hover fill under the pointer, soft accent fill when chosen.
        #expect(SettingsSelection.choice.fill(isSelected: false) == SettingsColor.neutralChoice)
        #expect(SettingsSelection.choice.fill(isSelected: false, isHovered: true) == SettingsColor.neutralChoiceHover)
        #expect(SettingsSelection.choice.fill(isSelected: true) == SettingsColor.accentSoft)
        #expect(SettingsSelection.choice.fill(isSelected: true, isHovered: true) == SettingsColor.accentSoft)
        #expect(SettingsSelection.choiceRingWidth == 1.5)
    }

    /// The selected navigation pill draws the opaque glass colour with Reduce Transparency on, and a
    /// translucent fill with it off.
    @Test(arguments: [false, true])
    func navigationPillFollowsReduceTransparency(reduceTransparency: Bool) throws {
        // The pill on the left; a swatch of the opaque glass colour on the right, drawn in the same pass so
        // both go through the same colour management.
        let content = HStack(spacing: 20) {
            Color.clear
                .frame(width: 120, height: 32)
                .settingsSelection(.navigation, isSelected: true, in: RoundedRectangle.settings(SettingsRadius.tile))
            SettingsColor.floatingGlassOpaque.frame(width: 120, height: 32)
        }
        .padding(20)
        .background(Color.black)
        .environment(\._accessibilityReduceTransparency, reduceTransparency)
        let host = try SettingsSnapshotHost(content, dark: true, width: 300)
        defer { host.close() }
        let bitmap = try host.render()
        let scale = Double(bitmap.pixelsWide) / 300
        let drawn = try #require(bitmap.colorAt(x: Int(80 * scale), y: Int(36 * scale))?.usingColorSpace(.sRGB))
        let swatch = try #require(bitmap.colorAt(x: Int(220 * scale), y: Int(36 * scale))?.usingColorSpace(.sRGB))
        let distance = abs(drawn.redComponent - swatch.redComponent) + abs(drawn.greenComponent - swatch.greenComponent)
            + abs(drawn.blueComponent - swatch.blueComponent)
        if reduceTransparency {
            #expect(distance < 0.02, "the opaque glass colour: \(drawn) vs \(swatch)")
        } else {
            // 13 % white over black is darker than the opaque colour.
            #expect(drawn.redComponent < swatch.redComponent - 0.05, "\(drawn) vs \(swatch)")
        }
    }

    /// An Accessibility Press on a picture or icon tile chooses it, as a click does.
    @Test(arguments: [false, true])
    func accessibilityPressChoosesATile(iconChoice: Bool) throws {
        let record = ChoiceRecord()
        let content = ChoicePressSample(iconChoice: iconChoice, record: record)
            .environment(\.accessibilityEnabled, true)
        let host = try SettingsSnapshotHost(content, dark: false, width: 400)
        defer { host.close() }
        let wide = try #require(accessibilityElements(host.view).first {
            string($0, #selector(NSAccessibilityProtocol.accessibilityLabel)) == "Wide"
        })
        #expect(role(wide) == NSAccessibility.Role.button.rawValue)
        #expect(record.chosen == "Thin")
        let press = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        typealias Call = @convention(c) (NSObject, Selector) -> Bool
        let pressed = unsafeBitCast(wide.method(for: press), to: Call.self)(wide, press)
        #expect(pressed)
        host.settle()
        #expect(record.chosen == "Wide")
    }

    /// Tabbing through an untouched field keeps the stored value, even when the field shows it rounded.
    @Test func anUntouchedNumberFieldCommitsNothing() {
        var edit = SettingsNumberFieldEdit()
        edit.show(12.4, fractionDigits: 0)
        #expect(edit.text == "12")
        #expect(edit.commit(current: 12.4, in: 0 ... 40, fractionDigits: 0) == nil)
        // Typing the text it already shows is not an edit either.
        edit.type("12")
        #expect(edit.commit(current: 12.4, in: 0 ... 40, fractionDigits: 0) == nil)
    }

    /// Return commits once; the focus loss that follows commits nothing more, so the clamped value is not
    /// rounded a second time.
    @Test func returnThenFocusLossCommitsOnce() {
        var edit = SettingsNumberFieldEdit()
        edit.show(5, fractionDigits: 0)
        edit.type("20")
        #expect(edit.commit(current: 5, in: 1 ... 13.6, fractionDigits: 0) == 13.6)
        #expect(edit.text == "14")
        #expect(!edit.isEdited)
        #expect(edit.commit(current: 13.6, in: 1 ... 13.6, fractionDigits: 0) == nil)
        // A new edit after the commit is committed again.
        edit.type("3")
        #expect(edit.commit(current: 13.6, in: 1 ... 13.6, fractionDigits: 0) == 3)
    }

    /// The owner can reject a committed value or keep another one. The field then shows the value the owner
    /// kept, even when nothing changed, so a rejected entry never stays on screen.
    @Test func aRejectedOrAdjustedCommitShowsTheKeptValue() {
        var edit = SettingsNumberFieldEdit()
        edit.show(40, fractionDigits: 0)
        edit.type("0")
        var stored = 40.0
        edit.commit(current: stored, in: 0 ... 100, fractionDigits: 0) { _ in stored }
        #expect(edit.text == "40")
        #expect(!edit.isEdited)
        edit.type("99")
        edit.commit(current: stored, in: 0 ... 100, fractionDigits: 0) { typed in stored = min(typed, 80); return stored }
        #expect(stored == 80)
        #expect(edit.text == "80")
    }

    @Test func typedNumbersAreClampedAndShownAsKept() {
        let range = 1.0 ... 40.0
        #expect(SettingsNumberField.commit("12", current: 5, in: range, fractionDigits: 0) == (12, "12"))
        // Out of range: the field shows the clamped value, not the typed text.
        #expect(SettingsNumberField.commit("500", current: 40, in: range, fractionDigits: 0) == (40, "40"))
        #expect(SettingsNumberField.commit("-3", current: 5, in: range, fractionDigits: 0) == (1, "1"))
        // Not a number: the value is kept and shown again.
        #expect(SettingsNumberField.commit("abc", current: 7, in: range, fractionDigits: 0) == (7, "7"))
        #expect(SettingsNumberField.commit("", current: 7, in: range, fractionDigits: 0) == (7, "7"))
        // The value is rounded to the digits the field shows.
        #expect(SettingsNumberField.commit("12.6", current: 5, in: range, fractionDigits: 0) == (13, "13"))
        #expect(SettingsNumberField.commit(" 0.125 ", current: 0.5, in: 0 ... 1, fractionDigits: 2).value == 0.13)
    }

    /// A chosen picture or icon tile draws the accent ring at its edge; an unselected one draws the neutral
    /// grey fill there.
    @Test(arguments: [false, true], [false, true])
    func choicesDrawTheChoiceTreatment(isSelected: Bool, iconChoice: Bool) throws {
        let choice = Group {
            if iconChoice {
                IconChoice("Left", isSelected: isSelected, action: {}) {
                    Image(systemName: "rectangle.lefthalf.inset.filled")
                }
            } else {
                PictureChoice("Standard", isSelected: isSelected, action: {}) { Color.clear }
                    .frame(width: 100)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .environment(\.colorScheme, .light)
        let host = try SettingsSnapshotHost(choice, dark: false, width: 140)
        defer { host.close() }
        let bitmap = try host.render()
        let scale = Double(bitmap.pixelsWide) / 140
        // Sample the left edge of the tile, half way down, 0.5 pt inside the edge.
        let height = Double(bitmap.pixelsHigh) / scale
        let color = try #require(bitmap.colorAt(x: Int(20.5 * scale), y: Int(height / 2 * scale))?.usingColorSpace(.sRGB))
        if isSelected {
            // The ring is the resolved accent colour, whatever accent this Mac uses.
            var accent = NSColor.clear
            NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                accent = NSColor(Color.accentColor).usingColorSpace(.sRGB) ?? .clear
            }
            let distance = abs(color.redComponent - accent.redComponent) + abs(color.greenComponent - accent.greenComponent)
                + abs(color.blueComponent - accent.blueComponent)
            #expect(distance < 0.2, "ring \(color) accent \(accent)")
        } else {
            #expect(abs(color.blueComponent - color.redComponent) < 0.03)
            #expect(color.redComponent < 0.99)
        }
    }

    @Test(arguments: [1, 3])
    func groupsDrawOneSeparatorBetweenEachPairOfRows(rows: Int) throws {
        let content = SettingsGroup {
            ForEach(0 ..< rows, id: \.self) { _ in Color.clear.frame(height: 40) }
        }
        .padding(20)
        let host = try SettingsSnapshotHost(content, dark: false, width: 300)
        defer { host.close() }
        let bitmap = try host.render()
        let scale = Double(bitmap.pixelsWide) / 300
        // Scan down the middle of the group, inside its border, and count the darker runs.
        let x = Int(150 * scale)
        var runs = 0
        var inRun = false
        for y in Int(24 * scale) ..< Int((20 + Double(rows) * 40 - 4) * scale) {
            let white = (bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 1) > 0.99
            if !white, !inRun { runs += 1 }
            inRun = !white
        }
        #expect(runs == rows - 1)
    }
}

@MainActor private final class ChoiceRecord {
    var chosen = "Thin"
}

/// Three tiles that write the chosen title to `record`.
private struct ChoicePressSample: View {
    let iconChoice: Bool
    let record: ChoiceRecord
    @State private var chosen = "Thin"

    var body: some View {
        HStack {
            ForEach(["Thin", "Wide"], id: \.self) { title in
                let choose = { chosen = title; record.chosen = title }
                if iconChoice {
                    IconChoice(title, isSelected: chosen == title, action: choose) { Image(systemName: "square") }
                } else {
                    PictureChoice(title, isSelected: chosen == title, action: choose) { Color.clear }.frame(width: 100)
                }
            }
        }
        .padding(20)
    }
}

@MainActor private final class FrameRecord {
    var frames: [String: CGRect] = [:]
}

private extension View {
    func recordFrame(_ name: String, in record: FrameRecord) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            MainActor.assumeIsolated { record.frames[name] = frame }
        }
    }
}

@MainActor private final class InsideGroupRecord {
    var values: [String: Bool] = [:]
}

private struct InsideGroupProbe: View {
    let name: String
    let record: InsideGroupRecord
    @Environment(\.settingsInsideGroup) private var insideGroup

    var body: some View {
        Color.clear.frame(height: 10).onAppear { record.values[name] = insideGroup }
    }
}

@MainActor private func accessibilityElements(_ root: NSObject) -> [NSObject] {
    var seen: Set<ObjectIdentifier> = []
    func walk(_ object: NSObject) -> [NSObject] {
        guard seen.insert(ObjectIdentifier(object)).inserted else { return [] }
        let children = [#selector(NSAccessibilityProtocol.accessibilityChildren),
                        #selector(NSAccessibilityProtocol.accessibilityChildrenInNavigationOrder)].flatMap { selector -> [NSObject] in
            guard object.responds(to: selector) else { return [] }
            return object.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? []
        }
        return [object] + children.flatMap(walk)
    }
    return walk(root)
}

@MainActor private func string(_ object: NSObject, _ selector: Selector) -> String? {
    guard object.responds(to: selector) else { return nil }
    return object.perform(selector)?.takeUnretainedValue() as? String
}

@MainActor private func role(_ object: NSObject) -> String? {
    string(object, #selector(NSAccessibilityProtocol.accessibilityRole))
}

/// The name `object` exposes: the text of its title element when it has that link, otherwise its own label.
@MainActor private func accessibleName(_ object: NSObject) -> String? {
    titleElementValue(object) ?? string(object, #selector(NSAccessibilityProtocol.accessibilityLabel))
}

/// The text of the element that names `object` for VoiceOver (its AXTitleUIElement).
@MainActor private func titleElementValue(_ object: NSObject) -> String? {
    let selector = #selector(NSAccessibilityProtocol.accessibilityTitleUIElement)
    guard object.responds(to: selector),
          let title = object.perform(selector)?.takeUnretainedValue() as? NSObject
    else { return nil }
    return string(title, #selector(NSAccessibilityProtocol.accessibilityValue))
        ?? string(title, #selector(NSAccessibilityProtocol.accessibilityLabel))
}

/// Offline snapshots of the Settings design-system components and of each settings page.
///
/// A plain test run renders one component sample as a smoke test. Set `BT_SNAPSHOT_DIR` to write
/// PNGs for the full matrix: light and dark, the content width of a 980 pt window and of a wide window,
/// and, for Window Layout, Liquid Glass on and off.
@MainActor @Suite(.appTestApplication, .serialized) struct SettingsStyleSnapshotTests {
    nonisolated static let snapshotDirectory = ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"]
    /// Detail widths beside the 210 pt sidebar in a 980 pt window and in a 1280 pt window.
    nonisolated static let contentWidths: [Double] = [770, 1070]

    struct Variant: CustomTestStringConvertible {
        var dark: Bool, width: Double
        var testDescription: String { "\(dark ? "dark" : "light") \(Int(width))" }
    }

    nonisolated static let componentVariants: [Variant] = snapshotDirectory == nil
        ? [Variant(dark: false, width: 770)]
        : [false, true].flatMap { dark in contentWidths.map { Variant(dark: dark, width: $0) } }

    @Test(arguments: componentVariants)
    func rendersEveryComponent(variant: Variant) throws {
        let host = try SettingsSnapshotHost(SettingsStyleSample(), dark: variant.dark, width: variant.width)
        defer { host.close() }
        let bitmap = try host.render()
        #expect(bitmap.pixelsWide >= Int(variant.width))
        #expect(host.view.fittingSize.height > 600)
        try write(bitmap, name: "components-\(variant.testDescription.replacingOccurrences(of: " ", with: "-"))")
    }

    enum Page: String, CaseIterable {
        case general, windowLayout, snapZones, menuBar, layoutWheel, applicationRules
    }

    @Test(.enabled(if: snapshotDirectory != nil, "Writes page PNGs only when BT_SNAPSHOT_DIR is set."))
    func rendersEveryPage() throws {
        for page in Page.allCases {
            for dark in [false, true] {
                for width in Self.contentWidths {
                    for glass in page == .windowLayout ? [true, false] : [true] {
                        let model = makeModel(system: FakeAppWindowSystem())
                        defer { model.shutdown() }
                        model.updateConfiguration { $0.overlayAppearance.useLiquidGlass = glass }
                        let host = try SettingsSnapshotHost(pageView(page, model: model), dark: dark, width: width, height: 1800)
                        defer { host.close() }
                        let suffix = page == .windowLayout ? (glass ? "-glass" : "-solid") : ""
                        try write(host.render(), name: "page-\(page.rawValue)-\(dark ? "dark" : "light")-\(Int(width))\(suffix)")
                    }
                }
            }
        }
    }

    @Test(.enabled(if: snapshotDirectory != nil, "Writes window PNGs only when BT_SNAPSHOT_DIR is set."))
    func rendersTheSettingsWindow() throws {
        for dark in [false, true] {
            for size in [NSSize(width: 980, height: 640), NSSize(width: 1280, height: 800)] {
                let model = makeModel(system: FakeAppWindowSystem())
                defer { model.shutdown() }
                let host = try SettingsSnapshotHost(SettingsTestFactory.makeSettingsView(model: model, openSetup: {}), dark: dark,
                                            width: size.width, height: size.height, fitHeight: false)
                defer { host.close() }
                try write(host.render(), name: "window-general-\(dark ? "dark" : "light")-\(Int(size.width))")
            }
        }
    }

    private func pageView(_ page: Page, model: BetterTileModel) -> AnyView {
        switch page {
        case .general:
            AnyView(SettingsTestFactory.makeGeneralSettingsPage(
                model: model, openSetup: {}, search: "", openShortcuts: {}, openSnapZones: {}
            ))
        case .windowLayout: AnyView(WindowLayoutSettings(model: model))
        case .snapZones: AnyView(ZoneSettings(model: model))
        case .menuBar: AnyView(MenuBarSettings(model: model))
        case .layoutWheel: AnyView(LayoutWheelSettings(model: model))
        case .applicationRules: AnyView(ApplicationRuleSettings(model: model))
        }
    }

    private func write(_ bitmap: NSBitmapImageRep, name: String) throws {
        guard let directory = Self.snapshotDirectory else { return }
        let folder = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    }
}

/// Hosts a SwiftUI view in a borderless window so it can render offline. Page snapshot tests share it.
@MainActor struct SettingsSnapshotHost {
    let view: NSHostingView<AnyView>
    let window: NSWindow

    /// - Parameter fitHeight: Shrinks the window to the view's fitting height (at least 200 pt).
    init(_ content: some View, dark: Bool, width: Double, height: Double = 1600, fitHeight: Bool = true) throws {
        _ = NSApplication.shared
        let rooted = content
            .frame(width: width)
            .frame(maxHeight: fitHeight ? nil : height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
        view = NSHostingView(rootView: AnyView(rooted))
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.appearance = appearance
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window = OffscreenTestWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.isReleasedWhenClosed = false
        window.contentView = view
        settle()
        if fitHeight {
            let fitted = view.fittingSize.height
            if fitted > 0, fitted < height {
                window.setContentSize(NSSize(width: width, height: max(200, fitted)))
                view.frame = NSRect(origin: .zero, size: window.contentLayoutRect.size)
                settle()
            }
        }
    }

    /// Several layout passes with the run loop turning between them, so `.task` and geometry work land.
    func settle() {
        turnNativeRunLoop(layout: view)
    }

    func render() throws -> NSBitmapImageRep {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        let appearance = view.appearance ?? NSAppearance.currentDrawing()
        appearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        return bitmap
    }

    func close() {
        window.close()
    }
}

/// A sample page that uses every component once, for the design-system snapshot.
private struct SettingsStyleSample: View {
    @State private var launchAtLogin = true
    @State private var showDockIcon = false
    @State private var appearance = 0
    @State private var paneGap = 1.0
    @State private var dividerWidth = 1
    @State private var side = 0
    @State private var opacity = 0.5
    @State private var resultPills = 1

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
            SettingsPageHeader(title: "Design System", subtitle: "Every component in the Settings style, drawn at real size.")
            NoticeBanner(
                .problem,
                title: "Accessibility access needed",
                message: "Allow BetterTile to inspect, move and resize windows. macOS shows its prompt only once.",
                action: .init(title: "Request Access…", isPrimary: true) {}
            )
            HStack(alignment: .top, spacing: SettingsSpacing.s3) {
                StatusCard("Accessibility", systemImage: "checkmark.circle.fill", value: "Granted",
                           caption: "Windows can move and resize.", tint: SettingsColor.green)
                StatusCard("Default mode", systemImage: "rectangle.split.2x2", value: "Adaptive",
                           caption: "New desktops start here.", tint: .accentColor)
                StatusCard("Updates", systemImage: "arrow.clockwise", value: "1.9 available",
                           caption: "Released Oct 18.", tint: SettingsColor.gray, valueTint: SettingsColor.orange)
                StatusCard("Shortcuts", systemImage: "keyboard", value: "On",
                           caption: "41 actions.", tint: SettingsColor.purple)
            }
            SettingsGroup("Startup", aside: "4 settings") {
                SettingsRow("Launch at login") {
                    Toggle("Launch at login", isOn: $launchAtLogin).labelsHidden().toggleStyle(.switch)
                }
                SettingsRow("Show Dock icon", caption: "Also lists BetterTile in Cmd-Tab.") {
                    Toggle("Show Dock icon", isOn: $showDockIcon).labelsHidden().toggleStyle(.switch)
                }
                SettingsRow("Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        Text("System").tag(0)
                        Text("Light").tag(1)
                        Text("Dark").tag(2)
                    }
                    .settingsSegmented()
                }
                SettingsRow("Result pills", caption: "Short messages after a window action.",
                            valueCaption: resultPills == 1 ? "Shows a pill only when an action fails." : nil,
                            controlAlignment: .top) {
                    Picker("Result pills", selection: $resultPills) {
                        Text("Always").tag(0)
                        Text("Only problems").tag(1)
                        Text("Never").tag(2)
                    }
                    .settingsSegmented()
                }
                StepperRow("Pane gap", caption: "Space between Adaptive panes.", value: $paneGap, in: 0 ... 12, unit: "pt")
                SettingsRow("Opacity") {
                    SettingsSlider("Opacity", value: $opacity, in: 0 ... 1, ends: ("Opaque", "Transparent")) {
                        "\(Int(($0 * 100).rounded())) %"
                    }
                }
                NoticeBanner(.info, title: "Notice inside a group",
                             message: "Uses the tile radius (12 pt) instead of the group radius (18 pt).")
                    .padding(SettingsMetrics.groupEdgeInset)
            } footer: {
                GroupFooter(help: "Help text, left aligned.", reset: {})
            }
            SettingsGroup("Divider width") {
                LazyVGrid(columns: PictureChoice<EmptyView>.gridColumns, spacing: SettingsSpacing.s3) {
                    ForEach(Array(["Thin", "Standard", "Wide"].enumerated()), id: \.offset) { index, title in
                        PictureChoice(title, detail: "\(4 + index * 4) pt", badge: index == 1 ? "Today" : nil,
                                      isSelected: dividerWidth == index, action: { dividerWidth = index }) {
                            Capsule()
                                .fill(SettingsColor.fillStrong)
                                .frame(width: CGFloat(4 + index * 4))
                                .padding(.vertical, SettingsSpacing.s2)
                        }
                    }
                }
                .padding(SettingsSpacing.s3)
            } footer: {
                GroupFooter(help: "Picture choices replace sliders for a few values.", isAtDefault: true, reset: {})
            }
            SettingsGroup("New window side") {
                VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
                    SettingsOverline("Icon choices")
                    HStack(spacing: 6) {
                        ForEach(Array(["Automatic", "Left", "Right"].enumerated()), id: \.offset) { index, title in
                            IconChoice(title, isSelected: side == index, action: { side = index }) {
                                Image(systemName: ["sparkles", "rectangle.lefthalf.inset.filled", "rectangle.righthalf.inset.filled"][index])
                                    .font(.system(size: 18))
                            }
                        }
                    }
                }
                .padding(SettingsMetrics.rowInset)
            }
            HStack(spacing: SettingsSpacing.s2) {
                ForEach(SettingsDestination.allCases) { destination in
                    SidebarGlyph(destination: destination)
                }
                HelpText("Sidebar glyphs: outlines in each page's colour.")
            }
            NoticeBanner(.warning, title: "macOS tiling also reacts to drags",
                         message: "Turn off macOS window tiling to avoid two previews.",
                         action: .init(title: "Open Desktop & Dock Settings…") {},
                         secondaryAction: .init(title: "Dismiss") {})
        }
        .padding(28)
    }
}
