import Foundation
import PhotoXExport
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import Testing
@testable import PhotoXMobile

/// The Export page's model, on real scratch folders in the temp directory:
/// a "card" with the photos and a target folder.
@MainActor
struct ExportModelTests {
    final class Folders {
        let root = FileManager.default.temporaryDirectory.appending(path: "ExportModelTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        var source: URL { root.appending(path: "100MSDCF", directoryHint: .isDirectory) }
        var target: URL { root.appending(path: "Picks", directoryHint: .isDirectory) }

        init() throws {
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func write(_ name: String, _ bytes: Int, seed: UInt8 = 1, in folder: URL? = nil) throws {
            let data = Data((0 ..< bytes).map { UInt8(truncatingIfNeeded: $0 &* 7) &+ seed })
            try data.write(to: (folder ?? source).appending(path: name))
        }

        func contents(_ name: String, in folder: URL? = nil) -> Data? {
            try? Data(contentsOf: (folder ?? target).appending(path: name))
        }

        func names() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []).sorted()
        }
    }

    func model(_ f: Folders, read: any FileSystem = LocalFileSystem(), write: any ExportFileSystem = LocalFileSystem()) async throws -> ExportModel {
        let index = try await Indexer.index(f.source, using: LocalFileSystem())
        let model = ExportModel(folder: f.source, photos: index.photos, filter: PhotoFilter(), scores: [:], unsaved: [], saving: false,
                                read: read, write: write, photosLibrary: FakePhotos.shared, photosAlbums: FakePhotos.shared,
                                record: PhotosRecord(url: f.root.appending(path: "photos.log")))
        try await until { model.sidecars != nil }
        return model
    }

    func until(_ done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            guard ContinuousClock.now - start < .seconds(10) else { throw Timeout() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    struct Timeout: Error {}

    /// A sidecar saved again while the confirm alert is up differs from
    /// the copy in the target now, but the alert didn't show it: its photo
    /// isn't touched, the result says so, and Review asks about it. Replace
    /// goes over only the files the alert showed.
    @Test func theConfirmAlertNeverReplacesWhatItDidntShow() async throws {
        for replacing in [false, true] {
            let f = try Folders()
            try f.write("DSC00001.HIF", 100)
            try f.write("DSC00001.xmp", 50, seed: 2)
            try f.write("DSC00002.HIF", 100, seed: 4)
            try f.write("DSC00002.xmp", 50, seed: 5)
            // Exported before: the target has them all, identical.
            let first = try await model(f)
            first.choose(f.target)
            try await until { first.check != nil }
            #expect(!first.needsConfirmation)
            first.start(.skip)
            try await until { first.isDone }
            first.close()
            // With Replace: DSC00002 has another sidecar there now.
            if replacing { try f.write("DSC00002.xmp", 40, seed: 9, in: f.target) }

            let model = try await model(f)
            model.choose(f.target)
            try await until { model.check != nil }
            #expect(model.check?.differing.count == (replacing ? 1 : 0) && model.needsConfirmation)
            let before = f.contents("DSC00001.xmp")

            // The alert opens, and a score lands while it's up.
            model.askToConfirm()
            try f.write("DSC00001.xmp", 60, seed: 3)
            model.scoresChanged(scores: [:], unsaved: [], saving: false)
            try await until { model.sidecars != nil && model.check?.changed.contains { $0.stem == "DSC00001" } == true }
            #expect(model.confirming?.differing.count == (replacing ? 1 : 0), "the alert shows what it showed")

            model.start(.replaceAll)   // "Export", or "Replace it"
            try await until { model.isDone }
            #expect(f.contents("DSC00001.xmp") == before, "kept: the alert didn't offer to replace it")
            #expect(f.contents("DSC00002.xmp") == f.contents("DSC00002.xmp", in: f.source))
            guard case .copied(let outcome) = model.run else { Issue.record("not copied"); continue }
            #expect(outcome.failure == nil && outcome.unconfirmed == ["DSC00001"] && outcome.kept.isEmpty && outcome.replaced == (replacing ? 1 : 0))
            // Review: back on the page, which asks about it now.
            model.review()
            #expect(model.run == .idle)
            model.scoresChanged(scores: [:], unsaved: [], saving: false)
            try await until { model.sidecars != nil && model.check != nil }
            #expect(model.check?.conflicts.map(\.stem) == ["DSC00001"] && model.blocked == nil && model.needsConfirmation)
            model.askToConfirm()
            model.start(.replaceChanged)
            try await until { model.isDone }
            #expect(f.contents("DSC00001.xmp") == f.contents("DSC00001.xmp", in: f.source))
            model.close()
        }
    }

    /// A score lands while the confirm alert is up: the sidecars are looked
    /// up again, and the choice the user then taps waits for that instead
    /// of being dropped.
    @Test func aChoiceTappedWhileTheSidecarsAreLookedUpAgainStarts() async throws {
        let f = try Folders()
        try f.write("DSC00001.HIF", 100)
        try f.write("notes.txt", 5, in: f.target)
        let model = try await model(f)
        model.choose(f.target)
        try await until { model.check != nil }
        #expect(model.needsConfirmation)
        model.askToConfirm()
        model.scoresChanged(scores: [:], unsaved: [], saving: false)
        #expect(model.blocked != nil, "looking the sidecars up again")
        model.start(.skip)
        try await until { model.isDone }
        guard case .copied(let outcome) = model.run else { Issue.record("not copied"); return }
        #expect(outcome.failure == nil && outcome.copied == 1)
        model.close()
    }

    /// A change that's only pending (or slow) leaves the sidecars on disk
    /// as they were: no new lookup (on a share, a round trip per photo),
    /// and nothing blocks Export.
    @Test func aPendingChangeDoesntLookTheSidecarsUpAgain() async throws {
        let f = try Folders()
        try f.write("DSC00001.HIF", 100)
        let model = try await model(f)
        model.choose(f.target)
        try await until { model.check != nil }
        model.scoresChanged(scores: [:], unsaved: [], saving: false, sidecarWritten: false)
        #expect(model.blocked == nil, "the sidecars as looked up stay")
        model.scoresChanged(scores: [:], unsaved: [], saving: false, sidecarWritten: true)
        #expect(model.blocked != nil, "a write landed: looked up again")
        model.close()
    }

    /// A choice waiting for a lookup never starts something the alert
    /// didn't show: changing where or what to export, or closing the page,
    /// drops it, and a score change that couldn't be saved meanwhile asks
    /// again (with its warning) instead of starting.
    @Test func aWaitingChoiceNeverStartsWhatTheAlertDidntShow() async throws {
        for change in ["photos", "kind", "close", "unsaved"] {
            let f = try Folders()
            try f.write("DSC00001.HIF", 100)
            try f.write("DSC00001.ARW", 200, seed: 5)
            try f.write("notes.txt", 5, in: f.target)
            let model = try await model(f)
            model.choose(f.target)
            try await until { model.check != nil }
            model.askToConfirm()
            // A score lands (and, for "unsaved", is still being saved).
            model.scoresChanged(scores: [:], unsaved: [], saving: change == "unsaved")
            model.start(.skip)
            #expect(model.waiting == .skip, "\(change): the choice waits")
            switch change {
            case "photos": model.destination = .photos
            case "kind": model.kind = .raw
            case "close": model.close()
            default: model.scoresChanged(scores: [:], unsaved: ["DSC00001"], saving: false)   // the save failed
            }
            if change != "close" { try await until { model.sidecars != nil } }
            try await Task.sleep(for: .milliseconds(300))
            #expect(model.run == .idle, "\(change): nothing started")
            #expect(f.names() == ["notes.txt"], "\(change): nothing copied")
            if change == "unsaved" { #expect(model.reconfirm == 1, "asked again") }
            model.close()
        }
    }

    /// A waiting choice locks the page; Cancel, or picking a folder again,
    /// drops it, and a new folder's check is never shown with the old one's
    /// frozen counts.
    @Test func cancelOrAnotherFolderDropsAWaitingChoice() async throws {
        for how in ["cancel", "choose"] {
            let f = try Folders()
            try f.write("DSC00001.HIF", 100)
            try f.write("notes.txt", 5, in: f.target)
            let other = f.root.appending(path: "Other", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            let model = try await model(f)
            model.choose(f.target)
            try await until { model.check != nil }
            model.askToConfirm()
            model.scoresChanged(scores: [:], unsaved: [], saving: false)
            model.start(.skip)
            #expect(model.waiting == .skip && model.locksPage, "\(how)")
            if how == "cancel" { model.cancelWaiting() } else { model.choose(other) }
            #expect(model.waiting == nil && !model.locksPage, "\(how)")
            if how == "choose" { #expect(model.confirming == nil, "the old folder's alert is gone") }
            try await until { model.sidecars != nil && !model.scanning }
            try await Task.sleep(for: .milliseconds(300))
            #expect(model.run == .idle && f.names() == ["notes.txt"], "\(how)")
            model.close()
        }
    }

    /// The alert asked for again is taken once per ask, and isn't shown
    /// after the page closed, the user left the app or chose Photos.
    @Test func theAlertIsAskedAgainOnlyOnAnOpenPageThatNeedsIt() async throws {
        for change in ["none", "close", "left", "photos"] {
            let f = try Folders()
            try f.write("DSC00001.HIF", 100)
            try f.write("notes.txt", 5, in: f.target)
            let model = try await model(f)
            model.choose(f.target)
            try await until { model.check != nil }
            model.askToConfirm()
            model.scoresChanged(scores: [:], unsaved: ["DSC00001"], saving: false)   // a save failed
            try await until { model.sidecars != nil }
            model.start(.skip)
            #expect(model.reconfirm == 1 && model.run == .idle, "\(change)")
            switch change {
            case "close": model.close()
            case "left": model.leftApp()
            case "photos": model.destination = .photos
            default: break
            }
            let ask = try #require(model.takeReask())
            #expect(model.stillAsks(ask) == (change == "none"), "\(change)")
            #expect(model.takeReask() == nil, "\(change): once per ask (the page appearing again doesn't ask)")
            model.close()
        }
    }

    /// A closed page never starts: its folder's access and claim are given
    /// up (an alert shown late can't start a copy).
    @Test func aClosedPageNeverStarts() async throws {
        let f = try Folders()
        try f.write("DSC00001.HIF", 100)
        let model = try await model(f)
        model.choose(f.target)
        try await until { model.check != nil }
        #expect(model.blocked == nil)
        model.close()
        model.start(.skip)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.run == .idle && f.names().isEmpty)
    }

    /// Scores that couldn't be saved after the alert opened: its choice
    /// doesn't start; the alert asks again, with its warning.
    @Test func aChoiceAfterNewUnsavedScoresAsksAgain() async throws {
        let f = try Folders()
        try f.write("DSC00001.HIF", 100)
        try f.write("notes.txt", 5, in: f.target)
        let model = try await model(f)
        model.choose(f.target)
        try await until { model.check != nil }
        model.askToConfirm()
        model.scoresChanged(scores: [:], unsaved: ["DSC00001"], saving: false)   // a save failed
        try await until { model.sidecars != nil }
        model.start(.skip)
        #expect(model.run == .idle && model.reconfirm == 1)
        // Asked again (it warns of them now): the choice there exports.
        model.askToConfirm()
        model.start(.skip)
        try await until { model.isDone }
        guard case .copied(let outcome) = model.run else { Issue.record("not copied"); return }
        #expect(outcome.failure == nil && outcome.copied == 1)
        model.close()
    }

    /// Room for the new file, not for replacing the one that differs too
    /// (each is written in full before it goes over the old one): the
    /// page lets Export start only as the run will.
    @Test func thePageAndTheRunAgreeOnSpace() async throws {
        for free: Int64 in [150, 200] {
            let f = try Folders()
            try f.write("DSC00001.HIF", 100)
            // There already, but for its sidecar, which differs.
            try f.write("DSC00002.HIF", 100, seed: 4)
            try FileManager.default.copyItem(at: f.source.appending(path: "DSC00002.HIF"), to: f.target.appending(path: "DSC00002.HIF"))
            try f.write("DSC00002.xmp", 100, seed: 4)
            try f.write("DSC00002.xmp", 90, seed: 9, in: f.target)
            let model = try await model(f, write: SmallDisk(free: free))
            model.choose(f.target)
            try await until { model.check != nil }
            #expect(model.check?.differing.count == 1 && model.targetFree == free, "free space as the run reads it")
            #expect(model.blocked == nil, "the new file fits")
            model.askToConfirm()
            let fits = free >= 200
            #expect((model.tooBig[.replaceChanged] == nil) == fits, "Replace is offered only when it fits")
            if !fits { #expect(model.tooBig[.replaceChanged]?.need == 200 && model.tooBig[.replaceChanged]?.free == free) }
            model.start(fits ? .replaceChanged : .skip)
            try await until { model.isDone }
            guard case .copied(let outcome) = model.run else { Issue.record("not copied"); continue }
            #expect(outcome.failure == nil && outcome.copied == (fits ? 2 : 1) && outcome.kept == (fits ? [] : ["DSC00002.xmp"]))
            model.close()
        }
    }

    /// Another photo has DSC00001's name in the target: left out of the
    /// counts, the space and the run unless Replace All is chosen, and then
    /// the whole photo is swapped, its old sidecar gone.
    @Test func aPhotoWhoseNameAnotherHas() async throws {
        for (choice, replaced) in [(ConflictChoice.skip, false), (.replaceChanged, false), (.replaceAll, true)] {
            let f = try Folders()
            try f.write("DSC00001.HIF", 100)
            try f.write("DSC00002.HIF", 100, seed: 4)
            try f.write("DSC00001.HIF", 70, seed: 9, in: f.target)
            try f.write("DSC00001.xmp", 30, seed: 9, in: f.target)
            let model = try await model(f, write: SmallDisk(free: 220))
            model.choose(f.target)
            try await until { model.check != nil }
            for kind in [ExportKind.compressed, .both] {
                model.kind = kind
                #expect(model.check?.otherPhotos.map(\.stem) == ["DSC00001"] && model.check?.changed.isEmpty == true)
                #expect(model.filesToCopy(choice)?.count == (replaced ? 2 : 1) && model.blocked == nil)
            }
            #expect(model.needsConfirmation && model.check?.asksTwice == true)
            model.askToConfirm()
            #expect(model.tooBig.isEmpty)
            model.start(choice)
            try await until { model.isDone }
            guard case .copied(let outcome) = model.run else { Issue.record("not copied"); return }
            #expect(outcome.copied == (replaced ? 2 : 1) && outcome.removed == (replaced ? 1 : 0) && outcome.leftOut == (replaced ? [] : ["DSC00001"]))
            #expect(f.names() == (replaced ? ["DSC00001.HIF", "DSC00002.HIF"] : ["DSC00001.HIF", "DSC00001.xmp", "DSC00002.HIF"]))
            #expect((f.contents("DSC00001.HIF") == f.contents("DSC00001.HIF", in: f.source)) == replaced)
            model.close()
        }
        // One that can't be replaced, and nothing else: Export says why.
        let f = try Folders()
        try f.write("DSC00001.HIF", 100)
        try f.write("DSC00001.ARW", 70, seed: 9, in: f.target)
        let model = try await model(f)
        model.choose(f.target)
        try await until { model.check != nil }
        #expect(model.blocked?.contains("new folder") == true)
        model.close()
    }

    /// "Everything is already here" only when it's true: not before the
    /// sidecars were looked up, nor with one that differs or a score that
    /// isn't on disk. Check Again sees a file deleted since.
    @Test func everythingIsHereOnlyWhenItIs() async throws {
        let f = try Folders()
        for name in ["DSC00001.HIF", "DSC00001.ARW", "DSC00002.HIF"] { try f.write(name, 100, seed: 3) }
        try f.write("DSC00001.xmp", 50, seed: 2)
        for name in ["DSC00001.HIF", "DSC00001.ARW", "DSC00002.HIF"] {   // all but the sidecar
            try FileManager.default.copyItem(at: f.source.appending(path: name), to: f.target.appending(path: name))
        }
        let held = HeldLookup()
        let index = try await Indexer.index(f.source, using: LocalFileSystem())
        let early = ExportModel(folder: f.source, photos: index.photos, filter: PhotoFilter(), scores: [:], unsaved: [], saving: false,
                                read: held, write: LocalFileSystem(), photosLibrary: FakePhotos.shared, photosAlbums: FakePhotos.shared,
                                record: PhotosRecord(url: f.root.appending(path: "photos.log")))
        try await until { held.lookups == 1 }
        early.choose(f.target)
        try await until { early.check != nil }
        #expect(early.check?.identical.count == 3 && early.allThere == nil, "the sidecars aren't known yet")
        held.release()
        try await until { early.sidecars != nil }
        #expect(early.allThere == nil && early.filesToCopy(.skip)?.map(\.name) == ["DSC00001.xmp"])
        early.close()

        try FileManager.default.copyItem(at: f.source.appending(path: "DSC00001.xmp"), to: f.target.appending(path: "DSC00001.xmp"))
        let model = try await model(f)
        model.choose(f.target)
        try await until { model.check != nil }
        #expect(model.allThere == .yes && model.blocked != nil)
        model.kind = .compressed
        #expect(model.allThere == .yes)
        model.scoresChanged(scores: [:], unsaved: ["DSC00001"], saving: false, sidecarWritten: false)
        #expect(model.allThere == .butUnsaved)
        model.scoresChanged(scores: [:], unsaved: [], saving: true, sidecarWritten: false)
        #expect(model.allThere == .butUnsaved)
        model.scoresChanged(scores: [:], unsaved: [], saving: false, sidecarWritten: false)
        #expect(model.allThere == .yes)
        model.isDemo = true
        #expect(model.allThere == nil)
        model.isDemo = false
        try FileManager.default.removeItem(at: f.target.appending(path: "DSC00002.HIF"))
        model.rescan()
        #expect(model.allThere == nil)
        try await until { !model.scanning && model.check != nil }
        #expect(model.allThere == nil && model.filesToCopy(.skip)?.map(\.name) == ["DSC00002.HIF"] && model.blocked == nil)
        try f.write("DSC00001.xmp", 60, seed: 2)
        model.scoresChanged(scores: [:], unsaved: [], saving: false)
        try await until { model.sidecars != nil && model.check?.asksTwice == true }
        #expect(model.allThere == nil)
        model.close()
    }

    /// The result says what the look at the folder afterwards found.
    @Test func theResultSaysWhatTheCheckFound() async throws {
        let f = try Folders()
        try f.write("DSC00001.HIF", 100)
        try f.write("DSC00001.xmp", 50, seed: 2)
        let model = try await model(f)
        model.choose(f.target)
        try await until { model.check != nil }
        model.start(.skip)
        try await until { model.isDone }
        guard case .copied(let outcome) = model.run else { Issue.record("not copied"); return }
        #expect(outcome.check == .done(with(ExportCheck.Report()) { $0.checked = 2 }))
        model.close()
        let good = CheckedText(outcome.check)
        #expect(good?.good == true && good?.title == nil && good?.lines == ["Checked: all 2 files are there."])
        #expect(CheckedText(nil) == nil && CheckedText(.done(.init())) == nil)
        let bad = CheckedText(.done(with(ExportCheck.Report()) {
            $0.checked = 284
            $0.missing = ["a", "b"]
            $0.wrongSize = ["c"]
        }))
        #expect(bad?.good == false && bad?.title == "3 of 284 files aren’t right" && bad?.lines == ["Missing: a, b.", "Wrong size: c."])
        let dates = CheckedText(.done(with(ExportCheck.Report()) {
            $0.checked = 3
            $0.otherDate = ["a.xmp"]
        }))
        #expect(dates?.good == true && dates?.lines.count == 2)
        let locked = CheckedText(.done(with(ExportCheck.Report()) {
            $0.checked = 9
            $0.unreadable = ["a"]
        }))
        #expect(locked?.good == false && locked?.title == "1 of 9 files couldn’t be checked" && locked?.lines.count == 1)
        #expect(CheckedText(.stopped)?.good == false && CheckedText(.couldNot("Input/output error"))?.title == CheckedText.notChecked)
    }

    /// Stop while the folder is being checked: the copies stay, and the
    /// result says they weren't checked. A slow check is said on the page,
    /// for a second at least.
    @Test func theCheckCanBeStoppedAndIsSaidWhenSlow() async throws {
        let f = try Folders()
        for i in 1 ... 64 { try f.write(String(format: "DSC%05d.HIF", i), 100, seed: UInt8(i)) }
        for stops in [true, false] {
            try? FileManager.default.removeItem(at: f.target)
            try FileManager.default.createDirectory(at: f.target, withIntermediateDirectories: true)
            let model = try await model(f, read: SlowTarget(target: f.target, delay: 0.5))
            model.choose(f.target)
            try await until { model.check != nil }
            model.start(.skip)
            // 64 files, 8 at a time, half a second each: 4 s, so there's
            // plenty left when it's first said.
            try await until { if case .copying(let p) = model.run { p.phase == .checking } else { false } }
            let said = ContinuousClock.now
            if stops { model.requestStop() }
            try await until { model.isDone }
            guard case .copied(let outcome) = model.run else { Issue.record("not copied"); return }
            #expect(outcome.copied == 64 && !outcome.stopped && f.names().count == 64)
            if stops {
                #expect(outcome.check == .stopped)
            } else {
                #expect(outcome.check == .done(with(ExportCheck.Report()) { $0.checked = 64 }) && ContinuousClock.now - said > .milliseconds(900))
            }
            model.close()
        }
    }

    private func with<T>(_ value: T, _ change: (inout T) -> Void) -> T {
        var value = value
        change(&value)
        return value
    }

    /// The photos are the same and only ratings changed: PhotoX reads those
    /// .xmp files, just them, and says what changes. A rating that changes
    /// while the page is open is read again; edits only the copy has are
    /// said to be lost.
    @Test func changedRatingsAreSaidAsRatings() async throws {
        func xmp(_ rating: Int, _ label: String? = nil, more: String = "") -> Data {
            let label = label.map { " xmp:Label=\"\($0)\"" } ?? ""
            return Data("""
                <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about=""\
                 xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmp:Rating="\(rating)"\(label)\(more)/></rdf:RDF></x:xmpmeta>
                """.utf8)
        }
        let f = try Folders()
        for i in 1 ... 9 {
            let stem = "DSC0000\(i)"
            try f.write(stem + ".HIF", 100, seed: UInt8(i))
            try xmp(i == 9 ? 2 : 5, i == 2 ? "Green" : nil).write(to: f.source.appending(path: stem + ".xmp"))
            for name in [stem + ".HIF", stem + ".xmp"] {
                try FileManager.default.copyItem(at: f.source.appending(path: name), to: f.target.appending(path: name))
            }
        }
        func there(_ i: Int, _ data: Data) throws { try data.write(to: f.target.appending(path: "DSC0000\(i).xmp")) }
        try there(1, xmp(3, more: " crs:Tint=\"+12\""))
        try there(2, xmp(5, "Red", more: "    "))
        let model = try await model(f)
        model.choose(f.target)
        try await until { model.changes?.count == 2 }
        let first = try #require(RatingsText(model.check, model.changes, photos: 9))
        #expect(first.allHere == "All 9 photos are already here" && first.differ == "2 ratings are different" && first.update == "Update 2 ratings")
        #expect(first.message == "All 9 photos are already there. 2 have a different rating or label. 1 of them also has edits yours doesn’t.")
        #expect(first.lines == ["DSC00001: ★★★ → ★★★★★", "DSC00002: red → green",
                                "1 .xmp there also has edits yours doesn’t (from Lightroom, for example). They’d be lost: DSC00001.",
                                "The photos aren’t touched. This can’t be undone."])

        // The rating changes while the page is open: compared again.
        try xmp(1).write(to: f.source.appending(path: "DSC00001.xmp"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: f.source.appending(path: "DSC00001.xmp").path)
        model.scoresChanged(scores: [:], unsaved: [], saving: false)
        try await until { model.changes?.map(RatingsText.line).first == "DSC00001: ★★★ → ★" }

        // Not read yet, or not all: the question names the files instead.
        #expect(ConflictQuestion(try #require(model.check), choice: .replaceChanged, target: "Picks").message
                == "Overwritten: DSC00001.xmp, DSC00002.xmp.\nThis can’t be undone.")
        // To Photos it doesn't matter, and nothing waits for it.
        model.destination = .photos
        #expect(!model.isComparing && model.changes == nil)
        model.destination = .folder
        try await until { model.changes?.count == 2 }

        // More than the question can name, one of them with no rating change.
        for i in 3 ... 8 { try there(i, xmp(4, more: "     ")) }
        try there(9, xmp(2, more: " crs:Tint=\"+3\""))
        model.rescan()
        try await until { model.changes?.count == 9 }
        let many = try #require(RatingsText(model.check, model.changes, photos: 9))
        #expect(many.count == "9 .xmp files" && many.lines.contains("and 4 more, all listed on the page under Details"))
        #expect(model.changes?.last.map(RatingsText.line) == "DSC00009: same rating, other edits")

        model.askToConfirm()
        #expect(ConflictQuestion(try #require(model.confirming), choice: .replaceChanged, target: "Picks", changes: model.confirmingChanges).title
                == "Update 9 .xmp files in “Picks”?")
        model.start(.replaceChanged)
        try await until { model.isDone }
        guard case .copied(let outcome) = model.run else { Issue.record("not copied"); return }
        #expect(outcome.updatedSidecars == 9 && outcome.copied == 9 && outcome.unconfirmed.isEmpty)
        model.close()
        // Said some other way when a photo's image differs too.
        #expect(RatingsText(nil, nil) == nil)
        #expect(RatingsText.scores(Score(label: .red), Score(rating: Rating(4)!, label: .blue)) == "unrated, red → ★★★★, blue")
        #expect(RatingsText.scores(Score(rating: Rating(2)!), Score(isRejected: true)) == "★★ → rejected")
    }

    /// Sidecars from a server's listing: the exact name, never another
    /// spelling's beside it; a name only in another case, or an unlisted one
    /// in a folder that lists nothing, is the server's to answer; an error
    /// is one, never "no sidecar" (a rating would be left out).
    @Test func sidecarsAreFoundInAServersListing() throws {
        let folder = URL(string: "photox-smb://server/share/100MSDCF/")!
        func at(_ name: String) -> URL { folder.appending(path: name, directoryHint: .notDirectory) }
        let places = [("a", at("A.xmp")), ("b", at("B.xmp")), ("c", at("C.xmp")), ("d", at("D.xmp"))]
        func print(_ name: String, _ size: Int64) -> FileFingerprint { FileFingerprint(name: name, size: size, modificationTimeNanos: 1) }
        let files = [print("A.xmp", 1), print("a.XMP", 2), print("B.XMP", 3), print("A.ARW", 9)]
        let listing = files.map { FolderEntry($0, isFolder: false) } + [FolderEntry(print("D.xmp", 0), isFolder: true)]
        func look(_ server: ListingOnly, cancelled: Bool = false) -> ExportModel.SidecarLookup {
            ExportModel.lookUp(places, using: server, cancelled: { cancelled })
        }

        let folded = ListingOnly(entries: .success(listing), answers: ["B.xmp": .success(print("B.xmp", 3))])
        #expect(look(folded) == .found(["a": print("A.xmp", 1), "b": print("B.xmp", 3)]))
        #expect(folded.asked == ["B.xmp"], "not for C (not there), nor D (a folder)")
        let exact = ListingOnly(entries: .success(listing), answers: [:])
        #expect(look(exact) == .found(["a": print("A.xmp", 1)]), "a server that tells cases apart has no B.xmp")
        for entries in [Result<[FolderEntry]?, FileSystemError>.success([]), .success(nil)] {
            let one = ListingOnly(entries: entries, answers: ["C.xmp": .success(print("C.xmp", 5))])
            #expect(look(one) == .found(["c": print("C.xmp", 5)]) && one.asked.count == 4)
        }
        let down = FileSystemError(.list, name: "100MSDCF", code: ENOTCONN)
        guard case .failed = look(ListingOnly(entries: .failure(down), answers: [:])) else { Issue.record("read as none"); return }
        guard case .failed = look(ListingOnly(entries: .success(listing), answers: ["B.xmp": .failure(down)])) else { Issue.record("read as none"); return }
        #expect(look(folded, cancelled: true) == .cancelled)
    }

    /// Reading a big target says how many files of how many, and about how
    /// long is left, as opening a shoot does; a quick one says nothing. The
    /// settings' number of files is read at a time. Cancel lets go of it.
    @Test func readingTheTargetSaysHowFarItIs() async throws {
        let f = try Folders()
        try f.write("DSC00001.HIF", 100)
        for i in 1 ... 60 { try f.write("other\(i).txt", 5, in: f.target) }
        let slow = CountingLookups(target: f.target, delay: 0.1)
        let index = try await Indexer.index(f.source, using: LocalFileSystem())
        func page(inFlight: Int, _ fs: any FileSystem) -> ExportModel {
            ExportModel(folder: f.source, photos: index.photos, filter: PhotoFilter(), scores: [:], unsaved: [], saving: false,
                        settings: .init(inFlight: { _ in inFlight }), read: fs, write: LocalFileSystem(), photosLibrary: FakePhotos.shared,
                        photosAlbums: FakePhotos.shared, record: PhotosRecord(url: f.root.appending(path: "photos.log")))
        }
        let model = page(inFlight: 3, slow)
        model.choose(f.target)
        #expect(model.scanning && model.readingProgress == nil, "nothing in the first second")
        var seen: [ExportModel.ReadingProgress] = []
        try await until {
            if let p = model.readingProgress, seen.last != p { seen.append(p) }
            return !model.scanning
        }
        #expect(slow.most == 3, "\(slow.most) at a time")
        #expect(seen.count > 3 && seen.allSatisfy { $0.total == 60 && $0.done > 10 } && seen.map(\.done) == seen.map(\.done).sorted())
        #expect(seen.contains { $0.secondsLeft.map { $0 < 2 } == true && $0.filesPerSecond.map { (15 ... 40).contains($0) } == true })
        #expect(model.readingProgress == nil && model.check?.existingFiles == 60)
        model.close()
        #expect(ExportView.readingTime(.init(done: 1, total: 9, secondsLeft: 11.2, filesPerSecond: 340.4)) == "About 12 s left · 340 files/s")
        #expect(ExportView.readingTime(.init(done: 0, total: 9)) == "Estimating…")

        let quick = page(inFlight: 3, LocalFileSystem())
        quick.choose(f.target)
        try await until { #expect(quick.readingProgress == nil); return !quick.scanning }
        quick.close()

        let cancelled = page(inFlight: 3, CountingLookups(target: f.target, delay: 0.1))
        cancelled.choose(f.target)
        try await until { cancelled.readingProgress != nil }
        cancelled.cancelReading()
        #expect(cancelled.target == nil && !cancelled.scanning && cancelled.readingProgress == nil && cancelled.blocked == "Choose a folder first.")
        try await Task.sleep(for: .milliseconds(400))
        #expect(cancelled.check == nil && cancelled.target == nil, "what was read is dropped")
        cancelled.choose(f.target)
        try await until { cancelled.check?.existingFiles == 60 }
        cancelled.close()
    }

    /// What the second question says for each choice.
    @Test func theSecondQuestionNamesWhatHappens() async throws {
        let f = try Folders()
        for i in 1 ... 3 { try f.write("DSC0000\(i).HIF", 100, seed: UInt8(i)) }
        try f.write("DSC00001.xmp", 50, seed: 2)
        try FileManager.default.copyItem(at: f.source.appending(path: "DSC00001.HIF"), to: f.target.appending(path: "DSC00001.HIF"))
        try f.write("DSC00001.xmp", 40, seed: 9, in: f.target)
        try f.write("DSC00002.HIF", 40, seed: 9, in: f.target)
        try f.write("DSC00002.xmp", 30, seed: 9, in: f.target)
        try f.write("DSC00003.ARW", 30, seed: 9, in: f.target)   // can't be replaced
        let model = try await model(f)
        model.choose(f.target)
        try await until { model.check != nil }
        let check = try #require(model.check)
        let skip = ConflictQuestion(check, choice: .skip, target: "Picks")
        #expect(!skip.replaces && skip.message == "Kept as they are there: DSC00001.xmp.\nNot exported: DSC00002, DSC00003.")
        let changed = ConflictQuestion(check, choice: .replaceChanged, target: "Picks")
        #expect(changed.title == "Replace 1 file in “Picks”?" && changed.replaces)
        #expect(changed.message == "Overwritten: DSC00001.xmp.\nThis can’t be undone.\nNot exported: DSC00002, DSC00003.")
        let all = ConflictQuestion(check, choice: .replaceAll, target: "Picks")
        #expect(all.title == "Replace 3 files in “Picks”?")
        #expect(all.message == "Overwritten: DSC00001.xmp.\nA different photo is replaced: DSC00002.\nDeleted, its old sidecar: DSC00002.xmp.\nThis can’t be undone.\nNot exported: DSC00003.")
        #expect(ConflictQuestion.names((1 ... 9).map(String.init)) == "1, 2, 3, 4, 5 and 4 more")
        // More names than fit: the page lists them all.
        for i in 1 ... 8 {
            try f.write("DSC0010\(i).HIF", 100, seed: UInt8(i))
            try f.write("DSC0010\(i).HIF", 40, seed: 9, in: f.target)
        }
        let many = try await self.model(f)
        many.choose(f.target)
        try await until { many.check != nil }
        let long = ConflictQuestion(try #require(many.check), choice: .replaceAll, target: "Picks").message
        #expect(long.contains("DSC00102, DSC00103, DSC00104 and 4 more") && long.contains("listed on the page"))
        many.close()
        model.close()
    }

    /// The capture times the index read reach the comparison: another
    /// photo of the same name, size and date is seen, and the same photo is
    /// known on a drive that shifted its date, or by a cut-off copy.
    @Test func theIndexedCaptureTimeTellsPhotosApart() async throws {
        let photo = TestLaunch.burstJPEG(seconds: 5.2, sequence: 1), other = TestLaunch.burstJPEG(seconds: 5.4, sequence: 1)
        #expect(photo.count == other.count)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for (there, shift, clash) in [(other, 0.0, true), (photo, 0, false), (photo, 3600, false), (other, 3600, true), (photo.dropLast(9), 0, false)] {
            let f = try Folders()
            // Its header is read whatever the name says; a RAW is what
            // can have another photo's size.
            for (folder, data, date) in [(f.source, photo, date), (f.target, there, date + shift)] {
                let url = folder.appending(path: "DSC00001.ARW")
                try data.write(to: url)
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            }
            let model = try await model(f)
            #expect(model.photos.first?.metadata?.captureTime?.subsecondDigits != nil)
            model.choose(f.target)
            try await until { model.check != nil }
            #expect(model.check?.otherPhotos.map(\.stem) == (clash ? ["DSC00001"] : []))
            #expect(model.check?.identical.count == (!clash && there.count == photo.count ? 1 : 0))
            model.close()
        }
    }

    /// Two subfolders' photos with one name: neither goes, also into an
    /// empty folder; the page asks first, and with nothing else to copy it
    /// says why and doesn't send the user to another folder.
    @Test func photosThatShareANameInTheExportAreLeftOut() async throws {
        for others in [true, false] {
            let f = try Folders()
            var photos: [IndexedPhoto] = []
            for (folder, name) in [("A", "DSC00001.HIF"), ("B", "DSC00001.HIF")] + (others ? [("B", "DSC00002.HIF")] : []) {
                let dir = f.source.appending(path: folder, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try f.write(name, 100, in: dir)
                let file = PhotoFile(fingerprint: try LocalFileSystem().fingerprint(of: dir.appending(path: name)), role: .compressed, folder: folder)
                var photo = try #require(try await Indexer.index(dir, using: LocalFileSystem()).photos.first { $0.photo.compressed?.name == name })
                photo.photo = Photo(stem: photo.photo.stem, compressed: file)
                photos.append(photo)
            }
            let model = ExportModel(folder: f.source, photos: photos, filter: PhotoFilter(), scores: [:], unsaved: [], saving: false,
                                    shown: ShootNames(cameraFolders: ["A", "B"]),
                                    read: LocalFileSystem(), write: LocalFileSystem(), photosLibrary: FakePhotos.shared, photosAlbums: FakePhotos.shared,
                                    record: PhotosRecord(url: f.root.appending(path: "photos.log")))
            model.choose(f.target)
            try await until { model.sidecars != nil && model.check != nil }
            #expect(model.check?.sameNamed == ["A/DSC00001", "B/DSC00001"] && model.check?.conflicts.isEmpty == true && model.needsConfirmation)
            #expect(model.filesToCopy(.replaceAll)?.count == (others ? 1 : 0))
            if others {
                model.askToConfirm()
                model.start(.skip)
                try await until { model.isDone }
                guard case .copied(let outcome) = model.run else { Issue.record("not copied"); continue }
                #expect(outcome.copied == 1 && outcome.sameNamed.count == 2 && f.names() == ["DSC00002.HIF"])
            } else {
                #expect(model.blocked?.contains("share a name") == true)
            }
            model.close()
        }
    }

    /// The same with capture times: both go, each named by its own, with
    /// nothing to ask; the user can leave them out instead, and change back.
    @Test func photosThatShareANameGetTheirCaptureTime() async throws {
        let f = try Folders()
        var photos: [IndexedPhoto] = []
        for (folder, name, seconds) in [("A", "DSC00001.JPG", 5.2), ("B", "DSC00001.JPG", 65.4), ("B", "DSC00002.JPG", 70)] {
            let dir = f.source.appending(path: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try TestLaunch.burstJPEG(seconds: seconds, sequence: 1).write(to: dir.appending(path: name))
            var photo = try #require(try await Indexer.index(dir, using: LocalFileSystem()).photos.first { $0.photo.compressed?.name == name })
            photo.photo = Photo(stem: photo.photo.stem, compressed: PhotoFile(fingerprint: try #require(photo.photo.compressed).fingerprint, role: .compressed, folder: folder))
            photos.append(photo)
        }
        let shared = SharedNames(photos.map(\.photo), captureTimes: Dictionary(uniqueKeysWithValues: photos.compactMap { p in p.metadata?.captureTime.map { (p.id, $0) } }))
        // One twin alone gets the same name: it doesn't depend on the filter.
        for (exported, names) in [(Array(photos[1...]), ["DSC00001-100105.JPG", "DSC00002.JPG"]),
                                  (photos, ["DSC00001-100005.JPG", "DSC00001-100105.JPG", "DSC00002.JPG"])] {
            let model = ExportModel(folder: f.source, photos: exported, filter: PhotoFilter(), scores: [:], unsaved: [], saving: false, shared: shared, shown: ShootNames(cameraFolders: ["A", "B"]),
                                    read: LocalFileSystem(), write: LocalFileSystem(), photosLibrary: FakePhotos.shared, photosAlbums: FakePhotos.shared,
                                    record: PhotosRecord(url: f.root.appending(path: "photos.log")))
            model.choose(f.target)
            try await until { model.sidecars != nil && model.check != nil }
            #expect(model.check?.asksTwice == false && model.plan.files.map(\.name).sorted() == names)
            if exported.count == 3 {
                #expect(model.renamed(model.naming.suffixed) == ["A/DSC00001 → DSC00001-100005", "B/DSC00001 → DSC00001-100105"])
                model.addsSuffixes = false
                #expect(model.check?.sameNamed == ["A/DSC00001", "B/DSC00001"])
                model.addsSuffixes = true
                #expect(model.check?.identical.count == 2, "exported before: found under the same names")
            }
            model.askToConfirm()
            model.start(.skip)
            try await until { model.isDone }
            guard case .copied(let outcome) = model.run, case .done(let report) = outcome.check else { Issue.record("not checked"); continue }
            #expect(outcome.failure == nil && report.problems.isEmpty && f.names() == names)
            model.close()
        }
    }

    /// Another photo has the name in the target: Keep Both is its only
    /// question, and other conflicts are still asked about after it.
    @Test func keepBothAsksOnceAndTouchesNothingThere() async throws {
        for ratingDiffers in [false, true] {
            let f = try Folders()
            for (name, seconds) in [("DSC00001.JPG", 5.2), ("DSC00002.JPG", 6.4)] {
                try TestLaunch.burstJPEG(seconds: seconds, sequence: 1).write(to: f.source.appending(path: name))
            }
            try TestLaunch.burstJPEG(seconds: 900.1, sequence: 1).write(to: f.target.appending(path: "DSC00001.JPG"))
            if ratingDiffers {
                try FileManager.default.copyItem(at: f.source.appending(path: "DSC00002.JPG"), to: f.target.appending(path: "DSC00002.JPG"))
                try f.write("DSC00002.xmp", 40, seed: 2)
                try f.write("DSC00002.xmp", 50, seed: 3, in: f.target)
            }
            let theirs = f.contents("DSC00001.JPG")
            let model = try await model(f)
            model.choose(f.target)
            try await until { model.check != nil }
            #expect(model.check?.otherPhotos.map(\.stem) == ["DSC00001"] && !model.keepsBoth)
            model.askToConfirm()
            #expect(model.canKeepBoth == 1)
            #expect(model.keepBoth() == !ratingDiffers && model.keepsBoth && model.canKeepBoth == 0)
            #expect(model.reconfirm == (ratingDiffers ? 1 : 0), "asked again for the rating")
            #expect(model.confirming?.otherPhotos.isEmpty == true && model.confirming?.changed.count == (ratingDiffers ? 1 : 0))
            model.start(.skip)
            try await until { model.isDone }
            #expect(f.contents("DSC00001.JPG") == theirs && f.contents("DSC00001-100005.JPG") == f.contents("DSC00001.JPG", in: f.source))
            #expect(f.names() == ["DSC00001-100005.JPG", "DSC00001.JPG", "DSC00002.JPG"] + (ratingDiffers ? ["DSC00002.xmp"] : []))
            // Read again, it's found under its name there: nothing to ask.
            model.review()
            try await until { model.check != nil }
            #expect(!model.keepsBoth && model.check?.otherPhotos.isEmpty == true && model.naming.alreadyNamed.values.sorted() == ["DSC00001-100005"])
            model.close()
        }
    }

    /// A score that couldn't be saved while the question was up is still
    /// warned about after Keep Both; and Keep Both isn't offered when it
    /// doesn't fit.
    @Test func keepBothStillWarnsOfUnsavedScoresAndSpace() async throws {
        for free in [Int64(10_000_000), 1] {
            let f = try Folders()
            try TestLaunch.burstJPEG(seconds: 5.2, sequence: 1).write(to: f.source.appending(path: "DSC00001.JPG"))
            try TestLaunch.burstJPEG(seconds: 900.1, sequence: 1).write(to: f.target.appending(path: "DSC00001.JPG"))
            let model = try await model(f, write: SmallDisk(free: free))
            model.choose(f.target)
            try await until { model.check != nil }
            model.askToConfirm()
            #expect(model.canKeepBoth == (free == 1 ? 0 : 1) && (model.keepBothShort != nil) == (free == 1))
            if free > 1 {
                model.scoresChanged(scores: [:], unsaved: ["DSC00001"], saving: false, sidecarWritten: false)
                #expect(model.keepBoth())
                model.start(.skip)
                #expect(model.run == .idle && model.reconfirm == 1, "asks again, with the warning")
            }
            model.close()
        }
    }

    /// Free space that can't be read doesn't stop Export (the run checks
    /// again, and says so if it can't).
    @Test func unknownFreeSpaceDoesNotBlock() async throws {
        let f = try Folders()
        try f.write("DSC00001.HIF", 100)
        let model = try await model(f, write: SmallDisk(free: nil))
        model.choose(f.target)
        try await until { model.check != nil }
        #expect(model.targetFree == nil && model.blocked == nil)
        model.close()
    }

    /// A sidecar lookup replaced by a newer one, or left by closing the
    /// page, stops after the file in hand.
    @Test func aReplacedOrClosedLookupStops() async throws {
        for closing in [false, true] {
            let f = try Folders()
            for i in 1 ... 3 { try f.write("DSC0000\(i).HIF", 10, seed: UInt8(i)) }
            let index = try await Indexer.index(f.source, using: LocalFileSystem())
            let fs = HeldLookup()
            let model = ExportModel(folder: f.source, photos: index.photos, filter: PhotoFilter(), scores: [:], unsaved: [], saving: false,
                                    read: fs, write: fs, photosLibrary: FakePhotos.shared, photosAlbums: FakePhotos.shared,
                                    record: PhotosRecord(url: f.root.appending(path: "photos.log")))
            try await until { fs.lookups == 1 }
            if closing {
                model.close()
            } else {
                model.scoresChanged(scores: [:], unsaved: [], saving: false)
                try await until { fs.lookups == 4 }
            }
            fs.release()
            if !closing { try await until { model.sidecars != nil } }
            try await Task.sleep(for: .milliseconds(200))
            #expect(fs.lookups == (closing ? 1 : 4), "the first lookup stopped after its first file")
        }
    }

    /// Export's file work (sidecar lookups, reading the target, the copy)
    /// runs on BlockingIO's threads, never on Swift's cooperative pool: a
    /// read stuck on a dropped share must not hold a pool thread.
    @Test func fileWorkRunsOffTheCooperativePool() async throws {
        let f = try Folders()
        try f.write("DSC00001.HIF", 100)
        try f.write("DSC00001.xmp", 50, seed: 2)
        let fs = RecordingQueues()
        let model = try await model(f, read: fs, write: fs)
        model.choose(f.target)
        try await until { model.check != nil }
        model.start(.skip)
        try await until { model.isDone }
        model.close()
        #expect(fs.calls > 0)
        #expect(fs.queues == ["photox.io.bulk"])
    }
}

/// The real file system whose first attribute lookup waits until released.
final class HeldLookup: ExportFileSystem, @unchecked Sendable {
    let base = LocalFileSystem()
    private let lock = NSLock()
    private var count = 0
    private let gate = DispatchSemaphore(value: 0)
    var lookups: Int { lock.withLock { count } }
    func release() { gate.signal() }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        let first = lock.withLock { count += 1; return count == 1 }
        if first { gate.wait() }
        return try base.fingerprint(of: file)
    }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
    func isSameFolder(_ target: URL, as source: URL) -> Bool { base.isSameFolder(target, as: source) }
    func isFolder(_ target: URL, in source: URL) -> Bool { base.isFolder(target, in: source) }
    func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T {
        try base.withExportFolder(target, from: source, body)
    }
}

/// A server's folder made of answers; what it's asked for by name.
final class ListingOnly: FileSystem, @unchecked Sendable {
    let entries: Result<[FolderEntry]?, FileSystemError>
    let answers: [String: Result<FileFingerprint, FileSystemError>]
    private(set) var asked: [String] = []
    init(entries: Result<[FolderEntry]?, FileSystemError>, answers: [String: Result<FileFingerprint, FileSystemError>]) {
        self.entries = entries
        self.answers = answers
    }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try entries.get()?.map(\.fingerprint.name) ?? [] }
    func entries(in folder: URL) throws(FileSystemError) -> [FolderEntry]? { try entries.get() }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        asked.append(file.lastPathComponent)
        guard let answer = answers[file.lastPathComponent] else { throw FileSystemError(.attributes, name: file.lastPathComponent, code: ENOENT) }
        return try answer.get()
    }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { Data() }
}

/// The real file system, slow to look at files in `target`, counting how
/// many it's asked for at once.
final class CountingLookups: FileSystem, @unchecked Sendable {
    let base = LocalFileSystem()
    let target: URL
    let delay: Double
    private let lock = NSLock()
    private var now = 0, peak = 0
    var most: Int { lock.withLock { peak } }
    init(target: URL, delay: Double) { self.target = target; self.delay = delay }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try entry(file).fingerprint }
    func entry(_ file: URL) throws(FileSystemError) -> FolderEntry {
        if file.path.hasPrefix(target.path) {
            lock.withLock { now += 1; peak = max(peak, now) }
            Thread.sleep(forTimeInterval: delay)
            lock.withLock { now -= 1 }
        }
        return try base.entry(file)
    }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
}

/// The real file system, slow to look at files in `target`.
struct SlowTarget: FileSystem {
    let base = LocalFileSystem()
    let target: URL
    let delay: Double
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        if file.path.hasPrefix(target.path) { Thread.sleep(forTimeInterval: delay) }
        return try base.fingerprint(of: file)
    }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
}

/// The real file system, noting the dispatch queue of every call.
final class RecordingQueues: ExportFileSystem, @unchecked Sendable {
    let base = LocalFileSystem()
    private let lock = NSLock()
    private var seen: Set<String> = []
    private var count = 0
    var queues: Set<String> { lock.withLock { seen } }
    var calls: Int { lock.withLock { count } }
    private func note() {
        let label = String(cString: __dispatch_queue_get_label(nil))
        lock.withLock { seen.insert(label); count += 1 }
    }
    func names(in folder: URL) throws(FileSystemError) -> [String] { note(); return try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { note(); return try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { note(); return try base.read(file, offset: offset, length: length) }
    func isSameFolder(_ target: URL, as source: URL) -> Bool { note(); return base.isSameFolder(target, as: source) }
    func isFolder(_ target: URL, in source: URL) -> Bool { note(); return base.isFolder(target, in: source) }
    func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T {
        note()
        return try base.withExportFolder(target, from: source, body)
    }
}

/// The real file system with little free space.
struct SmallDisk: ExportFileSystem {
    let base = LocalFileSystem()
    /// nil: it can't be read.
    let free: Int64?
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
        let free: Int64?
        init(inner: any ExportFolder, free: Int64?) { self.inner = inner; self.free = free }
        func availableBytes() throws -> Int64 {
            guard let free else { throw FileSystemError(.volume, name: ".", code: EIO) }
            return free
        }
        func begin(_ name: String, size: Int64) throws -> any ExportFileWriter { try inner.begin(name, size: size) }
        func commit(_ name: String, replacing: Bool) throws -> ExportCommit { try inner.commit(name, replacing: replacing) }
        func removeTemp(for name: String) throws { try inner.removeTemp(for: name) }
        func removeSidecar(_ name: String) throws { try inner.removeSidecar(name) }
        func sync() throws { try inner.sync() }
    }
}

/// The page's words for photos stay as they were, and fit clips.
struct ExportNounTests {
    @Test func words() {
        #expect(ExportNoun.photo.count(1) == "1 photo" && ExportNoun.clip.count(3) == "3 videos" && ExportNoun.item.many == "items")
    }
}
