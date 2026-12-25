// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// What the Layout Wheel inspector lists for the current selection.
struct LayoutWheelSlotListContent: Equatable {
    enum Ring: Equatable {
        /// Custom One Level, or Grouped's inner ring when it has one.
        case slots(LayoutWheelRing)
        /// Grouped: one group's quick flick and children.
        case group(LayoutWheelSector)
    }

    struct Row: Equatable, Identifiable {
        let item: LayoutWheelEditorSelection
        /// A compass label for a slot ("Top right"), "Quick flick", or a child's own command.
        let label: String
        let command: LayoutWheelCommand?
        let isSelected: Bool
        var id: LayoutWheelEditorSelection { item }
    }

    /// The two lists a Two Levels wheel can show, in switch order. Empty for One Level.
    enum Switch: Equatable {
        case none
        case innerOuter(selectedInner: Bool)
        case groupsInner(selectedGroups: Bool)
    }

    let ring: Ring
    let title: String
    let rows: [Row]
    let switcher: Switch

    init(wheel: LayoutWheelConfiguration, editing: LayoutWheelEditorSelection) {
        let two = wheel.levelCount == .two
        switch editing {
        case let .slot(slot):
            let ringKind: LayoutWheelRing = wheel.style == .grouped ? .inner : slot.ring
            ring = .slots(ringKind)
            title = two ? (ringKind == .inner ? "Inner ring" : "Outer ring") : "Slots"
            rows = LayoutWheelSector.allCases.map { sector in
                let item = LayoutWheelEditorSelection.slot(.init(ring: ringKind, sector: sector))
                return Row(item: item, label: sector.displayName, command: item.command(in: wheel), isSelected: item == editing)
            }
            switcher = !two ? .none : wheel.style == .grouped ? .groupsInner(selectedGroups: false)
                : .innerOuter(selectedInner: ringKind == .inner)
        case let .group(sector), let .child(sector, _):
            ring = .group(sector)
            let contents = wheel.group(at: sector)
            if case let .child(_, index) = editing, contents.options.indices.contains(index) {
                title = wheel.slot(contents.options[index]).label
            } else {
                title = "Quick flick"
            }
            rows = [Row(item: .group(sector), label: "Quick flick", command: contents.quickAction, isSelected: editing == .group(sector))]
                + contents.options.indices.map { index in
                    let item = LayoutWheelEditorSelection.child(sector, index)
                    return Row(item: item, label: wheel.slot(contents.options[index]).label,
                               command: contents.options[index], isSelected: item == editing)
                }
            switcher = two ? .groupsInner(selectedGroups: true) : .none
        }
    }

    /// The selection after a switch: the same sector in the other list.
    static func switching(_ editing: LayoutWheelEditorSelection, toFirst first: Bool,
                          in wheel: LayoutWheelConfiguration) -> LayoutWheelEditorSelection {
        let sector = editing.sector
        if wheel.style == .grouped {
            return first ? .group(sector) : .slot(.init(ring: .inner, sector: sector))
        }
        return .slot(.init(ring: first ? .inner : .outer, sector: sector))
    }

    /// The arrow beside a compass label.
    static func arrow(_ sector: LayoutWheelSector) -> String {
        switch sector {
        case .top: "arrow.up"
        case .topRight: "arrow.up.right"
        case .right: "arrow.right"
        case .bottomRight: "arrow.down.right"
        case .bottom: "arrow.down"
        case .bottomLeft: "arrow.down.left"
        case .left: "arrow.left"
        case .topLeft: "arrow.up.left"
        }
    }
}

/// The inspector beside the editor: a slot list. Custom lists the eight slots of the selected ring
/// under compass labels that never change to the command; Grouped lists a group's quick flick and
/// children. The selected row opens with today's command pop-up.
struct LayoutWheelSlotList: View {
    let wheel: LayoutWheelConfiguration
    let currentMode: LayoutMode
    var builtIn: LayoutWheelPreset?
    var commandList: () -> LayoutWheelCommandList = { .init() }
    @Binding var editing: LayoutWheelEditorSelection
    @Binding var showingPicker: Bool
    let select: (LayoutWheelEditorSelection) -> Void
    let update: ((inout LayoutWheelConfiguration) -> Void) -> Void
    let addChild: () -> Void
    let resetGroup: (LayoutWheelSector) -> Void

    private var content: LayoutWheelSlotListContent { .init(wheel: wheel, editing: editing) }

    var body: some View {
        let content = content
        VStack(alignment: .leading, spacing: SettingsSpacing.s1) {
            header(content)
            switch content.ring {
            case .slots:
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(content.rows) { row in slotRow(row) }
                }
            case let .group(sector):
                groupList(content, sector: sector)
            }
        }
        .padding(.horizontal, SettingsSpacing.s2)
        .padding(.top, SettingsSpacing.s3)
        .padding(.bottom, SettingsSpacing.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface(RoundedRectangle.settings(SettingsRadius.group))
    }

    /// Slots: the title and the ring switch on one line. A group: a kicker line with the group and its
    /// child count, then the title with the switch, so neither is cut at the narrowest window.
    @ViewBuilder private func header(_ content: LayoutWheelSlotListContent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if case let .group(sector) = content.ring {
                let count = wheel.group(at: sector).options.count
                HStack(spacing: SettingsSpacing.s1) {
                    groupGlyph(sector).frame(width: 14, height: 14)
                    Text("\(LayoutWheelGroup.at(sector).title) · \(count) \(count == 1 ? "child" : "children")")
                        .lineLimit(1)
                }
                .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
            }
            HStack(alignment: .center, spacing: SettingsSpacing.s2) {
                title(content)
                Spacer(minLength: 0)
                switch content.switcher {
                case .none:
                    if case .slots = content.ring {
                        Text("8 slots").font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                    }
                case let .innerOuter(selectedInner):
                    ringSwitch(["Inner", "Outer"], first: selectedInner)
                case let .groupsInner(selectedGroups):
                    ringSwitch(["Groups", "Inner"], first: selectedGroups)
                }
            }
        }
        .padding(.horizontal, SettingsSpacing.s2)
        .padding(.bottom, SettingsSpacing.s2)
    }

    private func title(_ content: LayoutWheelSlotListContent) -> some View {
        Text(content.title).font(SettingsFont.itemTitle).foregroundStyle(SettingsColor.text1)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
    }

    private func ringSwitch(_ titles: [String], first: Bool) -> some View {
        Picker("Ring", selection: Binding(
            get: { first },
            set: { select(LayoutWheelSlotListContent.switching(editing, toFirst: $0, in: wheel)) })) {
            Text(titles[0]).tag(true)
            Text(titles[1]).tag(false)
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
    }

    @ViewBuilder private func groupGlyph(_ sector: LayoutWheelSector) -> some View {
        let group = LayoutWheelGroup.at(sector)
        if let glyph = group.glyph(currentMode: currentMode) {
            LayoutGlyphView(glyph, size: 14)
        } else {
            Image(systemName: group.symbolName).font(.system(size: 11))
        }
    }

    // MARK: Custom and inner-ring slots

    private func slotRow(_ row: LayoutWheelSlotListContent.Row) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { select(row.item) } label: {
                HStack(spacing: SettingsSpacing.s2) {
                    Image(systemName: LayoutWheelSlotListContent.arrow(row.item.sector))
                        .font(.system(size: 11, weight: .medium)).frame(width: 14)
                        .foregroundStyle(row.isSelected ? Color.accentColor : SettingsColor.text2)
                    Text(row.label).lineLimit(1)
                        .foregroundStyle(row.isSelected ? Color.accentColor : SettingsColor.text2)
                        .frame(width: 80, alignment: .leading)
                    LayoutWheelCommandIcon(command: row.command, size: 12)
                        .foregroundStyle(row.isSelected ? Color.accentColor : SettingsColor.text1)
                    Text(wheel.slot(row.command).label).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(row.isSelected ? Color.accentColor : SettingsColor.text1)
                        .fontWeight(row.isSelected ? .semibold : .regular)
                    Spacer(minLength: 0)
                }
                .font(SettingsFont.control)
                .padding(.horizontal, SettingsSpacing.s2)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(row.label) · \(wheel.slot(row.command).label)")
            if row.isSelected { slotDetail(row) }
        }
        .modifier(SlotSelection(isSelected: row.isSelected, treatment: .choice))
        .overlay(alignment: .top) { if !row.isSelected { rowSeparator } }
    }

    private func slotDetail(_ row: LayoutWheelSlotListContent.Row) -> some View {
        let defaultCommand = row.item.defaultCommand(in: wheel, builtIn: builtIn)
        let atDefault = row.command == defaultCommand
        return VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            Text(row.command == nil ? "Empty cancels the gesture." : "Release on this slot to use its command.")
                .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                .fixedSize(horizontal: false, vertical: true)
            commandButton(row.command)
            HStack(spacing: SettingsSpacing.s2) {
                Text(atDefault ? "Default command" : "Default: \(wheel.slot(defaultCommand).label)")
                    .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2).lineLimit(1)
                Spacer(minLength: 0)
                Button("Reset Slot") { update { row.item.assign(defaultCommand, in: &$0) } }
                    .buttonStyle(.link).font(SettingsFont.caption).disabled(atDefault)
            }
        }
        .padding(.horizontal, SettingsSpacing.s2)
        .padding(.bottom, SettingsSpacing.s2)
    }

    // MARK: Grouped

    @ViewBuilder private func groupList(_ content: LayoutWheelSlotListContent, sector: LayoutWheelSector) -> some View {
        let group = wheel.group(at: sector)
        Text("Choose a quick-flick command or a child after its fan opens.")
            .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SettingsSpacing.s2).padding(.bottom, SettingsSpacing.s2)
        VStack(alignment: .leading, spacing: 0) {
            if let quick = content.rows.first { groupRow(quick, sector: sector, index: nil, count: group.options.count) }
            HStack {
                Text("Group contents").font(SettingsFont.headline).foregroundStyle(SettingsColor.text1)
                Spacer()
                Text("\(group.options.count) of \(LayoutWheelGroupContents.maximumChildren)")
                    .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
            }
            .padding(.horizontal, SettingsSpacing.s2).padding(.top, SettingsSpacing.s3).padding(.bottom, SettingsSpacing.s1)
            if group.options.isEmpty {
                Text("No children. Add child creates the fan.").font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                    .padding(.horizontal, SettingsSpacing.s2).padding(.vertical, SettingsSpacing.s1)
            }
            ForEach(Array(content.rows.dropFirst().enumerated()), id: \.element.id) { index, row in
                groupRow(row, sector: sector, index: index, count: group.options.count)
            }
        }
        HStack {
            Button("Add child", action: addChild)
                .disabled(group.options.count >= LayoutWheelGroupContents.maximumChildren)
            Spacer(minLength: 0)
            Button("Remove child") { update { editing.removeChild(in: &$0) } }
                .disabled(!isChildSelected)
        }
        .buttonStyle(.link).font(SettingsFont.caption)
        .padding(.horizontal, SettingsSpacing.s2).padding(.top, SettingsSpacing.s2)
        Button("Reset \(LayoutWheelGroup.at(sector).title) group") { resetGroup(sector) }
            .buttonStyle(.link).font(SettingsFont.caption)
            .padding(.horizontal, SettingsSpacing.s2).padding(.top, SettingsSpacing.s2)
    }

    private func groupRow(_ row: LayoutWheelSlotListContent.Row, sector: LayoutWheelSector, index: Int?, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Button { select(row.item) } label: {
                    HStack(spacing: SettingsSpacing.s2) {
                        if index == nil {
                            Text(row.label).foregroundStyle(row.isSelected ? Color.accentColor : SettingsColor.text2)
                                .frame(width: 80, alignment: .leading)
                        }
                        LayoutWheelCommandIcon(command: row.command, size: 12)
                        Text(wheel.slot(row.command).label).lineLimit(1)
                            .fontWeight(row.isSelected ? .semibold : .regular)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(row.isSelected ? Color.accentColor : SettingsColor.text1)
                    .font(SettingsFont.control)
                    .padding(.horizontal, SettingsSpacing.s2)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if let index {
                    moveButton(sector: sector, index: index, offset: -1, count: count)
                    moveButton(sector: sector, index: index, offset: 1, count: count)
                }
            }
            if row.isSelected {
                VStack(alignment: .leading, spacing: SettingsSpacing.s1) {
                    commandButton(row.command)
                    if row.command == nil { HelpText("Empty cancels the gesture.").padding(.horizontal, -SettingsMetrics.rowInset) }
                }
                .padding(.horizontal, SettingsSpacing.s2).padding(.bottom, SettingsSpacing.s2)
            }
        }
        // The quick-flick row is a slot; Group contents rows are a list, so they take the navigation pill.
        .modifier(SlotSelection(isSelected: row.isSelected, treatment: index == nil ? .choice : .navigation))
        .overlay(alignment: .top) { if !row.isSelected, index != nil { rowSeparator } }
    }

    private func moveButton(sector: LayoutWheelSector, index: Int, offset: Int, count: Int) -> some View {
        Button {
            editing = .child(sector, index)
            update { editing.moveChild(by: offset, in: &$0) }
        } label: {
            Image(systemName: offset < 0 ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(SettingsColor.text2)
        .help(offset < 0 ? "Earlier" : "Later")
        .disabled(index + offset < 0 || index + offset >= count)
    }

    // MARK: Shared

    /// Today's command pop-up: the selected command, opening the searchable command list.
    private func commandButton(_ command: LayoutWheelCommand?) -> some View {
        Button { showingPicker = true } label: {
            HStack(spacing: SettingsSpacing.s2) {
                LayoutWheelCommandIcon(command: command, size: 13)
                Text(wheel.slot(command).label).lineLimit(1).fontWeight(.medium)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(SettingsColor.text2)
            }
            .font(SettingsFont.control)
            .foregroundStyle(SettingsColor.text1)
            .padding(.horizontal, SettingsSpacing.s2)
            .frame(maxWidth: .infinity, minHeight: SettingsMetrics.controlHeight, alignment: .leading)
            .background(SettingsColor.controlBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(SettingsColor.controlBorder, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose command")
        .popover(isPresented: $showingPicker, arrowEdge: .bottom) {
            LayoutWheelCommandPicker(list: commandList(), current: command) { command in
                update { editing.assign(command, in: &$0) }
                showingPicker = false
            }
        }
    }

    private var rowSeparator: some View {
        SettingsColor.separator.frame(height: 0.5).padding(.horizontal, SettingsSpacing.s2)
    }

    private var isChildSelected: Bool { if case .child = editing { true } else { false } }
}

/// The selection of one inspector row, with the two shared treatments on the tile radius: a slot is a
/// choice (soft accent fill and accent ring), a Group contents row is navigation (the glass pill, opaque
/// with Reduce Transparency). An unselected row draws nothing, so the list keeps no fill at rest.
private struct SlotSelection: ViewModifier {
    let isSelected: Bool
    let treatment: SettingsSelection

    func body(content: Content) -> some View {
        // An unselected row uses the navigation treatment, which draws nothing, so the list has no fill at
        // rest. The shared modifier draws each treatment in its own branch, so selecting a row rebuilds its
        // background and contents, as the shared navigation selection does elsewhere.
        content.settingsSelection(isSelected ? treatment : .navigation, isSelected: isSelected,
                                  in: RoundedRectangle.settings(SettingsRadius.tile))
    }
}
