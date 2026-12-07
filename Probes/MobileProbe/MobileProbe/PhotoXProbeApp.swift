import SwiftUI

@main
struct PhotoXProbeApp: App {
    /// One model for the whole app: every window shares the same saved
    /// folders and can't start a parallel run.
    @State private var model = ProbeModel()

    var body: some Scene {
        WindowGroup(id: ProbeRootView.windowGroupID) {
            ProbeRootView(model: model)
        }
        .commands {
            // Step-0 input checks: bare-key menu-bar shortcuts that clash on
            // purpose with keys the key area also takes (3, R, ⇧1), to see
            // which path wins and how they show in the iPadOS menu bar.
            // The probe's viewer doesn't use these keys.
            CommandMenu("Key Check") {
                Button("Menu: 3") { InputLog.shared.add("menu bar", "3") }
                    .keyboardShortcut("3", modifiers: [])
                Button("Menu: R") { InputLog.shared.add("menu bar", "R") }
                    .keyboardShortcut("r", modifiers: [])
                Button("Menu: ⇧1") { InputLog.shared.add("menu bar", "⇧1") }
                    .keyboardShortcut("1", modifiers: .shift)
                Button("Menu: no shortcut") { InputLog.shared.add("menu bar", "item without shortcut chosen") }
            }
        }
    }
}
