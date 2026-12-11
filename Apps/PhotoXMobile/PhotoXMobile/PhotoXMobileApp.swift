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
        .commands { ViewerMenuCommands() }
    }

    static let windowGroupID = "photox-window"
}

/// The app delegate owns what every window shares (`AppModel`) and hears
/// when a window is closed for good.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// For scene delegates (SwiftUI wraps `UIApplication.shared.delegate`).
    private(set) static weak var shared: AppDelegate?

    override init() {
        super.init()
        Self.shared = self
    }

    lazy var app: AppModel = {
        #if DEBUG
        AppModel(fileSystem: TestLaunch.fileSystem, photosLibrary: TestLaunch.photosLibrary,
                 photosAlbums: TestLaunch.photosAlbums, photosRecordURL: TestLaunch.photosRecordURL,
                 journalURL: TestLaunch.journalURL, labsURL: TestLaunch.labsURL,
                 cardTestURL: TestLaunch.cardTestURL, defaults: TestLaunch.defaults)
        #else
        AppModel()
        #endif
    }()

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { configuration.delegateClass = SceneDelegate.self }
        return configuration
    }

    /// Windows closed for good (also, soon after launch, those closed while
    /// PhotoX wasn't running: nothing is kept for those).
    func application(_ application: UIApplication, didDiscardSceneSessions sessions: Set<UISceneSession>) {
        for session in sessions { app.discardWindow(session.persistentIdentifier) }
    }
}

/// One per window: which window this is, and when iPadOS sets it aside.
final class SceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    /// The window's session ID, stable while the window exists (also across
    /// a disconnect and reconnect).
    @Published private(set) var sessionID: String?
    private(set) weak var session: UISceneSession?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        self.session = session
        sessionID = session.persistentIdentifier
    }

    /// Set aside to save memory (it may come back): its caches go.
    func sceneDidDisconnect(_ scene: UIScene) {
        guard let id = sessionID else { return }
        AppDelegate.shared?.app.windowDisconnected(id)
    }
}

/// A window's content: its own `WindowModel`, kept by `AppModel` per session.
struct WindowRoot: View {
    let app: AppModel
    @EnvironmentObject private var scene: SceneDelegate

    var body: some View {
        if let id = scene.sessionID {
            WindowContent(model: app.window(for: id))
        } else {
            Color.clear
        }
    }
}

private struct WindowContent: View {
    let model: WindowModel

    var body: some View {
        RootView()
            #if DEBUG
            .overlay(alignment: .topLeading) { TestSnapshotView() }
            .task { await TestLaunch.apply(to: model) }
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
