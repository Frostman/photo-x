import SwiftUI

@main
struct PhotoXMobileApp: App {
    #if DEBUG
    @State private var model = WindowModel(fileSystem: TestLaunch.fileSystem, photosLibrary: TestLaunch.photosLibrary,
                                        photosAlbums: TestLaunch.photosAlbums, photosRecordURL: TestLaunch.photosRecordURL,
                                        journalURL: TestLaunch.journalURL, labsURL: TestLaunch.labsURL,
                                        cardTestURL: TestLaunch.cardTestURL, defaults: TestLaunch.defaults)
    #else
    @State private var model = WindowModel()
    #endif

    init() {
        // Share copies an earlier run left behind (it quit mid-share).
        ShareCopies.removeAll()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                #if DEBUG
                .overlay(alignment: .topLeading) { TestSnapshotView() }
                .task { await TestLaunch.apply(to: model) }
                #endif
                .modifier(TextSizeSetting(size: model.settings.textSize))
                .environment(model)
        }
        .commands { ViewerMenuCommands(model: model) }
    }
}
