// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI
import UniformTypeIdentifiers

enum MenuActionOrder {
    static func moving<Item: Equatable>(
        _ action: Item,
        toInsertionIndex insertionIndex: Int,
        in actions: [Item]
    ) -> [Item]? {
        guard let sourceIndex = actions.firstIndex(of: action),
              (0 ... actions.count).contains(insertionIndex)
        else { return nil }
        var result = actions
        let item = result.remove(at: sourceIndex)
        let adjustedIndex = insertionIndex > sourceIndex ? insertionIndex - 1 : insertionIndex
        result.insert(item, at: min(adjustedIndex, result.count))
        return result == actions ? nil : result
    }

    static func moving<Item: Equatable>(
        _ action: Item,
        by offset: Int,
        in actions: [Item]
    ) -> [Item]? {
        guard let sourceIndex = actions.firstIndex(of: action) else { return nil }
        let destinationIndex = sourceIndex + offset
        guard actions.indices.contains(destinationIndex) else { return nil }
        var result = actions
        let item = result.remove(at: sourceIndex)
        result.insert(item, at: destinationIndex)
        return result
    }
}

/// How a checkbox of the Menu Bar page changes the menu. The list keeps its groups; the menu keeps its own order.
enum MenuActionCatalogue {
    /// A checked action joins the end of the menu. An unchecked action leaves it; the others keep their order.
    static func setting(_ action: AppCommand, visible: Bool, in selected: [AppCommand]) -> [AppCommand]? {
        var actions = selected
        if visible {
            guard !actions.contains(action) else { return nil }
            actions.append(action)
        } else {
            actions.removeAll { $0 == action }
        }
        return actions
    }
}

#if BETTERTILE_TEST_HOOKS
/// Tests observe which catalogue rows the lazy stack builds.
@MainActor enum MenuActionCatalogueTestHooks {
    static var rowAppeared: ((AppCommand) -> Void)?
}
#endif

private extension View {
    func catalogueRowTestHook(_ action: AppCommand) -> some View {
#if BETTERTILE_TEST_HOOKS
        onAppear { MenuActionCatalogueTestHooks.rowAppeared?(action) }
#else
        self
#endif
    }
}

struct MenuBarSettings: View {
    @Bindable var model: BetterTileModel
    @State private var search = ""
    /// Why the last change of the menu did not happen.
    @State private var problem: String?

    init(model: BetterTileModel, search: String = "") {
        self.model = model
        _search = State(initialValue: search)
    }

    private static let defaultActions = WindowAction.menuBarDefaultOrder.map(AppCommand.window)
    private var selectedActions: [AppCommand] { model.panelCommands }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
                MenuBarIconsGroup(model: model)
                if let problem { NoticeBanner(.problem, title: "The menu did not change", message: problem) }
                HStack(alignment: .top, spacing: SettingsSpacing.s6) {
                    actionCatalog
                        .settingsSearchGroup("Available actions")
                        .frame(maxWidth: .infinity, alignment: .top)
                    editablePreview
                        .settingsSearchGroup("Your menu")
                        .frame(width: MenuPanelMetrics.width)
                }
            }
            .padding(SettingsSpacing.s6)
        }
        .font(SettingsFont.body)
    }

    /// The title row above a column: a headline, an optional accent pill, and a caption on the right.
    /// It matches a `SettingsGroup` title.
    private func columnHeader(_ title: String, pill: String? = nil, aside: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SettingsSpacing.s2) {
            SettingsSearchTitle(title, kind: .group)
                .font(SettingsFont.headline)
                .foregroundStyle(SettingsColor.text1)
                .accessibilityAddTraits(.isHeader)
            if let pill { SettingsPill(pill, tint: .accentColor) }
            Spacer(minLength: SettingsSpacing.s3)
            Text(aside)
                .font(SettingsFont.caption)
                .foregroundStyle(SettingsColor.text2)
        }
        .padding(.horizontal, SettingsMetrics.groupEdgeInset)
    }

    private var actionCatalog: some View {
        let all = model.commandSections(on: .panel)
        let groups = model.commandSections(on: .panel, matching: search, in: all)
        let selected = Set(selectedActions)
        return VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            columnHeader("Available actions",
                         aside: "\(all.map(\.commands.count).reduce(0, +)) actions in \(all.count) groups")
            SettingsSearchField("Search actions", text: $search)
                .padding(.bottom, SettingsSpacing.s1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: SettingsSpacing.s4) {
                    ForEach(groups, id: \.section) { group, actions in
                        SettingsGroup(group.title, aside: "\(actions.filter(selected.contains).count) of \(actions.count)") {
                            ForEach(actions) { action in
                                Toggle(isOn: actionBinding(action)) {
                                    HStack(spacing: 10) {
                                        CommandGlyph(command: action, panes: model.savedLayoutPanes(action))
                                        Text(model.commands.title(action))
                                            .foregroundStyle(SettingsColor.text1)
                                        Spacer(minLength: 0)
                                        ShortcutLabel(shortcut: model.shortcut(for: action), emptyLabel: "")
                                            .foregroundStyle(SettingsColor.text2)
                                    }
                                    .font(SettingsFont.control)
                                }
                                .toggleStyle(.checkbox)
                                .padding(.horizontal, SettingsMetrics.rowInset)
                                .frame(minHeight: SettingsMetrics.listRowMinHeight)
                                .catalogueRowTestHook(action)
                            }
                        }
                    }
                    if groups.isEmpty {
                        HelpText("No actions match “\(search)”. Try a shorter word, such as “third” or “desktop”.")
                            .padding(.vertical, SettingsSpacing.s4)
                    }
                }
                // Room for the overlay scroller beside the groups.
                .padding(.trailing, SettingsSpacing.s1)
            }
            .frame(height: Self.catalogueHeight)
            .settingsSearchCard("Available actions")
            // The shared footer layout: help on the left, small capsule buttons on the right. In the narrow
            // column at the minimum window width the help would wrap to a sliver, so it goes under the buttons.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: SettingsSpacing.s4) {
                    catalogueHelp.frame(minWidth: Self.catalogueHelpMinWidth, alignment: .leading)
                    catalogueButtons
                }
                VStack(alignment: .trailing, spacing: SettingsSpacing.s2) {
                    catalogueButtons
                    catalogueHelp.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// The narrowest the catalogue help may be beside the footer buttons before it moves under them.
    static let catalogueHelpMinWidth: CGFloat = 220

    private var catalogueHelp: some View {
        HelpText("Hiding an action keeps its shortcut and Layout Wheel assignments unchanged.")
    }

    private var catalogueButtons: some View {
        HStack(spacing: SettingsSpacing.s2) {
            Button("Deselect All") { setActions([]) }
                .disabled(selectedActions.isEmpty)
            Button("Reset to Default") { setActions(Self.defaultActions) }
                .disabled(selectedActions == Self.defaultActions)
        }
        .controlSize(.small)
        .buttonBorderShape(.capsule)
        .fixedSize()
        .padding(.trailing, SettingsMetrics.groupEdgeInset)
    }

    /// The fixed height of the scrolling action catalogue.
    static let catalogueHeight: CGFloat = 600

    private var editablePreview: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            columnHeader("Your menu",
                         pill: "\(selectedActions.count) in menu",
                         aside: "Drag tiles to arrange")

            let shape = RoundedRectangle.settings(SettingsRadius.group)
            MenuPanelContent(model: model, isEditing: true) {
                actionGrid
            } notice: {
                EmptyView()
            }
            .background { GlassBacking(model.configuration.overlayAppearance) }
            .clipShape(shape)
            .overlay { SettingsRim(shape: shape) }
            .modifier(MenuReplicaShadow(shape: shape))
            .settingsSearchCard("Your menu")

            HelpText("Window mode, drag snapping, Repair Layout, the desktops, Settings, Help, and Quit always stay in your menu. The Layout Wheel preset also stays when you use more than one preset. Open Help in the menu bar panel for Setup Assistant, Troubleshooting, Send Feedback, and Copy Diagnostics. Move onto a neighboring tile to reorder. Hold Option and press an arrow key to move the focused tile.")
        }
    }

    private var actionGrid: some View {
        MenuActionCollection(
            actions: selectedActions,
            title: model.commands.title,
            shortcut: model.shortcut,
            panes: model.savedLayoutPanes,
            isOn: { model.commands.isOn($0, .init(surface: .panel, inUse: .init(mode: model.activeDisplayID))) },
            commit: { actions, moved in
                setActions(actions)
                announceMove(moved, actions: actions)
            }
        )
    }

    private func actionBinding(_ action: AppCommand) -> Binding<Bool> {
        Binding(
            get: { selectedActions.contains(action) },
            set: { isVisible in
                guard let actions = MenuActionCatalogue.setting(action, visible: isVisible, in: selectedActions) else { return }
                setActions(actions)
            }
        )
    }

    private func setActions(_ actions: [AppCommand]) { problem = model.setPanelCommands(actions) }

    private func announceMove(_ action: AppCommand, actions: [AppCommand]) {
        guard let index = actions.firstIndex(of: action) else { return }
        AccessibilityNotification.Announcement(
            "\(model.commands.title(action)), position \(index + 1) of \(actions.count)"
        ).post()
    }
}

/// The "Menu bar icons" group at the top of the Menu Bar page: the BetterTile icon, its style, its
/// update mark, and the Repair Layout icon. While the BetterTile icon is off, the other three rows
/// are disabled and keep their values for when it comes back.
struct MenuBarIconsGroup: View {
    @Bindable var model: BetterTileModel
    @AppStorage(MenuBarIconStyle.defaultsKey) private var styleRawValue = MenuBarIconStyle.defaultStyle.rawValue
    @AppStorage(MenuBarUpdateMark.defaultsKey) private var markRawValue = MenuBarUpdateMark.defaultMark.rawValue

    static let hiddenIconCaption = "To open Settings, open BetterTile again from Finder or Spotlight."
    static let repairCaption = "One click repairs the current layout. In Manual with several windows, it switches the desktop to Adaptive. Repair Layout stays in the menu either way."

    private var showsIcon: Bool { model.configuration.showMenuBarIcon }

    var body: some View {
        SettingsGroup("Menu bar icons") {
            SettingsRow("Show menu bar icon", caption: showsIcon ? nil : Self.hiddenIconCaption) {
                Toggle("Show menu bar icon", isOn: configurationBinding(\.showMenuBarIcon))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            styleRow
                .disabled(!showsIcon)
                .opacity(showsIcon ? 1 : Self.disabledOpacity)
            markRow
                .disabled(!showsIcon)
                .opacity(showsIcon ? 1 : Self.disabledOpacity)
            SettingsRow("Show Repair Layout icon", caption: Self.repairCaption) {
                HStack(spacing: SettingsSpacing.s3) {
                    RepairIconPreview(isOn: model.configuration.showRepairMenuBarItem)
                    Toggle("Show Repair Layout icon", isOn: configurationBinding(\.showRepairMenuBarItem))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            .disabled(!showsIcon)
            .opacity(showsIcon ? 1 : Self.disabledOpacity)
        }
    }

    /// How far the rows that depend on the menu bar icon fade while it is hidden. Light enough that
    /// the tile labels and switches stay readable, strong enough to read as unavailable.
    static let disabledOpacity = 0.6

    /// Tiles beside the label; under it when the row is too narrow, for example with longer text.
    private var styleRow: some View {
        ViewThatFits(in: .horizontal) {
            SettingsRow("Icon style") {
                MenuBarIconPicker(selectedRawValue: $styleRawValue)
            }
            VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
                SettingsRow("Icon style") { EmptyView() }
                MenuBarIconPicker(selectedRawValue: $styleRawValue)
                    .padding(.horizontal, SettingsMetrics.rowInset)
                    .padding(.bottom, SettingsMetrics.rowVerticalPadding)
            }
        }
    }

    /// The narrowest label column the Update mark row accepts beside its tiles. The caption wraps
    /// inside it.
    static let markLabelMinWidth: CGFloat = 240

    /// The width the Update mark row needs to keep its tiles beside the label: the row insets, the
    /// narrowest label column, the gap and the tiles, as `SettingsRow` lays them out. It does not
    /// depend on the caption, so choosing a mark never switches the row between beside and under the
    /// label. Below this width a caption that wraps to another line can still move the stacked tiles.
    static var markRowSideBySideWidth: CGFloat {
        SettingsMetrics.rowInset * 2 + markLabelMinWidth + SettingsSpacing.s4 + MenuBarUpdateMarkPicker.width
    }

    /// The update mark tiles, laid out like the Icon style row. The caption follows the choice. The
    /// row's ideal width is fixed, because `ViewThatFits` would otherwise measure the caption on one
    /// line, and a longer caption would move the tiles under the label.
    private var markRow: some View {
        let caption = MenuBarUpdateMark.caption(for: MenuBarUpdateMarkPicker.mark(rawValue: markRawValue))
        let style = MenuBarIconPicker.style(rawValue: styleRawValue)
        return ViewThatFits(in: .horizontal) {
            SettingsRow("Update mark", caption: caption) {
                MenuBarUpdateMarkPicker(selectedRawValue: $markRawValue, style: style)
            }
            .frame(idealWidth: Self.markRowSideBySideWidth)
            VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
                SettingsRow("Update mark", caption: caption) { EmptyView() }
                MenuBarUpdateMarkPicker(selectedRawValue: $markRawValue, style: style)
                    .padding(.horizontal, SettingsMetrics.rowInset)
                    .padding(.bottom, SettingsMetrics.rowVerticalPadding)
            }
        }
    }

    private func configurationBinding(_ keyPath: WritableKeyPath<BetterTileConfiguration, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.configuration[keyPath: keyPath] },
            set: { value in model.updateConfiguration { $0[keyPath: keyPath] = value } }
        )
    }
}

/// The five menu bar icon styles as picture choices, laid out like the App icon row in General.
struct MenuBarIconPicker: View {
    @Binding var selectedRawValue: String

    var body: some View {
        HStack(alignment: .top, spacing: SettingsSpacing.s2) {
            ForEach(MenuBarIconStyle.allCases) { style in
                PictureChoice(style.title, isSelected: selected == style, action: { select(style) }) {
                    Image(nsImage: MenuBarIconImage.image(style: style, updateAvailable: false))
                        .renderingMode(.template)
                        .foregroundStyle(.primary)
                }
                .frame(width: 84)
                .help("Use the \(style.title) icon in the menu bar")
            }
        }
    }

    var selected: MenuBarIconStyle { Self.style(rawValue: selectedRawValue) }

    static func style(rawValue: String) -> MenuBarIconStyle {
        MenuBarIconStyle(rawValue: rawValue) ?? .defaultStyle
    }

    func select(_ style: MenuBarIconStyle) {
        selectedRawValue = style.rawValue
    }
}

/// The four update marks as picture choices. Each tile shows the selected icon style with an update
/// ready, drawn by the same code as the menu bar, with the badge at the same point as on the status
/// button.
struct MenuBarUpdateMarkPicker: View {
    @Binding var selectedRawValue: String
    let style: MenuBarIconStyle

    static let tileWidth: CGFloat = 84

    /// The width of the four tiles and the gaps between them.
    static var width: CGFloat {
        let count = CGFloat(MenuBarUpdateMark.allCases.count)
        return tileWidth * count + SettingsSpacing.s2 * (count - 1)
    }

    var body: some View {
        HStack(alignment: .top, spacing: SettingsSpacing.s2) {
            ForEach(MenuBarUpdateMark.allCases) { mark in
                PictureChoice(mark.title, isSelected: selected == mark, action: { select(mark) }) {
                    MenuBarUpdateMarkTilePicture(style: style, mark: mark)
                }
                .frame(width: Self.tileWidth)
                .help(Self.help(for: mark))
            }
        }
    }

    var selected: MenuBarUpdateMark { Self.mark(rawValue: selectedRawValue) }

    static func mark(rawValue: String) -> MenuBarUpdateMark {
        MenuBarUpdateMark(rawValue: rawValue) ?? .defaultMark
    }

    static func help(for mark: MenuBarUpdateMark) -> String {
        mark == .off ? "Show no update mark on the menu bar icon" : "Use the \(mark.title) update mark in the menu bar"
    }

    func select(_ mark: MenuBarUpdateMark) {
        selectedRawValue = mark.rawValue
    }
}

/// One Update mark tile picture: the template image in the primary colour and the blue badge on top.
private struct MenuBarUpdateMarkTilePicture: View {
    let style: MenuBarIconStyle
    let mark: MenuBarUpdateMark

    var body: some View {
        let image = MenuBarIconImage.image(style: style, mark: mark, updateAvailable: true)
        Image(nsImage: image)
            .renderingMode(.template)
            .foregroundStyle(.primary)
            .overlay(alignment: .topLeading) {
                if let kind = mark.badge {
                    let origin = MenuBarUpdateBadge.origin(kind, in: image)
                    MenuBarUpdateBadge(kind: kind)
                        .offset(x: origin.x, y: origin.y)
                }
            }
    }
}

/// The Repair Layout status item's glyph at its real size, in a small well beside the switch.
private struct RepairIconPreview: View {
    let isOn: Bool

    var body: some View {
        Image(systemName: "arrow.triangle.2.circlepath")
            .font(.system(size: 12, weight: .semibold))
            .opacity(isOn ? 1 : 0.35)
            .foregroundStyle(SettingsColor.text1)
            .frame(width: 32, height: 22)
            .background(SettingsColor.fill, in: .settings(SettingsRadius.thumbnail))
            .overlay(RoundedRectangle.settings(SettingsRadius.thumbnail).strokeBorder(SettingsColor.controlBorder, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

struct MenuActionDrag<Item: Equatable> {
    let source: Item
    let original: [Item]
    var preview: [Item]

    init(source: Item, actions: [Item]) {
        self.source = source
        original = actions
        preview = actions
    }

    mutating func move(to insertion: Int) -> (from: Int, to: Int)? {
        guard let from = preview.firstIndex(of: source),
              let reordered = MenuActionOrder.moving(source, toInsertionIndex: insertion, in: preview),
              let to = reordered.firstIndex(of: source) else { return nil }
        preview = reordered
        return (from, to)
    }

    var committedOrder: [Item]? { preview == original ? nil : preview }
}

/// AppKit owns the full drag session, including cancellation and edge scrolling.
/// Hover ordering stays local; configuration is written only after a valid drop.
struct MenuActionCollection: NSViewRepresentable {
    /// One tile. A new name, shortcut or state draws the tile again.
    struct Tile: Equatable {
        let command: AppCommand
        let title: String
        let shortcut: BetterTileCore.KeyboardShortcut?
        let panes: [NormalizedRect]?
        let isOn: Bool?
    }

    private(set) var tiles: [Tile]
    var actions: [AppCommand] {
        get { tiles.map(\.command) }
        set { tiles = newValue.compactMap { command in tiles.first { $0.command == command } } }
    }
    var commit: ([AppCommand], AppCommand) -> Void

    init(actions: [AppCommand], title: (AppCommand) -> String = \.title,
         shortcut: (AppCommand) -> BetterTileCore.KeyboardShortcut? = { _ in nil },
         panes: (AppCommand) -> [NormalizedRect]? = { _ in nil },
         isOn: (AppCommand) -> Bool? = { _ in nil },
         commit: @escaping ([AppCommand], AppCommand) -> Void) {
        tiles = actions.map { Tile(command: $0, title: title($0), shortcut: shortcut($0), panes: panes($0), isOn: isOn($0)) }
        self.commit = commit
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> ChromelessScrollView {
        let scroll = ChromelessScrollView(frame: .zero)
        let view = MenuReorderCollectionView(frame: NSRect(x: 0, y: 0, width: MenuPanelMetrics.width - MenuPanelMetrics.padding * 2 + MenuPanelMetrics.scrollContentInset * 2, height: 0))
        view.autoresizingMask = [.width]
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: MenuPanelMetrics.tileWidth, height: MenuPanelMetrics.tileHeight)
        layout.minimumInteritemSpacing = MenuPanelMetrics.gap
        layout.minimumLineSpacing = MenuPanelMetrics.gap
        layout.sectionInset = NSEdgeInsets(top: 0, left: MenuPanelMetrics.scrollContentInset,
                                          bottom: 22, right: MenuPanelMetrics.scrollContentInset)
        view.collectionViewLayout = layout
        view.backgroundColors = [.clear]
        view.isSelectable = true
        view.allowsMultipleSelection = false
        view.register(MenuActionCollectionItem.self, forItemWithIdentifier: Coordinator.itemID)
        view.registerForDraggedTypes([Coordinator.dragType])
        view.setDraggingSourceOperationMask(.move, forLocal: true)
        view.setDraggingSourceOperationMask([], forLocal: false)
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.reloadData()
        view.moveSelection = { [weak coordinator = context.coordinator, weak view] offset in
            guard let coordinator, let view,
                  let index = view.selectionIndexPaths.first?.item,
                  coordinator.displayed.indices.contains(index) else { return }
            coordinator.move(coordinator.displayed[index], by: offset, in: view)
        }
        scroll.documentView = view
        // Two fixed-width columns must still fit when a legacy scroller narrows the clip view.
        scroll.clipWidthChanged = { [weak layout] width in
            guard let layout else { return }
            let gutters = MenuPanelMetrics.gutters(clipWidth: width)
            layout.sectionInset.left = gutters.leading
            layout.sectionInset.right = gutters.trailing
            layout.invalidateLayout()
        }
        return scroll
    }

    func updateNSView(_ scroll: ChromelessScrollView, context: Context) {
        guard let view = scroll.documentView as? MenuReorderCollectionView else { return }
        let coordinator = context.coordinator
        let changed = coordinator.parent.tiles != tiles
        coordinator.parent = self
        if changed {
            coordinator.endDrag(in: view)
        }
    }

    static func dismantleNSView(_ scroll: ChromelessScrollView, coordinator: Coordinator) {
        (scroll.documentView as? MenuReorderCollectionView)?.stopDragFrames()
    }

    @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        static let itemID = NSUserInterfaceItemIdentifier("menu-action")
        static let dragType = NSPasteboard.PasteboardType("com.lmckarma.BetterTile.menu-action")
        var parent: MenuActionCollection
        var displayed: [AppCommand]
        var drag: MenuActionDrag<AppCommand>?
        private var reorderAnimationEndsAt: TimeInterval = 0

        init(parent: MenuActionCollection) {
            self.parent = parent
            displayed = parent.actions
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            displayed.count
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: Self.itemID, for: indexPath) as! MenuActionCollectionItem
            let action = displayed[indexPath.item]
            let tile = parent.tiles.first { $0.command == action }
            let label = MenuPanelActionButton(command: action, title: tile?.title, shortcut: tile?.shortcut,
                                              panes: tile?.panes, isOn: tile?.isOn) {}
                .accessibilityHint("Drag to reorder. Option with arrow keys moves the selected action.")
                .accessibilityValue("Position \(indexPath.item + 1) of \(displayed.count)")
                .accessibilityAction(named: "Move Earlier") { [weak self, weak collectionView] in
                    guard let self, let collectionView else { return }
                    self.move(action, by: -1, in: collectionView)
                }
                .accessibilityAction(named: "Move Later") { [weak self, weak collectionView] in
                    guard let self, let collectionView else { return }
                    self.move(action, by: 1, in: collectionView)
                }
            item.host.rootView = AnyView(label)
            item.isDraggingPlaceholder = drag?.source == action
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
            guard displayed.indices.contains(indexPath.item) else { return nil }
            let writer = NSPasteboardItem()
            writer.setString(displayed[indexPath.item].id, forType: Self.dragType)
            return writer
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
            guard let index = indexPaths.first?.item else { return }
            beginDrag(at: index, in: collectionView)
            (collectionView as? MenuReorderCollectionView)?.startDragFrames(session: session)
        }

        func beginDrag(at index: Int, in collectionView: NSCollectionView) {
            guard displayed.indices.contains(index) else { return }
            let source = displayed[index]
            drag = MenuActionDrag(source: source, actions: parent.actions)
            reorderAnimationEndsAt = 0
            // Let AppKit capture the lifted tile before leaving an empty slot.
            DispatchQueue.main.async { [weak self, weak collectionView] in
                guard let self, let collectionView, self.drag?.source == source,
                      let index = self.displayed.firstIndex(of: source) else { return }
                (collectionView.item(at: IndexPath(item: index, section: 0)) as? MenuActionCollectionItem)?.isDraggingPlaceholder = true
            }
        }

        func collectionView(_ collectionView: NSCollectionView, validateDrop info: any NSDraggingInfo,
                            proposedIndexPath proposed: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                            dropOperation operation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
            guard (info.draggingSource as? NSCollectionView) === collectionView, drag != nil else { return [] }
            previewDrop(at: collectionView.convert(info.draggingLocation, from: nil), in: collectionView)
            // Our preview already occupies the destination. Suppress AppKit's
            // separate insertion gap, which otherwise shifts the hover target.
            operation.pointee = .on
            if let source = drag?.source, let index = displayed.firstIndex(of: source) {
                proposed.pointee = NSIndexPath(forItem: index, inSection: 0)
            }
            return .move
        }

        func previewDrop(at point: NSPoint, in collectionView: NSCollectionView,
                         time: TimeInterval = CACurrentMediaTime(), finishing: Bool = false) {
            guard finishing || time >= reorderAnimationEndsAt else { return }
            guard var drag, let sourceIndex = displayed.firstIndex(of: drag.source) else { return }
            let target = displayed.indices.compactMap { index -> (Int, CGFloat)? in
                guard let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return nil }
                let dx = point.x - frame.midX
                let dy = point.y - frame.midY
                return (index, dx * dx + dy * dy)
            }.min { $0.1 < $1.1 }?.0
            guard let target else { return }
            let insertion = target > sourceIndex ? target + 1 : target
            if let movement = drag.move(to: insertion) {
                self.drag = drag
                displayed = drag.preview
                let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.16
                reorderAnimationEndsAt = time + duration
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = duration
                    collectionView.animator().moveItem(at: IndexPath(item: movement.from, section: 0), to: IndexPath(item: movement.to, section: 0))
                }
            }
        }

        func collectionView(_ collectionView: NSCollectionView, acceptDrop info: any NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
            guard (info.draggingSource as? NSCollectionView) === collectionView, drag != nil else { return false }
            previewDrop(at: collectionView.convert(info.draggingLocation, from: nil), in: collectionView, finishing: true)
            guard let drag else { return false }
            (collectionView as? MenuReorderCollectionView)?.stopDragFrames()
            self.drag = nil
            if let order = drag.committedOrder {
                parent.actions = order
                parent.commit(order, drag.source)
            }
            return true
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation: NSDragOperation) {
            endDrag(in: collectionView)
        }

        func endDrag(in collectionView: NSCollectionView) {
            (collectionView as? MenuReorderCollectionView)?.stopDragFrames()
            reorderAnimationEndsAt = 0
            let selected = drag?.source ?? collectionView.selectionIndexPaths.first.flatMap {
                displayed.indices.contains($0.item) ? displayed[$0.item] : nil
            }
            drag = nil
            displayed = parent.actions
            for case let item as MenuActionCollectionItem in collectionView.visibleItems() {
                item.isDraggingPlaceholder = false
            }
            collectionView.reloadData()
            if let selected, let index = displayed.firstIndex(of: selected) {
                collectionView.selectionIndexPaths = [IndexPath(item: index, section: 0)]
            }
        }

        func move(_ action: AppCommand, by offset: Int, in view: NSCollectionView) {
            guard drag == nil, let order = MenuActionOrder.moving(action, by: offset, in: parent.actions),
                  let index = order.firstIndex(of: action) else { return }
            displayed = order
            parent.actions = order
            parent.commit(order, action)
            view.reloadData()
            view.selectionIndexPaths = [IndexPath(item: index, section: 0)]
            view.window?.makeFirstResponder(view)
            // Resolve pending collection layout before asking AppKit to reveal it.
            if let frame = view.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame {
                view.scrollToVisible(frame)
            }
        }
    }
}

private final class MenuDragLabelHost: NSHostingView<AnyView> {
    // The collection view, not the decorative SwiftUI Button, owns pointer input.
    override func hitTest(_ point: NSPoint) -> NSView? {
        isHidden || !frame.contains(point) ? nil : self
    }
    override func mouseDown(with event: NSEvent) { nextResponder?.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { nextResponder?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { nextResponder?.mouseUp(with: event) }
}

private final class MenuActionCollectionItem: NSCollectionViewItem {
    let host = MenuDragLabelHost(rootView: AnyView(EmptyView()))

    override func loadView() { view = host }

    var isDraggingPlaceholder = false {
        didSet { view.alphaValue = isDraggingPlaceholder ? 0 : 1 }
    }

    override func apply(_ layoutAttributes: NSCollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        view.alphaValue = isDraggingPlaceholder ? 0 : 1
    }

    override var isSelected: Bool {
        didSet {
            view.wantsLayer = true
            view.layer?.cornerRadius = SettingsRadius.inner
            view.layer?.cornerCurve = .continuous
            view.layer?.borderColor = NSColor.controlAccentColor.cgColor
            view.layer?.borderWidth = isSelected ? 2 : 0
        }
    }
}

final class MenuReorderCollectionView: NSCollectionView {
    var lastDragScrollTime: TimeInterval?
    private(set) var dragDisplayLink: CADisplayLink?
    private var dragWindowPoint: NSPoint?
    private weak var dragSession: NSDraggingSession?

    override func wantsPeriodicDraggingUpdates() -> Bool { true }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateDragFrames(sender)
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateDragFrames(sender)
        return super.draggingUpdated(sender)
    }

    private func updateDragFrames(_ sender: any NSDraggingInfo) {
        guard (sender.draggingSource as? NSCollectionView) === self,
              (delegate as? MenuActionCollection.Coordinator)?.drag != nil else { return }
        dragWindowPoint = sender.draggingLocation
        startDragFrames()
    }

    func startDragFrames(session: NSDraggingSession) {
        dragSession = session
        startDragFrames()
    }

    private func startDragFrames() {
        guard dragDisplayLink == nil else { return }
        let link = (window?.contentView ?? self).displayLink(target: self, selector: #selector(drawDragFrame(_:)))
        dragDisplayLink = link
        link.add(to: .main, forMode: .common)
        link.add(to: .main, forMode: .eventTracking)
    }

    @objc private func drawDragFrame(_ link: CADisplayLink) {
        advanceDragFrame(time: link.timestamp)
    }

    func advanceDragFrame(time: TimeInterval) {
        // The source session keeps reporting the cursor after it leaves the
        // destination, including above or below the Settings window.
        let point = dragSession.flatMap { session in
            window?.convertPoint(fromScreen: session.draggingLocation)
        } ?? dragWindowPoint
        guard let point else { return }
        scrollDuringDrag(at: point, time: time)
        let local = convert(point, from: nil)
        if visibleRect.contains(local) {
            (delegate as? MenuActionCollection.Coordinator)?.previewDrop(at: local, in: self, time: time)
        }
    }

    func stopDragFrames() {
        dragDisplayLink?.invalidate()
        dragDisplayLink = nil
        dragWindowPoint = nil
        dragSession = nil
        lastDragScrollTime = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopDragFrames() }
        super.viewWillMove(toWindow: newWindow)
    }

    func scrollDuringDrag(at windowPoint: NSPoint, time: TimeInterval) {
        let point = convert(windowPoint, from: nil)
        let elapsed = min(0.1, max(0, time - (lastDragScrollTime ?? time)))
        var container = enclosingScrollView
        var edge: CGFloat = 0
        while let scroll = container {
            let clip = scroll.contentView
            let visible = convert(clip.visibleRect, from: clip)
            let band = min(32, visible.height / 3)
            // Each viewport owns its full width. Its vertical trigger extends
            // beyond the frame, with speed capped even far outside the window.
            if band > 0, point.x >= visible.minX, point.x <= visible.maxX {
                if point.y < visible.minY + band {
                    edge = -min(1, (visible.minY + band - point.y) / band)
                } else if point.y > visible.maxY - band {
                    edge = min(1, (point.y - visible.maxY + band) / band)
                }
            }
            if edge != 0 {
                let direction: CGFloat = scroll.documentView?.isFlipped == true ? 1 : -1
                let next = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: edge * 480 * elapsed * direction))
                if next.origin != clip.bounds.origin {
                    clip.scroll(to: next.origin)
                    scroll.reflectScrolledClipView(clip)
                    break
                }
            }
            // At the list's limit, let the Settings page reveal more content.
            container = scroll.enclosingScrollView
        }
        lastDragScrollTime = edge == 0 ? nil : time
    }

    var moveSelection: ((Int) -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option), let delta = [123: -1, 124: 1, 125: 2, 126: -2][Int(event.keyCode)] {
            moveSelection?(delta)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// The soft shadow under the menu replica. Over translucent glass it follows the drawn content. With Reduce
/// Transparency on, the replica's backing is opaque, so the shadow comes from one opaque shape behind it
/// instead of from every native control inside the replica.
private struct MenuReplicaShadow<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    // One view tree for both settings, so turning Reduce Transparency on or off keeps the replica's controls.
    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .shadow(color: SettingsColor.floatingShadow, radius: 4, y: 2)
                    .opacity(reduceTransparency ? 1 : 0)
            }
            .shadow(color: reduceTransparency ? .clear : SettingsColor.floatingShadow, radius: 4, y: 2)
    }
}
