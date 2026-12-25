// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import SwiftUI

// How the Settings search shows its matches on a page. Groups, rows and titles look themselves up in the
// search model, so a page needs no code of its own for a `SettingsGroup` or a `SettingsRow`.

extension EnvironmentValues {
    /// The search of the Settings window. Nil outside it, where nothing is highlighted.
    @Entry var settingsSearch: SettingsSearchModel? = nil
    /// The page that holds this view.
    @Entry var settingsSearchPage: SettingsDestination? = nil
    /// True inside a group the search already marks, so a group in it does not fade by itself.
    @Entry var settingsSearchInsideGroup = false
}

/// The measures of the search highlight.
enum SettingsSearchStyle {
    static let change = Animation.easeOut(duration: 0.2)
    /// What a part without a match fades to. Its text stays readable.
    static func recededOpacity(_ contrast: ColorSchemeContrast) -> Double { contrast == .increased ? 0.85 : 0.72 }
    /// The hint of accent inside a matching card.
    static let cardTint = 0.07
    static let tint = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor.controlAccentColor.withAlphaComponent(
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.2 : 0.11)
    })
    static let textMark = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor.controlAccentColor.withAlphaComponent(
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.5 : 0.26)
    })
}

extension View {
    /// Lets the search find, mark and scroll to a setting. `SettingsRow` does this itself; content that only
    /// looks like a row calls it with the title of its index entry.
    func settingsSearchRow(_ title: String) -> some View {
        modifier(SettingsSearchRowMark(title: title))
    }

    /// Lets the search find and mark a group. `SettingsGroup` does this itself. The whole view fades when
    /// nothing in it matches.
    func settingsSearchGroup(_ title: String) -> some View {
        modifier(SettingsSearchGroupMark(title: title))
    }

    /// Draws the rim of a matching group around its card.
    func settingsSearchCard(_ title: String?, kind: SettingsSearchKey.Kind = .group) -> some View {
        modifier(SettingsSearchCardMark(title: title, kind: kind))
    }

    /// Marks a control that sits on the page without a row or a group.
    func settingsSearchControl(_ title: String) -> some View {
        settingsSearchLoose(title).modifier(SettingsSearchRowMark(title: title, outset: SettingsSpacing.s2))
    }

    /// Marks a status card, which is a card and a setting in one.
    func settingsSearchStatusCard(_ title: String) -> some View {
        settingsSearchCard(title, kind: .setting).settingsSearchLoose(title).modifier(SettingsSearchAnchor(title: title))
    }

    /// Fades a setting that sits outside a group, such as a status card, while only other settings match.
    func settingsSearchLoose(_ title: String) -> some View {
        modifier(SettingsSearchRecede(title: title))
    }

    /// Fades content that the search cannot find, such as a note or a picture, while it marks something else.
    func settingsSearchRecedes() -> some View {
        modifier(SettingsSearchRecede())
    }

    /// Sets `value` so that a result shows. When the search ends without a choice, the earlier value comes back,
    /// unless the person changed it meanwhile.
    func settingsSearchOpens<Value: Equatable>(
        _ value: Binding<Value>, _ open: @escaping (Set<SettingsSearchReveal>, Value) -> Value?
    ) -> some View {
        modifier(SettingsSearchOpener(value: value, open: open))
    }
}

private struct SettingsSearchOpener<Value: Equatable>: ViewModifier {
    @Binding var value: Value
    let open: (Set<SettingsSearchReveal>, Value) -> Value?
    @Environment(\.settingsSearch) private var search
    @State private var before: Value?
    @State private var opened: Value?

    private struct Request: Equatable {
        var reveals: Set<SettingsSearchReveal>
        var number: Int
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: Request(reveals: search?.openReveals ?? [], number: search?.openRequest ?? 0), initial: true) { _, request in
                // What the person chose meanwhile is what comes back later.
                let own = value == opened ? before ?? value : value
                if let next = open(request.reveals, own) {
                    before = own
                    opened = next
                    if value != next { value = next }
                } else if let earlier = before {
                    if value == opened, search?.keepsReveals != true { value = earlier }
                    before = nil
                }
                if search?.keepsReveals == true { before = nil }
            }
            .onChange(of: search?.keepsReveals ?? false) { _, keeps in if keeps { before = nil } }
    }
}

// MARK: - Marks

/// Fades a mark in and out. With Reduce Motion it changes at once.
private struct SettingsSearchChange<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : SettingsSearchStyle.change, value: value)
    }
}

private struct SettingsSearchRowMark: ViewModifier {
    let title: String
    /// How far the mark reaches past a control without insets of its own. Nil for a row.
    var outset: CGFloat?
    @Environment(\.settingsSearch) private var search
    @Environment(\.settingsSearchPage) private var page

    func body(content: Content) -> some View {
        if let search, let page, !title.isEmpty {
            let key = SettingsSearchKey(page: page, kind: .setting, title: title)
            let isMatch = search.mark(for: key) == .match
            let isChosen = search.isChosen(key)
            content
                .background {
                    ZStack {
                        if isMatch { rowShape.fill(SettingsSearchStyle.tint).transition(.opacity) }
                        if isChosen { SettingsSearchEmphasis(shape: rowShape).transition(.opacity) }
                    }
                    // The tile radius inside the group radius, on the same inset as a picture tile.
                    .padding(.horizontal, outset.map { -$0 } ?? SettingsRadius.group - SettingsRadius.tile)
                    .padding(.vertical, outset.map { -$0 / 2 } ?? SettingsSpacing.s1)
                }
                .modifier(SettingsSearchChange(value: isMatch))
                .modifier(SettingsSearchChange(value: isChosen))
                .settingsSearchPresence(key, search)
        } else {
            content
        }
    }

    private var rowShape: RoundedRectangle { .settings(SettingsRadius.tile) }
}

/// The brief emphasis of a chosen setting: the accent fill and ring of a chosen tile.
private struct SettingsSearchEmphasis<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        shape.fill(SettingsSearchStyle.tint)
            .overlay { shape.strokeBorder(Color.accentColor, lineWidth: SettingsSelection.choiceRingWidth) }
    }
}

private struct SettingsSearchGroupMark: ViewModifier {
    let title: String
    @Environment(\.settingsSearch) private var search
    @Environment(\.settingsSearchPage) private var page
    @Environment(\.settingsSearchInsideGroup) private var isInsideGroup
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let key = page.map { SettingsSearchKey(page: $0, kind: .group, title: title) }
        if let search, let key, isInsideGroup, SettingsSearchIndex.byKey[key] != nil {
            content.settingsSearchPresence(key, search)
        } else if let search, let key, !isInsideGroup {
            let recedes = search.mark(for: key) == .receded
            content
                .environment(\.settingsSearchInsideGroup, true)
                // The group fades as one picture, so its layers do not show through each other.
                .compositingGroup()
                .opacity(recedes ? SettingsSearchStyle.recededOpacity(contrast) : 1)
                .background {
                    if let place = search.landing?.key, SettingsSearchIndex.byKey[place]?.groupKey == key {
                        SettingsSearchGroupAnchor()
                    }
                }
                .modifier(SettingsSearchChange(value: recedes))
                .settingsSearchPresence(key, search)
        } else {
            content
        }
    }
}

private struct SettingsSearchCardMark: ViewModifier {
    let title: String?
    let kind: SettingsSearchKey.Kind
    @Environment(\.settingsSearch) private var search
    @Environment(\.settingsSearchPage) private var page
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if let search, let page, let title {
            let key = SettingsSearchKey(page: page, kind: kind, title: title)
            let isMatch = search.mark(for: key) == .match
            let isChosen = search.isChosen(key)
            let shape = RoundedRectangle.settings(SettingsRadius.group)
            content
                .overlay {
                    ZStack {
                        if isMatch {
                            shape.strokeBorder(Color.accentColor.opacity(contrast == .increased ? 1 : 0.55),
                                               lineWidth: contrast == .increased ? 2 : 1)
                                .transition(.opacity)
                        }
                        if isChosen { SettingsSearchEmphasis(shape: shape).transition(.opacity) }
                    }
                    .allowsHitTesting(false)
                }
                .background { if isMatch { SettingsSearchGlow(shape: shape).transition(.opacity) } }
                .modifier(SettingsSearchChange(value: isMatch))
                .modifier(SettingsSearchChange(value: isChosen))
        } else {
            content
        }
    }
}

/// Soft accent light around `shape`, with an even hint of it inside. The light itself is cut out inside, because
/// a card lets what is behind it through.
private struct SettingsSearchGlow<S: Shape>: View {
    let shape: S

    var body: some View {
        shape.fill(Color.accentColor.opacity(0.45))
            .blur(radius: 8)
            .overlay { shape.fill(.black).blendMode(.destinationOut) }
            .compositingGroup()
            .overlay { shape.fill(Color.accentColor.opacity(SettingsSearchStyle.cardTint)) }
    }
}

/// The place of a control that draws its own mark.
struct SettingsSearchAnchor: ViewModifier {
    let title: String
    @Environment(\.settingsSearch) private var search
    @Environment(\.settingsSearchPage) private var page

    func body(content: Content) -> some View {
        if let search, let page {
            content.settingsSearchPresence(.init(page: page, kind: .setting, title: title), search)
        } else {
            content
        }
    }
}

/// Points at the page title for a chosen page, or for a setting the page cannot show now.
struct SettingsSearchPageMark: ViewModifier {
    let title: String
    @Environment(\.settingsSearch) private var search
    @Environment(\.settingsSearchPage) private var page

    func body(content: Content) -> some View {
        if let search, let page, page.rawValue == title {
            let key = SettingsSearchKey.page(page)
            let isChosen = search.isChosen(key)
            content
                .background {
                    if isChosen {
                        SettingsSearchEmphasis(shape: RoundedRectangle.settings(SettingsRadius.tile))
                            .padding(.horizontal, -SettingsSpacing.s2)
                            .padding(.vertical, -3)
                            .transition(.opacity)
                    }
                }
                .modifier(SettingsSearchChange(value: isChosen))
                .settingsSearchPresence(key, search)
        } else {
            content
        }
    }
}

private struct SettingsSearchRecede: ViewModifier {
    var title: String?
    @Environment(\.settingsSearch) private var search
    @Environment(\.settingsSearchPage) private var page
    @Environment(\.settingsSearchInsideGroup) private var isInsideGroup
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let recedes = !isInsideGroup && (page.flatMap { page in
            guard let title else { return search?.dims(page) }
            return search.map { $0.mark(for: .init(page: page, kind: .setting, title: title)) == .receded }
        } ?? false)
        content
            .opacity(recedes ? SettingsSearchStyle.recededOpacity(contrast) : 1)
            .modifier(SettingsSearchChange(value: recedes))
    }
}

/// Tells the search whether the control named by `key` is on the page now, and scrolls to it when a result lands
/// there. The page title keeps its identity while the page changes, so the key can change under it.
private struct SettingsSearchPresence: ViewModifier {
    let key: SettingsSearchKey
    let search: SettingsSearchModel
    @State private var told: SettingsSearchKey?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .background {
                if let landing = search.landing, landing.key == key {
                    SettingsSearchScroller(number: landing.number, animates: !reduceMotion && !landing.isPlacedAtOnce)
                }
            }
            .onChange(of: key, initial: true) { _, key in
                if let told { search.disappeared(told) }
                search.appeared(key)
                told = key
            }
            .onDisappear {
                if let told { search.disappeared(told) }
                told = nil
            }
            .onAppear {
                guard told == nil else { return }
                search.appeared(key)
                told = key
            }
    }
}

private extension View {
    func settingsSearchPresence(_ key: SettingsSearchKey, _ search: SettingsSearchModel) -> some View {
        modifier(SettingsSearchPresence(key: key, search: search))
            // A test looks for controls outside every setting the search knows.
            .settingsFrameProbe("search-\(key.kind)-\(key.title)")
    }
}

// MARK: - Title

/// A title whose matched letters sit on a soft accent mark. The mark is drawn behind the text, so the title
/// keeps its size and nothing on the page moves.
struct SettingsSearchTitle: View {
    let text: String
    let title: String
    let kind: SettingsSearchKey.Kind
    @Environment(\.settingsSearch) private var search
    @Environment(\.settingsSearchPage) private var page

    /// - Parameter title: The title of the index entry, when the page shows another text, such as "Fine-Tuning…".
    init(_ text: String, title: String? = nil, kind: SettingsSearchKey.Kind = .setting) {
        self.text = text
        self.title = title ?? text
        self.kind = kind
    }

    var body: some View {
        let ranges = page.flatMap { search?.titleRanges(for: .init(page: $0, kind: kind, title: title)) } ?? []
        // The ranges belong to the entry's title. They fit a text that starts with it.
        SettingsSearchMarkedText(text: text, ranges: text.hasPrefix(title) ? ranges : [])
    }
}

struct SettingsSearchMarkedText: View {
    let text: String
    let ranges: [Range<String.Index>]
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if ranges.isEmpty {
            Text(text).transition(.identity)
        } else {
            marked.textRenderer(SettingsSearchTextMark(isStrong: contrast == .increased)).transition(.identity)
        }
    }

    /// One mark for neighbouring words, such as "Left Half".
    private var joined: [Range<String.Index>] {
        ranges.reduce(into: []) { result, range in
            if let last = result.last, last.upperBound <= range.lowerBound, range.upperBound <= text.endIndex,
               text[last.upperBound..<range.lowerBound].allSatisfy(\.isWhitespace) {
                result[result.count - 1] = last.lowerBound..<range.upperBound
            } else {
                result.append(range)
            }
        }
    }

    private var marked: Text {
        var result = Text(verbatim: "")
        var place = text.startIndex
        for range in joined where range.lowerBound >= place && range.upperBound <= text.endIndex {
            let before = Text(verbatim: String(text[place..<range.lowerBound]))
            let match = Text(verbatim: String(text[range])).customAttribute(SettingsSearchTextAttribute())
            result = Text("\(result)\(before)\(match)")
            place = range.upperBound
        }
        return Text("\(result)\(Text(verbatim: String(text[place...])))")
    }
}

private struct SettingsSearchTextAttribute: TextAttribute {}

private struct SettingsSearchTextMark: TextRenderer {
    let isStrong: Bool

    var displayPadding: EdgeInsets { EdgeInsets(top: 2, leading: 3, bottom: 2, trailing: 3) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            var marks: [CGRect] = []
            for run in line where run[SettingsSearchTextAttribute.self] != nil {
                let rect = run.typographicBounds.rect
                if let last = marks.last, rect.minX - last.maxX < 0.5 { marks[marks.count - 1] = last.union(rect) } else { marks.append(rect) }
            }
            for mark in marks {
                let shape = Path(roundedRect: mark.insetBy(dx: -1.5, dy: -0.5), cornerRadius: SettingsRadius.pane, style: .continuous)
                context.fill(shape, with: .color(SettingsSearchStyle.textMark))
                if isStrong { context.stroke(shape, with: .color(.accentColor), lineWidth: 1) }
            }
            context.draw(line)
        }
    }
}

// MARK: - Scrolling

/// Brings the view behind which it sits into the middle part of its scroll view. A view that already shows in
/// full stays where it is.
struct SettingsSearchScroller: NSViewRepresentable {
    let number: Int
    let animates: Bool

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) { view.show(number, animates: animates) }

    final class AnchorView: NSView {
        private var number = 0
        /// New content scrolls while it lays out, so it never shows in another place first.
        private var waitsForPlace = false
        /// The target and the page as they were at the last scroll.
        private var place: [NSRect] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ number: Int, animates: Bool) {
            guard number != self.number else { return }
            self.number = number
            place = []
            waitsForPlace = !animates
            needsLayout = true
            // A tab or a section that just opened is in place on the next turn. When something moves the target
            // later, the second look corrects it, after the scroll has ended.
            look(after: 0, number: number, animates: animates)
            look(after: 0.35, number: number, animates: false)
        }

        private func look(after delay: TimeInterval, number: Int, animates: Bool) {
            Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.number == number else { return }
                    self.window?.contentView?.layoutSubtreeIfNeeded()
                    self.bringIntoView(animates: animates)
                }
            }
        }

        override func layout() {
            super.layout()
            placeAtOnce()
        }

        /// The page around a new view is in place already, and its first own layout can come one pass later.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            placeAtOnce()
        }

        private func placeAtOnce() {
            guard waitsForPlace, window != nil, bounds.height > 0 else { return }
            waitsForPlace = false
            bringIntoView(animates: false)
        }

        private static func groupAnchor(in view: NSView) -> NSView? {
            if view is SettingsSearchGroupAnchor.AnchorView { return view }
            for child in view.subviews { if let found = groupAnchor(in: child) { return found } }
            return nil
        }

        private func bringIntoView(animates: Bool) {
            guard let scroll = enclosingScrollView, let document = scroll.documentView, window != nil else { return }
            let clip = scroll.contentView
            let target = convert(bounds, to: document)
            guard place != [target, document.bounds] else { return }
            place = [target, document.bounds]
            // Close to an edge a row is cut off from the rest of its group, so that counts as hidden.
            let shown = clip.documentVisibleRect.insetBy(dx: 0, dy: clip.bounds.height * 0.1)
            if target.minY >= shown.minY, target.maxY <= shown.maxY { return }
            var frame = clip.bounds
            // A tall group shows its top; a row sits a little above the middle, or lower when its group's title
            // then shows too.
            var lead = max(SettingsSpacing.s4, min(clip.bounds.height * 0.32, clip.bounds.height - target.height - SettingsSpacing.s4))
            if let group = Self.groupAnchor(in: document).map({ $0.convert($0.bounds, to: document) }), group.contains(target) {
                let whole = (document.isFlipped ? target.minY - group.minY : group.maxY - target.maxY) + SettingsSpacing.s4
                if whole + target.height <= clip.bounds.height * 0.85 { lead = whole }
            }
            frame.origin.y = document.isFlipped ? target.minY - lead : target.maxY + lead - clip.bounds.height
            let origin = clip.constrainBoundsRect(frame).origin
            guard animates else {
                clip.setBoundsOrigin(origin)
                scroll.reflectScrolledClipView(clip)
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.26
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                clip.animator().setBoundsOrigin(origin)
            } completionHandler: {
                MainActor.assumeIsolated { scroll.reflectScrolledClipView(clip) }
            }
        }
    }
}

/// Marks the group that holds the landing, so the scroll can include the group's title.
struct SettingsSearchGroupAnchor: NSViewRepresentable {
    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ view: AnchorView, context: Context) {}
}
