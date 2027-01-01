import SwiftUI

/// The grid's and viewer's Zen button (an eye): only the photos, without
/// their scores and with nothing to rate them by. Lit while Zen is on.
struct ZenButton: View {
    @Environment(WindowModel.self) private var model
    /// An item in the iPhone Duo's column (the system draws it; a filled
    /// eye says Zen is on).
    var inColumn = false

    var body: some View {
        let on = model.zen
        // Nothing is anchored on this button, so swapping styles is safe.
        Group {
            if inColumn {
                Button("Zen", systemImage: on ? "eye.fill" : "eye", action: toggle)
                    .tint(on ? .accentColor : nil)
            } else if on {
                button.buttonStyle(.glassProminent)
            } else {
                button.buttonStyle(.glass)
            }
        }
        .disabled(!model.canToggleZen)
        .accessibilityIdentifier("zen.button")
        .accessibilityValue(on ? "on" : "off")
    }

    private var button: some View {
        Button("Zen", systemImage: "eye", action: toggle).labelStyle(.iconButton)
    }

    private func toggle() {
        withAnimation(.easeInOut(duration: 0.2)) { model.toggleZen() }
    }
}

extension View {
    /// Not seen, tapped or read while `hidden`, but its room is kept, so
    /// nothing around it moves.
    func hiddenInPlace(_ hidden: Bool) -> some View {
        opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
    }
}
