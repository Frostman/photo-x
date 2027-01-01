import SwiftUI

/// The grid's "…": Settings and Zen (only the photos, without their scores).
/// In the accent colour while Zen is on, so it says why the scores are gone.
struct GridMoreButton: View {
    @Environment(WindowModel.self) private var model
    /// An item in the iPhone Duo's column (the system draws it; a filled
    /// icon says Zen is on).
    var inColumn = false
    var openSettings: () -> Void

    var body: some View {
        let zen = model.zen
        Menu {
            Button("Settings", systemImage: "gearshape", action: openSettings)
                .accessibilityIdentifier("grid.settings")
            Toggle("Zen", systemImage: "eye", isOn: Binding(get: { zen }, set: { _ in
                withAnimation(.easeInOut(duration: 0.2)) { model.toggleZen() }
            }))
            .disabled(!model.canToggleZen)
            .accessibilityIdentifier("grid.zen")
        } label: {
            if inColumn {
                Label("Options", systemImage: zen ? "ellipsis.circle.fill" : "ellipsis")
            } else {
                Label("Options", systemImage: "ellipsis").labelStyle(.iconButton)
            }
        }
        .menuStyle(.button)
        .modifier(GlassUnlessInColumn(inColumn: inColumn))
        .tint(zen ? .accentColor : nil)
        .foregroundStyle(zen ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .accessibilityValue(zen ? "Zen on" : "")
        .accessibilityIdentifier("grid.more")
    }
}

extension View {
    /// Not seen, tapped or read while `hidden`, but its room is kept, so
    /// nothing around it moves.
    func hiddenInPlace(_ hidden: Bool) -> some View {
        opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
    }
}
