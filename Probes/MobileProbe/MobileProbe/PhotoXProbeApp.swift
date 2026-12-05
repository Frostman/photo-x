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
    }
}
