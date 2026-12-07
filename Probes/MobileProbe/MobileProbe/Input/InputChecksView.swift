import SwiftUI

/// Step 0 of the mobile M1 plan: keyboard and trackpad checks on a real
/// iPad. The key area (UIKit first responder), a SwiftUI area with
/// `onKeyPress`, a bare-key SwiftUI shortcut, a sheet, layout markers and
/// the trackpad area sit in a fixed, non-scrolling layout (a scroll view
/// would compete with trackpad scrolling and recycle the key area); only the
/// log scrolls. The menu-bar part is the app's `Key Check` menu.
struct InputChecksView: View {
    @State private var log = InputLog.shared
    @State private var showingSheet = false
    @FocusState private var swiftUIFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                KeyLabView().frame(height: 84)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Key area has focus: \(log.keyAreaFocused ? "yes" : "no")")
                        .accessibilityIdentifier("input.focused")
                    Text(log.repeatSummary).accessibilityIdentifier("input.repeat")
                    Text("\(log.keyEvents) key events · last: \(log.lastKey)")
                        .lineLimit(2)
                        .accessibilityIdentifier("input.keys")
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                Text("SwiftUI area")
                    .font(.callout)
                    .frame(width: 130, height: 44)
                    .background(.green.opacity(0.15), in: .rect(cornerRadius: 10))
                    .focusable()
                    .focused($swiftUIFocused)
                    .onKeyPress(phases: .all) { press in
                        log.add("SwiftUI onKeyPress", "'\(InputLog.printable(press.characters))' key '\(InputLog.printable(press.key.character.description))' \(press.phase)\(Self.mods(press.modifiers))")
                        return .handled
                    }
                    .onChange(of: swiftUIFocused) { _, now in log.add("focus", "SwiftUI area focused → \(now)") }
                    .accessibilityIdentifier("input.swiftUIArea")
                Button("Focus it from code") {
                    swiftUIFocused = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        log.add("focus", "SwiftUI area 0.4 s after programmatic focus → \(swiftUIFocused)")
                    }
                }
                // A bare-key SwiftUI shortcut (no modifier): does it fire at all?
                Button("Shortcut K") { log.add("SwiftUI .keyboardShortcut", "K (bare)") }
                    .keyboardShortcut("k", modifiers: [])
                Button("Unfocus key area") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
                .accessibilityIdentifier("input.unfocus")
                Button("Sheet") { showingSheet = true }
                    .accessibilityIdentifier("input.sheet")
            }
            .buttonStyle(.bordered)
            .font(.callout)

            HStack(spacing: 16) {
                Toggle("Forward every key", isOn: $log.forwardAll).fixedSize()
                Toggle("Key commands for 1, ⇧1, [", isOn: $log.characterCommands).fixedSize()
                Menu("Mark layout") {
                    ForEach(["US", "French (AZERTY)", "German (QWERTZ)", "Russian"], id: \.self) { name in
                        Button(name) { log.add("layout", "owner switched to \(name)") }
                    }
                }
            }
            .font(.callout)

            TrackpadLabView().frame(height: 170)
            Text("Pointer \(log.pointer)").font(.caption.monospaced())

            HStack {
                Button("Copy log", systemImage: "doc.on.doc") { UIPasteboard.general.string = log.text }
                    .buttonStyle(.borderedProminent)
                ShareLink("Share", item: log.text).buttonStyle(.bordered)
                Button("Clear", role: .destructive) { log.clear() }.buttonStyle(.bordered)
                Spacer()
                Text("\(log.rows.count) rows").font(.caption).accessibilityIdentifier("input.count")
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    Text(Self.instructions).font(.caption).padding(.bottom, 6)
                    ForEach(log.rows.reversed()) { row in
                        Text(String(format: "%.3f  ", row.seconds) + "\(row.path)  \(row.text)")
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 8))
        }
        .padding()
        .navigationTitle("Keyboard and trackpad")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingSheet, onDismiss: {
            log.add("sheet", "closed")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                log.add("focus", "0.5 s after the sheet closed, key area has focus → \(log.keyAreaFocused)")
            }
        }) {
            VStack(spacing: 16) {
                Text("Press a few keys now (they may go nowhere), then close.").multilineTextAlignment(.center)
                Button("Close") { showingSheet = false }.buttonStyle(.borderedProminent)
            }
            .padding()
            .onAppear { log.add("sheet", "opened") }
        }
        .onAppear { log.add("screen", "input checks opened") }
    }

    static func mods(_ m: EventModifiers) -> String {
        var s: [String] = []
        if m.contains(.command) { s.append("⌘") }
        if m.contains(.shift) { s.append("⇧") }
        if m.contains(.option) { s.append("⌥") }
        if m.contains(.control) { s.append("⌃") }
        if m.contains(.capsLock) { s.append("⇪") }
        return s.isEmpty ? "" : " · " + s.joined(separator: " ")
    }

    static let instructions = """
    Steps (Magic Keyboard attached): 1) Tap the blue key area. Press 1–5, ⇧1–5, 0, ⇧0, R, X, A, I, [ ], J, ?, Space, \
    Esc, ⌥→, fn← / fn→, then hold → for 3 s. 2) Open the Key Check menu (Globe+M) and choose an item; then press 3, R \
    and ⇧1. 3) Tap Sheet, press keys, close it, press keys. 4) Turn on "Forward every key", press 3, R, ⇧1, K; turn it \
    off. 5) Tap "Unfocus key area", press 3, R, ⇧1, K. 6) Tap "Focus it from code", then press keys. 7) For each \
    layout (Globe to switch; also choose it under Mark layout): press 1–5, ⇧1–5, R, [ ]; then turn on "Key commands \
    for 1, ⇧1, [" and press 1, ⇧1, [ again; turn it off. 8) In the orange area with the trackpad: two-finger scroll, \
    ⌘ + scroll, pinch with the pointer near a corner, click-drag, double click, right click (two-finger click). With \
    a mouse too, if you have one. 9) Copy log and send it.
    """
}
