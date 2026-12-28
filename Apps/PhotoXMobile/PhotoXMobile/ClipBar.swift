import SwiftUI

/// A clip's controls, as in Photos: play, the progress bar and sound in one
/// glass capsule over the filmstrip. The time shows above it while scrubbing
/// or paused, with a frame back and forward when paused; it lies over the
/// video, so nothing moves.
struct ClipBar: View {
    var player: ClipPlayer
    var toggleSound: () -> Void

    static let height: CGFloat = 48
    static let maxWidth: CGFloat = 560

    var body: some View {
        HStack(spacing: 4) {
            button(player.isPlaying ? "Pause" : "Play", player.isPlaying ? "pause.fill" : "play.fill", id: "viewer.play") { player.toggle() }
            Slider(value: Binding(get: { player.position }, set: { player.seek(to: $0) }), in: 0 ... max(player.duration, 0.01)) {
                Text("Position")
            } onEditingChanged: { editing in
                if editing { player.beginScrub() } else { player.endScrub() }
            }
            .sliderThumbVisibility(.hidden)
            .tint(.white)
            .accessibilityValue("\(ClipText.clock(player.position)) of \(ClipText.length(player.duration))")
            .accessibilityIdentifier("viewer.scrubber")
            button(player.isMuted ? "Turn sound on" : "Turn sound off", player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                   id: "viewer.sound", action: toggleSound)
        }
        .padding(.horizontal, 4)
        .frame(height: Self.height)
        .frame(maxWidth: Self.maxWidth)
        .glassEffect(.regular, in: .capsule)
        .overlay(alignment: .top) { time.alignmentGuide(.top) { $0[.bottom] + 8 } }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("viewer.clipBar")
    }

    @ViewBuilder private var time: some View {
        if player.isScrubbing || !player.isPlaying {
            HStack(spacing: 8) {
                if !player.isScrubbing { button("Previous frame", "backward.frame.fill", id: "viewer.frameBack") { player.step(-1) }.glassEffect(.regular, in: .circle) }
                Text("\(Self.exact(player.position)) / \(ClipText.length(player.duration))")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .glassEffect()
                    .fixedSize()
                    .accessibilityIdentifier("viewer.time")
                if !player.isScrubbing { button("Next frame", "forward.frame.fill", id: "viewer.frameForward") { player.step(1) }.glassEffect(.regular, in: .circle) }
            }
        }
    }

    private func button(_ title: String, _ symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .font(.body)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .accessibilityIdentifier(id)
    }

    /// `0:24.31`.
    static func exact(_ seconds: Double) -> String {
        let hundredths = Int((max(0, min(seconds.isFinite ? seconds : 0, 1e9)) * 100).rounded(.down))
        let s = hundredths / 100
        let tail = String(format: "%02d.%02d", s % 60, hundredths % 100)
        return s >= 3600 ? String(format: "%d:%02d:", s / 3600, s / 60 % 60) + tail : "\(s / 60):" + tail
    }
}
