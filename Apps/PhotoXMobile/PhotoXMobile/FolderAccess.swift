import Foundation
import Synchronization

/// Which folder's access grant covers a subfolder: iOS grants access to the
/// folder the user picked, and a URL built for one inside it carries none of
/// its own. The write queue and the reconnect probe know only the folder a
/// sidecar is in, so they ask here what to hold access to.
final class FolderAccess: Sendable {
    private let roots = Mutex<[URL: URL]>([:])

    /// `root` was picked, and its shoot keeps sidecars in `folders` (itself,
    /// or folders inside it). Kept for the session: a save can still be
    /// under way there after the shoot closes. The last way a folder was
    /// opened wins.
    func opened(_ root: URL, sidecarsIn folders: [URL]) {
        roots.withLock { for folder in folders { $0[folder] = folder == root ? nil : root } }
    }

    /// The picked folder whose grant covers `folder` (itself when it was
    /// picked).
    func root(of folder: URL) -> URL {
        roots.withLock { $0[folder] } ?? folder
    }
}
