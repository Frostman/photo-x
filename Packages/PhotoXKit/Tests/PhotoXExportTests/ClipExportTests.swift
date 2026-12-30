import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import PhotoXTestSupport
import Testing
@testable import PhotoXExport

/// Exporting video clips: every file of a clip into one flat folder, clip by
/// clip, never two clips' files mixed. Synthetic clips only.
struct ClipExportTests {
    let fs = LocalFileSystem()

    /// One moment for every file: written seconds apart on a busy Mac, the
    /// same files would have different dates.
    static let now = Date()

    /// Writes clip `name`, recorded as `material`, in `root` as the camera
    /// lays it out (`flat`: side by side), each file dated `ago` seconds back.
    func clip(_ name: String = "C0001", material: Int, in root: URL, flat: Bool = false, proxy: Bool = true, rated: String? = nil, frames: Int = 60,
              describesItself: Bool = true, created: String = "2026-01-02T03:04:05-08:00", ago: Double = 5000) throws {
        var made = SyntheticClip(material: material, frames: frames, created: created)
        made.describesItself = describesItself
        var small = made
        small.width = 1920
        small.frames = frames / 2
        func write(_ folder: String, _ file: String, _ data: Data) throws {
            let into = flat ? root : root.appending(path: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
            let url = into.appending(path: file)
            try data.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Self.now.addingTimeInterval(-ago)], ofItemAtPath: url.path)
        }
        try write("CLIP", "\(name).MP4", made.mp4)
        try write("CLIP", "\(name)M01.XML", made.xml)
        try write("THMBNL", "\(name)T01.JPG", SyntheticClip.thumbnail(created: created))
        if proxy { try write("SUB", "\(name)S03.MP4", small.mp4) }
        if let rated { try write("CLIP", "\(name).xmp", Self.xmp(rated)) }
    }

    static func xmp(_ rating: String) -> Data {
        Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="\(rating)"/></rdf:RDF></x:xmpmeta>
        """.utf8)
    }

    /// The plan the app makes of a folder opened for its videos.
    func plan(_ root: URL) async throws -> ExportPlan {
        let index = try await Indexer.index(root, using: fs, clips: true)
        return ExportPlan(index.photos.map(\.photo), kind: .both,
                          sidecars: Dictionary(uniqueKeysWithValues: index.photos.compactMap { p in p.photo.sidecar.map { (p.id, $0.fingerprint) } }),
                          captureTimes: Dictionary(uniqueKeysWithValues: index.photos.compactMap { p in p.metadata?.captureTime.map { (p.id, $0) } }),
                          clipIDs: Dictionary(uniqueKeysWithValues: index.photos.compactMap { p in p.clip.flatMap { $0.idInFile ? $0.clipID : nil }.map { (p.id, $0) } }))
    }

    @discardableResult
    func export(_ plan: ExportPlan, _ s: Scratch, _ choice: ConflictChoice = .skip, from source: URL? = nil,
                shouldStop: () -> Bool = { false }) throws -> (TargetCheck, Exporter.Outcome) {
        let found = try check(plan, s.target)
        return (found, Exporter.run(plan, from: source ?? s.source, to: s.target, check: found, confirmed: found.conflicts, choice: choice, read: fs, write: fs,
                                    chunk: 4096, shouldStop: shouldStop))
    }

    func contents(_ folder: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! {
            if let data = try? Data(contentsOf: url) { out[url.lastPathComponent] = data }
        }
        return out
    }

    static let all = ["C0001.MP4", "C0001.xmp", "C0001M01.XML", "C0001S03.MP4", "C0001T01.JPG"]

    /// Everything goes, byte for byte, into one folder, and the folder that's
    /// open isn't touched. A second export finds it all there.
    @Test(arguments: [false, true]) func everyFileOfAClipGoesIntoOneFolder(flat: Bool) async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source, flat: flat, rated: "5")
        try clip("C0002", material: 2, in: s.source, flat: flat, proxy: false)
        let before = contents(s.source), plan = try await plan(s.source)
        #expect(plan.clips == 2 && plan.photos == 2 && plan.missingRAW.isEmpty && plan.missingCompressed.isEmpty)
        let (_, outcome) = try export(plan, s)
        #expect(outcome.failure == nil && outcome.copied == 8, "\(outcome)")
        #expect(contents(s.target) == before && contents(s.source) == before)
        #expect(s.names() == (Self.all + ["C0002.MP4", "C0002M01.XML", "C0002T01.JPG"]).sorted())
        #expect(await ExportCheck.run(outcome.expected, in: s.target, using: fs) == .done({ var r = ExportCheck.Report(); r.checked = 8; return r }()))
        let (found, again) = try export(plan, s)
        #expect(found.conflicts.isEmpty && found.identical.count == 8 && again.copied == 0 && again.identical == 8)
        // Only the rating changed since.
        try clip(material: 1, in: s.source, flat: flat, rated: "1", ago: 10)
        let changed = try await self.plan(s.source)
        let (one, updated) = try export(changed, s, .replaceChanged)
        #expect(one.onlySidecarsDiffer && one.sidecarPairs.map(\.stem) == ["C0001"], "\(one.conflicts)")
        #expect(updated.copied == 1 && updated.updatedSidecars == 1 && s.contents("C0001.xmp") == contents(s.source)["C0001.xmp"])
    }

    /// Two cards' `C0001`, of one size to the byte: what's there, what
    /// Replace All leaves (nil: it can't).
    static let mixes: [(theirProxy: Bool, theirRating: String?, ourProxy: Bool, ourRating: String?, replaced: [String]?)] = [
        (true, "5", true, "1", all),
        (true, "5", true, nil, all.filter { $0 != "C0001.xmp" }),
        (false, "5", true, "1", all),
        (false, nil, false, "1", all.filter { $0 != "C0001S03.MP4" }),
        // Their proxy has nothing of ours to go over it.
        (true, "5", false, "1", nil),
    ]

    @Test(arguments: mixes.indices, ConflictChoice.allCases) func twoCardsClipsAreNeverMixed(_ mix: Int, choice: ConflictChoice) async throws {
        let mix = Self.mixes[mix], s = try Scratch()
        try clip(material: 1, in: s.target, flat: true, proxy: mix.theirProxy, rated: mix.theirRating)
        try clip(material: 2, in: s.source, proxy: mix.ourProxy, rated: mix.ourRating)
        let theirs = contents(s.target), ours = contents(s.source)
        #expect(theirs["C0001.MP4"]?.count == ours["C0001.MP4"]?.count)
        let (found, outcome) = try export(try await plan(s.source), s, choice)
        #expect(found.conflicts.map(\.kind) == [.otherPhoto] && found.conflicts[0].canReplace == (mix.replaced != nil))
        if choice == .replaceAll, let left = mix.replaced {
            #expect(s.names() == left && contents(s.target) == ours, "\(outcome)")
            #expect(outcome.removed == (mix.theirRating != nil && mix.ourRating == nil ? 1 : 0))
        } else {
            #expect(contents(s.target) == theirs && outcome.copied == 0 && outcome.leftOut == ["C0001"])
        }
        #expect(contents(s.source) == ours)
    }

    /// A drive that shifts dates: the ID says it's the same clip, and every
    /// file of it is there already.
    @Test func anotherDateIsTheSameClip() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source)
        try clip(material: 1, in: s.target, flat: true, ago: 99_000)
        let (found, outcome) = try export(try await plan(s.source), s)
        #expect(found.conflicts.isEmpty && found.identical.count == 4 && outcome.copied == 0, "\(found.conflicts)")
        // Its rating, dated otherwise too, is still asked about.
        try clip(material: 1, in: s.source, rated: "5")
        try clip(material: 1, in: s.target, flat: true, rated: "1", ago: 99_000)
        #expect(try check(try await plan(s.source), s.target).onlySidecarsDiffer)
    }

    /// Without an ID in the MP4 (another app rewrote it): size and start
    /// time, or date; anything less is another clip.
    @Test func withoutAnID() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source, proxy: false, describesItself: false)
        let plan = try await plan(s.source)
        #expect(plan.items[0].clipID == nil)
        try clip(material: 1, in: s.target, flat: true, proxy: false, describesItself: false)
        #expect(try check(plan, s.target).conflicts.isEmpty, "the same date")
        try clip(material: 1, in: s.target, flat: true, proxy: false, describesItself: false, ago: 99_000)
        #expect(try check(plan, s.target).conflicts.map(\.kind) == [.otherPhoto], "nothing shows it's the same")
        try clip(material: 1, in: s.target, flat: true, proxy: false, frames: 62, describesItself: false)
        #expect(try check(plan, s.target).conflicts.map(\.kind) == [.otherPhoto])
    }

    /// The clip is there, its proxy is not: only that goes. A different file
    /// in the proxy's place is asked about, and the clip isn't touched.
    @Test func whatsMissingOfAClipIsAdded() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source, rated: "4")
        let plan = try await plan(s.source)
        try export(plan, s)
        try FileManager.default.removeItem(at: s.target.appending(path: "C0001S03.MP4"))
        #expect(try export(plan, s).1.copied == 1 && s.names() == Self.all)
        try Data("not a proxy".utf8).write(to: s.target.appending(path: "C0001S03.MP4"))
        let (found, outcome) = try export(plan, s, .replaceChanged)
        #expect(found.conflicts.map(\.overwritten) == [["C0001S03.MP4"]] && !found.onlySidecarsDiffer && !found.conflicts[0].replacesImage)
        #expect(outcome.replaced == 1 && outcome.updatedSidecars == 0 && outcome.removed == 0 && contents(s.target) == contents(s.source))
    }

    /// A photo that has the clip's name, or a side file's.
    @Test func photosWithAClipsNames() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source, proxy: false, rated: "4")
        let plan = try await plan(s.source)
        try s.file("C0001.JPG", bytes: 50, in: s.target)
        let there = contents(s.target)
        let (found, outcome) = try export(plan, s, .replaceAll)
        #expect(found.conflicts.map(\.canReplace) == [false] && outcome.copied == 0 && contents(s.target) == there)
        try FileManager.default.removeItem(at: s.target.appending(path: "C0001.JPG"))
        // Somebody's photo where the clip's thumbnail goes: never gone over unasked.
        try s.file("C0001T01.JPG", bytes: 50, in: s.target)
        #expect(try export(plan, s).1.copied == 0 && s.contents("C0001T01.JPG")?.count == 50)
        // In an export of photos it's just a photo.
        let photo = try s.file("C0001T01.JPG", bytes: 50)
        #expect(try check(PhotoXExportTests.plan([photo]), s.target).conflicts.isEmpty)
    }

    /// Two folders' clips in one export, or a photo and a clip of one name:
    /// neither goes.
    @Test func sameNamesWithinOneExport() throws {
        func file(_ name: String, _ role: PhotoFile.Role, _ folder: String) -> PhotoFile {
            PhotoFile(fingerprint: FileFingerprint(name: name, size: 1, modificationTimeNanos: 1), role: role, folder: folder)
        }
        func video(_ folder: String) -> Photo {
            Photo(stem: "C0001", clip: Clip(main: file("C0001.MP4", .video, folder), thumbnail: file("C0001T01.JPG", .clipThumbnail, folder)))
        }
        let photo = Photo(stem: "C0001T01", compressed: file("C0001T01.JPG", .compressed, "DCIM"))
        // Its RAW alone too: they'd share a sidecar's name.
        let raw = Photo(stem: "C0001T01", raw: file("C0001T01.ARW", .raw, "DCIM"))
        #expect(ExportPlan([video("A"), raw], kind: .both, sidecars: [:]).sameNamed.count == 2)
        #expect(ExportPlan([video("A"), video("B")], kind: .both, sidecars: [:]).sameNamed.count == 2)
        #expect(ExportPlan([video("A"), photo], kind: .both, sidecars: [:]).sameNamed.count == 2)
        #expect(ExportPlan([video("A")], kind: .compressed, sidecars: [:]).items.map(\.files.count) == [2], "always all of a clip")
    }

    /// Stop in the middle of a file leaves nothing of the clip in hand, the
    /// files of it already written included.
    @Test(arguments: ["C0002.MP4", "C0002S03.MP4", "C0002M01.XML"]) func stopLeavesNothingHalfDone(during name: String) async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source)
        try clip("C0002", material: 2, in: s.source)
        let plan = try await plan(s.source)
        var there = false, seenHalf = false
        let outcome = Exporter.run(plan, from: s.source, to: s.target, check: try check(plan, s.target), confirmed: [], choice: .skip, read: fs, write: fs, chunk: 1024,
                                   progress: { p in
            guard p.current == name else { return }
            there = true
            seenHalf = seenHalf || s.names().contains { $0.hasSuffix(".photox-part") }
        }, shouldStop: { there && seenHalf })
        #expect(there && seenHalf && outcome.stopped && outcome.copied == 4)
        #expect(s.names() == ["C0001.MP4", "C0001M01.XML", "C0001S03.MP4", "C0001T01.JPG"], "\(s.names())")
    }

    /// Ratings under a side file's name, or `C0001.MP4.xmp`, belong to what's
    /// there: ours never lands beside one, and Replace takes them out.
    @Test(arguments: [["C0001T01.xmp"], ["C0001S03.xmp"], ["C0001S03.MP4.xmp"], ["C0001.MP4.xmp"], ["c0001.xmp"], ["C0001M01.xmp"],
                      ["C0001S03.MP4", "C0001S03.xmp"], ["c0001t01.jpg", "c0001t01.xmp"]])
    func aRatingUnderASideFilesNameIsNeverLeftBesideOurs(there: [String]) async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source)
        for name in there { try s.file(name, bytes: 40, in: s.target) }
        let before = contents(s.target), plan = try await plan(s.source)
        let (found, skipped) = try export(plan, s)
        #expect(found.conflicts.map(\.kind) == [.otherPhoto] && skipped.copied == 0 && contents(s.target) == before)
        let (_, outcome) = try export(plan, s, .replaceAll)
        #expect(outcome.copied == 4 && outcome.removed == 1, "\(outcome)")
        #expect(s.names().map { $0.lowercased() } == Self.all.filter { $0 != "C0001.xmp" }.map { $0.lowercased() })
    }

    /// A photo called like the clip's thumbnail, with its own RAW: it isn't
    /// replaced, and its rating stays.
    @Test func aPhotoUnderASideFilesNameKeepsItsRating() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source)
        try s.file("C0001T01.ARW", bytes: 40, in: s.target)
        try s.file("C0001T01.xmp", bytes: 40, in: s.target)
        let before = contents(s.target)
        let (found, outcome) = try export(try await plan(s.source), s, .replaceAll)
        #expect(found.conflicts.map(\.canReplace) == [false] && outcome.copied == 0 && contents(s.target) == before)
    }

    /// Names in another case on the other side are the same names.
    @Test func anotherCase() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source, rated: "4")
        let plan = try await plan(s.source)
        try clip("c0001", material: 1, in: s.target, flat: true, rated: "4")
        #expect(try check(plan, s.target).conflicts.isEmpty)
        try clip("c0001", material: 2, in: s.target, flat: true, rated: "1")
        let (found, outcome) = try export(plan, s, .replaceAll)
        #expect(found.conflicts.map(\.kind) == [.otherPhoto] && outcome.failure == nil && s.names().count == 5, "\(outcome) \(s.names())")
        #expect(s.contents(try #require(s.names().first { $0.lowercased() == "c0001.mp4" })) == contents(s.source)["C0001.MP4"])
    }

    /// A clip whose name looks like another's proxy, both exported: each is
    /// its own.
    @Test func aClipNamedLikeAProxy() async throws {
        let s = try Scratch()
        func file(_ name: String, _ role: PhotoFile.Role) throws -> PhotoFile {
            var f = try s.file(name, bytes: 300, seed: UInt8(name.count))
            f.role = role
            return f
        }
        let plan = ExportPlan([Photo(stem: "C0001", clip: Clip(main: try file("C0001.MP4", .video))),
                               Photo(stem: "C0001S03", clip: Clip(main: try file("C0001S03.MP4", .video)))], kind: .both, sidecars: [:])
        #expect(plan.sameNamed.isEmpty)
        #expect(try export(plan, s).1.copied == 2 && check(plan, s.target).conflicts.isEmpty)
    }

    /// Another clip's file lands while ours is being written: ours isn't put
    /// beside it.
    @Test func aFileThatArrivesMeanwhile() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source)
        let plan = try await plan(s.source)
        var landed = false
        let outcome = Exporter.run(plan, from: s.source, to: s.target, check: try check(plan, s.target), confirmed: [], choice: .skip, read: fs, write: fs,
                                   chunk: 4096, relist: .zero, progress: { p in
            guard !landed, p.current == "C0001S03.MP4" else { return }
            landed = true
            _ = try? s.file("C0001T01.xmp", bytes: 9, in: s.target)
        })
        #expect(landed && outcome.unconfirmed == ["C0001"] && s.names() == ["C0001T01.xmp"], "\(outcome)")
    }

    /// A description without an ID: the start time and size stand in, and a
    /// different date is asked about.
    @Test func aStartTimeWithoutAnID() async throws {
        let s = try Scratch()
        func write(_ url: URL, _ ago: Double, _ created: String = "2026-01-02T03:04:05-08:00") throws {
            var made = SyntheticClip(material: 1, frames: 60, created: created)
            made.id = ""
            try made.mp4.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Self.now.addingTimeInterval(-ago)], ofItemAtPath: url.path)
        }
        let ours = s.source.appending(path: "C0001.MP4"), theirs = s.target.appending(path: "C0001.MP4")
        try write(ours, 5000)
        let plan = try await plan(s.source)
        #expect(plan.items[0].clipID == nil && plan.items[0].captureTime != nil)
        try write(theirs, 5000)
        #expect(try check(plan, s.target).conflicts.isEmpty)
        try write(theirs, 90_000)
        #expect(try check(plan, s.target).conflicts.map(\.kind) == [.changed])
        try write(theirs, 5000, "2026-01-02T03:04:09-08:00")
        #expect(try check(plan, s.target).conflicts.map(\.kind) == [.otherPhoto])
        // The check afterwards has nothing to compare but size and date: no false alarm.
        try FileManager.default.removeItem(at: theirs)
        let (_, outcome) = try export(plan, s)
        #expect(await ExportCheck.run(outcome.expected, in: s.target, using: fs) == .done({ var r = ExportCheck.Report(); r.checked = 1; return r }()))
    }

    /// An ID that can't be read because the share dropped is an error, not
    /// an answer; one that's locked leaves the clip to size and date.
    @Test func anUnreadableID() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source)
        let plan = try await plan(s.source)
        try export(plan, s)
        #expect(throws: FileSystemError.self) { _ = try check(plan, s.target, using: Probe(failingReads: "C0001.MP4")) }
        #expect(try check(plan, s.target, using: Probe(failingReads: "C0001.MP4", code: EACCES)).conflicts.isEmpty)
    }

    /// Photos and clips in one export.
    @Test func photosAndClipsTogether() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source, flat: true, rated: "2")
        try s.file("DSC00001.HIF", bytes: 70)
        try s.file("DSC00001.ARW", bytes: 90)
        let plan = try await plan(s.source)
        #expect(plan.photos == 2 && plan.clips == 1)
        #expect(try export(plan, s).1.copied == 7 && contents(s.target) == contents(s.source))
        #expect(try check(plan, s.target).conflicts.isEmpty)
        // Somebody's video beside a photo that's replaced keeps its rating.
        try s.file("DSC00001.MP4", bytes: 30, in: s.target)
        try s.file("DSC00001.MP4.xmp", bytes: 30, in: s.target)
        #expect(TargetNames(plan.items).stem("DSC00001.MP4.xmp") == "dsc00001.mp4")
        try s.file("DSC00001.ARW", bytes: 90, in: s.target, seed: 9)
        _ = try export(plan, s, .replaceAll)
        #expect(s.names().contains("DSC00001.MP4.xmp"))
    }

    /// Never into the opened folder or its `CLIP`, `SUB` or any other.
    @Test func neverIntoTheCard() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source)
        let plan = try await plan(s.source), before = contents(s.source)
        let empty = TargetCheck(plan, listing: .init(files: [], leftovers: []), owners: TargetOwners())
        for inside in ["", "CLIP", "SUB", "THMBNL"] {
            let target = inside.isEmpty ? s.source : s.source.appending(path: inside)
            let outcome = Exporter.run(plan, from: s.source, to: target, check: empty, confirmed: [], choice: .replaceAll, read: fs, write: fs)
            #expect(outcome.copied == 0 && outcome.failure?.contains("folder that’s open") == true)
        }
        #expect(contents(s.source) == before)
    }

    /// The check afterwards reads the videos' own ID.
    @Test func theCheckSeesAnotherClipUnderTheName() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source)
        let (_, outcome) = try export(try await plan(s.source), s)
        try clip(material: 9, in: s.target, flat: true)
        guard case .done(let report) = await ExportCheck.run(outcome.expected, in: s.target, using: fs) else {
            Issue.record("not done")
            return
        }
        #expect(report.wrongImage.sorted() == ["C0001.MP4", "C0001S03.MP4"], "\(report)")
    }

    /// A drive whose format can't hold a file: said before anything is copied.
    @Test func aFileTooBigForTheDrive() async throws {
        let s = try Scratch()
        try clip(material: 1, in: s.source)
        let plan = try await plan(s.source)
        let outcome = Exporter.run(plan, from: s.source, to: s.target, check: try check(plan, s.target), confirmed: [], choice: .skip, read: fs, write: SmallFiles())
        #expect(outcome.copied == 0 && s.names().isEmpty && outcome.failure?.contains("C0001.MP4 is") == true, "\(outcome)")
    }

    /// Two cards' C0001 in one folder: the second keeps its files together
    /// under a name with its start time, and is found there the next time.
    @Test func keepBothRenamesAWholeClip() async throws {
        let s = try Scratch()
        let other = s.root.appending(path: "Other", directoryHint: .isDirectory)
        try clip(material: 1, in: other, created: "2026-01-01T10:00:00-08:00")
        _ = try export(try await plan(other), s, from: other)
        try clip(material: 2, in: s.source, rated: "4")
        let before = s.names()
        func named(_ keepingBoth: Bool) async throws -> (ExportPlan, ExportNaming, TargetCheck) {
            let index = try await Indexer.index(s.source, using: fs, clips: true), photos = index.photos.map(\.photo)
            let sidecars = Dictionary(uniqueKeysWithValues: index.photos.compactMap { p in p.photo.sidecar.map { (p.id, $0.fingerprint) } })
            let times = Dictionary(uniqueKeysWithValues: index.photos.compactMap { p in p.metadata?.captureTime.map { (p.id, $0) } })
            let ids = Dictionary(uniqueKeysWithValues: index.photos.compactMap { p in p.clip?.clipID.map { (p.id, $0) } })
            let all = ExportPlan(photos, kind: .both, sidecars: sidecars, captureTimes: times, clipIDs: ids)
            let reading = try Exporter.read(s.target, for: ExportNaming.candidates(all.items), using: fs)
            let naming = ExportNaming(all.items, shared: SharedNames(photos, captureTimes: times), owners: reading.owners, suffixes: true, keepingBoth: keepingBoth)
            let plan = ExportPlan(photos, kind: .both, sidecars: sidecars, captureTimes: times, clipIDs: ids, names: naming.names)
            return (plan, naming, TargetCheck(plan, listing: reading.listing, owners: reading.owners))
        }
        #expect(try await named(false).1.keepBoth.values.sorted() == ["C0001-030405"])
        let (plan, _, check) = try await named(true)
        let outcome = Exporter.run(plan, from: s.source, to: s.target, check: check, confirmed: [], choice: .skip, read: fs, write: fs)
        #expect(outcome.copied == 5 && outcome.failure == nil)
        #expect(Set(s.names()).subtracting(before) == ["C0001-030405.MP4", "C0001-030405S03.MP4", "C0001-030405M01.XML", "C0001-030405T01.JPG", "C0001-030405.xmp"])
        let again = try await named(false)
        #expect(again.2.conflicts.isEmpty && again.2.files(.skip).isEmpty && again.1.alreadyNamed.count == 1)
        // The folder opened for its videos shows two clips, each with its own files.
        let opened = try await Indexer.index(s.target, using: fs, clips: true)
        #expect(opened.photos.map(\.photo.stem) == ["C0001", "C0001-030405"] && opened.photos.allSatisfy { $0.photo.clip?.proxy != nil && $0.photo.clip?.thumbnail != nil })
    }
}

/// A drive that holds files of up to 1,000 bytes.
private struct SmallFiles: ExportFileSystem {
    let base = LocalFileSystem()
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
    func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? { try base.volumeIdentity(of: folder) }
    func isFolder(_ url: URL) -> Bool { base.isFolder(url) }
    func isSameFolder(_ target: URL, as source: URL) -> Bool { base.isSameFolder(target, as: source) }
    func isFolder(_ target: URL, in source: URL) -> Bool { base.isFolder(target, in: source) }
    func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T {
        try base.withExportFolder(target, from: source) { try body(Folder(base: $0)) }
    }

    private final class Folder: ExportFolder {
        let base: any ExportFolder
        init(base: any ExportFolder) { self.base = base }
        var largestFile: Int64? { 1000 }
        func availableBytes() throws -> Int64 { try base.availableBytes() }
        func begin(_ name: String, size: Int64) throws -> any ExportFileWriter { try base.begin(name, size: size) }
        func commit(_ name: String, replacing: Bool) throws -> ExportCommit { try base.commit(name, replacing: replacing) }
        func removeTemp(for name: String) throws { try base.removeTemp(for: name) }
        func removeSidecar(_ name: String) throws { try base.removeSidecar(name) }
        func sync() throws { try base.sync() }
    }
}
