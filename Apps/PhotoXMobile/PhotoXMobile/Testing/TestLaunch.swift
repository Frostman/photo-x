#if DEBUG
import Foundation
import PhotoXFiles
import PhotoXModel

/// Launch arguments for UI tests (Debug builds only; Release and TestFlight
/// builds don't contain this file's code).
///
/// - `-PhotoXUITest YES`: show the test snapshot element.
/// - `-PhotoXFixture synthetic:<count>`: generate `<count>` empty ARW + HIF
///   photos in the app's own temp folder and open it without the picker.
/// - `-PhotoXFixture <absolute path>`: open that folder without the picker,
///   read-only: scoring is off there (e.g. `sample/` from the host).
/// - `-PhotoXLabsFolder synthetic:<count>` or `<absolute path>`: Labs on
///   the start screen starts with that folder chosen (no picker).
/// - `-PhotoXFixtureSidecars <count>`: the first `<count>` synthetic photos
///   also get a sidecar (2★), e.g. for Labs' card test.
/// - `-PhotoXSlowReads <ms>`: every file read waits that long first, so UI
///   tests can see and cancel the indexing screen.
/// - `-PhotoXResetGrid YES`: forget every saved grid column count first.
enum TestLaunch {
    enum Fixture: Equatable {
        case synthetic(count: Int)
        case path(String)
    }

    struct Options: Equatable {
        var uiTest = false
        var fixture: Fixture?
        var slowReadsMs: Int?
        var labsFolder: Fixture?
        var fixtureSidecars = 0
        var resetGrid = false
    }

    static func parse(_ arguments: [String]) -> Options {
        var options = Options()
        var i = arguments.startIndex
        while i < arguments.endIndex {
            let value = arguments.index(after: i) < arguments.endIndex ? arguments[arguments.index(after: i)] : nil
            switch arguments[i] {
            case "-PhotoXUITest":
                options.uiTest = value == "YES" || value == "1" || value == "true"
            case "-PhotoXSlowReads":
                if let value, let ms = Int(value), (1 ... 5_000).contains(ms) { options.slowReadsMs = ms }
            case "-PhotoXFixture":
                options.fixture = value.flatMap(fixture)
            case "-PhotoXFixtureSidecars":
                if let value, let n = Int(value), (0 ... 1_000).contains(n) { options.fixtureSidecars = n }
            case "-PhotoXResetGrid":
                options.resetGrid = value == "YES" || value == "1" || value == "true"
            case "-PhotoXLabsFolder":
                options.labsFolder = value.flatMap(fixture)
            default:
                break
            }
            i = arguments.index(after: i)
        }
        return options
    }

    private static func fixture(_ value: String) -> Fixture? {
        if value.hasPrefix("synthetic:"), let n = Int(value.dropFirst("synthetic:".count)), (0 ... 100_000).contains(n) {
            return .synthetic(count: n)
        }
        return value.hasPrefix("/") ? .path(value) : nil
    }

    static let current = parse(ProcessInfo.processInfo.arguments)

    /// The folder Labs starts with in UI tests.
    static func labsFolder() -> URL? {
        switch current.labsFolder {
        case .synthetic(let count)?: try? makeSyntheticFolder(count: count, folderName: "PhotoXFixture-labs")
        case .path(let path)?: URL(filePath: path, directoryHint: .isDirectory)
        case nil: nil
        }
    }

    /// Where the card test keeps its saved ratings: a fresh temp file in UI
    /// tests, so a test killed mid-run doesn't block the next one.
    static let cardTestURL: URL = {
        guard current.uiTest else { return CardTestModel.defaultURL }
        let url = FileManager.default.temporaryDirectory.appending(path: "PhotoXUITest-card-test.json")
        try? FileManager.default.removeItem(at: url)
        return url
    }()

    /// The file system the app uses: the real one, slowed down on request.
    static var fileSystem: any FileSystem {
        guard let ms = current.slowReadsMs else { return LocalFileSystem() }
        return SlowFileSystem(delay: .milliseconds(ms))
    }

    @MainActor
    static func apply(to model: AppModel) async {
        if current.resetGrid { model.resetAllGridColumns() }
        guard let fixture = current.fixture else { return }
        switch fixture {
        case .synthetic(let count):
            do {
                await model.open(try makeSyntheticFolder(count: count, sidecars: current.fixtureSidecars))
            } catch {
                assertionFailure("fixture: \(error)")
            }
        case .path(let path):
            // A host folder (the local sample shoot): never written to.
            let url = URL(filePath: path, directoryHint: .isDirectory)
            model.readOnlyFolders.insert(url.standardizedFileURL.path)
            await model.open(url)
        }
    }

    /// `DSC00001.ARW` + `DSC00001.HIF` … in a fresh folder `folderName` under
    /// the app's own temp directory. Nothing outside the app container is
    /// written. Unit tests pass their own name so parallel tests don't share
    /// a folder.
    static func makeSyntheticFolder(count: Int, folderName: String = "PhotoXFixture-synthetic",
                                    sidecars: Int = 0) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in stride(from: 1, through: count, by: 1) {
            let stem = String(format: "DSC%05d", i)
            for ext in ["ARW", "HIF"] {
                fm.createFile(atPath: dir.appendingPathComponent("\(stem).\(ext)").path, contents: Data())
            }
            if i <= sidecars {
                fm.createFile(atPath: dir.appendingPathComponent("\(stem).xmp").path, contents: Data(sidecarText.utf8))
            }
        }
        return dir
    }
}
/// A minimal sidecar: 2★.
private let sidecarText = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
    <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="2"/></rdf:RDF></x:xmpmeta>
    """

/// `LocalFileSystem` with a delay before every read.
struct SlowFileSystem: FileSystem {
    let base = LocalFileSystem()
    let delay: Duration
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        let (s, a) = delay.components
        Thread.sleep(forTimeInterval: Double(s) + Double(a) / 1e18)
        return try base.read(file, offset: offset, length: length)
    }
}
#endif
