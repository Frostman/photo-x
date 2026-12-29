import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
@testable import PhotoXExport

/// Real files in scratch folders under the temp directory.
final class Scratch {
    let root: URL
    let source: URL
    let target: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "photox-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        source = root.appending(path: "100MSDCF", directoryHint: .isDirectory)
        target = root.appending(path: "Picks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// Writes `bytes` (a repeating pattern) to `name` in `folder`, dated
    /// `secondsAgo` before now; returns its file.
    @discardableResult
    func file(_ name: String, bytes: Int, in folder: URL? = nil, secondsAgo: Double = 3600, seed: UInt8 = 1) throws -> PhotoFile {
        let url = (folder ?? source).appending(path: name, directoryHint: .notDirectory)
        let data = Data((0 ..< bytes).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ Int(seed)) })
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -secondsAgo)], ofItemAtPath: url.path)
        let print = try LocalFileSystem().fingerprint(of: url)
        return PhotoFile(fingerprint: print, role: PhotoFile.Role(fileName: name) ?? .compressed)
    }

    func contents(_ name: String, in folder: URL? = nil) -> Data? {
        try? Data(contentsOf: (folder ?? target).appending(path: name, directoryHint: .notDirectory))
    }

    func names(in folder: URL? = nil) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: (folder ?? target).path)) ?? []).sorted()
    }
}

/// The plan for `files` (as `Scratch.file` returned them), grouped into
/// photos by name, with everything of each.
func plan(_ files: [PhotoFile], captureTimes: [String: CaptureTime] = [:]) -> ExportPlan {
    var photos: [Photo] = [], sidecars: [String: FileFingerprint] = [:]
    for file in files {
        let stem = String(file.name[..<file.name.lastIndex(of: ".")!])
        let id = Photo.id(folder: file.folder, stem: stem)
        if file.role == .sidecar { sidecars[id] = file.fingerprint; continue }
        let known = photos.firstIndex { $0.id == id }
        var photo = known.map { photos[$0] } ?? Photo(stem: stem, raw: file.role == .raw ? file : nil, compressed: file.role == .raw ? nil : file)
        if file.role == .raw { photo.raw = file } else { photo.compressed = file }
        if let known { photos[known] = photo } else { photos.append(photo) }
    }
    return ExportPlan(photos, kind: .both, sidecars: sidecars, captureTimes: captureTimes)
}

/// `target` read and compared as the page does it.
func check(_ plan: ExportPlan, _ target: URL, using fs: any FileSystem = LocalFileSystem()) throws -> TargetCheck {
    let reading = try Exporter.read(target, for: plan.items, using: fs)
    return TargetCheck(plan, listing: reading.listing, owners: reading.owners)
}

struct ExportPlanTests {
    func photo(_ stem: String, raw: Bool = true, compressed: Bool = true) -> Photo {
        func f(_ ext: String, _ size: Int64, _ role: PhotoFile.Role) -> PhotoFile {
            PhotoFile(fingerprint: FileFingerprint(name: stem + "." + ext, size: size, modificationTimeNanos: 1), role: role)
        }
        return Photo(stem: stem, raw: raw ? f("ARW", 100, .raw) : nil, compressed: compressed ? f("HIF", 10, .compressed) : nil)
    }

    @Test func eachKindAndTheSidecarsFoundOnDisk() {
        let photos = [photo("DSC00001"), photo("DSC00002", raw: false), photo("DSC00003", compressed: false)]
        let sidecars = ["dsc00001": FileFingerprint(name: "DSC00001.xmp", size: 1, modificationTimeNanos: 1),
                        "dsc00003": FileFingerprint(name: "DSC00003.xmp", size: 2, modificationTimeNanos: 1)]
        let both = ExportPlan(photos, kind: .both, sidecars: sidecars)
        #expect(both.files.map(\.name) == ["DSC00001.HIF", "DSC00001.ARW", "DSC00001.xmp", "DSC00002.HIF", "DSC00003.ARW", "DSC00003.xmp"])
        #expect(both.missingRAW == ["DSC00002"] && both.missingCompressed == ["DSC00003"])
        #expect(both.count(.compressed) == .init(files: 2, bytes: 20))
        #expect(both.count(.raw) == .init(files: 2, bytes: 200))
        #expect(both.count(.sidecar) == .init(files: 2, bytes: 3))
        #expect(both.total == .init(files: 6, bytes: 223))
        #expect(both.photosWithoutChosenImage.isEmpty)

        let hif = ExportPlan(photos, kind: .compressed, sidecars: sidecars)
        #expect(hif.files.map(\.name) == ["DSC00001.HIF", "DSC00001.xmp", "DSC00002.HIF"], "no sidecar without its image")
        #expect(hif.photosWithoutChosenImage == ["DSC00003"])
        #expect(ExportPlan(photos, kind: .raw, sidecars: [:]).files.map(\.name) == ["DSC00001.ARW", "DSC00003.ARW"])
        #expect(both.items.map(\.stem) == ["DSC00001", "DSC00002", "DSC00003"] && both.sameNamed.isEmpty)
        #expect(hif.items.map(\.stem) == ["DSC00001", "DSC00002"])
        #expect(hif.items[0].images.map(\.name) == ["DSC00001.ARW", "DSC00001.HIF"], "all its images, whatever the kind")
    }
}

struct TargetCheckTests {
    func f(_ name: String, _ size: Int64, _ seconds: Double) -> FileFingerprint {
        FileFingerprint(name: name, size: size, modificationTimeNanos: Int64(seconds * 1e9))
    }

    @Test func sameNameSizeAndTimeIsIdenticalOtherwiseItDiffers() {
        let planned = [f("DSC00001.HIF", 10, 100), f("DSC00002.HIF", 10, 100), f("DSC00003.HIF", 10, 100), f("DSC00004.HIF", 10, 100)]
            .map { PhotoFile(fingerprint: $0, role: .compressed) }
        let existing = Exporter.Listing(files: [f("dsc00001.hif", 10, 101.5),   // any case, within 2 s
                        f("DSC00002.HIF", 11, 100),     // other size
                        f("DSC00003.HIF", 10, 103),     // 3 s apart
                        f("notes.txt", 5, 200)], leftovers: [])
        let check = TargetCheck(plan(planned), listing: existing, owners: TargetOwners())
        #expect(check.existingFiles == 4 && check.existingBytes == 36 && check.newest == 200_000_000_000)
        #expect(check.identical == ["DSC00001.HIF"])
        #expect(check.differing.map(\.ours.name) == ["DSC00002.HIF", "DSC00003.HIF"])
        #expect(check.differing[0].theirs.size == 11)
        #expect(check.changed.map(\.stem) == ["DSC00002", "DSC00003"] && check.otherPhotos.isEmpty && check.asksTwice)
        #expect(check.files(.skip).map(\.name) == ["DSC00004.HIF"])
        #expect(check.files(.replaceChanged).map(\.name) == ["DSC00002.HIF", "DSC00003.HIF", "DSC00004.HIF"])
        #expect(TargetCheck(plan(planned), listing: .init(files: [], leftovers: []), owners: TargetOwners()).isEmpty)
        let left = TargetCheck(plan(planned), listing: existing, owners: TargetOwners(others: ["dsc00002"]))
        #expect(left.otherPhotos.map(\.stem) == ["DSC00002"] && left.differing.map(\.ours.name) == ["DSC00003.HIF"])
        #expect(left.files(.replaceChanged).map(\.name) == ["DSC00003.HIF", "DSC00004.HIF"], "another photo only with Replace All")
        #expect(left.files(.replaceAll).map(\.name) == ["DSC00002.HIF", "DSC00003.HIF", "DSC00004.HIF"])
    }
}

struct ExporterTests {
    let fs = LocalFileSystem()
    /// The page found nothing in the target.
    let empty = TargetCheck(plan([]), listing: .init(files: [], leftovers: []), owners: TargetOwners())

    @Test func copiesByteForByteKeepsTimesAndAnExportAgainFindsThemIdentical() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 10_000), try s.file("DSC00001.ARW", bytes: 25_000, seed: 3),
                     try s.file("DSC00001.xmp", bytes: 300, seed: 9), try s.file("DSC00002.HIF", bytes: 0)]
        var seen: [Exporter.Progress] = []
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs, chunk: 4096,
                                   progress: { seen.append($0) })
        #expect(outcome.failure == nil && !outcome.stopped)
        #expect(outcome.copied == 4 && outcome.bytes == 35_300 && outcome.kept.isEmpty)
        #expect(s.names() == ["DSC00001.ARW", "DSC00001.HIF", "DSC00001.xmp", "DSC00002.HIF"], "no temp files left")
        for file in files {
            #expect(s.contents(file.name) == s.contents(file.name, in: s.source))
            let copy = try fs.fingerprint(of: s.target.appending(path: file.name))
            #expect(TargetCheck.same(copy, file.fingerprint), "the copy keeps the original's time")
        }
        #expect(seen.last?.filesDone == 4 && seen.last?.bytesDone == 35_300 && seen.last?.current == nil)

        let again = try check(plan(files), s.target)
        #expect(again.identical.count == 4 && again.differing.isEmpty)
        let second = Exporter.run(plan(files), from: s.source, to: s.target, check: again, confirmed: again.conflicts, choice: .skip, read: fs, write: fs)
        #expect(second.copied == 0 && second.identical == 4)
    }

    /// The page read the target before Export was tapped: a file it found
    /// identical is looked at again. Gone since: copied. Changed since:
    /// left alone (never replaced unasked).
    @Test func anIdenticalFileGoneOrChangedSinceTheCheckIsLookedAtAgain() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 100), try s.file("DSC00002.HIF", bytes: 100), try s.file("DSC00003.HIF", bytes: 100)]
        let first = Exporter.run(plan(files), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs)
        #expect(first.copied == 3)
        let found = try check(plan(files), s.target)
        #expect(found.identical.count == 3)
        try FileManager.default.removeItem(at: s.target.appending(path: "DSC00001.HIF"))
        try s.file("DSC00002.HIF", bytes: 40, in: s.target, seed: 5)
        let theirs = s.contents("DSC00002.HIF")
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .skip, read: fs, write: fs)
        #expect(outcome.failure == nil && outcome.copied == 1 && outcome.identical == 1 && outcome.unconfirmed == ["DSC00002"])
        #expect(s.contents("DSC00001.HIF") == s.contents("DSC00001.HIF", in: s.source), "copied again")
        #expect(s.contents("DSC00002.HIF") == theirs, "kept as it is now")
        #expect(s.names() == ["DSC00001.HIF", "DSC00002.HIF", "DSC00003.HIF"])
    }

    /// A file found identical that changed since is left alone at once:
    /// it's never copied to a temp file, nor counted for space.
    @Test func anIdenticalFileChangedSinceIsNotCopiedOrCounted() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 100), try s.file("DSC00002.HIF", bytes: 100)]
        _ = Exporter.run(plan(files), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs)
        let found = try check(plan(files), s.target)
        try FileManager.default.removeItem(at: s.target.appending(path: "DSC00001.HIF"))
        try s.file("DSC00002.HIF", bytes: 40, in: s.target, seed: 5)
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .skip, read: fs, write: SmallDisk(free: 100))
        #expect(outcome.failure == nil && outcome.copied == 1 && outcome.unconfirmed == ["DSC00002"])
    }

    /// The target's file in another case is the same file.
    @Test func anIdenticalFileInAnotherCaseStaysIdentical() throws {
        let s = try Scratch()
        let a = try s.file("DSC00001.HIF", bytes: 100)
        try FileManager.default.copyItem(at: s.source.appending(path: "DSC00001.HIF"), to: s.target.appending(path: "dsc00001.hif"))
        let found = try check(plan([a]), s.target)
        #expect(found.identical.count == 1)
        let outcome = Exporter.run(plan([a]), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .skip, read: fs, write: fs)
        #expect(outcome.identical == 1 && outcome.copied == 0 && s.names() == ["dsc00001.hif"])
    }

    /// Looking at the files again stops on Stop, and a file that can't be
    /// looked at ends the export before anything is written.
    @Test func lookingAgainStopsOnStopAndOnAnError() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 100), try s.file("DSC00002.HIF", bytes: 100), try s.file("DSC00003.HIF", bytes: 100)]
        _ = Exporter.run(plan(files), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs)
        let found = try check(plan(files), s.target)
        let probe = Probe()
        let stopped = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .skip, read: fs, write: probe,
                                   shouldStop: { probe.lookups >= 1 })
        #expect(stopped.stopped && stopped.copied == 0)

        let failing = Probe(failing: "DSC00002.HIF")
        try FileManager.default.removeItem(at: s.target.appending(path: "DSC00001.HIF"))
        let failed = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .skip, read: fs, write: failing)
        #expect(failed.failure?.contains("Couldn't export") == true && failed.copied == 0)
        #expect(s.names() == ["DSC00002.HIF", "DSC00003.HIF"], "nothing written")
    }

    /// Of a photo that's there already, a sidecar that differs: kept, or
    /// replaced, and only that. Without a yes, not touched at all.
    @Test func aDifferentSidecarIsKeptOrReplacedAsChosen() throws {
        for (choice, confirmed) in [(ConflictChoice.skip, true), (.replaceChanged, true), (.replaceAll, true), (.replaceAll, false)] {
            let s = try Scratch()
            let files = [try s.file("DSC00001.HIF", bytes: 100), try s.file("DSC00001.xmp", bytes: 60), try s.file("DSC00002.HIF", bytes: 100)]
            _ = Exporter.run(plan(files), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs)
            try s.file("DSC00001.xmp", bytes: 50, in: s.target, seed: 7)
            let theirs = s.contents("DSC00001.xmp")
            let found = try check(plan(files), s.target)
            #expect(found.changed.map(\.overwritten) == [["DSC00001.xmp"]] && found.changed.map(\.removed) == [[]] && found.otherPhotos.isEmpty)
            let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: confirmed ? found.conflicts : [], choice: choice,
                                       read: fs, write: fs)
            let replaced = confirmed && choice != .skip
            #expect(outcome.replaced == (replaced ? 1 : 0) && outcome.copied == outcome.replaced && outcome.removed == 0)
            #expect(outcome.kept == (confirmed && !replaced ? ["DSC00001.xmp"] : []) && outcome.unconfirmed == (confirmed ? [] : ["DSC00001"]))
            #expect(s.contents("DSC00001.xmp") == (replaced ? s.contents("DSC00001.xmp", in: s.source) : theirs))
            #expect(s.names() == ["DSC00001.HIF", "DSC00001.xmp", "DSC00002.HIF"])
        }
    }

    /// What decides is what the rename went over: a link there (even one
    /// to nowhere) is replaced, as the folder sees it. Export itself never
    /// goes over one: what it is can't be told.
    @Test func aLinkReplacedCountsAsReplaced() throws {
        let s = try Scratch()
        let a = try s.file("DSC00001.HIF", bytes: 100)
        try FileManager.default.createSymbolicLink(atPath: s.target.appending(path: "DSC00001.HIF").path, withDestinationPath: "nowhere")
        let found = try check(plan([a]), s.target)
        #expect(found.otherPhotos.map(\.inTheWay) == [["DSC00001.HIF"]] && found.otherPhotos.first?.canReplace == false)
        let outcome = Exporter.run(plan([a]), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .replaceAll, read: fs, write: fs)
        #expect(outcome.copied == 0 && outcome.failure == nil && s.names() == ["DSC00001.HIF"])
        try fs.withExportFolder(s.target, from: s.source) { folder in
            let writer = try folder.begin("DSC00001.HIF", size: 0)
            try writer.finish(modificationTimeNanos: 0)
            #expect(try folder.commit("DSC00001.HIF", replacing: true) == .replaced)
        }
    }

    @Test func aFileThatTurnsUpIsNeverOverwritten() throws {
        let s = try Scratch()
        let a = try s.file("DSC00001.HIF", bytes: 100)
        // There, but the check didn't see it (a share's listing can miss it).
        try s.file("DSC00001.HIF", bytes: 40, in: s.target, seed: 5)
        let theirs = s.contents("DSC00001.HIF")
        let outcome = Exporter.run(plan([a]), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs)
        #expect(outcome.copied == 0 && outcome.unconfirmed == ["DSC00001"] && outcome.failure == nil)
        #expect(s.contents("DSC00001.HIF") == theirs)
        #expect(s.names() == ["DSC00001.HIF"], "its temp file is gone")
    }

    @Test func stopRemovesTheFileInHandAndKeepsTheDoneOnes() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 10_000), try s.file("DSC00002.HIF", bytes: 10_000), try s.file("DSC00003.HIF", bytes: 10_000)]
        var chunks = 0
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs, chunk: 4096,
                                   progress: { if $0.current != nil, $0.bytesDone > 0 { chunks += 1 } },
                                   shouldStop: { chunks >= 4 })
        #expect(outcome.stopped && outcome.copied == 1)
        #expect(s.names() == ["DSC00001.HIF"], "no half-written file, no temp file")
    }

    @Test func refusesTheFolderThePhotosAreIn() throws {
        let s = try Scratch()
        let a = try s.file("DSC00001.HIF", bytes: 10)
        let sameByOtherPath = s.root.appending(path: "Picks/../100MSDCF", directoryHint: .isDirectory)
        #expect(fs.isSameFolder(s.source, as: s.source) && fs.isSameFolder(sameByOtherPath, as: s.source))
        #expect(!fs.isSameFolder(s.target, as: s.source))
        let link = s.root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: s.source)
        #expect(fs.isSameFolder(link, as: s.source))
        // Nor into a folder anywhere inside it, however it's reached.
        let inside = s.source.appending(path: "Selects/Best", directoryHint: .isDirectory), beside = s.root.appending(path: "100MSDCF 2", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: beside, withIntermediateDirectories: true)
        let insideLink = s.root.appending(path: "inside")
        try FileManager.default.createSymbolicLink(at: insideLink, withDestinationURL: inside)
        #expect(!fs.isFolder(s.root, in: s.source) && !fs.isFolder(s.target, in: s.source) && !fs.isFolder(beside, in: s.source))
        #expect(!fs.isSameFolder(inside, as: s.source))
        for target in [s.source, sameByOtherPath, link, inside, insideLink, inside.deletingLastPathComponent(), link.appending(path: "Selects")] {
            #expect(fs.isFolder(target, in: s.source) && fs.isFolder(target, in: link), "\(target.path)")
            let outcome = Exporter.run(plan([a]), from: s.source, to: target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs)
            #expect(outcome.copied == 0 && outcome.failure?.contains("folder that’s open") == true)
        }
        #expect(s.names(in: s.source) == ["DSC00001.HIF", "Selects"] && s.names(in: inside) == [])
        // The folder it's in is fine, and so is one whose name only starts the same.
        for target in [s.root, beside] {
            #expect(Exporter.run(plan([a]), from: s.source, to: target, check: empty, confirmed: [], choice: .skip, read: fs, write: fs).copied == 1)
        }
    }

    @Test func leavesEverythingElseAloneEvenUnfinishedCopies() throws {
        let s = try Scratch()
        let a = try s.file("DSC00001.HIF", bytes: 10)
        // Another run's unfinished copy (maybe another device's, in flight).
        try s.file(".DSC00001.HIF.ab12cd34.photox-part", bytes: 5, in: s.target)
        try s.file(".hidden", bytes: 5, in: s.target)
        try s.file("notes.txt", bytes: 5, in: s.target)
        try FileManager.default.createDirectory(at: s.target.appending(path: "Sub"), withIntermediateDirectories: false)
        let listing = try Exporter.read(s.target, for: [], using: fs).listing
        #expect(listing.leftovers == [".DSC00001.HIF.ab12cd34.photox-part"])
        #expect(listing.files.map(\.name) == ["notes.txt"], "no hidden files, no folders")
        let outcome = Exporter.run(plan([a]), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs)
        #expect(outcome.copied == 1)
        #expect(s.names() == [".DSC00001.HIF.ab12cd34.photox-part", ".hidden", "DSC00001.HIF", "Sub", "notes.txt"])
    }

    @Test func aFolderWithThePhotosNameIsNeverReplaced() throws {
        let s = try Scratch()
        let a = try s.file("DSC00001.HIF", bytes: 10)
        try FileManager.default.createDirectory(at: s.target.appending(path: "DSC00001.HIF"), withIntermediateDirectories: false)
        let found = try check(plan([a]), s.target)
        #expect(found.otherPhotos.map(\.inTheWay) == [["DSC00001.HIF"]])
        for seen in [found, empty] {
            let outcome = Exporter.run(plan([a]), from: s.source, to: s.target, check: seen, confirmed: seen.conflicts, choice: .replaceAll, read: fs, write: fs)
            #expect(outcome.copied == 0 && outcome.leftOut + outcome.unconfirmed == ["DSC00001"] && outcome.failure == nil)
            #expect(s.names() == ["DSC00001.HIF"])
        }
    }

    @Test func aSidecarSavedAgainIsCopiedAsItIsNow() throws {
        let s = try Scratch()
        let image = try s.file("DSC00001.HIF", bytes: 10)
        let looked = try s.file("DSC00001.xmp", bytes: 100)
        try s.file("DSC00001.xmp", bytes: 120, seed: 4)   // a rating landed meanwhile
        let outcome = Exporter.run(plan([image, looked]), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs)
        #expect(outcome.copied == 2 && outcome.failure == nil)
        #expect(s.contents("DSC00001.xmp") == s.contents("DSC00001.xmp", in: s.source))
    }

    @Test func aReadErrorRemovesTheFileInHand() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 100), try s.file("DSC00002.HIF", bytes: 10_000)]
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: FailingReads(after: 2), write: fs, chunk: 4096)
        #expect(outcome.copied == 1 && outcome.failure?.contains("Couldn't export") == true)
        #expect(s.names() == ["DSC00001.HIF"], "no half-written file, no temp file")
    }

    @Test func stopBeforeTheFirstFileWritesNothing() throws {
        let s = try Scratch()
        let a = try s.file("DSC00001.HIF", bytes: 100)
        let outcome = Exporter.run(plan([a]), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs, shouldStop: { true })
        #expect(outcome.stopped && outcome.copied == 0 && s.names().isEmpty)
    }

    @Test func aChangedOriginalStopsTheExport() throws {
        let s = try Scratch()
        var a = try s.file("DSC00001.HIF", bytes: 10)
        a.fingerprint.size = 11
        let outcome = Exporter.run(plan([a]), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: fs)
        #expect(outcome.copied == 0 && outcome.failure?.contains("changed since the folder was opened") == true)
        #expect(s.names().isEmpty)
    }

    @Test func notEnoughSpaceStopsBeforeWriting() throws {
        let s = try Scratch()
        let a = try s.file("DSC00001.HIF", bytes: 100)
        let outcome = Exporter.run(plan([a]), from: s.source, to: s.target, check: empty, confirmed: empty.conflicts, choice: .skip, read: fs, write: SmallDisk(free: 50))
        #expect(outcome.copied == 0 && outcome.failure?.hasPrefix("Not enough space") == true)
        #expect(s.names().isEmpty)
    }

    @Test func onlyPlainNamesAndItsOwnTempFiles() throws {
        let s = try Scratch()
        #expect(ExportName.isPlain("DSC00001.HIF") && !ExportName.isPlain(".hidden") && !ExportName.isPlain("a/b"))
        #expect(!ExportName.isPlain("..") && !ExportName.isPlain("") && !ExportName.isPlain("a\u{1}b"))
        #expect(ExportName.isTemp(".DSC00001.HIF.ab12cd34.photox-part") && !ExportName.isTemp(".DSC00001.HIF.photox-part"))
        #expect(!ExportName.isTemp(".photox-part") && !ExportName.isTemp("DSC00001.HIF") && !ExportName.isTemp(".a.ABCDEFGH.photox-part"))
        #expect(ExportName.temp(for: "DSC00001.HIF", run: "ab12cd34") == ".DSC00001.HIF.ab12cd34.photox-part")
        #expect(ExportName.newRun().count == 8 && ExportName.isTemp(ExportName.temp(for: "x.HIF", run: ExportName.newRun())))
        try s.file("notes.txt", bytes: 5, in: s.target)
        try FileManager.default.createDirectory(at: s.target.appending(path: "Sub.xmp"), withIntermediateDirectories: false)
        try fs.withExportFolder(s.target, from: s.source) { folder in
            #expect(throws: FileSystemError.self) { _ = try folder.begin("../escape.HIF", size: 0) }
            #expect(throws: FileSystemError.self) { _ = try folder.begin(".hidden", size: 0) }
            #expect(throws: FileSystemError.self) { try folder.removeTemp(for: "../notes.txt") }
            #expect(throws: FileSystemError.self) { _ = try folder.commit("../x", replacing: true) }
            // Only a sidecar can be removed: never an image, a folder, or
            // anything outside.
            for name in ["notes.txt", "DSC00001.ARW", "../notes.xmp", ".hidden.xmp", "Sub.xmp"] {
                #expect(throws: FileSystemError.self) { try folder.removeSidecar(name) }
            }
            try folder.removeSidecar("DSC00009.xmp")   // already gone
        }
        #expect(s.names() == ["Sub.xmp", "notes.txt"] && s.names(in: s.root).sorted() == ["100MSDCF", "Picks"])
    }
}

/// The real file system with little free space.
struct SmallDisk: ExportFileSystem {
    let base = LocalFileSystem()
    let free: Int64
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
    func isSameFolder(_ target: URL, as source: URL) -> Bool { base.isSameFolder(target, as: source) }
    func isFolder(_ target: URL, in source: URL) -> Bool { base.isFolder(target, in: source) }
    func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T {
        try base.withExportFolder(target, from: source) { try body(Limited(inner: $0, free: free)) }
    }

    final class Limited: ExportFolder {
        let inner: any ExportFolder
        let free: Int64
        init(inner: any ExportFolder, free: Int64) { self.inner = inner; self.free = free }
        func availableBytes() throws -> Int64 { free }
        func begin(_ name: String, size: Int64) throws -> any ExportFileWriter { try inner.begin(name, size: size) }
        func commit(_ name: String, replacing: Bool) throws -> ExportCommit { try inner.commit(name, replacing: replacing) }
        func removeTemp(for name: String) throws { try inner.removeTemp(for: name) }
        func removeSidecar(_ name: String) throws { try inner.removeSidecar(name) }
        func sync() throws { try inner.sync() }
    }
}

/// The real file system, counting attribute lookups; one name's fail
/// (`removing` the file first), or its reads, or every listing after `listings`.
final class Probe: ExportFileSystem, @unchecked Sendable {
    let base = LocalFileSystem()
    let failing: String?
    let failingReads: String?
    let code: Int32
    let removing: Bool
    private let lock = NSLock()
    private var count = 0
    private var listings: Int
    /// Left out of the first listing, or of all.
    private var hiding: String?
    private let always: Bool
    init(failing: String? = nil, failingReads: String? = nil, code: Int32 = EIO, removing: Bool = false, listings: Int = .max,
         hiding: String? = nil, always: Bool = false) {
        self.hiding = hiding
        self.always = always
        self.failing = failing
        self.failingReads = failingReads
        self.code = code
        self.removing = removing
        self.listings = listings
    }
    var lookups: Int { lock.withLock { count } }
    private var done = (reads: 0, bytes: 0)
    var reads: Int { lock.withLock { done.reads } }
    var bytesRead: Int { lock.withLock { done.bytes } }
    func names(in folder: URL) throws(FileSystemError) -> [String] {
        let left = lock.withLock { listings -= 1; return listings }
        if left < 0 { throw FileSystemError(.list, name: folder.lastPathComponent, code: ENOENT) }
        let hidden = lock.withLock { defer { if !always { hiding = nil } }; return hiding }
        return try base.names(in: folder).filter { $0 != hidden }
    }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        lock.withLock { count += 1 }
        if file.lastPathComponent == failing {
            if removing { try? FileManager.default.removeItem(at: file) }
            throw FileSystemError(.attributes, name: file.lastPathComponent, code: code)
        }
        return try base.fingerprint(of: file)
    }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        if file.lastPathComponent == failingReads, removing { try? FileManager.default.removeItem(at: file) }
        if file.lastPathComponent == failingReads { throw FileSystemError(.read, name: file.lastPathComponent, code: code) }
        let data = try base.read(file, offset: offset, length: length)
        lock.withLock { done = (done.reads + 1, done.bytes + data.count) }
        return data
    }
    func isSameFolder(_ target: URL, as source: URL) -> Bool { base.isSameFolder(target, as: source) }
    func isFolder(_ target: URL, in source: URL) -> Bool { base.isFolder(target, in: source) }
    func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T {
        try base.withExportFolder(target, from: source, body)
    }
}

/// The real file system whose reads fail after `after` of them.
final class FailingReads: FileSystem, @unchecked Sendable {
    let base = LocalFileSystem()
    private var left: Int
    init(after: Int) { left = after }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        left -= 1
        if left < 0 { throw FileSystemError(.read, name: file.lastPathComponent, code: EIO) }
        return try base.read(file, offset: offset, length: length)
    }
}
