import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// Hosts the Saved Layouts page on its own (no Settings shell) at a fixed width. With `BT_SNAPSHOT_DIR` set,
/// each case also writes a PNG there. Without it, the cases only check that the page renders.
@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor struct SavedLayoutPageSnapshotTests {

    enum Scene: String, CaseIterable, CustomTestStringConvertible {
        case populated, emptySelected = "empty-selected", tabbed, manual, firstUse = "first-use", long, many, applying, failed, done, already
        case editor, editorTabbed = "editor-tabbed", editorManual = "editor-manual"
        var testDescription: String { rawValue }
        /// The scenes that open the layout editor in place of the selected layout.
        var edits: Bool { [.editor, .editorTabbed, .editorManual].contains(self) }
    }

    private static func app(_ id: String, _ name: String, _ path: String) -> ApplicationChoice {
        ApplicationChoice(bundleIdentifier: id, name: name, url: URL(filePath: path))
    }
    static let installed = [
        app("com.apple.Safari", "Safari", "/Applications/Safari.app"),
        app("com.apple.dt.Xcode", "Xcode", "/Applications/Xcode.app"),
        app("com.apple.Notes", "Notes", "/System/Applications/Notes.app"),
        app("com.apple.mail", "Mail", "/System/Applications/Mail.app"),
        app("com.apple.Terminal", "Terminal", "/System/Applications/Utilities/Terminal.app"),
        app("com.apple.calculator", "Calculator", "/System/Applications/Calculator.app"),
        app("com.apple.iCal", "Calendar", "/System/Applications/Calendar.app"),
        app("com.apple.TextEdit", "TextEdit", "/System/Applications/TextEdit.app"),
    ]

    private func editor(_ scene: Scene, directory: URL) throws -> SavedLayoutEditor {
        let editor = SavedLayoutEditor(files: .init(directory: directory))
        guard scene != .firstUse else { return editor }
        editor.newLayout()
        #expect(editor.edit { document in
            document = SavedLayoutDocument(name: "Work focus", mode: .bento,
                layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("browser"),
                    .split(axis: .horizontal, ratios: [0.5, 0.5], children: [.slot("editor"), .empty])]),
                slots: [.init(id: "browser", bundleID: "com.apple.Safari"), .init(id: "editor", bundleID: "com.apple.dt.Xcode")],
                paneGap: 6)
        })
        #expect(editor.save(as: "Work focus"))
        editor.select(path: [1, 0])
        switch scene {
        case .emptySelected: editor.select(path: [1, 1])
        case .tabbed, .editorTabbed:
            editor.setMode(.tabbed)
            let document = try #require(editor.document)
            let pane = try #require(SavedLayoutCanvasGeometry.panes(document).first)
            editor.assign(bundleID: "com.apple.Notes", pane: pane)
            editor.selectedPane = pane.id
        case .manual, .editorManual:
            editor.setMode(.manual)
            editor.selectedRectangle = "editor"
        case .many:
            for index in 1...24 { #expect(editor.save(as: "Workspace \(index)")) }
        case .long:
            #expect(editor.edit { $0.name = "Research, writing, and review for the autumn product launch across the team" })
        default: break
        }
        return editor
    }

    struct Variant: CustomTestStringConvertible {
        var dark: Bool, width: Double
        var testDescription: String { "\(dark ? "dark" : "light") \(Int(width))" }
    }
    nonisolated static let variants: [Variant] = ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"] == nil
        ? [Variant(dark: false, width: 760)]
        : [false, true].flatMap { dark in [640.0, 980, 1280].map { Variant(dark: dark, width: $0) } }

}
