// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing

struct AppCommandTests {
    static let samples = AppCommand.catalog + [
        .mode(.linked), .savedLayout(file: "A:B.json"), .desktop(3),
        .workspace(UUID(uuidString: "3B0E5B6A-6E3C-4C61-9C0B-2F9C0C2B7A11")!), .unknown("future.command:7"),
    ]

    @Test func everyCommandKeepsItsIdentityWhenSaved() throws {
        #expect(Set(Self.samples.map(\.id)).count == Self.samples.count)
        let data = try JSONEncoder().encode(Self.samples)
        #expect(try JSONDecoder().decode([AppCommand].self, from: data) == Self.samples)
        #expect(try JSONDecoder().decode([String].self, from: data) == Self.samples.map(\.id))
    }

    /// These strings are in users' files. A failure here means that a saved
    /// command would become unknown.
    @Test func shippedIdentifiersDoNotChange() {
        #expect(AppCommand.window(.leftHalf).id == "window.leftHalf")
        #expect(AppCommand.mode(.tabbed).id == "mode.tabbed-v1")
        #expect(AppCommand.preset(.focus).id == "tabbed.focus")
        #expect(AppCommand.savedLayout(file: "x.json").id == "savedLayout.apply:x.json")
        #expect(AppCommand.desktop(2).id == "desktop.number:2")
        #expect(AppCommand.Switch.allCases.map { AppCommand.toggle($0).id } == [
            "switch.dragSnapping", "switch.linkedResize", "switch.windowPreviews", "switch.halo", "switch.border",
            "switch.dimming", "switch.glide", "switch.desktopBar", "switch.desktopBarFold",
        ])
        #expect(AppCommand.Action.allCases.map(\.rawValue) == [
            "layout.repair", "layout.choose", "savedLayout.undo", "savedLayout.stopFollowing", "savedLayout.save",
            "savedLayout.menu", "desktop.menu", "desktop.next", "desktop.previous", "desktop.add", "desktop.name",
            "setup.save", "setup.restore", "switcher.open", "wheel.nextPreset", "settings.open",
        ])
    }

    @Test(arguments: ["", "desktop.number:0", "desktop.number:-1", "desktop.number:+2", "desktop.number:02", "desktop.number:x",
                      "savedLayout.apply:", "workspace.open:nope", "window.fly"])
    func aBrokenOrNewerIdentifierIsKeptAndRunsNowhere(_ id: String) {
        let command = AppCommand(id: id)
        #expect(command == .unknown(id) && command.id == id)
        #expect(command.surfaces.isEmpty)
        for surface in AppCommandSurface.allCases { #expect(command.exclusion(on: surface) == "Not available in this version.") }
    }

}
