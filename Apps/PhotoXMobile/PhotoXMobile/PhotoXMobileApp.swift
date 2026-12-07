import SwiftUI

@main
struct PhotoXMobileApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            StartView()
                #if DEBUG
                .overlay(alignment: .topLeading) { TestSnapshotView() }
                .task { await TestLaunch.apply(to: model) }
                #endif
                .environment(model)
        }
    }
}
