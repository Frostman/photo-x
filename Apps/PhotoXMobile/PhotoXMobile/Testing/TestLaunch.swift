#if DEBUG
import Foundation

/// Launch arguments for UI tests (Debug builds only; Release and TestFlight
/// builds don't contain this file's code).
///
/// - `-PhotoXUITest YES`: show the test snapshot element.
/// - `-PhotoXFixture synthetic:<count>`: generate `<count>` empty ARW + HIF
///   photos in the app's own temp folder and open it without the picker.
/// - `-PhotoXFixture <absolute path>`: open that folder without the picker
///   (read-only, e.g. `sample/` from the host).
enum TestLaunch {
    enum Fixture: Equatable {
        case synthetic(count: Int)
        case path(String)
    }

    struct Options: Equatable {
        var uiTest = false
        var fixture: Fixture?
    }

    static func parse(_ arguments: [String]) -> Options {
        var options = Options()
        var i = arguments.startIndex
        while i < arguments.endIndex {
            let value = arguments.index(after: i) < arguments.endIndex ? arguments[arguments.index(after: i)] : nil
            switch arguments[i] {
            case "-PhotoXUITest":
                options.uiTest = value == "YES" || value == "1" || value == "true"
            case "-PhotoXFixture":
                if let value {
                    if value.hasPrefix("synthetic:"), let n = Int(value.dropFirst("synthetic:".count)), (0 ... 100_000).contains(n) {
                        options.fixture = .synthetic(count: n)
                    } else if value.hasPrefix("/") {
                        options.fixture = .path(value)
                    }
                }
            default:
                break
            }
            i = arguments.index(after: i)
        }
        return options
    }

    static let current = parse(ProcessInfo.processInfo.arguments)

    @MainActor
    static func apply(to model: AppModel) async {
        guard let fixture = current.fixture else { return }
        switch fixture {
        case .synthetic(let count):
            do {
                await model.open(try makeSyntheticFolder(count: count))
            } catch {
                assertionFailure("fixture: \(error)")
            }
        case .path(let path):
            await model.open(URL(filePath: path, directoryHint: .isDirectory))
        }
    }

    /// `DSC00001.ARW` + `DSC00001.HIF` … in a fresh folder `folderName` under
    /// the app's own temp directory. Nothing outside the app container is
    /// written. Unit tests pass their own name so parallel tests don't share
    /// a folder.
    static func makeSyntheticFolder(count: Int, folderName: String = "PhotoXFixture-synthetic") throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in stride(from: 1, through: count, by: 1) {
            let stem = String(format: "DSC%05d", i)
            for ext in ["ARW", "HIF"] {
                fm.createFile(atPath: dir.appendingPathComponent("\(stem).\(ext)").path, contents: Data())
            }
        }
        return dir
    }
}
#endif
