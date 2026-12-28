import Foundation

/// A shoot's folder and the subfolders its photos are in.
public enum ShootFolder {
    /// The URL of `subfolder` (`PhotoFile.folder`) in the shoot's folder
    /// `root`; `root` itself when it's empty. Built one way everywhere: the
    /// write queue and its journal know a folder by its URL.
    public static func url(_ subfolder: String, in root: URL) -> URL {
        subfolder.isEmpty ? root : root.appending(path: subfolder, directoryHint: .isDirectory)
    }
}
