import Foundation

/// Chooses which windows a Save Current Layout capture includes. Pure policy.
/// The caller supplies only eligible windows of one display's current desktop.
public enum SavedLayoutCaptureSelection {
    /// Adaptive and Tabbed: windows in the pane tree or in a Tabbed pane. They cannot be left out,
    /// because the tree is the layout. Manual has no members.
    public static func members(of session: SavedLayoutSession) -> Set<WindowID> {
        switch session {
        case .manual: []
        case let .bento(state): Set(state.root?.windowIDs ?? [])
        case let .tabbed(state): state.windowIDs
        }
    }

    /// Manual: every eligible window. Adaptive and Tabbed: the members. Deliberate floats and other
    /// windows start unchecked, and the user can include them as floats.
    public static func defaultChecked(session: SavedLayoutSession, windows: [SavedLayoutEligibleWindow]) -> Set<WindowID> {
        if case .manual = session { return Set(windows.map(\.id)) }
        return members(of: session).intersection(windows.map(\.id))
    }

    /// Builds the capture input for the checked windows. Members stay in. Checked non-members become
    /// deliberate floats. Frames are clipped to the work area; a window fully outside it is an error.
    public static func input(session: SavedLayoutSession, windows: [SavedLayoutEligibleWindow],
                             checked: Set<WindowID>, workArea: BTRect) throws -> SavedLayoutCaptureInput {
        // A member with no known app (no bundle ID, or not eligible) cannot be saved. Leave it out.
        let session = session.keeping(Set(windows.map(\.id)))
        let members = Self.members(of: session)
        let included = windows.filter { checked.contains($0.id) || members.contains($0.id) }
        var frames: [WindowID: BTRect] = [:]
        for window in included {
            guard window.frame.intersection(workArea) != nil else {
                throw savedLayoutError("$.frames", "A window is outside this display. Move it back, then save again.")
            }
            // A window over an edge comes inside with its size. The format has no place outside the display.
            var inside = window.frame
            inside.size.width = min(inside.size.width, workArea.size.width)
            inside.size.height = min(inside.size.height, workArea.size.height)
            inside.origin.x = max(workArea.minX, min(inside.minX, workArea.maxX - inside.size.width))
            inside.origin.y = max(workArea.minY, min(inside.minY, workArea.maxY - inside.size.height))
            frames[window.id] = inside
        }
        let floats: Set<WindowID>
        let target: SavedLayoutSession
        switch session {
        case .manual:
            floats = []; target = session
        case var .bento(state):
            floats = Set(included.map(\.id)).subtracting(members)
            state.floatingWindowIDs.formUnion(floats)
            target = .bento(state)
        case var .tabbed(state):
            floats = Set(included.map(\.id)).subtracting(members)
            var layout = state.layout
            layout.floatingWindowIDs.formUnion(floats)
            state.synchronize(with: layout)
            target = .tabbed(state)
        }
        return SavedLayoutCaptureInput(session: target, bundleIDs: Dictionary(uniqueKeysWithValues: included.map { ($0.id, $0.bundleID) }),
            frames: frames, workArea: workArea, deliberateFloatingWindowIDs: floats)
    }

    public static func capture(name: String, session: SavedLayoutSession, windows: [SavedLayoutEligibleWindow],
                               checked: Set<WindowID>, workArea: BTRect) throws -> SavedLayoutDocument {
        try captureWithWindows(name: name, session: session, windows: windows, checked: checked, workArea: workArea).document
    }

    /// The document, and the open window of each slot. Only the document may leave the process.
    public static func captureWithWindows(name: String, session: SavedLayoutSession, windows: [SavedLayoutEligibleWindow],
                                          checked: Set<WindowID>, workArea: BTRect) throws
        -> (document: SavedLayoutDocument, windows: [String: WindowID]) {
        let result = try SavedLayoutCapture.captureWithIdentities(name: name, input: input(session: session, windows: windows,
                                                                                           checked: checked, workArea: workArea))
        return (result.document, Dictionary(uniqueKeysWithValues: result.slots.map { ($0.value, $0.key) }))
    }
}
