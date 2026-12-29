import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
@testable import PhotoXExport

/// Photos that share a name get their capture time added, the same for all
/// of a photo's files and in every export. Synthetic files only.
struct NameSuffixTests {
    let fs = LocalFileSystem()

    static func time(_ hour: Int, _ minute: Int, _ second: Int, digits: String? = "120") -> CaptureTime {
        CaptureTime(year: 2026, month: 3, day: 4, hour: hour, minute: minute, second: second, subsecondDigits: digits)
    }

    /// A shoot on disk with photos in several folders.
    final class Shoot {
        let s: Scratch
        var photos: [Photo] = [], times: [String: CaptureTime] = [:], sidecars: [String: FileFingerprint] = [:]
        init() throws { s = try Scratch() }

        /// RAW, HIF and (rated) sidecar of one photo.
        @discardableResult
        func add(_ stem: String, in folder: String, _ time: CaptureTime?, rated: Bool = true, raw: Bool = true, seed: UInt8 = 1, bytes: Int = 200) throws -> Photo {
            let dir = ShootFolder.url(folder, in: s.source)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            func file(_ ext: String, _ data: Data, _ role: PhotoFile.Role) throws -> PhotoFile {
                let url = dir.appending(path: "\(stem).\(ext)", directoryHint: .notDirectory)
                try data.write(to: url)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: url.path)
                return PhotoFile(fingerprint: try LocalFileSystem().fingerprint(of: url), role: role, folder: folder)
            }
            let hif = try file("HIF", NameClashTests.image(time, bytes: bytes, seed: seed), .compressed)
            let arw = raw ? try file("ARW", NameClashTests.image(time, bytes: bytes + 50, seed: seed), .raw) : nil
            let photo = Photo(stem: stem, raw: arw, compressed: hif)
            photos.append(photo)
            times[photo.id] = time
            if rated { sidecars[photo.id] = try file("xmp", Data("rating of \(folder) \(stem)".utf8), .sidecar).fingerprint }
            return photo
        }

        var shared: SharedNames { SharedNames(photos, captureTimes: times) }

        /// As the page does it: the target is read under every name, names
        /// are chosen, and the plan is made with them.
        func plan(_ exported: [Photo]? = nil, kind: ExportKind = .both, suffixes: Bool = true, keepingBoth: Bool = false,
                  into target: URL? = nil) throws -> (plan: ExportPlan, naming: ExportNaming, check: TargetCheck) {
            let exported = exported ?? photos, fs = LocalFileSystem(), target = target ?? s.target
            let all = ExportPlan(exported, kind: .both, sidecars: sidecars, captureTimes: times)
            let reading = try Exporter.read(target, for: ExportNaming.candidates(all.items), using: fs)
            let naming = ExportNaming(all.items, shared: shared, owners: reading.owners, suffixes: suffixes, keepingBoth: keepingBoth)
            let plan = ExportPlan(exported, kind: kind, sidecars: sidecars, captureTimes: times, names: naming.names)
            return (plan, naming, TargetCheck(plan, listing: reading.listing, owners: reading.owners))
        }

        @discardableResult
        func export(_ exported: [Photo]? = nil, kind: ExportKind = .both, suffixes: Bool = true, keepingBoth: Bool = false,
                    choosing choice: ConflictChoice = .skip) throws -> (ExportNaming, TargetCheck, Exporter.Outcome) {
            let (plan, naming, check) = try plan(exported, kind: kind, suffixes: suffixes, keepingBoth: keepingBoth)
            return (naming, check, Exporter.run(plan, from: s.source, to: s.target, check: check, confirmed: check.conflicts, choice: choice,
                                                read: LocalFileSystem(), write: LocalFileSystem()))
        }
    }

    static func files(_ stem: String) -> [String] { ["\(stem).ARW", "\(stem).HIF", "\(stem).xmp"] }

    func twins() throws -> Shoot {
        let shoot = try Shoot()
        try shoot.add("DSC00012", in: "100MSDCF", Self.time(9, 15, 40), seed: 1)
        try shoot.add("DSC00013", in: "100MSDCF", Self.time(9, 15, 41), seed: 2)
        try shoot.add("DSC00012", in: "101MSDCF", Self.time(14, 23, 7), seed: 3)
        return shoot
    }

    @Test func theSuffixIsTheCapturesTime() {
        #expect(NameSuffix.named("DSC00012", Self.time(9, 5, 7)) == "DSC00012-090507")
        #expect(NameSuffix.named("DSC00012", Self.time(14, 23, 7, digits: "69"), fine: true) == "DSC00012-142307-690")
        #expect(NameSuffix.named("DSC00012", Self.time(14, 23, 7, digits: "6991"), fine: true) == "DSC00012-142307-699")
        #expect(NameSuffix.named("DSC00012", Self.time(14, 23, 7, digits: nil), fine: true) == nil)
        #expect(NameSuffix.forms("DSC00012", nil).isEmpty)
    }

    @Test func twinsAreFoundOverTheWholeShoot() throws {
        let shoot = try Shoot()
        try shoot.add("DSC00001", in: "100MSDCF", Self.time(9, 0, 0))
        try shoot.add("dsc00001", in: "101MSDCF", Self.time(10, 0, 0))
        // The same second: milliseconds tell them apart.
        try shoot.add("DSC00002", in: "100MSDCF", Self.time(9, 0, 1, digits: "100"))
        try shoot.add("DSC00002", in: "101MSDCF", Self.time(9, 0, 1, digits: "200"))
        // Nothing tells these apart.
        try shoot.add("DSC00003", in: "100MSDCF", Self.time(9, 0, 2, digits: nil))
        try shoot.add("DSC00003", in: "101MSDCF", Self.time(9, 0, 2, digits: nil))
        try shoot.add("DSC00004", in: "100MSDCF", nil)
        try shoot.add("DSC00004", in: "101MSDCF", Self.time(9, 0, 4))
        try shoot.add("DSC00005", in: "101MSDCF", Self.time(9, 0, 5))
        let shared = shoot.shared
        #expect(shared.names == ["100MSDCF/dsc00001": "DSC00001-090000", "101MSDCF/dsc00001": "dsc00001-100000",
                                 "100MSDCF/dsc00002": "DSC00002-090001-100", "101MSDCF/dsc00002": "DSC00002-090001-200",
                                 "101MSDCF/dsc00004": "DSC00004-090004"])
        #expect(shared.ids.count == 8 && !shared.ids.contains("101MSDCF/dsc00005"))
    }

    /// Every file of each twin goes, under one name, and its rating with it.
    @Test func twinsGoTogetherUnderTheirOwnNames() throws {
        let shoot = try twins()
        let (naming, check, outcome) = try shoot.export()
        #expect(naming.suffixed.count == 2 && check.sameNamed.isEmpty && !check.asksTwice)
        #expect(outcome.failure == nil && outcome.copied == 9 && outcome.sameNamed.isEmpty)
        #expect(shoot.s.names() == (Self.files("DSC00012-091540") + Self.files("DSC00012-142307") + Self.files("DSC00013")).sorted())
        #expect(shoot.s.contents("DSC00012-091540.xmp") == Data("rating of 100MSDCF DSC00012".utf8))
        #expect(shoot.s.contents("DSC00012-142307.xmp") == Data("rating of 101MSDCF DSC00012".utf8))
        #expect(shoot.s.contents("DSC00012-142307.ARW") == NameClashTests.image(Self.time(14, 23, 7), bytes: 250, seed: 3))
        // The originals are as they were.
        #expect(shoot.s.names(in: ShootFolder.url("100MSDCF", in: shoot.s.source)) == (Self.files("DSC00012") + Self.files("DSC00013")).sorted())
    }

    /// The same names whatever goes along: one twin alone, either order, one
    /// kind after the other. A second export finds everything there.
    @Test func namesDontDependOnWhatElseIsExported() throws {
        let shoot = try twins(), all = shoot.photos
        try shoot.export([all[2]], kind: .raw)
        #expect(shoot.s.names() == ["DSC00012-142307.ARW", "DSC00012-142307.xmp"])
        try shoot.export([all[2], all[0]], kind: .compressed)
        #expect(shoot.s.names() == ["DSC00012-091540.HIF", "DSC00012-091540.xmp", "DSC00012-142307.ARW", "DSC00012-142307.HIF", "DSC00012-142307.xmp"])
        try shoot.export()
        let (_, check, outcome) = try shoot.export()
        #expect(outcome.copied == 0 && outcome.identical == 9 && check.identical.count == 9 && shoot.s.names().count == 9)
    }

    /// Exported earlier from its folder opened alone, so there under the
    /// camera's name: it stays that, and its twin gets a suffix.
    @Test func aPhotoThereUnderTheCamerasNameKeepsIt() throws {
        let shoot = try twins(), twin = shoot.photos[0]
        try FileManager.default.copyItem(at: twin.raw!.url(in: shoot.s.source), to: shoot.s.target.appending(path: "DSC00012.ARW"))
        let (naming, _, outcome) = try shoot.export()
        #expect(naming.alreadyNamed == [twin.id: "DSC00012"] && outcome.conflictFree)
        #expect(shoot.s.names() == (Self.files("DSC00012") + Self.files("DSC00012-142307") + Self.files("DSC00013")).sorted())
        #expect(shoot.s.contents("DSC00012.xmp") == Data("rating of 100MSDCF DSC00012".utf8), "its own rating, not its twin's")
        #expect(try shoot.export().2.copied == 0)
    }

    /// Without milliseconds nothing proves the one there is ours: said, and
    /// it goes under its new name. What's there isn't touched.
    @Test func aPhotoThatOnlyMayBeThereIsSaidNotJoined() throws {
        let shoot = try Shoot()
        let twin = try shoot.add("DSC00012", in: "100MSDCF", Self.time(9, 15, 40, digits: nil), seed: 1)
        try shoot.add("DSC00012", in: "101MSDCF", Self.time(14, 23, 7, digits: nil), seed: 3)
        try FileManager.default.copyItem(at: twin.raw!.url(in: shoot.s.source), to: shoot.s.target.appending(path: "DSC00012.ARW"))
        let (naming, _, outcome) = try shoot.export()
        #expect(naming.maybeThere == [twin.id: "DSC00012"] && naming.alreadyNamed.isEmpty && outcome.copied == 6)
        #expect(shoot.s.names() == (["DSC00012.ARW"] + Self.files("DSC00012-091540") + Self.files("DSC00012-142307")).sorted())
    }

    /// A copy of the same photo in two folders: nothing tells them apart,
    /// so both are left out and neither takes the file there.
    @Test func oneFileThereIsNeverTwoPhotos() throws {
        let shoot = try Shoot(), time = Self.time(9, 15, 40)
        let a = try shoot.add("DSC00012", in: "100MSDCF", time), b = try shoot.add("DSC00012", in: "Selects", time)
        try FileManager.default.copyItem(at: a.raw!.url(in: shoot.s.source), to: shoot.s.target.appending(path: "DSC00012.ARW"))
        let (plan, naming, _) = try shoot.plan()
        #expect(naming.alreadyNamed.isEmpty && naming.names.isEmpty && plan.sameNamed == [a.id, b.id], "nothing tells them apart: left out")
    }

    @Test func leftOutWhenTheUserSaysSo() throws {
        let shoot = try twins()
        let (naming, check, outcome) = try shoot.export(suffixes: false)
        #expect(naming.names.isEmpty && check.sameNamed.sorted() == ["100MSDCF/DSC00012", "101MSDCF/DSC00012"])
        #expect(outcome.copied == 3 && shoot.s.names() == Self.files("DSC00013"))
        // Also when one is there already, named by its time.
        try shoot.export([shoot.photos[2]])
        let again = try shoot.plan(suffixes: false)
        #expect(again.naming.names.isEmpty && again.check.sameNamed.count == 2)
    }

    // MARK: Another photo's name in the target

    func single(taken: CaptureTime, digits: String? = "120") throws -> Shoot {
        let shoot = try Shoot()
        try shoot.add("DSC00012", in: "", Self.time(14, 23, 7, digits: digits), seed: 1)
        try shoot.add("DSC00013", in: "", Self.time(14, 23, 8), seed: 2)
        try NameClashTests().photo(shoot.s, "DSC00012.ARW", taken, in: shoot.s.target, seed: 9)
        try shoot.s.file("DSC00012.xmp", bytes: 20, in: shoot.s.target, seed: 9)
        return shoot
    }

    @Test func keepBothPutsOursBesideTheOther() throws {
        let shoot = try single(taken: Self.time(8, 0, 0))
        let theirs = [shoot.s.contents("DSC00012.ARW"), shoot.s.contents("DSC00012.xmp")]
        // Offered, not done: nothing changes until the user says so.
        let offered = try shoot.plan()
        #expect(offered.naming.keepBoth == ["dsc00012": "DSC00012-142307"] && offered.naming.names.isEmpty && offered.check.otherPhotos.count == 1)
        let (_, check, outcome) = try shoot.export(keepingBoth: true)
        #expect(check.conflicts.isEmpty && outcome.copied == 6)
        #expect(shoot.s.names() == (["DSC00012.ARW", "DSC00012.xmp"] + Self.files("DSC00012-142307") + Self.files("DSC00013")).sorted())
        #expect([shoot.s.contents("DSC00012.ARW"), shoot.s.contents("DSC00012.xmp")] == theirs)
        // Next time it's found there, with nothing to ask.
        let again = try shoot.export()
        #expect(again.0.alreadyNamed == ["dsc00012": "DSC00012-142307"] && again.1.conflicts.isEmpty && again.2.copied == 0)
        // Also once the other photo is gone.
        for name in ["DSC00012.ARW", "DSC00012.xmp"] { try FileManager.default.removeItem(at: shoot.s.target.appending(path: name)) }
        #expect(try shoot.export().2.copied == 0 && shoot.s.names().count == 6)
    }

    /// The same with a camera that writes no milliseconds, and one kind
    /// after the other.
    @Test func keepBothIsFoundAgainWithoutMilliseconds() throws {
        let shoot = try single(taken: Self.time(8, 0, 0), digits: nil)
        try shoot.export(kind: .raw, keepingBoth: true)
        #expect(shoot.s.names().contains("DSC00012-142307.ARW"))
        let (naming, check, outcome) = try shoot.export()
        #expect(naming.alreadyNamed == ["dsc00012": "DSC00012-142307"] && check.conflicts.isEmpty && outcome.copied == 2)
        #expect(shoot.s.names() == (["DSC00012.ARW", "DSC00012.xmp"] + Self.files("DSC00012-142307") + Self.files("DSC00013")).sorted())
        #expect(try shoot.export().2.copied == 0)
    }

    /// Another camera's photo of the same second under our suffixed name,
    /// with no milliseconds to tell: never taken for ours. No rating of ours
    /// goes beside it; the user is asked.
    @Test func anotherCamerasPhotoOfTheSameSecondIsNotOurs() throws {
        for other in ["DSC00012-142307.ARW", "DSC00012-142307.JPG"] {
            let shoot = try single(taken: Self.time(8, 0, 0), digits: nil)
            try NameClashTests().photo(shoot.s, other, Self.time(14, 23, 7, digits: nil), bytes: 260, in: shoot.s.target, seed: 8)
            let before = shoot.s.names()
            for keepingBoth in [false, true] {
                let (naming, check, outcome) = try shoot.export(keepingBoth: keepingBoth)
                #expect(naming.names.isEmpty && check.otherPhotos.map(\.stem) == ["DSC00012"] && outcome.leftOut == ["DSC00012"])
            }
            #expect(shoot.s.names() == (before + Self.files("DSC00013")).sorted())
        }
    }

    /// Its twin has no capture time: that one keeps the camera's name, alone.
    @Test func aTwinWithoutACaptureTimeKeepsTheCamerasName() throws {
        let shoot = try Shoot()
        try shoot.add("DSC00012", in: "100MSDCF", nil, seed: 1)
        try shoot.add("DSC00012", in: "101MSDCF", Self.time(14, 23, 7), seed: 3)
        let (_, _, outcome) = try shoot.export()
        #expect(outcome.sameNamed.isEmpty && shoot.s.names() == (Self.files("DSC00012") + Self.files("DSC00012-142307")).sorted())
        #expect(shoot.s.contents("DSC00012.xmp") == Data("rating of 100MSDCF DSC00012".utf8))
        #expect(try shoot.export().2.copied == 0)
    }

    /// The suffixed name is another photo's too (same second, two cameras):
    /// milliseconds; and with those taken as well, only Skip and Replace.
    @Test func aTakenSuffixGetsMilliseconds() throws {
        let shoot = try single(taken: Self.time(8, 0, 0))
        try NameClashTests().photo(shoot.s, "DSC00012-142307.ARW", Self.time(14, 23, 7, digits: "500"), in: shoot.s.target, seed: 8)
        #expect(try shoot.plan().naming.keepBoth == ["dsc00012": "DSC00012-142307-120"])
        try shoot.s.file("DSC00012-142307-120.WAV", bytes: 5, in: shoot.s.target)
        #expect(try shoot.plan().naming.keepBoth.isEmpty && shoot.plan().check.otherPhotos.count == 1)
    }

    /// A changed rating of a photo there under its suffixed name goes over
    /// its own sidecar, after the same question as always.
    @Test func aRatingFollowsItsPhotosNameThere() throws {
        let shoot = try twins()
        try shoot.export()
        let id = shoot.photos[2].id, url = ShootFolder.url("101MSDCF", in: shoot.s.source).appending(path: "DSC00012.xmp")
        try Data("a newer rating".utf8).write(to: url)
        shoot.sidecars[id] = try fs.fingerprint(of: url)
        let found = try shoot.plan().check
        #expect(found.conflicts.map(\.stem) == ["DSC00012-142307"] && found.onlySidecarsDiffer && found.sidecarPairs.map(\.theirs.name) == ["DSC00012-142307.xmp"])
        try shoot.export(choosing: .replaceChanged)
        #expect(shoot.s.contents("DSC00012-142307.xmp") == Data("a newer rating".utf8))
        #expect(shoot.s.contents("DSC00012-091540.xmp") == Data("rating of 100MSDCF DSC00012".utf8))
    }

    /// The new name is taken between the page and the copy: that photo
    /// waits for the user, the rest goes.
    @Test func aNameTakenMeanwhileIsLeftForReview() throws {
        let shoot = try twins()
        let (plan, _, check) = try shoot.plan()
        try NameClashTests().photo(shoot.s, "DSC00012-142307.ARW", Self.time(1, 1, 1), in: shoot.s.target, seed: 9)
        let outcome = Exporter.run(plan, from: shoot.s.source, to: shoot.s.target, check: check, confirmed: [], choice: .skip, read: fs, write: fs)
        #expect(outcome.unconfirmed == ["DSC00012-142307"] && outcome.copied == 6)
        #expect(shoot.s.names() == (["DSC00012-142307.ARW"] + Self.files("DSC00012-091540") + Self.files("DSC00013")).sorted())
    }

    /// A photo really called like another one's suffixed name.
    @Test func aCamerasNameIsNeverGivenToAnotherPhoto() throws {
        let shoot = try twins()
        try shoot.add("DSC00012-142307", in: "100MSDCF", Self.time(20, 0, 0), seed: 6)
        // Also when that one isn't exported.
        #expect(Set(try shoot.plan(Array(shoot.photos.prefix(3))).naming.names.values) == ["DSC00012-091540", "DSC00012-142307-120"])
        let (naming, _, outcome) = try shoot.export()
        #expect(outcome.sameNamed.isEmpty && Set(naming.names.values) == ["DSC00012-091540", "DSC00012-142307-120"])
        #expect(shoot.s.contents("DSC00012-142307.xmp") == Data("rating of 100MSDCF DSC00012-142307".utf8))
    }

    /// The look afterwards goes by the names there.
    @Test func theCheckAfterwardsLooksUnderTheNewNames() async throws {
        let shoot = try twins()
        let outcome = try shoot.export().2
        guard case .done(let report) = await ExportCheck.run(outcome.expected, in: shoot.s.target, using: fs) else { return #expect(Bool(false)) }
        #expect(report.checked == 9 && report.problems.isEmpty)
        try FileManager.default.removeItem(at: shoot.s.target.appending(path: "DSC00012-142307.HIF"))
        guard case .done(let after) = await ExportCheck.run(outcome.expected, in: shoot.s.target, using: fs) else { return #expect(Bool(false)) }
        #expect(after.missing == ["DSC00012-142307.HIF"])
    }

    /// A stop leaves whole photos only, also under new names.
    @Test func aStopLeavesNoHalfNamedPhoto() throws {
        for steps in 0 ..< 40 {
            let shoot = try twins()
            let (plan, _, check) = try shoot.plan()
            var asked = 0
            _ = Exporter.run(plan, from: shoot.s.source, to: shoot.s.target, check: check, confirmed: [], choice: .skip, read: fs, write: fs, chunk: 64,
                             shouldStop: { asked += 1; return asked > steps })
            for stem in ["DSC00012-091540", "DSC00012-142307", "DSC00013"] {
                let there = shoot.s.names().filter { $0.hasPrefix(stem + ".") }
                #expect(there.isEmpty || there == Self.files(stem), "stopped at \(steps): \(there)")
            }
            #expect(!shoot.s.names().contains(where: ExportName.isTemp))
        }
    }
}

private extension Exporter.Outcome {
    var conflictFree: Bool { failure == nil && unconfirmed.isEmpty && unfinished.isEmpty && leftOut.isEmpty && sameNamed.isEmpty && kept.isEmpty }
}
