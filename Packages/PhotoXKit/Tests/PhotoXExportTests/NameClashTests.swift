import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
@testable import PhotoXExport

/// Two photos that share a name (two cameras, a counter that started over):
/// their files are never mixed in the target, and a photo never ends up
/// with a sidecar that isn't its own. Photo A is there; photo B, from the
/// shoot, is exported. Synthetic files only.
struct NameClashTests {
    let fs = LocalFileSystem()

    static func time(second: Int, digits: String? = "120") -> CaptureTime {
        CaptureTime(year: 2026, month: 3, day: 4, hour: 5, minute: 6, second: second, subsecondDigits: digits)
    }

    /// An image PhotoX can read a capture time from: a TIFF (as an ARW is)
    /// with only that, padded to `bytes`. nil: no capture time.
    static func image(_ time: CaptureTime?, bytes: Int, seed: UInt8 = 1) -> Data {
        var d = Data("II".utf8)
        func u16(_ v: Int) { d.append(contentsOf: [UInt8(v & 255), UInt8(v >> 8 & 255)]) }
        func u32(_ v: Int) { u16(v & 0xFFFF); u16(v >> 16) }
        u16(42); u32(8)
        if let time {
            u16(1); u16(0x8769); u16(4); u32(1); u32(26); u32(0)          // IFD0 at 8: the EXIF IFD at 26
            let digits = time.subsecondDigits
            u16(digits == nil ? 1 : 2)
            u16(0x9003); u16(2); u32(20); u32(60)                         // DateTimeOriginal at 60
            if let digits { u16(0x9291); u16(2); u32(4); d.append(contentsOf: Array(digits.utf8.prefix(3)) + [0]) }
            u32(0)
            d.append(Data(count: 60 - d.count))
            d.append(Data(String(format: "%04d:%02d:%02d %02d:%02d:%02d", time.year, time.month, time.day, time.hour, time.minute, time.second).utf8))
            d.append(0)
        } else {
            u16(0); u32(0)
        }
        precondition(d.count <= bytes)
        d.append(Data(repeating: seed, count: bytes - d.count))
        return d
    }

    @discardableResult
    func photo(_ s: Scratch, _ name: String, _ time: CaptureTime?, bytes: Int = 200, in folder: URL? = nil, secondsAgo: Double = 3600,
               seed: UInt8 = 1) throws -> PhotoFile {
        let url = (folder ?? s.source).appending(path: name, directoryHint: .notDirectory)
        try Self.image(time, bytes: bytes, seed: seed).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -secondsAgo)], ofItemAtPath: url.path)
        return PhotoFile(fingerprint: try fs.fingerprint(of: url), role: try #require(PhotoFile.Role(fileName: name)))
    }

    /// Every file in the target and its bytes.
    func contents(_ s: Scratch) -> [String: Data] {
        Dictionary(uniqueKeysWithValues: s.names().map { ($0, s.contents($0) ?? Data()) })
    }

    /// Another photo's RAW arrives while ours, a HIF, is being written: the
    /// HIF doesn't go beside it.
    @Test func aPhotoThatArrivesWhileItsNamesakeIsWritten() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 5000), try s.file("DSC00001.xmp", bytes: 30), try s.file("DSC00002.HIF", bytes: 50)]
        var last: Exporter.Progress?
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: try check(plan(files), s.target), confirmed: [], choice: .skip, read: fs, write: fs,
                                   chunk: 1000, relist: .zero, progress: { p in
            last = p
            if p.current == "DSC00001.HIF", p.bytesDone == 2000 { _ = try? s.file("DSC00001.ARW", bytes: 40, in: s.target, seed: 9) }
        })
        #expect(outcome.unconfirmed == ["DSC00001"] && outcome.copied == 1 && s.names() == ["DSC00001.ARW", "DSC00002.HIF"])
        #expect(last?.filesDone == last?.filesTotal && last?.bytesDone == last?.bytesTotal)
    }

    /// Reads the target, then exports with `choice` for what was found.
    func export(_ s: Scratch, _ plan: ExportPlan, _ choice: ConflictChoice = .skip) throws -> (TargetCheck, Exporter.Outcome) {
        let found = try check(plan, s.target)
        return (found, Exporter.run(plan, from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: choice, read: fs, write: fs))
    }

    /// Of photo A's names there, B's whole photo, which kind is exported,
    /// and what Replace All leaves (nil: it can't replace A).
    static let mixes: [([String], [String], ExportKind, [String]?)] = [
        (["DSC00001.ARW"], ["DSC00001.HIF", "DSC00001.ARW", "DSC00001.xmp"], .both, ["DSC00001.ARW", "DSC00001.HIF", "DSC00001.xmp"]),
        (["DSC00001.ARW", "DSC00001.xmp"], ["DSC00001.HIF", "DSC00001.ARW", "DSC00001.xmp"], .both, ["DSC00001.ARW", "DSC00001.HIF", "DSC00001.xmp"]),
        // B unrated: A's sidecar goes with A.
        (["DSC00001.ARW", "DSC00001.xmp"], ["DSC00001.HIF", "DSC00001.ARW"], .both, ["DSC00001.ARW", "DSC00001.HIF"]),
        (["DSC00001.ARW", "DSC00001.xmp", "DSC00001.ARW.xmp"], ["DSC00001.ARW"], .both, ["DSC00001.ARW"]),
        (["DSC00001.xmp"], ["DSC00001.HIF"], .both, ["DSC00001.HIF"]),
        (["DSC00001.xmp"], ["DSC00001.HIF", "DSC00001.xmp"], .both, ["DSC00001.HIF", "DSC00001.xmp"]),
        (["dsc00001.arw", "dsc00001.xmp"], ["DSC00001.ARW", "DSC00001.xmp"], .both, ["dsc00001.arw", "dsc00001.xmp"]),
        // Only one kind exported: B's other image goes too, over A's.
        (["DSC00001.ARW", "DSC00001.HIF"], ["DSC00001.HIF", "DSC00001.ARW", "DSC00001.xmp"], .compressed, ["DSC00001.ARW", "DSC00001.HIF", "DSC00001.xmp"]),
        (["DSC00001.ARW"], ["DSC00001.HIF", "DSC00001.ARW"], .compressed, ["DSC00001.ARW", "DSC00001.HIF"]),
        // An image or anything else of A's that B has nothing to put over.
        (["DSC00001.ARW"], ["DSC00001.HIF", "DSC00001.xmp"], .both, nil),
        (["DSC00001.JPG"], ["DSC00001.ARW", "DSC00001.xmp"], .both, nil),
        (["DSC00001.ARW", "DSC00001.HIF", "DSC00001.xmp"], ["DSC00001.ARW"], .both, nil),
        (["DSC00001.WAV"], ["DSC00001.HIF"], .both, nil),
        (["DSC00001.HIF", "DSC00001.WAV"], ["DSC00001.HIF"], .both, nil),
    ]

    /// Whatever A has there and B has here, and whatever is chosen: the
    /// target is as it was, or all of it is B's. Never a mix, never A's
    /// sidecar beside B's photo, never B's sidecar without B's photo.
    @Test(arguments: mixes.indices, ConflictChoice.allCases)
    func twoPhotosAreNeverMixed(_ mix: Int, choice: ConflictChoice) throws {
        let (there, ours, kind, replaced) = Self.mixes[mix]
        for known in [true, false] {
            for confirmed in [true, false] {
                let s = try Scratch()
                func add(_ name: String, _ second: Int, in folder: URL, _ ago: Double, _ seed: UInt8, bytes: Int) throws -> PhotoFile {
                    PhotoFile.Role(fileName: name)?.isImage == true
                        ? try photo(s, name, known ? Self.time(second: second) : nil, bytes: bytes, in: folder, secondsAgo: ago, seed: seed)
                        : try s.file(name, bytes: bytes, in: folder, secondsAgo: ago, seed: seed)
                }
                for name in there { _ = try add(name, 1, in: s.target, 9000, 7, bytes: 190) }
                try s.file("DSC00002.HIF", bytes: 10, in: s.target)   // another photo entirely
                let files = try ours.map { try add($0, 2, in: s.source, 3600, 1, bytes: 200) }
                let raw = files.first { $0.role == .raw }, hif = files.first { $0.role == .compressed }
                let exported = ExportPlan([Photo(stem: "DSC00001", raw: raw, compressed: hif)], kind: kind,
                                          sidecars: files.first { $0.role == .sidecar }.map { ["dsc00001": $0.fingerprint] } ?? [:],
                                          captureTimes: known ? ["dsc00001": Self.time(second: 2)] : [:])
                let before = contents(s)
                let found = try check(exported, s.target)
                #expect(found.conflicts.map(\.kind) == [.otherPhoto] && found.identical.isEmpty && found.differing.isEmpty && found.asksTwice)
                #expect(found.conflicts.first?.canReplace == (replaced != nil))
                let outcome = Exporter.run(exported, from: s.source, to: s.target, check: found, confirmed: confirmed ? found.conflicts : [], choice: choice,
                                           read: fs, write: fs)
                #expect(outcome.failure == nil && outcome.unfinished.isEmpty)
                if confirmed, choice == .replaceAll, let replaced {
                    #expect(s.names() == (replaced + ["DSC00002.HIF"]).sorted())
                    for name in replaced {
                        // By exact names: the simulator's volume tells cases apart.
                        let ours = try #require((files.map(\.name) + s.names(in: s.source)).first { $0.lowercased() == name.lowercased() })
                        #expect(s.contents(name) != nil && s.contents(name) == s.contents(ours, in: s.source), "\(name) is ours")
                    }
                    #expect(outcome.copied == replaced.count && outcome.leftOut.isEmpty)
                    #expect(outcome.removed == found.conflicts[0].removed.count && outcome.replaced == found.conflicts[0].overwritten.count)
                } else {
                    #expect(contents(s) == before && outcome.copied == 0 && outcome.removed == 0)
                    #expect(outcome.leftOut == (confirmed ? ["DSC00001"] : []) && outcome.unconfirmed == (confirmed ? [] : ["DSC00001"]))
                }
            }
        }
    }

    /// Case 7: two cameras fired in the same 2 s, both ARWs uncompressed
    /// (one size). Only the capture time tells them apart.
    @Test(arguments: ["DSC00001.ARW", "DSC00001.HIF"])
    func sameSizeAndDateButAnotherCaptureTimeIsAnotherPhoto(_ name: String) throws {
        for other in [Self.time(second: 1), Self.time(second: 2, digits: "480")] {
            let s = try Scratch()
            try photo(s, name, other, in: s.target)
            let ours = [try photo(s, name, Self.time(second: 2)), try s.file("DSC00001.xmp", bytes: 30)]
            let before = contents(s)
            let (found, outcome) = try export(s, plan(ours, captureTimes: ["dsc00001": Self.time(second: 2)]))
            #expect(found.identical.isEmpty && outcome.leftOut == ["DSC00001"] && outcome.identical == 0)
            #expect(contents(s) == before)
        }
    }

    @Test func theSamePhotoAgainAsksOnlyAboutItsNewerSidecar() throws {
        for choice in ConflictChoice.allCases {
            let s = try Scratch()
            let time = ["dsc00001": Self.time(second: 2)]
            let images = [try photo(s, "DSC00001.HIF", Self.time(second: 2), bytes: 100), try photo(s, "DSC00001.ARW", Self.time(second: 2))]
            let files = images + [try s.file("DSC00001.xmp", bytes: 30)]
            _ = try export(s, plan(files, captureTimes: time))
            let (again, second) = try export(s, plan(files, captureTimes: time))
            #expect(again.identical.count == 3 && !again.asksTwice && second.identical == 3 && second.copied == 0)

            let newer = try s.file("DSC00001.xmp", bytes: 40, secondsAgo: 60, seed: 5)
            let old = s.contents("DSC00001.xmp")
            let (found, outcome) = try export(s, plan(images + [newer], captureTimes: time), choice)
            #expect(found.conflicts.map(\.kind) == [.changed] && found.conflicts[0].overwritten == ["DSC00001.xmp"] && found.conflicts[0].removed.isEmpty)
            #expect(outcome.replaced == (choice == .skip ? 0 : 1) && outcome.kept == (choice == .skip ? ["DSC00001.xmp"] : []) && outcome.identical == 2)
            #expect(s.contents("DSC00001.xmp") == (choice == .skip ? old : s.contents("DSC00001.xmp", in: s.source)))
        }
    }

    /// A cut-off copy of the same photo there, with a sidecar. Replacing
    /// the image never keeps a sidecar that isn't ours; skipping it adds
    /// nothing beside it.
    @Test func replacingAnImageTakesItsOldSidecarAlong() throws {
        for rated in [true, false] {
            for choice in ConflictChoice.allCases {
                let s = try Scratch()
                let time = Self.time(second: 2)
                try photo(s, "DSC00001.ARW", time, bytes: 150, in: s.target)
                try s.file("DSC00001.xmp", bytes: 20, in: s.target, secondsAgo: 9000, seed: 9)
                let files = [try photo(s, "DSC00001.HIF", time, bytes: 100), try photo(s, "DSC00001.ARW", time)]
                    + (rated ? [try s.file("DSC00001.xmp", bytes: 30)] : [])
                let before = contents(s)
                let (found, outcome) = try export(s, plan(files, captureTimes: ["dsc00001": time]), choice)
                #expect(found.conflicts.map(\.kind) == [.changed] && found.conflicts[0].removed == (rated ? [] : ["DSC00001.xmp"]))
                if choice == .skip {
                    #expect(contents(s) == before && outcome.copied == 0, "no HIF or sidecar beside a copy that isn't ours")
                    #expect(outcome.kept == ["DSC00001.ARW"] + (rated ? ["DSC00001.xmp"] : []) && outcome.leftOut == ["DSC00001"])
                } else {
                    #expect(contents(s) == Dictionary(uniqueKeysWithValues: files.map { ($0.name, s.contents($0.name, in: s.source)!) }))
                    #expect(outcome.removed == (rated ? 0 : 1))
                }
            }
        }
    }

    /// The image is replaced and the sidecar there is ours already: it stays.
    @Test func aSidecarThatsOursStaysWithTheReplacedImage() throws {
        let s = try Scratch()
        let time = Self.time(second: 2)
        let files = [try photo(s, "DSC00001.ARW", time), try s.file("DSC00001.xmp", bytes: 30)]
        _ = try export(s, plan(files, captureTimes: ["dsc00001": time]))
        try photo(s, "DSC00001.ARW", time, bytes: 150, in: s.target)
        let (found, outcome) = try export(s, plan(files, captureTimes: ["dsc00001": time]), .replaceChanged)
        #expect(found.conflicts[0].removed.isEmpty && outcome.removed == 0 && outcome.copied == 1 && outcome.identical == 1)
        #expect(contents(s) == Dictionary(uniqueKeysWithValues: files.map { ($0.name, s.contents($0.name, in: s.source)!) }))
    }

    /// HIFs first, their RAWs later: the RAW joins its own photo. The other
    /// way round and with a JPG another export made too, by capture time.
    @Test func theOtherKindOfTheSamePhotoIsAdded() throws {
        let s = try Scratch()
        let time = Self.time(second: 2)
        let hif = try photo(s, "DSC00001.HIF", time, bytes: 100), raw = try photo(s, "DSC00001.ARW", time)
        let whole = Photo(stem: "DSC00001", raw: raw, compressed: hif)
        for known in [true, false] {
            try? FileManager.default.removeItem(at: s.target.appending(path: "DSC00001.ARW"))
            let times = known ? ["dsc00001": time] : [:]
            _ = try export(s, ExportPlan([whole], kind: .compressed, sidecars: [:], captureTimes: times))
            let (found, outcome) = try export(s, ExportPlan([whole], kind: .raw, sidecars: [:], captureTimes: times))
            #expect(!found.asksTwice && outcome.copied == 1 && s.names() == ["DSC00001.ARW", "DSC00001.HIF"])
        }
        let t = try Scratch()
        try photo(t, "DSC00001.JPG", time, bytes: 90, in: t.target, secondsAgo: 50)
        let (found, outcome) = try export(t, plan([try photo(t, "DSC00001.ARW", time)], captureTimes: ["dsc00001": time]))
        #expect(!found.asksTwice && outcome.copied == 1 && t.names() == ["DSC00001.ARW", "DSC00001.JPG"])
    }

    /// A drive that shifted the dates by an hour: same size, same capture
    /// time to the sub-second, so the same file, and nothing to ask, also
    /// for the photo's other files.
    @Test func anotherDateWithTheSameCaptureTimeIsTheSameFile() throws {
        let s = try Scratch()
        let time = Self.time(second: 2)
        try photo(s, "DSC00001.ARW", time, in: s.target, secondsAgo: 7200)
        let files = [try photo(s, "DSC00001.HIF", time, bytes: 100), try photo(s, "DSC00001.ARW", time), try s.file("DSC00001.xmp", bytes: 30)]
        let exported = plan(files, captureTimes: ["dsc00001": time])
        let (found, outcome) = try export(s, exported)
        #expect(!found.asksTwice && found.identical == ["DSC00001.ARW"] && outcome.identical == 1 && outcome.copied == 2)
        #expect(outcome.unconfirmed.isEmpty && s.names() == ["DSC00001.ARW", "DSC00001.HIF", "DSC00001.xmp"])
    }

    /// Another size (a cut-off copy), or another date without sub-seconds:
    /// the same photo by its capture time, but not the same file, so Export
    /// asks. Another size needs the sub-seconds to be the same photo at all.
    @Test func anotherSizeWithTheSameCaptureTimeIsTheSamePhoto() throws {
        for (bytes, digits, same) in [(200, nil, true), (150, "120", true), (150, nil, false)] as [(Int, String?, Bool)] {
            let s = try Scratch()
            let time = Self.time(second: 2, digits: digits)
            try photo(s, "DSC00001.ARW", time, bytes: bytes, in: s.target, secondsAgo: 7200)
            let files = [try photo(s, "DSC00001.ARW", time)]
            let (found, outcome) = try export(s, plan(files, captureTimes: ["dsc00001": time]), .replaceChanged)
            #expect(found.conflicts.map(\.kind) == [same ? .changed : .otherPhoto] && found.differing.count == (same ? 1 : 0))
            #expect(outcome.replaced == (same ? 1 : 0))
            #expect((s.contents("DSC00001.ARW") == s.contents("DSC00001.ARW", in: s.source)) == same)
        }
    }

    /// No capture time on one side: name, size and date decide.
    @Test func withoutACaptureTimeSizeAndDateDecide() throws {
        for (oursKnown, theirsKnown) in [(true, false), (false, true), (false, false)] {
            for ago in [3600.0, 7200] {
                let s = try Scratch()
                try photo(s, "DSC00001.ARW", theirsKnown ? Self.time(second: 1) : nil, in: s.target, secondsAgo: ago)
                let files = [try photo(s, "DSC00001.ARW", oursKnown ? Self.time(second: 2) : nil)]
                let found = try check(plan(files, captureTimes: oursKnown ? ["dsc00001": Self.time(second: 2)] : [:]), s.target)
                #expect(found.identical.isEmpty == (ago != 3600) && found.otherPhotos.isEmpty == (ago == 3600))
            }
        }
    }

    /// Two subfolders' photos in one export, one name: neither is copied,
    /// into an empty folder either.
    @Test func twoPhotosOfOneNameInAnExportAreBothLeftOut() throws {
        let s = try Scratch()
        var files: [PhotoFile] = []
        for folder in ["A", "B"] {
            let dir = s.source.appending(path: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            var file = try s.file(folder == "A" ? "DSC00001.HIF" : "dsc00001.ARW", bytes: 50, in: dir)
            file.folder = folder
            files.append(file)
        }
        files.append(try s.file("DSC00002.HIF", bytes: 50))
        let (found, outcome) = try export(s, plan(files), .replaceAll)
        #expect(found.sameNamed == ["A/DSC00001", "B/dsc00001"] && found.conflicts.isEmpty && found.asksTwice)
        #expect(outcome.sameNamed == found.sameNamed && outcome.copied == 1 && s.names() == ["DSC00002.HIF"])
    }

    /// Another photo's image turns up under the name while its own image is
    /// being copied: none of its other files are written.
    @Test func aPhotoThatTurnsUpDuringTheRunStopsItsNamesake() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 5000), try s.file("DSC00001.ARW", bytes: 5000), try s.file("DSC00001.xmp", bytes: 30),
                     try s.file("DSC00002.HIF", bytes: 50)]
        let found = try check(plan(files), s.target)
        var last: Exporter.Progress?
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .skip, read: fs, write: fs, chunk: 1000, progress: { p in
            last = p
            if p.current == "DSC00001.HIF", p.bytesDone == 2000 { _ = try? s.file("DSC00001.HIF", bytes: 40, in: s.target, seed: 9) }
        })
        #expect(outcome.unconfirmed == ["DSC00001"] && outcome.copied == 1 && outcome.failure == nil)
        #expect(s.names() == ["DSC00001.HIF", "DSC00002.HIF"] && s.contents("DSC00001.HIF")?.count == 40)
        #expect(last?.filesDone == last?.filesTotal, "the files left out aren't waited for")
    }

    /// The same between reading the target and tapping Export.
    @Test func aPhotoThatTurnsUpBeforeTheRunIsLookedAtAgain() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 50), try s.file("DSC00001.xmp", bytes: 30)]
        let found = try check(plan(files), s.target)
        #expect(!found.asksTwice)
        try s.file("DSC00001.ARW", bytes: 40, in: s.target, seed: 9)
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .replaceAll, read: fs, write: fs)
        #expect(outcome.unconfirmed == ["DSC00001"] && s.names() == ["DSC00001.ARW"])
    }

    /// Another kind of image turns up while an earlier photo is copied: the
    /// target is listed again before the next one, so nothing goes beside it.
    /// Its own image added meanwhile (the same photo) doesn't stop it.
    @Test func aPhotoAddedDuringALongExportIsSeenBeforeItsNamesake() throws {
        for same in [false, true] {
            let s = try Scratch()
            let time = Self.time(second: 2)
            let files = [try s.file("DSC00001.HIF", bytes: 5000), try photo(s, "DSC00002.ARW", time), try s.file("DSC00002.xmp", bytes: 30)]
            let exported = plan(files, captureTimes: ["dsc00002": time])
            var last: Exporter.Progress?
            let outcome = Exporter.run(exported, from: s.source, to: s.target, check: try check(exported, s.target), confirmed: [], choice: .skip, read: fs, write: fs,
                                       chunk: 1000, relist: .zero, progress: { p in
                last = p
                guard p.current == "DSC00001.HIF", p.bytesDone == 2000 else { return }
                _ = try? photo(s, "DSC00002.JPG", same ? time : Self.time(second: 1), in: s.target, seed: 9)
            })
            #expect(outcome.failure == nil && outcome.unconfirmed == (same ? [] : ["DSC00002"]) && outcome.copied == (same ? 3 : 1))
            #expect(s.names() == ["DSC00001.HIF"] + (same ? ["DSC00002.ARW", "DSC00002.JPG", "DSC00002.xmp"] : ["DSC00002.JPG"]))
            #expect(last?.filesDone == last?.filesTotal && last?.bytesDone == last?.bytesTotal)
        }
    }

    /// Another device exports the same photo there meanwhile: what it
    /// brought is there already, and only the rest goes. With a sidecar of
    /// its own it's a conflict nobody said yes to: not touched.
    @Test func theSamePhotoFromAnotherDeviceMeanwhile() throws {
        for sidecar in [false, true] {
            let s = try Scratch()
            let time = Self.time(second: 2)
            let files = [try s.file("DSC00001.HIF", bytes: 5000), try photo(s, "DSC00002.HIF", time), try photo(s, "DSC00002.ARW", time),
                         try s.file("DSC00002.xmp", bytes: 30)]
            let exported = plan(files, captureTimes: ["dsc00002": time])
            var last: Exporter.Progress?
            let outcome = Exporter.run(exported, from: s.source, to: s.target, check: try check(exported, s.target), confirmed: [], choice: .skip, read: fs, write: fs,
                                       chunk: 1000, relist: .zero, progress: { p in
                last = p
                guard p.current == "DSC00001.HIF", p.bytesDone == 2000 else { return }
                try? FileManager.default.copyItem(at: s.source.appending(path: "DSC00002.HIF"), to: s.target.appending(path: "DSC00002.HIF"))
                if sidecar { _ = try? s.file("DSC00002.xmp", bytes: 10, in: s.target, seed: 9) }
            })
            #expect(outcome.unfinished.isEmpty && outcome.failure == nil && outcome.unconfirmed == (sidecar ? ["DSC00002"] : []))
            #expect(outcome.copied == (sidecar ? 1 : 3) && outcome.identical == (sidecar ? 0 : 1))
            #expect(s.names() == ["DSC00001.HIF"] + (sidecar ? [] : ["DSC00002.ARW"]) + ["DSC00002.HIF", "DSC00002.xmp"])
            #expect(s.contents("DSC00002.xmp")?.count == (sidecar ? 10 : 30))
            #expect(outcome.expected.map(\.fingerprint.name).sorted() == (sidecar ? ["DSC00001.HIF"] : s.names()), "each file once")
            #expect(last?.filesDone == last?.filesTotal && last?.bytesDone == last?.bytesTotal)
        }
    }

    /// What was confirmed is what's replaced: another file under the name
    /// since (or one more) leaves the photo untouched, up to the moment it
    /// goes into place.
    @Test func replaceTouchesOnlyWhatWasConfirmed() throws {
        for late in [false, true] {
            for extra in ["DSC00001.xmp", "DSC00001.ARW"] {
                let s = try Scratch()
                let files = [try s.file("DSC00001.HIF", bytes: 5000)]
                try s.file("DSC00001.HIF", bytes: 60, in: s.target, seed: 9)
                try s.file("DSC00001.ARW", bytes: 5000, in: s.source)
                let exported = ExportPlan([Photo(stem: "DSC00001", raw: PhotoFile(fingerprint: try fs.fingerprint(of: s.source.appending(path: "DSC00001.ARW")), role: .raw),
                                                 compressed: files[0])], kind: .compressed, sidecars: [:])
                let found = try check(exported, s.target)
                #expect(found.conflicts.first?.canReplace == true)
                func change() { _ = try? s.file(extra == "DSC00001.xmp" ? "DSC00001.HIF" : extra, bytes: 70, in: s.target, seed: 11) }
                if !late { change() }
                let outcome = Exporter.run(exported, from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .replaceAll, read: fs, write: fs, chunk: 1000,
                                           relist: .zero, progress: { p in if late, p.bytesDone == 2000 { change() } })
                #expect(outcome.failure == nil && outcome.copied == 0 && outcome.removed == 0 && outcome.unconfirmed == ["DSC00001"])
                #expect(s.contents("DSC00001.HIF")?.count == (extra == "DSC00001.xmp" ? 70 : 60))
                #expect(!s.names().contains { $0.hasSuffix(".photox-part") })
            }
        }
    }

    /// The drive or share fails while a photo goes into place: the photo is
    /// named, for the user to review. Its old sidecar is gone by then, so
    /// it's never left beside a new image, and ours never goes without its
    /// images. The next export sees the rest as a conflict and asks.
    @Test func aFailureHalfwayNamesThePhotoAndLeavesNoSidecar() throws {
        let order = ["DSC00001.HIF", "DSC00001.ARW", "DSC00001.xmp"]
        for (i, failing) in order.enumerated() {
            let s = try Scratch()
            for name in order { try s.file(name, bytes: 60, in: s.target, seed: 9) }
            let theirs = contents(s)
            let files = try order.map { try s.file($0, bytes: 200) }
            let found = try check(plan(files), s.target)
            let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .replaceAll,
                                       read: fs, write: Commits(failing: failing))
            #expect(outcome.failure != nil && outcome.unfinished == ["DSC00001"] && outcome.copied == i)
            #expect(s.names() == ["DSC00001.ARW", "DSC00001.HIF"], "no sidecar at all, no temp files")
            for (j, name) in order.prefix(2).enumerated() {
                #expect(s.contents(name) == (j < i ? s.contents(name, in: s.source) : theirs[name]))
            }
            let next = try check(plan(files), s.target)
            #expect(next.asksTwice == (i < 2), "with both images ours only our sidecar is missing")
        }
    }

    /// The old sidecar can't be deleted: nothing of ours goes in beside it.
    @Test func anOldSidecarThatStaysKeepsTheNewImageOut() throws {
        let s = try Scratch()
        for name in ["DSC00001.HIF", "DSC00001.xmp"] { try s.file(name, bytes: 60, in: s.target, seed: 9) }
        let before = contents(s), files = [try s.file("DSC00001.HIF", bytes: 200)]
        let found = try check(plan(files), s.target)
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .replaceAll,
                                   read: fs, write: Commits(failing: "DSC00001.xmp", failsRemoving: true))
        #expect(outcome.failure != nil && outcome.unfinished == ["DSC00001"] && outcome.copied == 0 && outcome.removed == 0)
        #expect(contents(s) == before)
    }

    /// What's in the way on the page is in the way in the run, and what
    /// isn't there isn't here: no conflict that Review can't show.
    @Test func thePageAndTheRunSeeTheSameThingsInTheWay() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 50), try s.file("DSC00002.HIF", bytes: 50), try s.file("DSC00002.xmp", bytes: 20)]
        // Folders that aren't called like a photo's file don't matter; a link to nowhere under a photo's name does.
        for name in ["DSC00001", "DSC00001.d"] {
            try FileManager.default.createDirectory(at: s.target.appending(path: name), withIntermediateDirectories: false)
        }
        try FileManager.default.createSymbolicLink(atPath: s.target.appending(path: "DSC00002.ARW").path, withDestinationPath: "nowhere")
        let (found, outcome) = try export(s, plan(files))
        #expect(found.conflicts.map(\.stem) == ["DSC00002"] && found.conflicts[0].inTheWay == ["DSC00002.ARW"])
        #expect(outcome.copied == 1 && outcome.leftOut == ["DSC00002"] && outcome.unconfirmed.isEmpty)
        #expect(s.names() == ["DSC00001", "DSC00001.HIF", "DSC00001.d", "DSC00002.ARW"])
    }

    /// Thousands of files can be there: several are read at once, with the
    /// same answer, one small read per RAW under an exported name, and the
    /// count says how far it is.
    @Test func theTargetIsReadSeveralFilesAtATime() throws {
        let s = try Scratch()
        var files: [PhotoFile] = [], times: [String: CaptureTime] = [:]
        for i in 1 ... 40 {
            let name = String(format: "DSC%05d.ARW", i), ours = Self.time(second: 2)
            files.append(try photo(s, name, ours, bytes: 40_000))
            times[String(format: "dsc%05d", i)] = ours
            if i <= 30 { try photo(s, name, i % 3 == 0 ? Self.time(second: 1) : ours, bytes: 40_000, in: s.target) }
        }
        for i in 1 ... 5 { try photo(s, "OTHER\(i).ARW", Self.time(second: 3), bytes: 40_000, in: s.target) }
        try s.file(".hidden", bytes: 5, in: s.target)
        let exported = plan(files, captureTimes: times)
        let others = Set(stride(from: 3, through: 30, by: 3).map { String(format: "dsc%05d", $0) })
        for lanes in [1, 8, 100] {
            let counting = Probe()
            var seen: [(Int, Int)] = []
            let reading = try Exporter.read(s.target, for: exported.items, using: counting, lanes: lanes, progress: { seen.append(($0, $1)) })
            #expect(reading.owners.others == others && reading.owners.same.isEmpty && reading.listing.files.count == 35)
            #expect(counting.lookups == 35 && counting.reads == 30 && counting.bytesRead == 30 * TargetPhotos.rawPrefix, "only what's under our names")
            #expect(seen.allSatisfy { $0.1 == 35 } && seen.last?.0 == 35 && seen.map(\.0) == seen.map(\.0).sorted())
        }
        #expect(throws: FileSystemError(.read, name: "DSC00007.ARW", code: EIO)) {
            _ = try Exporter.read(s.target, for: exported.items, using: Probe(failingReads: "DSC00007.ARW"))
        }
        // Stopped: it ends early, and is never taken for all of it.
        let stopping = Probe()
        #expect(throws: FileSystemError(.list, name: "Picks", code: ECANCELED)) {
            _ = try Exporter.read(s.target, for: exported.items, using: stopping, lanes: 1, shouldStop: { true })
        }
        #expect(stopping.lookups < 35)
    }

    /// A server's listing holds sizes and dates: no lookup per file, before
    /// the export or when it starts, and the same answers. One that rounds a
    /// lookup's date otherwise isn't a change.
    @Test func aServersListingSavesTheLookups() throws {
        let s = try Scratch()
        let time = Self.time(second: 2)
        let files = [try photo(s, "DSC00001.ARW", time), try s.file("DSC00001.xmp", bytes: 30), try photo(s, "DSC00002.ARW", time)]
        for name in ["DSC00001.ARW", "DSC00001.xmp"] {
            try FileManager.default.copyItem(at: s.source.appending(path: name), to: s.target.appending(path: name))
        }
        try s.file("DSC00001.xmp", bytes: 20, in: s.target, seed: 9)
        try FileManager.default.createDirectory(at: s.target.appending(path: "Sub"), withIntermediateDirectories: false)
        let exported = plan(files, captureTimes: ["dsc00001": time, "dsc00002": time])
        let server = Listed()
        let found = try check(exported, s.target, using: server)
        #expect(server.lookups == 0 && found.identical == ["DSC00001.ARW"] && found.changed.map(\.overwritten) == [["DSC00001.xmp"]] && found.existingFiles == 2)
        var looked: [Exporter.Progress] = []
        let outcome = Exporter.run(exported, from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .replaceChanged, read: fs,
                                   write: server, progress: { if $0.phase == .looking { looked.append($0) } })
        #expect(outcome.failure == nil && outcome.unconfirmed.isEmpty && outcome.copied == 2 && outcome.updatedSidecars == 1 && outcome.identical == 1)
        #expect(server.lookups == 2, "only DSC00001's two, right before its .xmp is replaced")
        #expect(looked.isEmpty, "nothing to look up one by one")
        // By lookups the run says how far it is.
        let local = try check(exported, s.target)
        _ = Exporter.run(exported, from: s.source, to: s.target, check: local, confirmed: local.conflicts, choice: .skip, read: fs, write: fs,
                         progress: { if $0.phase == .looking { looked.append($0) } })
        #expect(looked.last?.filesDone == 3 && looked.last?.filesTotal == 3)
    }

    /// Every image's capture time is compared, each one's: a HIF that's ours
    /// doesn't vouch for the RAW beside it.
    @Test func everyImageThereIsChecked() throws {
        let s = try Scratch()
        let time = Self.time(second: 2)
        let files = [try photo(s, "DSC00001.HIF", time, bytes: 100), try photo(s, "DSC00001.ARW", time)]
        try FileManager.default.copyItem(at: s.source.appending(path: "DSC00001.HIF"), to: s.target.appending(path: "DSC00001.HIF"))
        try photo(s, "DSC00001.ARW", Self.time(second: 1), in: s.target)   // the same size and date
        let found = try check(plan(files, captureTimes: ["dsc00001": time]), s.target)
        #expect(found.identical.isEmpty && found.otherPhotos.map(\.stem) == ["DSC00001"])
    }

    /// A RAW whose first bytes don't hold the whole capture time is read as
    /// the indexer reads it.
    @Test func aRAWWithItsCaptureTimeFurtherInIsReadInFull() throws {
        let s = try Scratch()
        let time = Self.time(second: 2, digits: nil)   // no sub-seconds: could be cut off
        try photo(s, "DSC00001.ARW", time, bytes: 40_000, in: s.target)
        let exported = plan([try photo(s, "DSC00001.ARW", time, bytes: 40_000)], captureTimes: ["dsc00001": time])
        let probe = Probe()
        #expect(try check(exported, s.target, using: probe).identical == ["DSC00001.ARW"])
        #expect(probe.reads == 2 && probe.bytesRead == TargetPhotos.rawPrefix + 40_000)
    }

    /// The photo is gone from the target by the time its newer sidecar is
    /// to go: the sidecar doesn't go alone.
    @Test func aSidecarNeverGoesWithoutItsPhoto() throws {
        for differs in [false, true] {
            let s = try Scratch()
            let files = [try s.file("DSC00001.HIF", bytes: 5000), try s.file("DSC00002.HIF", bytes: 50), try s.file("DSC00002.xmp", bytes: 30)]
            try FileManager.default.copyItem(at: s.source.appending(path: "DSC00002.HIF"), to: s.target.appending(path: "DSC00002.HIF"))
            if differs { try s.file("DSC00002.xmp", bytes: 10, in: s.target, seed: 9) }
            let found = try check(plan(files), s.target)
            let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .replaceAll,
                                       read: fs, write: fs, chunk: 1000, progress: { p in
                if p.bytesDone == 2000 { try? FileManager.default.removeItem(at: s.target.appending(path: "DSC00002.HIF")) }
            })
            #expect(outcome.unconfirmed == ["DSC00002"] && outcome.failure == nil && s.names() == ["DSC00001.HIF"] + (differs ? ["DSC00002.xmp"] : []))
            if differs { #expect(s.contents("DSC00002.xmp")?.count == 10) }
        }
    }

    /// A file removed from the target just as its capture time is read: the
    /// name is looked up again, and it's free.
    @Test func aFileRemovedWhileItsLookedAtDoesntEndTheExport() throws {
        let s = try Scratch()
        let time = Self.time(second: 2)
        let files = [try photo(s, "DSC00001.ARW", time)]
        let exported = plan(files, captureTimes: ["dsc00001": time]), free = try check(exported, s.target)
        try photo(s, "DSC00001.ARW", time, in: s.target, secondsAgo: 9000)
        let outcome = Exporter.run(exported, from: s.source, to: s.target, check: free, confirmed: free.conflicts, choice: .skip, read: fs,
                                   write: Probe(failingReads: "DSC00001.ARW", code: ENOENT, removing: true))
        #expect(outcome.failure == nil && outcome.copied == 1 && s.contents("DSC00001.ARW") == s.contents("DSC00001.ARW", in: s.source))
    }

    /// The name is taken in the instant between a photo's two images: what's
    /// there stays, no more is added, and it's said to be unfinished.
    @Test func aNameTakenHalfwayLeavesThePhotoUnfinished() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 50), try s.file("DSC00001.ARW", bytes: 50), try s.file("DSC00001.xmp", bytes: 30)]
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: try check(plan(files), s.target), confirmed: [], choice: .skip, read: fs,
                                   write: Commits(before: "DSC00001.ARW") { _ = try? s.file("DSC00001.ARW", bytes: 40, in: s.target, seed: 9) })
        #expect(outcome.unfinished == ["DSC00001"] && outcome.unconfirmed.isEmpty && outcome.copied == 1 && outcome.failure == nil)
        #expect(s.names() == ["DSC00001.ARW", "DSC00001.HIF"] && s.contents("DSC00001.ARW")?.count == 40)
    }

    /// Replace writes under the name the file has there: a server that
    /// tells cases apart would hold both spellings otherwise.
    @Test func replaceKeepsTheSpellingThere() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 50), try s.file("DSC00001.xmp", bytes: 30)]
        try FileManager.default.copyItem(at: s.source.appending(path: "DSC00001.HIF"), to: s.target.appending(path: "DSC00001.HIF"))
        try s.file("dsc00001.XMP", bytes: 20, in: s.target, seed: 9)
        let names = Commits(), found = try check(plan(files), s.target)
        let outcome = Exporter.run(plan(files), from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .replaceChanged,
                                   read: fs, write: names)
        #expect(outcome.replaced == 1 && names.committed == ["dsc00001.XMP"])
        #expect(s.names() == ["DSC00001.HIF", "dsc00001.XMP"] && s.contents("dsc00001.XMP") == s.contents("DSC00001.xmp", in: s.source))
    }

    /// Stop between two photos and inside one: nothing of the photo in hand
    /// is left, and the next export finishes without asking.
    @Test func anExportStoppedInsideAPhotoIsFinishedByTheNext() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 50), try s.file("DSC00001.xmp", bytes: 30), try s.file("DSC00002.HIF", bytes: 50),
                     try s.file("DSC00002.xmp", bytes: 30)]
        var stop = false
        let first = Exporter.run(plan(files), from: s.source, to: s.target, check: try check(plan(files), s.target), confirmed: [], choice: .skip, read: fs, write: fs,
                                 progress: { if $0.current == "DSC00002.xmp" { stop = true } }, shouldStop: { stop })
        #expect(first.stopped && first.copied == 2 && s.names() == ["DSC00001.HIF", "DSC00001.xmp"])
        let (found, second) = try export(s, plan(files))
        #expect(!found.asksTwice && second.identical == 2 && second.copied == 2 && s.names().count == 4)
    }

    /// A file under the photo's name that can't be looked up: an error of
    /// the drive or share says so; one that isn't ours to read leaves the
    /// photo out. Neither reads as "nothing there".
    @Test func aNameThatCantBeLookedUpIsNeverFree() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 50)]
        try s.file("DSC00001.ARW", bytes: 40, in: s.target)
        #expect(throws: FileSystemError(.attributes, name: "DSC00001.ARW", code: EIO)) {
            _ = try check(plan(files), s.target, using: Probe(failing: "DSC00001.ARW"))
        }
        let found = try check(plan(files), s.target, using: Probe(failing: "DSC00001.ARW", code: EACCES))
        #expect(found.otherPhotos.map(\.inTheWay) == [["DSC00001.ARW"]])
        #expect(try check(plan(files), s.target, using: Probe(failing: "DSC00001.ARW", code: ETXTBSY)).otherPhotos.map(\.stem) == ["DSC00001"], "locked by another app")
        try s.file("DSC00009.ARW", bytes: 40, in: s.target)
        #expect(throws: Never.self) {
            _ = try check(plan([try s.file("DSC00003.HIF", bytes: 50)]), s.target, using: Probe(failing: "DSC00009.ARW"))
        }
    }

    /// The card is pulled while its folder is read: that's an error, not
    /// "another photo has these names". One file removed meanwhile is just
    /// gone, and its name free.
    @Test func aTargetThatGoesAwayWhileReadIsAnError() throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 50)]
        try s.file("DSC00001.ARW", bytes: 40, in: s.target)
        let pulled = Probe(failing: "DSC00001.ARW", code: ENOENT, listings: 1)
        #expect(throws: FileSystemError(.list, name: "Picks", code: ENOENT)) { _ = try check(plan(files), s.target, using: pulled) }

        let removing = Probe(failing: "DSC00001.ARW", code: ENOENT, removing: true)
        #expect(try check(plan(files), s.target, using: removing).conflicts.isEmpty)
    }

    /// A capture time that can't be read because the share dropped is an
    /// error too, on the page and in the run.
    @Test func aReadErrorOnACaptureTimeIsNotAnAnswer() throws {
        let s = try Scratch()
        let time = Self.time(second: 2)
        let files = [try photo(s, "DSC00001.ARW", time)]
        let free = try check(plan(files), s.target)
        try photo(s, "DSC00001.ARW", time, in: s.target, secondsAgo: 9000)
        let failing = Probe(failingReads: "DSC00001.ARW")
        #expect(throws: FileSystemError.self) { _ = try check(plan(files, captureTimes: ["dsc00001": time]), s.target, using: failing) }
        let outcome = Exporter.run(plan(files, captureTimes: ["dsc00001": time]), from: s.source, to: s.target, check: free, confirmed: free.conflicts, choice: .skip, read: fs, write: failing)
        #expect(outcome.failure?.contains("Couldn't export") == true && outcome.copied == 0 && outcome.unconfirmed.isEmpty)
    }

    @Test func namesAreGroupedAsTheIndexerGroupsThem() {
        #expect(["DSC00001.ARW", "dsc00001.xmp", "DSC00001.ARW.xmp", "DSC00001", "a.b.HIF", "notes.txt.xmp"].map(TargetName.stem)
                == ["dsc00001", "dsc00001", "dsc00001", "dsc00001", "a.b", "notes.txt"])
    }
}

/// The real file system, noting the names renamed into place; one of them
/// fails, or something happens right before it.
final class Commits: ExportFileSystem, @unchecked Sendable {
    let base = LocalFileSystem()
    private(set) var committed: [String] = []
    let failing: String?
    let before: String?
    let happens: () -> Void
    let failsRemoving: Bool
    init(failing: String? = nil, failsRemoving: Bool = false, before: String? = nil, happens: @escaping () -> Void = {}) {
        self.failing = failing
        self.failsRemoving = failsRemoving
        self.before = before
        self.happens = happens
    }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
    func isSameFolder(_ target: URL, as source: URL) -> Bool { base.isSameFolder(target, as: source) }
    func isFolder(_ target: URL, in source: URL) -> Bool { base.isFolder(target, in: source) }
    func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T {
        try base.withExportFolder(target, from: source) { try body(Noting(inner: $0, owner: self)) }
    }

    final class Noting: ExportFolder {
        let inner: any ExportFolder
        let owner: Commits
        init(inner: any ExportFolder, owner: Commits) { self.inner = inner; self.owner = owner }
        func availableBytes() throws -> Int64 { try inner.availableBytes() }
        func begin(_ name: String, size: Int64) throws -> any ExportFileWriter { try inner.begin(name, size: size) }
        func commit(_ name: String, replacing: Bool) throws -> ExportCommit {
            if name == owner.failing { throw FileSystemError(.rename, name: name, code: EIO) }
            if name == owner.before { owner.happens() }
            owner.committed.append(name)
            return try inner.commit(name, replacing: replacing)
        }
        func removeTemp(for name: String) throws { try inner.removeTemp(for: name) }
        func removeSidecar(_ name: String) throws {
            if name == owner.failing, owner.failsRemoving { throw FileSystemError(.remove, name: name, code: EIO) }
            try inner.removeSidecar(name)
        }
        func sync() throws { try inner.sync() }
    }
}

/// The real file system whose listing holds everything, as a server's does;
/// a lookup rounds dates to the second.
final class Listed: ExportFileSystem, @unchecked Sendable {
    let base = LocalFileSystem()
    private let lock = NSLock()
    private var count = 0
    var lookups: Int { lock.withLock { count } }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func entries(in folder: URL) throws(FileSystemError) -> [FolderEntry]? {
        var entries: [FolderEntry] = []
        for name in try base.names(in: folder) { entries.append(try base.entry(folder.appending(path: name))) }
        return entries
    }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try entry(file).fingerprint }
    func entry(_ file: URL) throws(FileSystemError) -> FolderEntry {
        lock.withLock { count += 1 }
        var entry = try base.entry(file)
        entry.fingerprint.modificationTimeNanos -= entry.fingerprint.modificationTimeNanos % 1_000_000_000
        return entry
    }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
    func isSameFolder(_ target: URL, as source: URL) -> Bool { base.isSameFolder(target, as: source) }
    func isFolder(_ target: URL, in source: URL) -> Bool { base.isFolder(target, in: source) }
    func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T {
        try base.withExportFolder(target, from: source, body)
    }
}
