// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// Every command that a slot can hold, in the groups that the picker shows.
struct LayoutWheelCommandList: Equatable {
    enum Page: String, CaseIterable, Identifiable {
        case windows = "Windows", layouts = "Layouts", desktops = "Desktops", more = "More"
        var id: Self { self }
    }

    struct Item: Equatable, Identifiable {
        let command: LayoutWheelCommand
        let label: String
        var id: LayoutWheelCommand { command }
    }

    struct Section: Equatable, Identifiable {
        let page: Page
        let title: String
        let items: [Item]
        var id: String { title }
    }

    let sections: [Section]

    /// - Parameters:
    ///   - layouts: The user's Saved Layouts.
    ///   - desktops: How many numbered desktops to offer.
    ///   - workspaces: The desktops that the user named.
    init(layouts: [(file: String, name: String)] = [], desktops: Int = 4, workspaces: [(id: UUID, name: String)] = []) {
        var sections: [Section] = []
        func add(_ page: Page, _ title: String, _ commands: [AppCommand], names: [AppCommand: String] = [:]) {
            let items = commands.filter { $0.exclusion(on: .wheel) == nil }.map { command in
                let slot = LayoutWheelCommand(command)
                return Item(command: slot, label: names[command] ?? LayoutWheelSlot(command: slot).label)
            }
            if !items.isEmpty { sections.append(.init(page: page, title: title, items: items)) }
        }
        for group in LayoutWheelActionGroup.all {
            let isTabs = group.actions == WindowAction.tabCommands
            add(.windows, group.title, (group.actions + (isTabs ? [.showTabBar] : [])).map(AppCommand.window))
        }
        add(.layouts, "Modes", LayoutMode.availableModes.map(AppCommand.mode) + [.action(.repairLayout)])
        add(.layouts, "Tabbed Layouts", TabbedPreset.allCases.map(AppCommand.preset) + [.action(.chooseLayout)])
        add(.layouts, "Saved Layouts", [.savedLayoutsMenu, .saveCurrentLayout, .undoApply, .stopFollowing].map(AppCommand.action))
        add(.layouts, "Your Saved Layouts", layouts.map { .savedLayout(file: $0.file) },
            names: .init(layouts.map { (.savedLayout(file: $0.file), $0.name) }) { first, _ in first })
        add(.desktops, "Desktops", [.desktopsMenu, .nextDesktop, .previousDesktop, .addDesktop, .nameDesktop].map(AppCommand.action))
        add(.desktops, "Your Named Desktops", workspaces.map { .workspace($0.id) },
            names: .init(workspaces.map { (.workspace($0.id), $0.name) }) { first, _ in first })
        add(.desktops, "By Number", (1...max(1, desktops)).map(AppCommand.desktop))
        add(.desktops, "Desktop Bar", [.toggle(.desktopBar), .toggle(.desktopBarFold)])
        add(.desktops, "Setup", [.action(.saveSetup), .action(.restoreSetup)])
        add(.more, "BetterTile", [.windowSwitcher, .nextPreset, .openSettings].map(AppCommand.action))
        add(.more, "Turn On or Off", AppCommand.Switch.allCases.filter { ![.desktopBar, .desktopBarFold].contains($0) }.map(AppCommand.toggle))
        self.sections = sections
    }

    func page(of command: LayoutWheelCommand?) -> Page {
        sections.first { $0.items.contains { $0.command == command } }?.page ?? .windows
    }

    /// Commands whose name has the words, then those whose group or other words have them.
    func matches(_ query: String) -> [(item: Item, section: Section)] {
        let words = query.split(separator: " ")
        guard !words.isEmpty else { return [] }
        func found(_ text: String) -> Bool { words.allSatisfy { text.localizedStandardContains($0) } }
        let all = sections.flatMap { section in section.items.map { (item: $0, section: section) } }
        let named = all.filter { found($0.item.label) }
        let others = all.filter { row in
            !found(row.item.label)
                && found([row.item.label, row.section.title, row.item.command.appCommand?.searchWords ?? ""].joined(separator: " "))
        }
        return named + others
    }
}

extension BetterTileModel {
    var wheelCommandList: LayoutWheelCommandList {
        let desktops = workspaceRuntime.map { runtime in
            availableDisplays.map { runtime.desktopCommands(on: $0.id).count }.max() ?? 0
        } ?? 0
        let named = workspaceRuntime?.bindings.catalog.entries ?? []
        var layouts = savedLayoutActions.entries.map { (file: $0.file, name: $0.name) }
        if !savedLayoutsEnabled {
            // The library is not read while the feature is off. The layouts in the slots stay listed.
            let files = configuration.layoutWheel.names(commands.title).keys.compactMap { command in
                if case let .savedLayout(file) = command { file } else { nil }
            }
            layouts = files.sorted().map { ($0, commands.title(.savedLayout(file: $0))) }
        }
        return .init(layouts: layouts, desktops: max(4, desktops),
                     workspaces: named.compactMap { entry in entry.customName.map { (entry.id.rawValue, $0) } })
    }
}

/// The searchable command list of one slot.
struct LayoutWheelCommandPicker: View {
    let list: LayoutWheelCommandList
    let current: LayoutWheelCommand?
    let choose: (LayoutWheelCommand?) -> Void
    @State private var query: String
    @State private var page: LayoutWheelCommandList.Page
    @State private var hovered: LayoutWheelCommand?
    /// The match that Return chooses.
    @State private var marked = 0
    @FocusState private var searches: Bool

    init(list: LayoutWheelCommandList, current: LayoutWheelCommand?, query: String = "",
         choose: @escaping (LayoutWheelCommand?) -> Void) {
        self.list = list
        self.current = current
        self.choose = choose
        _query = State(initialValue: query)
        _page = State(initialValue: list.page(of: current))
    }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s3) {
            TextField("Search commands", text: $query).textFieldStyle(.roundedBorder).focused($searches)
                .onSubmit { if let match = markedMatch { choose(match) } else if Self.findsEmpty(query) { choose(nil) } }
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    guard isSearching else { return .ignored }
                    marked = Self.moved(marked, by: press.key == .downArrow ? 1 : -1, in: list.matches(query).count)
                    return .handled
                }
                .onChange(of: query) { marked = 0 }
            if !isSearching {
                Picker("Commands", selection: $page) {
                    ForEach(LayoutWheelCommandList.Page.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if isSearching { results } else { sections }
                    }
                }
                .onAppear { if let current { scroll.scrollTo(current, anchor: .center) } }
                .onChange(of: page) { hovered = nil }
                .onChange(of: marked) { if let match = markedMatch { scroll.scrollTo(match) } }
            }
        }
        .padding(SettingsSpacing.s3).frame(width: 350, height: 400)
        .onAppear { searches = true }
    }

    private var markedMatch: LayoutWheelCommand? {
        let matches = list.matches(query)
        return matches.indices.contains(marked) ? matches[marked].item.command : nil
    }

    /// Emptying a slot is a choice of the list, so the search finds it too.
    static func findsEmpty(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        return !query.isEmpty && "Empty".range(of: query, options: [.anchored, .caseInsensitive]) != nil
    }

    static func moved(_ index: Int, by step: Int, in count: Int) -> Int { max(0, min(count - 1, index + step)) }

    @ViewBuilder private var sections: some View {
        row(nil, "Empty")
        ForEach(list.sections.filter { $0.page == page }) { section in
            Text(section.title).font(SettingsFont.sidebarHeading).foregroundStyle(SettingsColor.text2)
                .padding(.horizontal, SettingsSpacing.s2).padding(.top, SettingsSpacing.s3).padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            ForEach(section.items) { row($0.command, $0.label).id($0.command) }
        }
    }

    @ViewBuilder private var results: some View {
        let matches = list.matches(query)
        ForEach(matches, id: \.item.id) { match in
            row(match.item.command, match.item.label, group: match.section.title, isMarked: match.item.command == markedMatch)
        }
        if Self.findsEmpty(query) {
            row(nil, "Empty", isMarked: matches.isEmpty)
        } else if matches.isEmpty {
            Text("No commands match.").font(SettingsFont.control).foregroundStyle(SettingsColor.text2).padding(SettingsSpacing.s2)
        }
    }

    private func row(_ command: LayoutWheelCommand?, _ label: String, group: String? = nil, isMarked: Bool = false) -> some View {
        let isHovered = hovered == command && isHovering
        return Button { choose(command) } label: {
            HStack(spacing: SettingsSpacing.s2) {
                LayoutWheelCommandIcon(command: command, size: 14)
                Text(label).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let group { Text(group).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2).lineLimit(1) }
                if command == current { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)) }
            }
            .font(SettingsFont.control)
            .padding(.horizontal, SettingsSpacing.s2).frame(minHeight: 26)
            .background(isMarked ? SettingsColor.accentSoft : isHovered ? SettingsColor.fill : .clear, in: RoundedRectangle.settings(SettingsRadius.tile))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { (hovered, isHovering) = (command, true) } else if hovered == command { isHovering = false }
        }
    }

    /// Empty is a nil command, so it needs its own flag.
    @State private var isHovering = false
}
