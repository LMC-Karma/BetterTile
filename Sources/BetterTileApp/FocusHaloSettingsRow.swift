import BetterTileCore
import SwiftUI

/// The Focus halo row in Window Layout, next to Window feedback.
struct FocusHaloRow: View {
    @Binding var selection: FocusHaloMode

    static let title = "Focus halo"
    static let caption = "Briefly highlight the focused window. Dragging a window shows no halo."

    var body: some View {
        SettingsRow(
            Self.title,
            caption: Self.caption,
            controlAlignment: .top
        ) {
            Picker(Self.title, selection: $selection) {
                ForEach(FocusHaloMode.allCases, id: \.self) { value in
                    Text(value.title).tag(value)
                }
            }
            .settingsSegmented()
        }
    }
}
