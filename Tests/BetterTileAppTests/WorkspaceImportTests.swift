// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication)
struct WorkspaceImportTests {
    private let example = """
    {
      "version": 1,
      "layouts": {
        "Columns": {"columns":["com.apple.Notes", "com.apple.Safari"], "widths":[65,35], "follow":true},
        "References": {"tabs":["com.apple.Preview", "com.apple.Safari"]}
      },
      "desktops": {
        "Research": {"defaultLayout":"Columns", "prepareAtLogin":true},
        "Editing": {"defaultLayout":"Columns"}
      }
    }
    """

    @Test func readableReminderNamePreservesOlderFilesAndRejectsConflictingKeys() throws {
        let new = example.replacingOccurrences(of: "prepareAtLogin", with: "remindAtSignIn")
        let oldSetup = try WorkspaceSetup(data: Data(example.utf8))
        let setup = try WorkspaceSetup(data: Data(new.utf8))
        #expect(oldSetup.desktops.map(\.remindAtSignIn) == setup.desktops.map(\.remindAtSignIn))
        #expect(setup.desktops.last?.remindAtSignIn == true)
        let both = new.replacingOccurrences(of: "\"remindAtSignIn\":true",
                                            with: "\"prepareAtLogin\":false,\"remindAtSignIn\":true")
        #expect(throws: (any Error).self) { try WorkspaceSetup(data: Data(both.utf8)) }
    }

    @Test func previewIsReadOnlyAndImportSharesOneLayoutWithoutOpeningAnything() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model)
        let setup = try WorkspaceSetup(data: Data(example.utf8))
        #expect(try f.files.entries().count == 1)
        #expect(setup.layouts.map(\.mode) == [.bento, .tabbed])
        #expect(setup.layouts.first?.keepForNewWindows == true)
        try runtime.importSetup(setup)
        #expect(try f.files.entries().count == 3)
        let entries = runtime.bindings.catalog.entries
        #expect(entries.count == 2)
        let file = try #require(entries.first?.defaultLayoutFile)
        #expect(entries.last?.defaultLayoutFile == file)
        #expect(entries.last?.remindAtSignIn == true)
        #expect(entries.allSatisfy { runtime.bindings.desktop(for: $0.id) == nil })
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.system.applicationActivations.isEmpty)
        #expect(throws: (any Error).self) { try runtime.importSetup(setup) }
        #expect(try f.files.entries().count == 3)
    }

    @Test func externalStoreChangeRollsBackOnlyNewFiles() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let url = f.root.appendingPathComponent("Workspaces.json")
        let runtime = WorkspaceRuntime(model: f.model, defaults: MemoryDefaults(), store: WorkspaceStore(url: url))
        #expect(runtime.setPersistence(true))
        let changed = Data("external edit".utf8)
        try changed.write(to: url)
        let setup = try WorkspaceSetup(data: Data(example.utf8))
        #expect(throws: (any Error).self) { try runtime.importSetup(setup) }
        #expect(try f.files.entries() == [f.url])
        #expect(runtime.bindings.catalog.entries.isEmpty)
        #expect(try Data(contentsOf: url) == changed)
    }

    @Test func invalidSetupsCannotBecomeActionsOrUnresolvedReferences() {
        for (old, new) in [("65,35", "99,5"), ("65,35", "-1,101"), ("com.apple.Notes", "/tmp/app"),
                           ("prepareAtLogin", "command"), ("follow", "run"), ("defaultLayout", "shell"),
                           ("65,35", "9223372036854775807,1"), ("Columns\"", "not a layout\""),
                           ("com.apple.Notes", "notes"), ("true", "null")] {
            let value = example.replacingOccurrences(of: old, with: new, options: [.anchored],
                range: example.range(of: old))
            #expect(throws: (any Error).self) { try WorkspaceSetup(data: Data(value.utf8)) }
        }
    }
}
