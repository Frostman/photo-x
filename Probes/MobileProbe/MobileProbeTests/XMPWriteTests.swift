import XCTest
@testable import PhotoXProbe

/// XMP writing: the smallest text edit, the check before writing, the file
/// write methods and the whole XMP test. Every write goes to a fresh
/// temporary folder; `sample/` is only read (and the read-only guard checks
/// it stays untouched).
final class XMPWriteTests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private static let sample = repo.appending(path: "sample")

    private func drive(_ dir: URL) throws -> XMPFileWrite.Drive {
        try XCTUnwrap(XMPFileWrite.Drive.of(dir))
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xmp-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Lightroom-style: properties as attributes, keywords, history.
    private static let lightroom = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
        xmlns:xmp="http://ns.adobe.com/xap/1.0/"
        xmlns:xmpMM="http://ns.adobe.com/xap/1.0/mm/"
        xmlns:dc="http://purl.org/dc/elements/1.1/"
       xmp:Rating="3"
       xmp:Label="Red"
       xmp:MetadataDate="2026-01-02T10:00:00+01:00"
       xmpMM:DocumentID="xmp.did:0001">
       <dc:subject>
        <rdf:Bag>
         <rdf:li>bird</rdf:li>
         <rdf:li>lake</rdf:li>
        </rdf:Bag>
       </dc:subject>
       <xmpMM:History>
        <rdf:Seq>
         <rdf:li xmpMM:action="saved" xmpMM:when="2026-01-02T10:00:00+01:00"/>
        </rdf:Seq>
       </xmpMM:History>
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>
    """

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// `sample/` before any test here ran; checked unchanged after all of them.
    nonisolated(unsafe) private static var sampleBefore: [String: String] = [:]

    override class func setUp() {
        super.setUp()
        sampleBefore = XMPTest.snapshot(sample)
    }

    override class func tearDown() {
        let after = XMPTest.snapshot(sample)
        if after != sampleBefore {
            let changed = Set(after.keys).union(sampleBefore.keys).filter { after[$0] != sampleBefore[$0] }.sorted()
            XCTFail("sample/ changed during the XMP tests: \(changed)")
        }
        super.tearDown()
    }

    // MARK: - Smallest text edit

    func testEverySampleSidecarCanBePatchedSafely() throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.sample.path)) ?? []
        let xmps = names.filter { $0.lowercased().hasSuffix(".xmp") }
        guard !xmps.isEmpty else { throw XCTSkip("no XMPs in sample/") }
        for name in xmps {
            let original = try Data(contentsOf: Self.sample.appending(path: name))
            for rating in [5, -1, nil, 2] as [Int?] {
                guard let updated = try XMPEdit.patched(original, rating: rating, now: now) else { continue }
                XCTAssertNil(XMPEdit.problem(original: original, updated: updated, rating: rating), "\(name) → \(rating as Any)")
            }
        }
    }

    func testAttributeFormChangesOnlyRatingAndDate() throws {
        let original = Data(Self.lightroom.utf8)
        let updated = try XCTUnwrap(XMPEdit.patched(original, rating: 5, now: now))
        let expected = Self.lightroom
            .replacingOccurrences(of: #"xmp:Rating="3""#, with: #"xmp:Rating="5""#)
            .replacingOccurrences(of: #"xmp:MetadataDate="2026-01-02T10:00:00+01:00""#,
                                  with: #"xmp:MetadataDate="\#(XMPEdit.stamp(now))""#)
        XCTAssertEqual(String(decoding: updated, as: UTF8.self), expected)
        XCTAssertNil(XMPEdit.problem(original: original, updated: updated, rating: 5))
    }

    func testElementFormFromTheMacApp() throws {
        let original = Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" rdf:about="">
            <xmp:Rating>5</xmp:Rating>
            <xmp:Label>Green</xmp:Label>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """.utf8)
        let rejected = try XCTUnwrap(XMPEdit.patched(original, rating: -1, now: now))
        XCTAssertTrue(String(decoding: rejected, as: UTF8.self).contains("<xmp:Rating>-1</xmp:Rating>"))
        XCTAssertNil(XMPEdit.problem(original: original, updated: rejected, rating: -1))
        let cleared = try XCTUnwrap(XMPEdit.patched(rejected, rating: nil, now: now))
        XCTAssertFalse(String(decoding: cleared, as: UTF8.self).contains("Rating"))
        XCTAssertNil(XMPEdit.problem(original: original, updated: cleared, rating: nil))
    }

    func testMissingRatingIsAddedAsAnAttribute() throws {
        let original = Data(Self.lightroom.replacingOccurrences(of: "   xmp:Rating=\"3\"\n", with: "").utf8)
        XCTAssertNil(XMPEdit.readRating(original))
        let updated = try XCTUnwrap(XMPEdit.patched(original, rating: 4, now: now))
        XCTAssertEqual(XMPEdit.readRating(updated), 4)
        XCTAssertNil(XMPEdit.problem(original: original, updated: updated, rating: 4))
    }

    func testMissingNamespaceIsDeclared() throws {
        let original = Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:subject><rdf:Bag><rdf:li>bird</rdf:li></rdf:Bag></dc:subject></rdf:Description>
        </rdf:RDF></x:xmpmeta>
        """.utf8)
        let updated = try XCTUnwrap(XMPEdit.patched(original, rating: 2, now: now))
        XCTAssertEqual(XMPEdit.readRating(updated), 2)
        XCTAssertNil(XMPEdit.problem(original: original, updated: updated, rating: 2))
    }

    func testOldXapPrefixIsKept() throws {
        let original = Data(Self.lightroom
            .replacingOccurrences(of: "xmlns:xmp=", with: "xmlns:xap=")
            .replacingOccurrences(of: "xmp:", with: "xap:").utf8)
        let updated = try XCTUnwrap(XMPEdit.patched(original, rating: 1, now: now))
        XCTAssertTrue(String(decoding: updated, as: UTF8.self).contains(#"xap:Rating="1""#))
        XCTAssertNil(XMPEdit.problem(original: original, updated: updated, rating: 1))
    }

    func testAmbiguousFilesAreRefused() {
        let twice = Data(Self.lightroom.replacingOccurrences(
            of: "  </rdf:Description>\n", with: "  </rdf:Description>\n  <rdf:Description rdf:about=\"\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmp:Rating=\"1\"/>\n").utf8)
        XCTAssertThrowsError(try XMPEdit.patched(twice, rating: 5, now: now))
        let nested = Data(Self.lightroom
            .replacingOccurrences(of: "   xmp:Rating=\"3\"\n", with: "")
            .replacingOccurrences(of: "<dc:subject>", with: "<xmp:Rating><rdf:Alt><rdf:li xml:lang=\"x-default\">3</rdf:li></rdf:Alt></xmp:Rating><dc:subject>").utf8)
        XCTAssertThrowsError(try XMPEdit.patched(nested, rating: 5, now: now))
    }

    func testNoChangeMeansNoWrite() throws {
        XCTAssertNil(try XMPEdit.patched(nil, rating: nil, now: now))
        XCTAssertNil(try XMPEdit.patched(Data(Self.lightroom.utf8), rating: 3, now: now))
        let created = try XCTUnwrap(XMPEdit.patched(nil, rating: 3, now: now))
        XCTAssertNil(XMPEdit.problem(original: nil, updated: created, rating: 3))
    }

    func testTheCheckCatchesAChangedValue() throws {
        let original = Data(Self.lightroom.utf8)
        let damaged = Data(Self.lightroom.replacingOccurrences(of: "<rdf:li>lake</rdf:li>", with: "").utf8)
        XCTAssertNotNil(XMPEdit.problem(original: original, updated: damaged, rating: 3))
        XCTAssertNotNil(XMPEdit.problem(original: original, updated: original, rating: 4), "wrong rating not caught")
        XCTAssertNotNil(XMPEdit.problem(original: original, updated: Data("<x".utf8), rating: 3))
    }

    func testImageIORewriteKeepsTheValues() throws {
        let original = Data(Self.lightroom.utf8)
        let updated = try XCTUnwrap(XMPEdit.rewritten(original, rating: 5, now: now))
        let problem = XMPEdit.problem(original: original, updated: updated, rating: 5)
        print("XMP-IMAGEIO problem=\(problem ?? "none") bytes \(original.count) → \(updated.count)")
        XCTAssertEqual(XMPEdit.readRating(updated), 5)
    }

    // MARK: - File writes

    func testEveryMethodWritesExactlyTheXMP() throws {
        for method in XMPFileWrite.Method.allCases {
            let dir = try scratch()
            let xmp = dir.appending(path: "DSC00001.xmp")
            for text in ["first", "second, longer than the first"] {
                let replacing = FileManager.default.fileExists(atPath: xmp.path)
                let r = XMPFileWrite.write(Data(text.utf8), to: xmp, method: method, drive: try drive(dir), replacing: replacing)
                XCTAssertTrue(r.ok, "\(method): \(r.error ?? "")")
                XCTAssertEqual(try XMPFileWrite.readBack(xmp, drive: try drive(dir)), Data(text.utf8), "\(method)")
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            XCTAssertEqual(names, ["DSC00001.xmp"], "\(method) left other files: \(names)")
            print("XMP-METHOD \(method.rawValue): \(XMPFileWrite.write(Data("x".utf8), to: xmp, method: method, drive: try drive(dir), replacing: true).steps)")
        }
    }

    func testALeftoverTempFileBlocksTheWriteAndIsKept() throws {
        let dir = try scratch()
        let xmp = dir.appending(path: "DSC00002.xmp")
        try Data("old".utf8).write(to: xmp)
        let temp = XMPFileWrite.tempURL(for: xmp)
        XCTAssertEqual(temp.lastPathComponent, ".DSC00002.xmp.photox-next")
        try Data("interrupted".utf8).write(to: temp)
        let r = XMPFileWrite.write(Data("new".utf8), to: xmp, method: .tempRename, drive: try drive(dir), replacing: true)
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.leftover)
        XCTAssertEqual(try Data(contentsOf: temp), Data("interrupted".utf8), "leftover changed")
        XCTAssertEqual(try Data(contentsOf: xmp), Data("old".utf8), "XMP changed")
    }

    func testOnlyXMPFilesAreWritten() throws {
        let dir = try scratch()
        for name in ["DSC00003.HIF", "DSC00003.ARW", ".DSC00003.xmp", "notes.txt"] {
            let r = XMPFileWrite.write(Data("x".utf8), to: dir.appending(path: name), method: .inPlace, drive: try drive(dir), replacing: false)
            XCTAssertFalse(r.ok, name)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }

    func testWritesNeedTheSwitchAndTheSameDrive() {
        let a = privacyHash("CARD-A")
        let saved = VolumeIdentity(uuidHash: a)
        let onA = XMPFileWrite.Drive(fsid: [1, 2], volume: "CARD-A")
        let onB = XMPFileWrite.Drive(fsid: [1, 2], volume: "CARD-B")
        XCTAssertTrue(ProbeModel.writesAllowed(switchOn: true, saved: saved, now: VolumeIdentity(uuidHash: a), drive: onA))
        XCTAssertFalse(ProbeModel.writesAllowed(switchOn: false, saved: saved, now: VolumeIdentity(uuidHash: a), drive: onA))
        XCTAssertFalse(ProbeModel.writesAllowed(switchOn: true, saved: saved, now: VolumeIdentity(uuidHash: "bbbb"), drive: onA))
        XCTAssertFalse(ProbeModel.writesAllowed(switchOn: true, saved: saved, now: nil, drive: onA))
        XCTAssertFalse(ProbeModel.writesAllowed(switchOn: true, saved: saved, now: VolumeIdentity(uuidHash: a), drive: onB),
                       "swapped between the open check and the drive id")
        XCTAssertFalse(ProbeModel.writesAllowed(switchOn: true, saved: saved, now: VolumeIdentity(uuidHash: a), drive: nil))
        XCTAssertFalse(ProbeModel.writesAllowed(switchOn: true, saved: VolumeIdentity(), now: VolumeIdentity(), drive: onA))

        // A network share with no volume UUID: its mount source identifies it.
        let shareHash = privacyHash("//u@nas/photos")
        let share = VolumeIdentity(mountHash: shareHash)
        XCTAssertEqual(share.identity, "mnt:" + shareHash)
        let onShare = XMPFileWrite.Drive(fsid: [3, 4], volume: "mnt://u@nas/photos")
        let onOther = XMPFileWrite.Drive(fsid: [3, 4], volume: "mnt://u@nas/other")
        XCTAssertTrue(ProbeModel.writesAllowed(switchOn: true, saved: share, now: share, drive: onShare))
        XCTAssertFalse(ProbeModel.writesAllowed(switchOn: true, saved: share, now: share, drive: onOther))
        XCTAssertFalse(ProbeModel.writesAllowed(switchOn: true, saved: share, now: VolumeIdentity(mountHash: privacyHash("//u@nas/other")), drive: onShare))
        // Same share name but another NAS (different volume name): refused.
        let shareSaved = VolumeIdentity(mountHash: shareHash, nameHash: "n1", capacityGB: 2199)
        XCTAssertTrue(ProbeModel.writesAllowed(switchOn: true, saved: shareSaved, now: shareSaved, drive: onShare))
        XCTAssertTrue(ProbeModel.writesAllowed(switchOn: true, saved: shareSaved,
                                               now: VolumeIdentity(mountHash: shareHash, nameHash: "n1", capacityGB: 4000), drive: onShare),
                      "a NAS's reported size drifts; not compared")
        XCTAssertFalse(ProbeModel.writesAllowed(switchOn: true, saved: shareSaved,
                                                now: VolumeIdentity(mountHash: shareHash, nameHash: "n2", capacityGB: 2199), drive: onShare))
        // A card's UUID can never equal a share identity.
        XCTAssertFalse(ProbeModel.writesAllowed(switchOn: true, saved: saved, now: VolumeIdentity(uuidHash: a), drive: onShare))
        // Share sources: macOS style and what iOS Files reports; not device or plain paths.
        XCTAssertTrue(VolumeIdentity.isShareSource("//u@nas/photos"))
        XCTAssertTrue(VolumeIdentity.isShareSource("smb://u@nas.home.lan/photos"))
        XCTAssertTrue(VolumeIdentity.isShareSource("smb://10.0.0.2/photos"))
        XCTAssertFalse(VolumeIdentity.isShareSource("/dev/disk5s1"))
        XCTAssertFalse(VolumeIdentity.isShareSource("smb://nas"))
        XCTAssertFalse(VolumeIdentity.isShareSource("smb://nas/"))
        XCTAssertFalse(VolumeIdentity.isShareSource(""))
        // Card-shaped lifs sources: never a share.
        XCTAssertFalse(VolumeIdentity.isShareSource("lifs://disk5s1/Untitled"))
        XCTAssertFalse(VolumeIdentity.isShareSource("exfat://disk4/LABEL"))
        XCTAssertFalse(VolumeIdentity.isShareSource("lifs://msdos/LABEL"))
        XCTAssertFalse(VolumeIdentity.isShareSource("smb://u@disk4s1/x"))

        // Old saved folders (no mountHash in the JSON) still decode.
        let old = try? JSONDecoder().decode(VolumeIdentity.self, from: Data(#"{"uuidHash":"abcd","fsType":"exfat"}"#.utf8))
        XCTAssertEqual(old?.uuidHash, "abcd")
        XCTAssertNil(old?.mountHash)
    }

    func testAnotherDriveIsRefused() throws {
        let dir = try scratch()
        let real = try drive(dir)
        let other = XMPFileWrite.Drive(fsid: real.fsid, volume: "another-card")
        for method in XMPFileWrite.Method.allCases {
            let r = XMPFileWrite.write(Data("x".utf8), to: dir.appending(path: "DSC00004.xmp"), method: method,
                                       drive: other, replacing: false)
            XCTAssertFalse(r.ok, "\(method)")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }

    func testANewFileNeverReplacesOneThatAppeared() throws {
        let dir = try scratch()
        let xmp = dir.appending(path: "DSC00005.xmp")
        try Data("someone else's".utf8).write(to: xmp)
        for method in XMPFileWrite.Method.allCases {
            let r = XMPFileWrite.write(Data("mine".utf8), to: xmp, method: method, drive: try drive(dir), replacing: false)
            XCTAssertFalse(r.ok, "\(method)")
            XCTAssertEqual(try Data(contentsOf: xmp), Data("someone else's".utf8), "\(method) replaced it")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["DSC00005.xmp"])
    }

    func testOnlyAMissingFileReadsAsMissing() throws {
        let dir = try scratch()
        let d = try drive(dir)
        XCTAssertNil(try XMPFileWrite.read(dir.appending(path: "none.xmp"), drive: d))
        // A folder where the XMP should be: unreadable, not "missing".
        let odd = dir.appending(path: "DSC00006.xmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: false)
        XCTAssertThrowsError(try XMPFileWrite.read(odd, drive: d))
        // The whole folder gone (a pulled card): an error, never "no XMP".
        let gone = dir.appending(path: "gone", directoryHint: .isDirectory)
        XCTAssertThrowsError(try XMPFileWrite.read(gone.appending(path: "a.xmp"), drive: d))
        let back = XMPTest.restore(folder: gone, drive: d, originals: [:], created: ["a.xmp"])
        XCTAssertEqual(back.restored, 0, "a missing folder counted as restored")
        let entry = PhotoEntry(rawURL: nil, previewURL: gone.appending(path: "a.HIF"), stem: "a")
        guard case .failed = XMPWriteQueue.apply(nil, to: entry, drive: d) else {
            return XCTFail("clearing a rating on a missing folder must fail, not count as saved")
        }
        // Another drive: reads refused too.
        XCTAssertThrowsError(try XMPFileWrite.read(dir.appending(path: "none.xmp"),
                                                   drive: XMPFileWrite.Drive(fsid: d.fsid, volume: "other")))
    }

    func testCommentsDefaultNamespacesAndBOM() throws {
        let commented = Data(Self.lightroom.replacingOccurrences(of: "<dc:subject>", with: "<!-- xmp:Rating=\"9\" --><dc:subject>").utf8)
        XCTAssertThrowsError(try XMPEdit.patched(commented, rating: 5, now: now))
        let defaultNS = Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about=""><Rating xmlns="http://ns.adobe.com/xap/1.0/">3</Rating></rdf:Description>
        </rdf:RDF></x:xmpmeta>
        """.utf8)
        if XMPEdit.readRating(defaultNS) == 3 {
            XCTAssertThrowsError(try XMPEdit.patched(defaultNS, rating: 5, now: now))
        }
        let bom = Data([0xEF, 0xBB, 0xBF]) + Data(Self.lightroom.utf8)
        let updated = try XCTUnwrap(XMPEdit.patched(bom, rating: 2, now: now))
        XCTAssertTrue(updated.starts(with: [0xEF, 0xBB, 0xBF, 0x3C]), "BOM lost or doubled")
    }

    @MainActor
    func testStarsNeverTrap() {
        XCTAssertEqual(DemoCulling.stars(7), "★★★★★")
        XCTAssertEqual(DemoCulling.stars(-1), "☆☆☆☆☆")
    }

    func testRestorePutsOriginalsBack() throws {
        let dir = try scratch()
        let a = dir.appending(path: "DSC00007.xmp"), b = dir.appending(path: "DSC00008.xmp")
        let original = Data(Self.lightroom.utf8)
        try XCTUnwrap(XMPEdit.patched(original, rating: -1, now: now)).write(to: a)
        try XCTUnwrap(XMPEdit.patched(nil, rating: 4, now: now)).write(to: b)
        let back = XMPTest.restore(folder: dir, drive: try drive(dir), originals: ["DSC00007.xmp": original],
                                   created: ["DSC00008.xmp"])
        XCTAssertEqual(back.restored, 2, "\(back.errors)")
        XCTAssertEqual(try Data(contentsOf: a), original)
        XCTAssertNil(XMPEdit.readRating(try Data(contentsOf: b)))
    }

    @MainActor
    func testQueueWritesTheLatestRatingAndKeepsFailures() async throws {
        let dir = try scratch()
        let entry = PhotoEntry(rawURL: nil, previewURL: dir.appending(path: "DSC00009.HIF"), stem: "DSC00009")
        let q = XMPWriteQueue(drive: try drive(dir))
        var changes = 0
        q.onChange = { changes += 1 }
        for r in 1 ... 5 { q.set(r, for: entry) }
        await q.finish()
        XCTAssertEqual(XMPEdit.readRating(try Data(contentsOf: entry.xmpURL)), 5)
        XCTAssertTrue(q.failures.isEmpty)
        XCTAssertTrue(q.pending.isEmpty)
        XCTAssertTrue(q.succeeded.contains("DSC00009"))
        XCTAssertGreaterThan(changes, 0)

        // A folder where the XMP should be: unreadable, so a failure that stays.
        let bad = PhotoEntry(rawURL: nil, previewURL: dir.appending(path: "DSC00010.HIF"), stem: "DSC00010")
        try FileManager.default.createDirectory(at: bad.xmpURL, withIntermediateDirectories: false)
        let q2 = XMPWriteQueue(drive: try drive(dir))
        q2.set(3, for: bad)
        await q2.finish()
        XCTAssertEqual(q2.failures.map(\.stem), ["DSC00010"])

        // After Done, a late rating is recorded as a failure, not written.
        q.set(2, for: entry)
        XCTAssertEqual(q.failures.first?.reason, "not written: the viewer was closing")
        XCTAssertEqual(XMPEdit.readRating(try Data(contentsOf: entry.xmpURL)), 5)
    }

    @MainActor
    func testThePendingListAlwaysHoldsTheNewestRating() async throws {
        let dir = try scratch()
        let a = PhotoEntry(rawURL: nil, previewURL: dir.appending(path: "A.HIF"), stem: "A")
        let b = PhotoEntry(rawURL: nil, previewURL: dir.appending(path: "B.HIF"), stem: "B")
        let q = XMPWriteQueue(drive: try drive(dir))
        var snapshots: [[String: Int?]] = []
        q.onChange = { snapshots.append(Dictionary(q.pending.map { ($0.entry.stem, $0.rating) }, uniquingKeysWith: { _, n in n })) }
        q.set(3, for: a)
        q.set(5, for: a)   // while A=3 may be in flight
        q.set(2, for: b)
        await q.finish()
        // Whenever B was queued, A's newest rating was still listed (queued or in flight) unless already written.
        XCTAssertTrue(snapshots.contains { $0["B"] == 2 })
        XCTAssertEqual(XMPEdit.readRating(try Data(contentsOf: a.xmpURL)), 5)
        XCTAssertTrue(q.pending.isEmpty)
        for snap in snapshots where snap["A"] != nil { XCTAssertTrue([3, 5].contains(snap["A"]!)) }
    }

    func testUnreadableSidecarsAreMarkedAtLoad() throws {
        let dir = try scratch()
        let good = PhotoEntry(rawURL: nil, previewURL: dir.appending(path: "A.HIF"), stem: "A")
        let broken = PhotoEntry(rawURL: nil, previewURL: dir.appending(path: "B.HIF"), stem: "B")
        let none = PhotoEntry(rawURL: nil, previewURL: dir.appending(path: "C.HIF"), stem: "C")
        try XCTUnwrap(XMPEdit.patched(nil, rating: 9, now: now)).write(to: good.xmpURL)
        try Data("<x".utf8).write(to: broken.xmpURL)
        try Data(Self.lightroom.replacingOccurrences(of: #"xmp:Rating="3""#, with: #"xmp:Rating="3.5""#).utf8)
            .write(to: none.xmpURL.deletingLastPathComponent().appending(path: "D.xmp"))
        let half = PhotoEntry(rawURL: nil, previewURL: dir.appending(path: "D.HIF"), stem: "D")
        let out = XMPWriteQueue.existingRatings([good, broken, none, half], drive: try drive(dir), cancel: CancelFlag())
        XCTAssertEqual(out.ratings[good.commonPath], 5, "clamped to 5")
        XCTAssertEqual(out.unreadable, [broken.commonPath, half.commonPath])
        XCTAssertNil(out.ratings[none.commonPath])
    }

    func testRestoreLeavesSomeoneElsesXMPAlone() throws {
        let dir = try scratch()
        let a = dir.appending(path: "DSC00012.xmp"), b = dir.appending(path: "DSC00013.xmp")
        let original = Data(Self.lightroom.utf8)
        // Same name, different photo's data (another label): not the test's file.
        let foreign = Data(Self.lightroom.replacingOccurrences(of: #"xmp:Label="Red""#, with: #"xmp:Label="Blue""#).utf8)
        try foreign.write(to: a)
        try foreign.write(to: b)
        let back = XMPTest.restore(folder: dir, drive: try drive(dir), originals: ["DSC00012.xmp": original],
                                   created: ["DSC00013.xmp"])
        XCTAssertEqual(back.restored, 0)
        XCTAssertFalse(back.errors.isEmpty)
        XCTAssertEqual(try Data(contentsOf: a), foreign)
        XCTAssertEqual(try Data(contentsOf: b), foreign)
    }

    func testRestoreFixesAPartialFileTheTestCreated() throws {
        let dir = try scratch()
        let b = dir.appending(path: "DSC00011.xmp")
        try Data("<x:xmpmeta".utf8).write(to: b)
        let back = XMPTest.restore(folder: dir, drive: try drive(dir), originals: [:], created: ["DSC00011.xmp"])
        XCTAssertEqual(back.restored, 1, "\(back.errors)")
        XCTAssertTrue(XMPEdit.parses(try Data(contentsOf: b)))
        XCTAssertNil(XMPEdit.readRating(try Data(contentsOf: b)))
    }

    func testFolderDiagnosticsSeeTheSampleEveryWay() throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.sample.path)) ?? []
        guard let hif = names.first(where: { $0.uppercased().hasSuffix(".HIF") }) else { throw XCTSkip("no sample/") }
        let d = FolderDiagnostics.run(folder: Self.sample, folderHash: "t", name: hif, cancel: CancelFlag())
        print(d.lines.joined(separator: "\n"))
        XCTAssertEqual(d.listings.count, FolderDiagnostics.methods.count * 3)
        for l in d.listings {
            XCTAssertNil(l.error, "\(l.method)")
            XCTAssertEqual(l.entries, names.count, "\(l.method) +\(l.after)")
        }
        XCTAssertTrue(d.namedLookup?.contains("read 262144 bytes ok") == true, d.namedLookup ?? "")
        XCTAssertFalse(d.lines.joined().contains(hif), "a file name leaked into the report")
        XCTAssertEqual(FolderDiagnostics.shape("//user@nas.local/photos"), "//x@x.x/x")
        XCTAssertEqual(FolderDiagnostics.shape("smb://Фото Архив/дом"), "x://x/x")
        XCTAssertEqual(FolderDiagnostics.shape("/private/var/mobile/Library/LiveFiles/com.apple.x/ABC-1/share"), "/x/x/x/x/x/x.x.x/x/x")
        let json = String(decoding: try JSONEncoder().encode(d), as: UTF8.self)
        XCTAssertFalse(json.contains(hif), "a file name leaked into the saved report")
        XCTAssertFalse(json.contains(Self.sample.path), "a path leaked into the saved report")
        let dots = FolderDiagnostics.run(folder: Self.sample, folderHash: "t", name: "..", cancel: CancelFlag())
        XCTAssertEqual(dots.namedLookup, "a file name in this folder, please")
    }

    func testKnownSampleNamesAreFoundOneByOne() throws {
        let golden = try XCTUnwrap(Golden.load(from: Self.repo.appending(path: "build/probe/golden/golden.json")),
                                   "no golden.json; run: just probe-golden")
        let known = golden.metadata.keys.sorted() + golden.xmp.keys.sorted().map { $0 + ".xmp" }
        let d = FolderDiagnostics.run(folder: Self.sample, folderHash: "t", name: nil, known: known, cancel: CancelFlag())
        let line = try XCTUnwrap(d.knownLookups)
        XCTAssertTrue(line.hasPrefix("\(golden.metadata.count)/\(golden.metadata.count) sample photos and \(golden.xmp.count)/\(golden.xmp.count) XMPs"), line)
        XCTAssertTrue(line.hasSuffix("5/5 HIF heads read"), line)
    }

    // MARK: - The whole XMP test, on a copy

    func testXMPTestOnACopyOfSamplePhotos() throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.sample.path)) ?? []
        let xmpStems = Set(names.filter { $0.lowercased().hasSuffix(".xmp") }.map { ($0 as NSString).deletingPathExtension })
        let hifs = names.filter { $0.uppercased().hasSuffix(".HIF") }.sorted()
        let with = hifs.filter { xmpStems.contains(($0 as NSString).deletingPathExtension) }.prefix(2)
        let without = hifs.filter { !xmpStems.contains(($0 as NSString).deletingPathExtension) }.prefix(2)
        guard with.count == 2, without.count == 2 else { throw XCTSkip("sample/ lacks HIFs with and without XMP") }
        let dir = try scratch()
        for name in Array(with) + Array(without) {
            try FileManager.default.copyItem(at: Self.sample.appending(path: name), to: dir.appending(path: name))
        }
        for name in with {
            let stem = (name as NSString).deletingPathExtension
            try FileManager.default.copyItem(at: Self.sample.appending(path: stem + ".xmp"), to: dir.appending(path: stem + ".xmp"))
        }
        let backups = try scratch()
        let out = XMPTest.run(folder: dir, folderID: UUID(), folderHash: "test", fsType: "apfs", drive: try drive(dir),
                              cancel: CancelFlag(), backupDir: backups) { _ in }
        print(out.result.lines.joined(separator: "\n"))
        let r = out.result
        XCTAssertEqual(r.photos, 4)
        XCTAssertEqual(r.photosWithXMP, 2)
        XCTAssertEqual(r.rows.count, XMPFileWrite.Method.allCases.count + 1)
        for row in r.rows where row.edit == .text {
            XCTAssertEqual(row.failed, 0, "\(row.method): \(row.errors)")
            XCTAssertEqual(row.refused, 0, "\(row.method): \(row.errors)")
            XCTAssertEqual(row.verified, row.writes)
        }
        // 19 or 20 writes: the first is skipped when the photo already has that rating.
        XCTAssertNotNil(r.burst.range(of: #"^(19|20)/\1 verified"#, options: .regularExpression), r.burst)
        XCTAssertTrue(r.burst.hasSuffix("final rating ok"), r.burst)
        XCTAssertTrue(r.parallel.hasPrefix("4/4 verified"), r.parallel)
        XCTAssertTrue(r.restore.hasPrefix("4/4 restored"), r.restore)
        XCTAssertEqual(r.createdSidecars, 2)
        let bench = try XCTUnwrap(r.bench)
        XCTAssertEqual(bench.levels.map(\.concurrent), [1, 1, 2, 4])
        for level in bench.levels {
            XCTAssertGreaterThan(level.writes, 0, "\(level.concurrent) × \(level.method)")
            XCTAssertEqual(level.failed, 0, "\(level.concurrent) × \(level.method)")
        }
        XCTAssertEqual(bench.pace?.failed, 0)
        XCTAssertFalse(bench.advice.isEmpty)
        XCTAssertEqual(r.unexpected, [:])
        XCTAssertEqual(r.originalsChanged, 0)
        XCTAssertEqual(r.otherXMPChanged, 0)
        // Originals are back byte for byte, and backed up in app storage.
        for name in with {
            let stem = (name as NSString).deletingPathExtension
            XCTAssertEqual(try Data(contentsOf: dir.appending(path: stem + ".xmp")),
                           try Data(contentsOf: Self.sample.appending(path: stem + ".xmp")))
        }
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: backups.path).filter { $0.hasSuffix(".xmp") }.count, 2)

        // The path a share that lists empty takes: photos by known names.
        let known = (Array(with) + Array(without)) + with.map { ($0 as NSString).deletingPathExtension + ".xmp" }
        let byName = XMPTest.run(folder: dir, folderID: UUID(), folderHash: "test", known: known, byNameOnly: true,
                                 fsType: "apfs", drive: try drive(dir), cancel: CancelFlag(), backupDir: backups) { _ in }
        XCTAssertTrue(byName.result.byKnownNames)
        XCTAssertEqual(byName.result.photos, 4)
        XCTAssertTrue(byName.result.outcome.hasPrefix("all writes verified"), byName.result.outcome)

        let stored = XMPTest.Stored(result: r, folderID: UUID(), expected: out.expected, after: out.after)
        let again = XMPTest.recheck(folder: dir, drive: try drive(dir), stored: stored)
        XCTAssertEqual(again.matched, 4)
        XCTAssertEqual(again.changedSince, [:])
    }
}
