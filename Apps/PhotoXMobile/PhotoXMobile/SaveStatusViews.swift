import SwiftUI

/// One save state's glyph (SS1–SS3), the same wherever it shows: the
/// viewer, the grid, the banners and the list of unsaved scores.
struct SaveGlyph: View {
    var state: SaveState

    var body: some View {
        Image(systemName: Self.symbol(state))
            .foregroundStyle(Self.tint(state))
            .accessibilityLabel(Self.words(state))
    }

    static func symbol(_ state: SaveState) -> String {
        switch state {
        case .saved: "checkmark.circle"
        case .saving: "arrow.triangle.2.circlepath"
        case .waiting: "hourglass"
        case .needsYou: "exclamationmark.triangle.fill"
        }
    }

    /// Amber only where PhotoX tries again by itself; red where only the
    /// user can settle it.
    static func tint(_ state: SaveState) -> Color {
        switch state {
        case .saved, .saving: .secondary
        case .waiting: .orange
        case .needsYou: .red
        }
    }

    static func words(_ state: SaveState) -> String {
        switch state {
        case .saved: "All saved"
        case .saving: "Saving"
        case .waiting: "Waiting to save"
        case .needsYou: "Not saved"
        }
    }
}
