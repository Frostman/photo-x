import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXSidecar
import Testing
@testable import PhotoXExport

/// What Export says of photos that are there already with another sidecar.
struct SidecarChangeTests {
    let fs = LocalFileSystem()

    /// A sidecar as another app writes one, with `more` attributes.
    static func xmp(_ rating: String?, _ label: String? = nil, more: String = "", saved: String = "2026-03-04T05:06:07Z") -> Data {
        let values = (rating.map { " xmp:Rating=\"\($0)\"" } ?? "") + (label.map { " xmp:Label=\"\($0)\"" } ?? "")
        return Data("""
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about=""\
             xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"\
             xmp:MetadataDate="\(saved)" xmpMM:InstanceID="xmp.iid:\(saved)"\(values)\(more)/></rdf:RDF></x:xmpmeta>
            """.utf8)
    }

    @Test func ratingsLabelsAndEditsAreToldApart() throws {
        let edit = " crs:Exposure2012=\"+0.50\"", other = " crs:Exposure2012=\"+1.00\"", later = "2026-04-05T06:07:08Z"
        func compare(_ ours: Data, _ theirs: Data) -> SidecarChange {
            SidecarChange(stem: "a", name: "a.xmp", SidecarComparison(ours: ours, theirs: theirs))
        }
        func score(_ stars: Int, _ label: ColorLabel? = nil) throws -> Score { Score(rating: try #require(Rating(stars)), label: label) }

        // Only the rating, whatever a save sets besides.
        var c = compare(Self.xmp("5", saved: later), Self.xmp("3"))
        #expect(c.kind == .score(from: try score(3), to: try score(5)) && !c.losesEdits)
        c = compare(Self.xmp("5", "Red"), Self.xmp(nil, "Green"))
        #expect(c.kind == .score(from: Score(label: .green), to: try score(5, .red)) && !c.losesEdits)
        c = compare(Self.xmp("-1"), Self.xmp("4"))
        #expect(c.kind == .score(from: try score(4), to: Score(isRejected: true)))
        // The same edits in both: nothing is lost. Edits only there, or others: they are.
        #expect(!compare(Self.xmp("5", more: edit), Self.xmp("3", more: edit)).losesEdits)
        #expect(compare(Self.xmp("5"), Self.xmp("3", more: edit)).losesEdits)
        #expect(compare(Self.xmp("5", more: other), Self.xmp("3", more: edit)).losesEdits)
        #expect(!compare(Self.xmp("5", more: edit), Self.xmp("3")).losesEdits, "edits only in ours aren't lost")
        // The same score.
        c = compare(Self.xmp("3", more: edit), Self.xmp("3"))
        #expect(c.kind == .otherEdits && !c.losesEdits)
        c = compare(Self.xmp("3", saved: later), Self.xmp("3"))
        #expect(c.kind == .dateOnly && !c.losesEdits)
        // A label PhotoX doesn't know isn't shown, but isn't lost silently.
        c = compare(Self.xmp("3"), Self.xmp("3", "Zu prüfen"))
        #expect(c.kind == .otherEdits && c.losesEdits)
        c = compare(Self.xmp("5"), Self.xmp("3", "Rot"))
        #expect(c.kind == .score(from: try score(3), to: try score(5)) && c.losesEdits, "also when the rating differs")
        #expect(compare(Self.xmp("5"), Self.xmp("2.5")).losesEdits)
        c = compare(Self.xmp("3", "Rot"), Self.xmp("3"))
        #expect(c.kind == .otherEdits && !c.losesEdits, "one only ours has isn't lost")
        #expect(compare(Self.xmp("3", "Rot"), Self.xmp("5", "Rot")).losesEdits == false)
        c = compare(Self.xmp(nil), Self.xmp("0"))
        #expect(c.kind == .dateOnly && !c.losesEdits, "0 stars is unrated")
        #expect(SidecarComparison(ours: Data("no".utf8), theirs: Self.xmp("3")) == nil)
    }

    /// The form Lightroom writes: elements, lists, structures in lists,
    /// texts by language. A difference deep inside one is seen.
    @Test func editsInsideStructuresAreSeen() throws {
        func lightroom(rating: String, amount: String, keyword: String = "coast", saved: String) -> Data {
            Data("""
                <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
                 <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                  <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/"
                    xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/" xmlns:stEvt="http://ns.adobe.com/xap/1.0/sType/ResourceEvent#"
                    xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmp:MetadataDate="\(saved)" crs:HasSettings="True">
                   <xmp:Rating>\(rating)</xmp:Rating>
                   <xmpMM:History><rdf:Seq><rdf:li stEvt:action="saved" stEvt:when="\(saved)" stEvt:instanceID="xmp.iid:\(saved)"/></rdf:Seq></xmpMM:History>
                   <dc:subject><rdf:Bag><rdf:li>\(keyword)</rdf:li><rdf:li>sea</rdf:li></rdf:Bag></dc:subject>
                   <dc:title><rdf:Alt><rdf:li xml:lang="x-default">Made up</rdf:li></rdf:Alt></dc:title>
                   <crs:MaskGroupBasedCorrections><rdf:Seq><rdf:li><rdf:Description crs:What="Correction" crs:LocalExposure2012="\(amount)">
                     <crs:CorrectionMasks><rdf:Seq><rdf:li crs:What="Mask/Image" crs:MaskValue="1"/></rdf:Seq></crs:CorrectionMasks>
                   </rdf:Description></rdf:li></rdf:Seq></crs:MaskGroupBasedCorrections>
                  </rdf:Description>
                 </rdf:RDF>
                </x:xmpmeta>
                """.utf8)
        }
        func compare(_ ours: Data, _ theirs: Data) -> SidecarChange {
            SidecarChange(stem: "a", name: "a.xmp", SidecarComparison(ours: ours, theirs: theirs))
        }
        let theirs = lightroom(rating: "3", amount: "0.25", saved: "2026-03-04T05:06:07")
        var c = compare(lightroom(rating: "4", amount: "0.25", saved: "2026-04-05T06:07:08"), theirs)
        #expect(c.kind == .score(from: Score(rating: Rating(3)!), to: Score(rating: Rating(4)!)) && !c.losesEdits, "history and dates aren't edits")
        c = compare(lightroom(rating: "3", amount: "0.50", saved: "2026-04-05T06:07:08"), theirs)
        #expect(c.kind == .otherEdits && c.losesEdits, "a mask's amount")
        c = compare(lightroom(rating: "3", amount: "0.25", keyword: "harbour", saved: "2026-04-05T06:07:08"), theirs)
        #expect(c.kind == .otherEdits && c.losesEdits, "a keyword")
    }

    /// A shoot of three photos that are all there: one with another rating,
    /// one the same, one whose image there is another size.
    func shoot(_ s: Scratch) throws -> (ExportPlan, TargetCheck) {
        let time = NameClashTests.time(second: 2), clash = NameClashTests()
        var files: [PhotoFile] = []
        for (i, ours) in ["5", "2", "4"].enumerated() {
            let stem = "DSC0000\(i + 1)"
            files.append(try clash.photo(s, stem + ".ARW", time))
            try fs.copy(files.last!.name, s)
            try Self.xmp(ours).write(to: s.source.appending(path: stem + ".xmp"))
            files.append(PhotoFile(fingerprint: try fs.fingerprint(of: s.source.appending(path: stem + ".xmp")), role: .sidecar))
            if i == 1 {
                try fs.copy(stem + ".xmp", s)
            } else {
                let there = s.target.appending(path: stem + ".xmp")
                try Self.xmp("3", more: " crs:Tint=\"4\"").write(to: there)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: there.path)
            }
        }
        try clash.photo(s, "DSC00003.ARW", time, bytes: 150, in: s.target)
        let exported = plan(files, captureTimes: ["dsc00001": time, "dsc00002": time, "dsc00003": time])
        return (exported, try check(exported, s.target))
    }

    @Test func onlySidecarsOfTheSamePhotosAreCompared() async throws {
        let s = try Scratch()
        let (exported, found) = try shoot(s)
        #expect(found.conflicts.map(\.stem) == ["DSC00001", "DSC00003"] && !found.onlySidecarsDiffer)
        #expect(found.sidecarPairs.map(\.stem) == ["DSC00001"], "DSC00003's image differs too: that's not about its rating")
        let probe = Probe()
        let changes = await SidecarChange.compare(found.sidecarPairs, from: s.source, in: s.target, using: probe)
        #expect(changes.count == 1 && probe.reads == 2)
        #expect(changes.values.first == SidecarChange(stem: "DSC00001", name: "DSC00001.xmp",
                                                      kind: .score(from: Score(rating: Rating(3)!), to: Score(rating: Rating(5)!)), losesEdits: true))
        let locked = await SidecarChange.compare(found.sidecarPairs, from: s.source, in: s.target, using: Probe(failingReads: "DSC00001.xmp"))
        #expect(locked.values.map(\.kind) == [.unreadable])
        #expect(await SidecarChange.compare(found.sidecarPairs, from: s.source, in: s.target, using: fs, shouldStop: { true }).isEmpty)

        let before = found.files(.replaceChanged).count
        let outcome = Exporter.run(exported, from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .replaceChanged, read: fs, write: fs)
        #expect(before == 3 && outcome.replaced == 3 && outcome.updatedSidecars == 1, "DSC00003's went with its photo")
    }

    /// The rating changed again after it was confirmed: that's another
    /// change than the one the question showed, so the photo is left alone.
    @Test func aRatingChangedSinceIsNotWhatWasConfirmed() throws {
        let s = try Scratch()
        let (_, found) = try shoot(s)
        try Self.xmp("1", more: " crs:Tint=\"9\"").write(to: s.source.appending(path: "DSC00001.xmp"))
        let time = NameClashTests.time(second: 2)
        let now = plan(try ["DSC00001.ARW", "DSC00001.xmp"].map {
            PhotoFile(fingerprint: try fs.fingerprint(of: s.source.appending(path: $0)), role: try #require(PhotoFile.Role(fileName: $0)))
        }, captureTimes: ["dsc00001": time])
        let old = s.contents("DSC00001.xmp")
        let outcome = Exporter.run(now, from: s.source, to: s.target, check: try check(now, s.target), confirmed: found.conflicts, choice: .replaceChanged,
                                   read: fs, write: fs)
        #expect(outcome.unconfirmed == ["DSC00001"] && outcome.copied == 0 && s.contents("DSC00001.xmp") == old, "\(outcome)")
    }
}

extension LocalFileSystem {
    /// `name` from the scratch shoot into its target, its date kept.
    fileprivate func copy(_ name: String, _ s: Scratch) throws {
        try FileManager.default.copyItem(at: s.source.appending(path: name), to: s.target.appending(path: name))
    }
}
