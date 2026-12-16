import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
import UIKit
@testable import PhotoXMobile

/// Sharing hands out copies in the app's own temporary folder; the
/// originals are only read. Serialized: the tests look at the whole share folder.
@Suite(.serialized)
struct ShareTests {
    /// A scratch folder standing in for a card, with `files` (name → bytes).
    private func folder(_ files: [String: Data]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ShareTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, data) in files { try data.write(to: dir.appending(path: name)) }
        return dir
    }

    private func file(_ name: String, in dir: URL) throws -> PhotoFile {
        let fingerprint = try LocalFileSystem().fingerprint(of: dir.appending(path: name))
        return PhotoFile(fingerprint: fingerprint, role: try #require(PhotoFile.Role(fileName: name)))
    }

    private func bytes(_ count: Int, seed: UInt8) -> Data {
        Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 31) &+ seed })
    }

    @Test func choicesFollowTheFilesAPhotoHas() throws {
        let dir = try folder(["A.HIF": bytes(10, seed: 1), "A.ARW": bytes(10, seed: 2), "B.JPG": bytes(5, seed: 3)])
        defer { try? FileManager.default.removeItem(at: dir) }
        let hif = try file("A.HIF", in: dir), arw = try file("A.ARW", in: dir), jpg = try file("B.JPG", in: dir)
        let pair = Photo(stem: "A", raw: arw, compressed: hif)
        #expect(ShareCopies.choices(for: pair) == [.compressed, .raw, .both])
        #expect(ShareCopies.choices(for: Photo(stem: "B", compressed: jpg)) == [.compressed])
        #expect(ShareCopies.choices(for: Photo(stem: "A", raw: arw)) == [.raw])
        #expect(ShareCopies.choices(for: Photo(stem: "C")).isEmpty)
        #expect(ShareCopies.title(.compressed, for: pair) == "HIF")
        #expect(ShareCopies.title(.raw, for: pair) == "RAW (ARW)")
        #expect(ShareCopies.title(.both, for: pair) == "HIF + RAW")
        #expect(ShareCopies.title(.compressed, for: Photo(stem: "B", compressed: jpg)) == "JPG")
        #expect(ShareCopies.files(of: pair, .both).map(\.name) == ["A.HIF", "A.ARW"])
    }

    @Test func copiesAreExactAndTheOriginalsUntouched() throws {
        // Bigger than several chunks, with a short last one.
        let raw = bytes(10_000 + 123, seed: 7), hif = bytes(4096, seed: 9)
        let dir = try folder(["DSC1.ARW": raw, "DSC1.HIF": hif])
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = [try file("DSC1.HIF", in: dir), try file("DSC1.ARW", in: dir)]
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()

        let copies = try ShareCopies.make(files, in: dir, using: LocalFileSystem(), chunk: 1000)
        defer { ShareCopies.remove(copies) }

        #expect(copies.map(\.lastPathComponent) == ["DSC1.HIF", "DSC1.ARW"], "the camera's own names")
        #expect(try Data(contentsOf: copies[0]) == hif)
        #expect(try Data(contentsOf: copies[1]) == raw)
        #expect(copies.allSatisfy(ShareCopies.isInsideRoot), "only in the app's share folder")
        #expect(Set(copies.map { $0.deletingLastPathComponent() }).count == 1, "one folder per share")
        // The originals: same files, same bytes, same fingerprints.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == before)
        #expect(try Data(contentsOf: dir.appending(path: "DSC1.ARW")) == raw)
        #expect(try file("DSC1.ARW", in: dir) == files[1])
        #expect(try file("DSC1.HIF", in: dir) == files[0])

        ShareCopies.remove(copies)
        #expect(!FileManager.default.fileExists(atPath: copies[0].deletingLastPathComponent().path))
        #expect(shareFolderIsEmpty())
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "DSC1.ARW").path))
    }

    @Test func aFileThatChangedSizeIsNotSharedAndLeavesNoCopy() throws {
        let dir = try folder(["DSC2.HIF": bytes(500, seed: 1)])
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexed = try file("DSC2.HIF", in: dir)
        try bytes(300, seed: 2).write(to: dir.appending(path: "DSC2.HIF"))  // the card changed

        #expect(throws: ShareCopies.CopyError.self) {
            try ShareCopies.make([indexed], in: dir, using: LocalFileSystem())
        }
        #expect(shareFolderIsEmpty(), "the half-made copy is gone")
    }

    private func shareFolderIsEmpty() -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: ShareCopies.root.path)) ?? []).isEmpty
    }

    @Test func aFileThatIsAWholeNumberOfChunksCopiesWhole() throws {
        let data = bytes(3000, seed: 4)
        let dir = try folder(["DSC4.HIF": data])
        defer { try? FileManager.default.removeItem(at: dir) }
        let copies = try ShareCopies.make([try file("DSC4.HIF", in: dir)], in: dir, using: LocalFileSystem(), chunk: 1000)
        defer { ShareCopies.remove(copies) }
        #expect(try Data(contentsOf: copies[0]) == data)
    }

    /// Another window's share whose sheet is still open keeps its copies,
    /// also after an activity was cancelled back to the sheet. Once the
    /// sheet is gone they stay a while if something was done with them,
    /// and go at once if not, whichever of the sheet's handler and its
    /// dismissal comes first.
    @MainActor @Test func aNewShareLeavesAnotherSharesCopiesInUse() throws {
        let dir = try folder(["DSC5.HIF": bytes(10, seed: 1), "DSC6.HIF": bytes(10, seed: 2), "DSC8.HIF": bytes(10, seed: 3)])
        defer { try? FileManager.default.removeItem(at: dir) }
        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        let share = { (name: String, now: Date) in try ShareCopies.make([try self.file(name, in: dir)], in: dir, using: LocalFileSystem(), now: now) }
        let other = { (now: Date) in ShareCopies.remove(try share("DSC8.HIF", now)) }
        let saveToFiles = UIActivity.ActivityType("com.apple.CloudDocsUI.AddToiCloudDrive")
        let t = Date()
        for handlerFirst in [true, false] {
            // Used (Copy): kept a while, whatever other windows share.
            let first = try share("DSC5.HIF", t)
            defer { ShareCopies.remove(first) }
            let sheet = ShareCopies.Sheet(first)
            if handlerFirst {
                #expect(!sheet.activityEnded(saveToFiles, completed: false), "cancelled back to the open sheet")
            }
            try other(t)
            #expect(exists(first[0]), "the sheet is still open")
            if handlerFirst {
                #expect(sheet.activityEnded(.copyToPasteboard, completed: true))
                sheet.gone(now: t)
            } else {
                sheet.gone(now: t)
                #expect(exists(first[0]))
                _ = sheet.activityEnded(.copyToPasteboard, completed: true)
            }
            try other(t.addingTimeInterval(60))
            #expect(exists(first[0]), "kept a while after Copy (handler first: \(handlerFirst))")
            try other(t.addingTimeInterval(ShareCopies.keepUsed + 1))
            #expect(!exists(first[0]), "gone with a later share")

            // Closed with nothing chosen: gone once both have happened.
            let second = try share("DSC6.HIF", t)
            defer { ShareCopies.remove(second) }
            let closed = ShareCopies.Sheet(second)
            if handlerFirst {
                #expect(closed.activityEnded(nil, completed: false))
                #expect(exists(second[0]), "until the sheet is gone")
                closed.gone()
            } else {
                closed.gone()
                _ = closed.activityEnded(nil, completed: false)
            }
            #expect(!exists(second[0].deletingLastPathComponent()))
        }
        #expect(shareFolderIsEmpty())
    }

    /// A sheet says it closed once, however its handler and its dismissal
    /// come: a late handler of a sheet already gone never turns the
    /// viewer's keys back on under the next share's sheet.
    @MainActor @Test func aSheetSaysItClosedOnce() throws {
        let dir = try folder(["DSC5.HIF": bytes(10, seed: 1)])
        defer { try? FileManager.default.removeItem(at: dir) }
        for order in ["gone first", "handler first", "handler twice", "cancelled, then gone"] {
            let copies = try ShareCopies.make([try file("DSC5.HIF", in: dir)], in: dir, using: LocalFileSystem())
            defer { ShareCopies.remove(copies) }
            let sheet = ShareCopies.Sheet(copies)
            var closes = 0
            switch order {
            case "gone first":
                if sheet.gone() { closes += 1 }
                if sheet.activityEnded(.copyToPasteboard, completed: true) { closes += 1 }
            case "handler first":
                if sheet.activityEnded(.copyToPasteboard, completed: true) { closes += 1 }
                if sheet.gone() { closes += 1 }
            case "handler twice":
                if sheet.activityEnded(nil, completed: false) { closes += 1 }
                if sheet.activityEnded(nil, completed: false) { closes += 1 }
                if sheet.gone() { closes += 1 }
            default:
                // Save to Files cancelled back to the sheet, then the sheet
                // dismissed with no handler call: the copies count as used
                // (kept a while), and the close is told by the dismissal.
                if sheet.activityEnded(UIActivity.ActivityType("com.apple.CloudDocsUI.AddToiCloudDrive"), completed: false) { closes += 1 }
                #expect(closes == 0)
                if sheet.gone() { closes += 1 }
                #expect(FileManager.default.fileExists(atPath: copies[0].path), "kept a while")
            }
            #expect(closes == 1, "\(order)")
        }
    }

    /// Reads fail after the first chunk; anything but a read is a bug.
    private struct FailingReads: FileSystem {
        let real = LocalFileSystem()
        func names(in folder: URL) throws(FileSystemError) -> [String] {
            Issue.record("listed \(folder.lastPathComponent)"); return []
        }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
            Issue.record("looked up \(file.lastPathComponent)"); return try real.fingerprint(of: file)
        }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            if offset > 0 { throw FileSystemError(.read, name: file.lastPathComponent, code: 5) }
            return try real.read(file, offset: offset, length: length)
        }
    }

    @Test func aReadFailureMidCopyLeavesNoCopy() throws {
        let dir = try folder(["DSC7.ARW": bytes(5000, seed: 3)])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: FileSystemError.self) {
            try ShareCopies.make([try file("DSC7.ARW", in: dir)], in: dir, using: FailingReads(), chunk: 1000)
        }
        #expect(shareFolderIsEmpty())
        #expect(try Data(contentsOf: dir.appending(path: "DSC7.ARW")) == bytes(5000, seed: 3))
    }

    /// The copy runs on BlockingIO's threads, not Swift's cooperative pool.
    @Test func copiesOffTheCooperativePool() async throws {
        let dir = try folder(["DSC9.HIF": bytes(10, seed: 1)])
        defer { try? FileManager.default.removeItem(at: dir) }
        let fs = RecordingQueues()
        let copies = try await ShareCopies.copy([try file("DSC9.HIF", in: dir)], in: dir, using: fs).get()
        defer { ShareCopies.remove(copies) }
        #expect(fs.calls > 0 && fs.queues == ["photox.io.bulk"])
    }

    @Test func oddNamesAreRefused() throws {
        let dir = try folder([:])
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["..", "a/../../x.HIF"] {
            let bad = PhotoFile(fingerprint: FileFingerprint(name: name, size: 0, modificationTimeNanos: 0), role: .compressed)
            #expect(throws: ShareCopies.CopyError.self) { try ShareCopies.make([bad], in: dir, using: LocalFileSystem()) }
        }
        #expect(shareFolderIsEmpty())
    }

    @Test func removeOnlyDeletesInsideTheShareFolder() throws {
        let outside = try folder(["DSC3.HIF": bytes(10, seed: 1)])
        defer { try? FileManager.default.removeItem(at: outside) }
        ShareCopies.remove([outside.appending(path: "DSC3.HIF")])
        #expect(FileManager.default.fileExists(atPath: outside.appending(path: "DSC3.HIF").path))

        #expect(!ShareCopies.isInsideRoot(ShareCopies.root), "never the share folder itself")
        #expect(!ShareCopies.isInsideRoot(ShareCopies.root.deletingLastPathComponent().appending(path: "ShareX/a")))
        #expect(!ShareCopies.isInsideRoot(ShareCopies.root.appending(path: "../elsewhere")))
        #expect(ShareCopies.isInsideRoot(ShareCopies.root.appending(path: "x/DSC1.HIF")))
    }
}
