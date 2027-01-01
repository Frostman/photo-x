import SwiftUI

@main
struct PhotoXMobileApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        // Share copies an earlier run left behind (it quit mid-share).
        ShareCopies.removeAll()
    }

    var body: some Scene {
        WindowGroup(id: Self.windowGroupID) {
            WindowRoot(app: delegate.app)
        }
        .commands {
            WindowCommands()
            ViewerMenuCommands()
        }
    }

    static let windowGroupID = "photox-window"
}

/// The app delegate owns what every window shares (`AppModel`) and hears
/// when a window is closed for good.
final class AppDelegate: NSObject, UIApplicationDelegate {
    lazy var app: AppModel = {
        #if DEBUG
        let app = AppModel(fileSystem: TestLaunch.fileSystem, writeFS: TestLaunch.writeFS, photosLibrary: TestLaunch.photosLibrary,
                           photosAlbums: TestLaunch.photosAlbums, photosRecordURL: TestLaunch.photosRecordURL,
                           journalURL: TestLaunch.journalURL, labsURL: TestLaunch.labsURL,
                           cardTestURL: TestLaunch.cardTestURL, serversURL: TestLaunch.serversURL,
                           passwords: TestLaunch.passwords, defaults: TestLaunch.defaults,
                           today: TestLaunch.today, switchesIcon: TestLaunch.switchesIcon)
        TestLaunch.addServer(to: app)
        return app
        #else
        AppModel()
        #endif
    }()

    /// Windows closed for good (also, soon after launch, those closed while
    /// PhotoX wasn't running: nothing is kept for those).
    func application(_ application: UIApplication, didDiscardSceneSessions sessions: Set<UISceneSession>) {
        for session in sessions { app.discardWindow(session.persistentIdentifier) }
    }
}

/// A window's content: its own `WindowModel`, kept by `AppModel` under the
/// window's scene session ID. The ID is read from the window itself (not a
/// scene delegate, which a window saved by an earlier version wouldn't have).
struct WindowRoot: View {
    let app: AppModel
    @State private var sessionID: String?

    var body: some View {
        ZStack {
            if let sessionID {
                WindowContent(model: app.window(for: sessionID))
            } else {
                Color.clear
            }
            SessionIDReader { id in
                if sessionID != id { sessionID = id }
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
}

/// Reports the scene session ID of the window it's in.
private struct SessionIDReader: UIViewRepresentable {
    let found: (String) -> Void

    func makeUIView(context: Context) -> Probe { Probe(found: found) }
    func updateUIView(_ view: Probe, context: Context) { view.found = found }

    final class Probe: UIView {
        var found: (String) -> Void
        init(found: @escaping (String) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("not from a storyboard") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let id = window?.windowScene?.session.persistentIdentifier else { return }
            // After this layout pass, not during SwiftUI's update.
            DispatchQueue.main.async { [found] in found(id) }
        }
    }
}

private struct WindowContent: View {
    let model: WindowModel
    #if DEBUG
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        RootView()
            #if DEBUG
            .frame(width: TestLaunch.current.width)
            .overlay(alignment: .topLeading) { TestSnapshotView() }
            .task {
                if await TestLaunch.apply(to: model) {
                    if TestLaunch.current.secondWindow != nil { openWindow(id: PhotoXMobileApp.windowGroupID) }
                } else {
                    await TestLaunch.applySecondWindow(to: model)
                }
            }
            #endif
            .modifier(TextSizeSetting(size: model.settings.textSize))
            .environment(model)
            .focusedSceneValue(\.windowModel, model)
    }
}

extension FocusedValues {
    /// The front window's model, for the menu bar.
    @Entry var windowModel: WindowModel?
}

/// File → New Window (⌘N) on iPad: SwiftUI's iPad File menu has only
/// Close Window. Each new window opens on the start screen.
struct WindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: PhotoXMobileApp.windowGroupID) }
                .keyboardShortcut("n")
                .disabled(!supportsMultipleWindows)
        }
    }
}
