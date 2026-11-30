import SwiftUI

/// Full-screen viewer for M2. Swipe for next/previous, pinch to zoom,
/// double-tap for fit ↔ 100 %, HIF/JPG | RAW switch. On an iPad keyboard:
/// ← / → and X, like the Mac.
struct ViewerView: View {
    let session: ViewerSession
    /// True after Done while everything stops and the drive is released.
    let closing: Bool
    let onDone: () -> Void
    @State private var showingTests = false

    var body: some View {
        ZStack {
            CanvasRepresentable(session: session)
                .ignoresSafeArea()

            VStack(spacing: 8) {
                HStack {
                    Button("Done", action: onDone)
                        .buttonStyle(.borderedProminent)
                        .disabled(closing)
                        .accessibilityIdentifier("viewer.done")
                    Spacer()
                    if session.loading { ProgressView().tint(.white) }
                    Text(session.counter)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.white)
                        .accessibilityIdentifier("viewer.counter")
                    Text(session.displayedVariant.displayName)
                        .font(.caption.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.2), in: .capsule)
                        .foregroundStyle(.white)
                        .accessibilityIdentifier("viewer.shownVariant")
                }
                Spacer()
                if let text = closing ? "Stopping… releasing the drive. Don't unplug yet." : (session.testRunning ?? session.message) {
                    Text(text)
                        .font(.footnote)
                        .padding(8)
                        .background(.black.opacity(0.6), in: .rect(cornerRadius: 8))
                        .foregroundStyle(.white)
                        .accessibilityIdentifier("viewer.message")
                }
                HStack(spacing: 12) {
                    Picker("Variant", selection: Binding(get: { session.requestedVariant },
                                                         set: { session.setVariant($0) })) {
                        Text(ImageVariant.preview.displayName).tag(ImageVariant.preview)
                        Text(ImageVariant.raw.displayName).tag(ImageVariant.raw)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                    .disabled(!session.hasRaw || session.testRunning != nil)
                    .accessibilityIdentifier("viewer.variant")

                    Toggle("Auto RAW", isOn: Binding(get: { session.autoSwapToRAW },
                                                              set: { session.autoSwapToRAW = $0 }))
                        .toggleStyle(.button)
                        .accessibilityIdentifier("viewer.autoSwap")

                    // A plain dialog, not a Menu: the menu with a picker in it
                    // became keyboard-searchable and raised the on-screen keyboard.
                    Button("Tests") { showingTests = true }
                        .disabled(session.testRunning != nil)
                        .accessibilityIdentifier("viewer.tests")
                        .confirmationDialog("Tests", isPresented: $showingTests, titleVisibility: .hidden) {
                            if session.hasRaw {
                                Button("RAW decoder comparison") { session.runRawComparison() }
                            }
                            Button("Memory limit test") { session.runMemoryTest() }
                            Button("5-minute thermal test") { session.runThermalTest() }
                            ForEach([4, 8, 12], id: \.self) { n in
                                Button("Keep \(n) photos on the GPU\(session.cacheCapacity == n ? " ✓" : "")") {
                                    session.setCacheCapacity(n)
                                }
                            }
                        }
                }
                .padding(8)
                .background(.black.opacity(0.5), in: .rect(cornerRadius: 12))
            }
            .padding()
        }
        .background(.black)
        // Hardware keys (← / → / X) are handled by the canvas as a UIKit
        // first responder: SwiftUI's focusable() made iOS show the on-screen
        // keyboard over the viewer.
    }
}

private struct CanvasRepresentable: UIViewRepresentable {
    let session: ViewerSession

    func makeUIView(context: Context) -> UIView {
        guard let canvas = CanvasUIView.make() else {
            let label = UILabel()
            label.text = "Metal isn't available on this device."
            label.textColor = .white
            label.textAlignment = .center
            return label
        }
        session.attach(canvas)
        return canvas
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
