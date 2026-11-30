import SwiftUI

/// Full-screen viewer. Opens on a grid of the folder's photos; tapping one
/// shows it full size, and "Grid" goes back. Swipe for next/previous, pinch to zoom,
/// double-tap for fit ↔ 100 %, HIF/JPG | RAW switch. On an iPad keyboard:
/// ← / → and X, like the Mac. Demo culling (in memory only): a star slider
/// on the left, keep / reject on the right; each choice moves to the next photo.
struct ViewerView: View {
    let session: ViewerSession
    /// True after Done while everything stops and the drive is released.
    let closing: Bool
    let onDone: () -> Void
    @State private var showingTests = false
    @State private var culling = DemoCulling()
    /// Space kept clear at the bottom for the HIF/JPG | RAW bar.
    private static let bottomBarReserve: CGFloat = 72

    private var cullingEnabled: Bool { !closing && !session.showingGrid && session.testRunning == nil && session.entry != nil }
    /// While the next photo decodes, the previous one is still on screen:
    /// don't let a quick tap rate a photo the user hasn't seen yet.
    private var cullingReady: Bool { cullingEnabled && !session.loading }

    var body: some View {
        ZStack {
            CanvasRepresentable(session: session)
                .ignoresSafeArea()

            // Under the grid only the canvas stays (it keeps the photo on the
            // GPU); the controls aren't built at all, so neither touch,
            // VoiceOver nor a keyboard can reach them.
            if !session.showingGrid {
                photoControls
            }
        }
        .overlay {
            if session.showingGrid {
                PhotoGridView(session: session, culling: culling, closing: closing) {
                    culling.cancel()
                    onDone()
                }
            }
        }
        .background(.black)
        .onDisappear { culling.cancel() }
        // Hardware keys (← / → / X) are handled by the canvas as a UIKit
        // first responder: SwiftUI's focusable() made iOS show the on-screen
        // keyboard over the viewer.
    }

    @ViewBuilder private var photoControls: some View {
            // Lower half only, above the bottom bar, where thumbs rest. Over
            // the canvas's edge-tap zones: the controls take their own
            // touches, the rest of each edge still navigates.
            GeometryReader { geo in
                let room = max(geo.size.height / 2 - Self.bottomBarReserve, 0)
                let slot = min(max(room / 6, 26), 40)
                HStack(alignment: .bottom) {
                    RatingSlider(current: max(culling.rating(for: session), 0), slot: slot) { culling.rate($0, in: session) }
                    Spacer()
                    KeepRejectButtons(rating: culling.rating(for: session), spacing: min(max(room - 112, 12), 56),
                                      onKeep: { culling.keep(in: session) },
                                      onReject: { culling.toggleReject(in: session) })
                }
                .padding(.horizontal, 12)
                .padding(.bottom, Self.bottomBarReserve)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .disabled(!cullingReady)
            .opacity(cullingEnabled ? 1 : 0.4)

            if let flash = culling.flash { CullFlash(text: flash) }

            VStack(spacing: 8) {
                HStack {
                    Button { culling.cancel(); session.showGrid() } label: {
                        Label("Grid", systemImage: "square.grid.3x2")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(closing)
                    .accessibilityIdentifier("viewer.grid")
                    Spacer()
                    if let badge = cullBadge {
                        Text(badge)
                            .font(.caption.bold())
                            .foregroundStyle(.yellow)
                            .accessibilityIdentifier("viewer.cullBadge")
                    }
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
                            if session.isHIF {
                                Button("HIF upload comparison") { session.runHIFUploadComparison() }
                            }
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

    /// Current photo's demo rating for the top bar: "★3" or "✕".
    private var cullBadge: String? {
        let r = culling.rating(for: session)
        return r > 0 ? "★\(r)" : (r < 0 ? "✕" : nil)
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
