import Foundation
import Synchronization

/// Which folder's access grant covers a subfolder: iOS grants access to the
/// folder the user picked, and a URL built for one inside it carries none of
/// its own. The write queue and the reconnect probe know only the folder a
/// sidecar is in, so they ask here what to hold access to.
final class FolderAccess: Sendable {
    private let roots = Mutex<[String: URL]>([:])

    /// `root` was picked, and its shoot keeps sidecars in `folders` (itself,
    /// or folders inside it). Kept for the session: a save can still be
    /// under way there after the shoot closes. The last way a folder was
    /// opened wins; two windows can't have it open two ways at once
    /// (`AppModel.claimInside`).
    func opened(_ root: URL, sidecarsIn folders: [URL]) {
        roots.withLock { for folder in folders { $0[key(folder)] = folder == root ? nil : root } }
    }

    /// The picked folder whose grant covers `folder` (itself when it was
    /// picked).
    func root(of folder: URL) -> URL {
        roots.withLock { $0[key(folder)] } ?? folder
    }

    /// One key for a folder, picked itself or built from its parent (which
    /// ends in "/").
    private func key(_ folder: URL) -> String { folder.folderKey }
}
