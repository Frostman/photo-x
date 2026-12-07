import Foundation
import Observation
import PhotoXFiles

/// App-wide state. For now: the folder the user opened and what its listing
/// found. The shoot, index and write queue replace this in later steps.
@MainActor @Observable
final class AppModel {
    enum FolderState: Equatable {
        case none
        case listing(name: String)
        case listed(name: String, fileCount: Int)
        case failed(name: String, message: String)
    }

    private(set) var folder: FolderState = .none
    private let fileSystem: any FileSystem
    /// Bumped by every `open` and `close`; a listing that finishes after a
    /// newer request is dropped.
    private var generation = 0

    init(fileSystem: any FileSystem = LocalFileSystem()) {
        self.fileSystem = fileSystem
    }

    /// Lists `url` (from the folder picker, or a test fixture). Holds the
    /// folder's security-scoped access only while listing.
    func open(_ url: URL) async {
        let name = url.lastPathComponent
        generation += 1
        let mine = generation
        folder = .listing(name: name)
        let fs = fileSystem
        let result = await Task.detached(priority: .userInitiated) { () -> Result<[String], FileSystemError> in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return Result { () throws(FileSystemError) in try fs.names(in: url) }
        }.value
        guard mine == generation else { return }
        switch result {
        case .success(let names):
            folder = .listed(name: name, fileCount: names.filter { !$0.hasPrefix(".") }.count)
        case .failure(let error):
            folder = .failed(name: name, message: error.description)
        }
    }

    func close() {
        generation += 1
        folder = .none
    }
}
