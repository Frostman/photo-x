import SwiftUI

/// Left thumb: drag up for 1–5 stars, down to the bottom slot to clear,
/// then let go. A tap without a drag does nothing, so brushing the control
/// can't rate a photo. A readout beside the track shows the stars while dragging.
struct RatingSlider: View {
    let current: Int
    /// Height of one of the six slots; the viewer fits it to the space it has.
    var slot: CGFloat = 40
    let onCommit: (Int) -> Void

    @State private var dragValue: Int?
    @State private var moved = false

    private static let values = [5, 4, 3, 2, 1, 0]   // top to bottom
    /// Below this, a touch counts as a tap and is ignored.
    private static let minDrag: CGFloat = 10

    var body: some View {
        let shown = dragValue ?? current
        VStack(spacing: 0) {
            ForEach(Self.values, id: \.self) { v in
                ZStack {
                    if v == shown {
                        Circle().fill(.white).frame(width: min(34, slot - 4), height: min(34, slot - 4))
                    }
                    Text(v == 0 ? "⊘" : "\(v)")
                        .font(.callout.bold().monospacedDigit())
                        .foregroundStyle(v == shown ? .black : (v != 0 && v <= shown ? .yellow : .white.opacity(0.8)))
                }
                .frame(width: 48, height: slot)
            }
        }
        .background(.black.opacity(0.45), in: .capsule)
        .contentShape(.capsule)
        .overlay(alignment: .topLeading) {
            if let dragValue {
                Text(dragValue == 0 ? "clear" : DemoCulling.stars(dragValue))
                    .font(.title3)
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.black.opacity(0.7), in: .capsule)
                    .fixedSize()
                    .offset(x: 58, y: CGFloat(Self.values.firstIndex(of: dragValue) ?? 0) * slot + slot / 2 - 18)
                    .allowsHitTesting(false)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { g in
                    if !moved, hypot(g.translation.width, g.translation.height) >= Self.minDrag { moved = true }
                    guard moved else { return }
                    let i = min(max(Int(g.location.y / slot), 0), Self.values.count - 1)
                    dragValue = Self.values[i]
                }
                .onEnded { _ in
                    if moved, let v = dragValue { onCommit(v) }
                    dragValue = nil
                    moved = false
                }
        )
        .accessibilityElement()
        .accessibilityIdentifier("viewer.rating")
        .accessibilityLabel("Rating")
        .accessibilityValue(current == 0 ? "none" : "\(current) stars")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onCommit(min(current + 1, 5))
            case .decrement: onCommit(max(current - 1, 0))
            @unknown default: break
            }
        }
    }
}

/// Right thumb: ✓ keep above, ✕ reject below. Keep is lit when the photo
/// has stars, reject when it's rejected.
struct KeepRejectButtons: View {
    /// -1 rejected, 0 none, 1–5 stars.
    let rating: Int
    var spacing: CGFloat = 56
    let onKeep: () -> Void
    let onReject: () -> Void

    var body: some View {
        VStack(spacing: spacing) {
            button("checkmark", on: rating > 0, tint: .green, label: "Keep", id: "viewer.keep", action: onKeep)
            button("xmark", on: rating < 0, tint: .red, label: "Reject", id: "viewer.reject", action: onReject)
        }
    }

    private func button(_ symbol: String, on: Bool, tint: Color, label: String, id: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2.bold())
                .foregroundStyle(on ? .white : tint)
                .frame(width: 56, height: 56)
                .background(on ? tint : .black.opacity(0.45), in: .circle)
        }
        .accessibilityIdentifier(id)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The choice just made, centred over the photo for a moment.
struct CullFlash: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.largeTitle.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(.black.opacity(0.65), in: .capsule)
            .allowsHitTesting(false)
            .accessibilityIdentifier("viewer.cullFlash")
    }
}
