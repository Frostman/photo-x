import Foundation
import PhotoXFiles
import PhotoXModel
import Synchronization

/// A file that should be in the target once an export is done.
public struct ExpectedFile: Sendable, Equatable {
    /// Its name there, and its size and date: as they were written, or for
    /// a file found there already, as it was then.
    public var fingerprint: FileFingerprint
    public var role: PhotoFile.Role
    /// The photo's, for an image; nil when it isn't known.
    public var captureTime: CaptureTime?
    /// A clip's, for any of its files but the sidecar; nil when its MP4
    /// holds none.
    public var clipID: String?
    /// Copied by this export (or found there already).
    public var copied: Bool

    public init(fingerprint: FileFingerprint, role: PhotoFile.Role, captureTime: CaptureTime?, clipID: String? = nil, copied: Bool) {
        self.fingerprint = fingerprint
        self.role = role
        self.captureTime = role.isImage ? captureTime : nil
        self.clipID = role == .sidecar ? nil : clipID
        self.copied = copied
    }

    /// Something in the file says what it is.
    var tells: Bool { captureTime != nil || clipID != nil && (role == .video || role == .proxy) }
    /// Known to be the same file under any date (`TargetPhotos.own`).
    var isSureWithoutDate: Bool { captureTime?.subsecondDigits != nil || clipID != nil }
}

/// The look at the target after an export: every file that should be there
/// is looked up again, and every image's capture time (a video's ID) read. It only reads.
/// It doesn't compare contents, so it's called checked, never verified.
public enum ExportCheck {
    /// What it found; names as they are in the target.
    public struct Report: Sendable, Equatable {
        public var checked = 0
        public var missing: [String] = []
        public var wrongSize: [String] = []
        /// Images whose capture time isn't the photo's, and videos whose ID
        /// isn't the clip's, or that hold none.
        public var wrongImage: [String] = []
        /// There before the export, and changed while it ran.
        public var changed: [String] = []
        /// Another app has them locked, or they aren't ours to read: there,
        /// but not checked.
        public var unreadable: [String] = []
        /// Fine but for the date: the drive or share didn't keep it, so the
        /// next export will ask about them.
        public var otherDate: [String] = []

        public init() {}

        public var problems: [String] { missing + wrongSize + wrongImage + changed }

        fileprivate mutating func add(_ other: Report) {
            checked += other.checked
            missing += other.missing
            wrongSize += other.wrongSize
            wrongImage += other.wrongImage
            changed += other.changed
            unreadable += other.unreadable
            otherDate += other.otherDate
        }
    }

    public enum Result: Sendable, Equatable {
        case done(Report)
        /// The target couldn't be read (why): what's there isn't known.
        case couldNot(String)
        case stopped
    }

    /// Checks `files` in `target`, `lanes` at a time. `progress` gets how
    /// many are done, from any thread.
    public static func run(_ files: [ExpectedFile], in target: URL, using fs: any FileSystem, lanes: Int = 8,
                           progress: @escaping @Sendable (Int) -> Void = { _ in },
                           shouldStop: @escaping @Sendable () -> Bool = { false }) async -> Result {
        guard !files.isEmpty else { return .done(Report()) }
        let lanes = min(max(1, lanes), files.count), shared = Shared()
        // Listed first: a folder that's gone isn't one of missing files, and
        // a name that isn't there is never looked up (some servers drop the
        // connection when asked for one).
        let there: Set<String>
        switch await names(target, fs) {
        case .success(let names): there = names
        case .failure(let error): return .couldNot(text(error))
        }
        var report = Report()
        await withTaskGroup(of: Report.self) { group in
            for lane in 0 ..< lanes {
                group.addTask {
                    await BlockingIO.run {
                        var found = Report()
                        for i in stride(from: lane, to: files.count, by: lanes) {
                            if shouldStop() { shared.stop() }
                            if shared.ended { break }
                            do throws(FileSystemError) {
                                try look(files[i], there: there, in: target, using: fs, &found)
                            } catch {
                                shared.fail(error)
                                break
                            }
                            progress(shared.done())
                        }
                        return found
                    }
                }
            }
            for await found in group { report.add(found) }
        }
        if let error = shared.error { return .couldNot(text(error)) }
        if shared.stopped { return .stopped }
        // Once more for those not there: a share's listing can lag behind,
        // and files missing because the folder went away aren't missing.
        if !report.missing.isEmpty {
            switch await names(target, fs) {
            case .failure(let error): return .couldNot(text(error))
            case .success(let now):
                // Files' own shares can list from an old copy: there a name
                // is looked up all the same (only a server's connection of
                // PhotoX's own can drop on one that isn't there).
                let missing = Set(report.missing), direct = target.isFileURL
                let late = files.filter { missing.contains($0.fingerprint.name) && (direct || now.contains($0.fingerprint.name.lowercased())) }
                let names = now.union(late.map { $0.fingerprint.name.lowercased() })
                let found = await BlockingIO.run { () -> Swift.Result<Report, FileSystemError> in
                    var found = Report()
                    do throws(FileSystemError) {
                        for file in late { try look(file, there: names, in: target, using: fs, &found) }
                    } catch {
                        return .failure(error)
                    }
                    return .success(found)
                }
                switch found {
                case .failure(let error): return .couldNot(text(error))
                case .success(let found):
                    let looked = Set(late.map(\.fingerprint.name))
                    report.missing.removeAll(where: looked.contains)
                    report.checked -= late.count
                    report.add(found)
                }
            }
        }
        let order = Dictionary(files.enumerated().map { ($1.fingerprint.name, $0) }, uniquingKeysWith: { a, _ in a })
        for list in [\Report.missing, \.wrongSize, \.wrongImage, \.changed, \.unreadable, \.otherDate] {
            report[keyPath: list].sort { order[$0, default: 0] < order[$1, default: 0] }
        }
        return .done(report)
    }

    /// `there`: the names in the target, lowercased.
    private static func look(_ file: ExpectedFile, there: Set<String>, in target: URL, using fs: any FileSystem,
                             _ report: inout Report) throws(FileSystemError) {
        let name = file.fingerprint.name
        guard there.contains(name.lowercased()) else {
            report.checked += 1
            return report.missing.append(name)
        }
        do throws(FileSystemError) {
            let theirs = try fs.fingerprint(of: target.appending(path: name, directoryHint: .notDirectory))
            var identity: FileIdentity?
            if theirs.size == file.fingerprint.size, file.tells { identity = try TargetPhotos.read(theirs, in: target, using: fs) }
            report.checked += 1
            compare(file, theirs, identity, &report)
        } catch where error.code == ENOENT {
            report.checked += 1
            report.missing.append(name)
        } catch where error.cantTell {
            report.checked += 1
            report.unreadable.append(name)
        }
    }

    private static func compare(_ file: ExpectedFile, _ theirs: FileFingerprint, _ identity: FileIdentity?, _ report: inout Report) {
        let name = file.fingerprint.name
        guard theirs.size == file.fingerprint.size else { return report.wrongSize.append(name) }
        if let ours = file.captureTime {
            // One without a time, where ours has one, isn't the photo.
            guard let time = identity?.captureTime, TargetPhotos.same(ours, time) else { return report.wrongImage.append(name) }
        } else if file.tells, identity?.clipID != file.clipID {
            return report.wrongImage.append(name)
        }
        guard !file.fingerprint.sameContents(as: theirs) else { return }
        // Another date: a file that was there already was changed. For a
        // copy it only matters where the capture time can't stand in for it.
        if !file.copied {
            report.changed.append(name)
        } else if !file.isSureWithoutDate {
            report.otherDate.append(name)
        }
    }

    /// The names in `target`, lowercased.
    private static func names(_ target: URL, _ fs: any FileSystem) async -> Swift.Result<Set<String>, FileSystemError> {
        await BlockingIO.run {
            do throws(FileSystemError) {
                return .success(Set(try fs.names(in: target).map { $0.lowercased() }))
            } catch {
                return .failure(error)
            }
        }
    }

    private static func text(_ error: FileSystemError) -> String { String(cString: strerror(error.code)) }

    /// What the lanes share.
    private final class Shared: Sendable {
        private struct State {
            var done = 0
            var stopped = false
            var error: FileSystemError?
        }

        private let state = Mutex(State())
        var ended: Bool { state.withLock { $0.stopped || $0.error != nil } }
        var stopped: Bool { state.withLock { $0.stopped } }
        var error: FileSystemError? { state.withLock { $0.error } }
        func stop() { state.withLock { $0.stopped = true } }
        func fail(_ error: FileSystemError) { state.withLock { $0.error = $0.error ?? error } }
        func done() -> Int { state.withLock { $0.done += 1; return $0.done } }
    }
}
