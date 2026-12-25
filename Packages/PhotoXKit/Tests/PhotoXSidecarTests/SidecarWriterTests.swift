import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Testing
@testable import PhotoXSidecar

struct SidecarWriterTests {
    /// A server that refused the sign-in, or has none to sign in with, is
    /// never retried by itself (a retry could lock the account).
    @Test func refusedSignInsAreNotRetried() {
        #expect(!SidecarWriteError.io(FileSystemError(.open, name: "a.xmp", code: EAUTH)).isRetryable)
        #expect(!SidecarWriteError.io(FileSystemError(.open, name: "a.xmp", code: ENEEDAUTH)).isRetryable)
        #expect(SidecarWriteError.io(FileSystemError(.open, name: "a.xmp", code: ENOTCONN)).isRetryable)
    }

    static let folder = URL(fileURLWithPath: "/card/DCIM/100MSDCF")
    static let volume = MemoryFileSystem.defaultVolume
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    static let five = SidecarIntent.rating(of: Score(rating: Rating(5)!))
    static let oldSidecar = Data(SidecarCorpus.mac.utf8)   // 4★ Green

    static func location(_ name: String = "DSC00001.xmp") -> SidecarLocation {
        SidecarLocation(folder: folder, volume: volume, sidecarName: name)
    }

    /// A card folder with one photo and, optionally, its sidecar.
    static func card(sidecar: Data? = oldSidecar, name: String = "DSC00001.xmp",
                     caseInsensitive: Bool = false, exclusiveRename: Bool = true) -> MemoryFileSystem {
        let fs = MemoryFileSystem(caseInsensitive: caseInsensitive, exclusiveRenameSupported: exclusiveRename)
        fs.add(folder.appending(path: "DSC00001.ARW").path, data: Data(repeating: 1, count: 100))
        if let sidecar { fs.add(folder.appending(path: name).path, data: sidecar) }
        return fs
    }

    static func fields(_ fs: MemoryFileSystem, _ name: String = "DSC00001.xmp") throws -> SidecarFields? {
        try fs.contents(folder.appending(path: name).path).map { try SidecarEditor.read($0) }
    }

    static func temp(_ fs: MemoryFileSystem, _ name: String = "DSC00001.xmp") -> Data? {
        fs.contents(folder.appending(path: SidecarName.temp(for: name)).path)
    }

    // MARK: Normal writes

    @Test func updatesAnExistingSidecar() throws {
        let fs = Self.card()
        let r = try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                        at: Self.location(), using: fs, now: Self.now)
        #expect(r == .written(SidecarFields(rating: "5", label: "Green"), sync: .full))
        #expect(try Self.fields(fs) == SidecarFields(rating: "5", label: "Green"))
        #expect(Self.temp(fs) == nil)
        #expect(fs.counts.writeSteps == [
            "attributes .DSC00001.xmp.photox-next", "read DSC00001.xmp",
            "create .DSC00001.xmp.photox-next", "write .DSC00001.xmp.photox-next",
            "rename DSC00001.xmp", "sync", "read DSC00001.xmp",
        ])
        fs.pull()
        #expect(try Self.fields(fs) == SidecarFields(rating: "5", label: "Green"), "durable after a pull")
    }

    /// With the photo's image file given, the write first checks it's still
    /// there with that size and modification time (one read-only lookup);
    /// otherwise nothing is touched.
    @Test func writesOnlyOverTheSamePhoto() throws {
        let arw = FileFingerprint(name: "DSC00001.ARW", size: 100, modificationTimeNanos: 1_700_000_000_000_000_000)
        let changed = [FileFingerprint(name: "DSC00001.ARW", size: 101, modificationTimeNanos: arw.modificationTimeNanos),
                       // Same size (an uncompressed RAW), shot 10 s later.
                       FileFingerprint(name: "DSC00001.ARW", size: 100, modificationTimeNanos: arw.modificationTimeNanos + 10_000_000_000),
                       FileFingerprint(name: "DSC00001.HIF", size: 100, modificationTimeNanos: arw.modificationTimeNanos)]
        for other in changed {
            let fs = Self.card()
            #expect(throws: SidecarWriteError.notTheSamePhoto) {
                try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                        at: Self.location(), using: fs, now: Self.now, mainFile: other)
            }
            #expect(fs.counts.writeSteps == ["stat \(other.name)"], "only looked")
            #expect(fs.contents(Self.folder.appending(path: "DSC00001.xmp").path) == Self.oldSidecar)
        }
        #expect(SidecarWriteError.notTheSamePhoto.description
                 == "not written: this photo’s file changed since the folder was opened, or couldn’t be read")
        let fs = Self.card()
        let r = try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                        at: Self.location(), using: fs, now: Self.now, mainFile: arw)
        #expect(r == .written(SidecarFields(rating: "5", label: "Green"), sync: .full))
        #expect(fs.counts.writeSteps.first == "stat DSC00001.ARW")
    }

    /// The time tolerance's edge: 2 s apart is the same file, a nanosecond
    /// more isn't.
    @Test(arguments: [(Int64(2_000_000_000), true), (Int64(2_000_000_001), false)])
    func theTimeToleranceEndsAtTwoSeconds(apart: Int64, writes: Bool) throws {
        let fs = Self.card()
        let mainFile = FileFingerprint(name: "DSC00001.ARW", size: 100, modificationTimeNanos: 1_700_000_000_000_000_000 + apart)
        let write = {
            try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                    at: Self.location(), using: fs, now: Self.now, mainFile: mainFile)
        }
        if writes {
            #expect(try write() == .written(SidecarFields(rating: "5", label: "Green"), sync: .full))
        } else {
            #expect(throws: SidecarWriteError.notTheSamePhoto) { try write() }
        }
    }

    /// A share or provider that reports the time a second off is still the
    /// same file (the same 2 s tolerance as Export's check).
    @Test func aSlightlyDriftingTimeIsStillTheSamePhoto() throws {
        let fs = Self.card()
        let drifted = FileFingerprint(name: "DSC00001.ARW", size: 100, modificationTimeNanos: 1_700_000_000_000_000_000 - 1_000_000_000)
        let r = try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                        at: Self.location(), using: fs, now: Self.now, mainFile: drifted)
        #expect(r == .written(SidecarFields(rating: "5", label: "Green"), sync: .full))
    }

    @Test(arguments: [true, false])
    func createsANewSidecar(exclusiveRename: Bool) throws {
        let fs = Self.card(sidecar: nil, exclusiveRename: exclusiveRename)
        let r = try SidecarWriter.write(.label(.red), expected: .empty, at: Self.location(), using: fs, now: Self.now)
        #expect(r == .written(SidecarFields(label: "Red"), sync: .full))
        let text = String(decoding: try #require(fs.contents(Self.folder.appending(path: "DSC00001.xmp").path)), as: UTF8.self)
        #expect(text.contains("<xmp:CreatorTool>PhotoX</xmp:CreatorTool>"))
        fs.pull()
        #expect(try Self.fields(fs) == SidecarFields(label: "Red"))
        #expect(fs.paths.allSatisfy { !$0.contains("photox-next") })
    }

    @Test(arguments: [true, false])
    func neverReplacesASidecarThatAppearedMeanwhile(exclusiveRename: Bool) throws {
        // No sidecar at the fresh read; another app creates one just before the rename.
        let fs = Self.card(sidecar: nil, exclusiveRename: exclusiveRename)
        let other = Self.oldSidecar
        let path = Self.folder.appending(path: "DSC00001.xmp").path
        fs.beforeNext(.rename) { $0.add(path, data: other) }
        let r = try SidecarWriter.write(.label(.red), expected: .empty, at: Self.location(), using: fs, now: Self.now)
        #expect(r == .changedElsewhere(onDisk: SidecarFields(rating: "4", label: "Green")))
        #expect(fs.contents(path) == other, "the other app's sidecar is untouched")
        #expect(Self.temp(fs) == nil, "own temp removed")
    }

    @Test func caseInsensitiveVolumeWritesTheExistingFile() throws {
        // The sidecar is DSC00001.XMP; the photo asks for DSC00001.xmp.
        let fs = Self.card(sidecar: Self.oldSidecar, name: "DSC00001.XMP", caseInsensitive: true)
        let r = try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                        at: Self.location("DSC00001.xmp"), using: fs, now: Self.now)
        #expect(r == .written(SidecarFields(rating: "5", label: "Green"), sync: .full))
        #expect(fs.paths.filter { $0.lowercased().hasSuffix(".xmp") } == [Self.folder.appending(path: "DSC00001.XMP").path],
                "one sidecar, under its original name")
    }

    @Test func unchangedAndConflicts() throws {
        let fs = Self.card()
        #expect(try SidecarWriter.write(.label(.green), expected: SidecarFields(rating: "4", label: "Green"),
                                        at: Self.location(), using: fs) == .unchanged(SidecarFields(rating: "4", label: "Green")))
        #expect(try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "2"), at: Self.location(), using: fs)
            == .changedElsewhere(onDisk: SidecarFields(rating: "4", label: "Green")))
        #expect(fs.contents(Self.folder.appending(path: "DSC00001.xmp").path) == Self.oldSidecar)
        #expect(!fs.counts.writeSteps.contains { $0.hasPrefix("create") || $0.hasPrefix("rename") })
    }

    @Test func refusesUnparseableSidecarsAndOtherNames() {
        let fs = Self.card(sidecar: Data(SidecarCorpus.exiftoolSingleQuoted.utf8))
        #expect(throws: SidecarWriteError.self) {
            try SidecarWriter.write(Self.five, expected: .empty, at: Self.location(), using: fs)
        }
        for name in ["DSC00001.ARW", ".DSC00001.xmp", "x/y.xmp", "DSC00001.xmp.bak"] {
            #expect(throws: SidecarWriteError.refused("not a sidecar name")) {
                try SidecarWriter.write(Self.five, expected: .empty, at: Self.location(name), using: fs)
            }
        }
        #expect(fs.contents(Self.folder.appending(path: "DSC00001.ARW").path) == Data(repeating: 1, count: 100))
    }

    @Test func wrongVolumeIsRefused() {
        let fs = Self.card()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "ANOTHER-CARD"), for: Self.folder.path)
        #expect(throws: SidecarWriteError.wrongVolume) {
            try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                    at: Self.location(), using: fs)
        }
        #expect(fs.contents(Self.folder.appending(path: "DSC00001.xmp").path) == Self.oldSidecar)
    }

    // MARK: Failures at each step

    @Test(arguments: [
        (FileSystemError.Operation.create, ENOSPC), (.write, EIO), (.rename, EIO), (.sync, EIO),
    ])
    func aFailedStepLeavesNoTempAndNoBrokenSidecar(op: FileSystemError.Operation, code: Int32) throws {
        let fs = Self.card()
        fs.failNext(op, code: code)
        #expect(throws: SidecarWriteError.self) {
            try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                    at: Self.location(), using: fs, now: Self.now)
        }
        #expect(Self.temp(fs) == nil, "own temp file removed")
        let now = try #require(try Self.fields(fs))
        #expect(now == SidecarFields(rating: "4", label: "Green") || now == SidecarFields(rating: "5", label: "Green"))
        // A retry with the same (now possibly stale) expectation, as the queue makes, converges.
        let again = try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                            at: Self.location(), using: fs, now: Self.now)
        #expect([.written(SidecarFields(rating: "5", label: "Green"), sync: .full),
                 .unchanged(SidecarFields(rating: "5", label: "Green"))].contains(again))
    }

    // MARK: Killed at each step, with and without a pulled card

    @Test(arguments: [FileSystemError.Operation.create, .write, .rename, .sync])
    func killedAtAnyStepNeverLeavesABrokenSidecar(op: FileSystemError.Operation) throws {
        for pull in [false, true] {
            for existing in [true, false] {
                let fs = Self.card(sidecar: existing ? Self.oldSidecar : nil)
                let expected = existing ? SidecarFields(rating: "4", label: "Green") : .empty
                fs.killAfter(op)
                #expect(throws: MemoryFileSystem.Killed.self) {
                    try SidecarWriter.write(Self.five, expected: expected, at: Self.location(), using: fs, now: Self.now)
                }
                if pull { fs.pull() }
                // The sidecar is the old one, the new one, or (new sidecar) absent: never partial.
                let now = try Self.fields(fs)
                #expect([expected, Self.five.applied(to: expected)].contains(now ?? .empty), "\(op) pull \(pull)")
                // The next write sees any leftover instead of writing past it.
                let next = try SidecarWriter.write(Self.five, expected: now ?? .empty, at: Self.location(), using: fs, now: Self.now)
                if Self.temp(fs) != nil {
                    guard case .leftover = next else { Issue.record("leftover not reported: \(next)"); continue }
                } else {
                    #expect(try Self.fields(fs) == Self.five.applied(to: expected))
                }
            }
        }
    }

    // MARK: Leftovers

    /// Reported, never written past; Discard removes only the temp file.
    /// (Apply goes through the queue: `SidecarWriteQueueTests`.)
    @Test func leftoverIsReportedThenDiscarded() throws {
        let fs = Self.card()
        let tempData = Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8)
        fs.add(Self.folder.appending(path: ".DSC00001.xmp.photox-next").path, data: tempData)
        let r = try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                        at: Self.location(), using: fs, now: Self.now)
        let expectedLeftover = LeftoverTemp(tempName: ".DSC00001.xmp.photox-next",
                                            intended: SidecarFields(rating: "3", label: "Green"),
                                            onDisk: SidecarFields(rating: "4", label: "Green"))
        #expect(r == .leftover(expectedLeftover))
        #expect(try SidecarWriter.leftover(at: Self.location(), using: fs) == expectedLeftover)
        #expect(fs.contents(Self.folder.appending(path: "DSC00001.xmp").path) == Self.oldSidecar, "nothing written")
        try SidecarWriter.discardLeftover(at: Self.location(), using: fs)
        #expect(Self.temp(fs) == nil)
        #expect(fs.contents(Self.folder.appending(path: "DSC00001.xmp").path) == Self.oldSidecar)
        #expect(fs.contents(Self.folder.appending(path: "DSC00001.ARW").path) != nil)
    }

    @Test func anIncompleteLeftoverHasNoIntendedValues() throws {
        let fs = Self.card()
        fs.add(Self.folder.appending(path: ".DSC00001.xmp.photox-next").path, data: Data())
        let found = try #require(try SidecarWriter.leftover(at: Self.location(), using: fs))
        #expect(found.intended == nil)
        #expect(found.onDisk == SidecarFields(rating: "4", label: "Green"))
    }

    /// An empty temp from this write's own create that was cut off (a NAS
    /// whose reply was lost) holds nothing to apply: it's removed and the
    /// write goes on. Any other temp, empty or not, is still the user's.
    @Test func anEmptyTempFromThisWritesOwnCreateIsRemoved() throws {
        let fs = Self.card()
        fs.add(Self.folder.appending(path: ".DSC00001.xmp.photox-next").path, data: Data())
        let other = try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                            at: Self.location(), using: fs, now: Self.now)
        guard case .leftover = other else { Issue.record("not this write's: a leftover, got \(other)"); return }
        let r = try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                        at: Self.location(), using: fs, now: Self.now, removeEmptyTemp: true)
        guard case .written = r else { Issue.record("expected written, got \(r)"); return }
        #expect(Self.temp(fs) == nil)
        #expect(try Self.fields(fs) == SidecarFields(rating: "5", label: "Green"))
        let removed = fs.counts.writeSteps.filter { $0.hasPrefix("remove") }
        #expect(removed == ["remove .DSC00001.xmp.photox-next"], "only the temp: \(removed)")
    }

    @Test func aTempWithContentsIsNeverRemovedByAWrite() throws {
        let fs = Self.card()
        let tempData = Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8)
        fs.add(Self.folder.appending(path: ".DSC00001.xmp.photox-next").path, data: tempData)
        let r = try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"),
                                        at: Self.location(), using: fs, now: Self.now, removeEmptyTemp: true)
        guard case .leftover = r else { Issue.record("expected leftover, got \(r)"); return }
        #expect(Self.temp(fs) == tempData)
    }

    @Test func onlySidecarAndTempNamesAreEverTouched() throws {
        let fs = Self.card()
        _ = try SidecarWriter.write(Self.five, expected: SidecarFields(rating: "4", label: "Green"), at: Self.location(), using: fs)
        for step in fs.counts.writeSteps where step != "sync" {
            let name = String(step.split(separator: " ", maxSplits: 1)[1])
            #expect(SidecarName.isWritable(name), "\(step)")
        }
    }

    @Test func sidecarNames() {
        #expect(SidecarName.isSidecar("DSC00001.xmp"))
        #expect(SidecarName.isSidecar("DSC00001.XMP"))
        #expect(!SidecarName.isSidecar(".xmp"))
        #expect(!SidecarName.isSidecar("DSC00001.ARW"))
        #expect(!SidecarName.isSidecar("._DSC00001.xmp"))
        #expect(!SidecarName.isSidecar("a/b.xmp"))
        #expect(SidecarName.isTemp(".DSC00001.xmp.photox-next"))
        #expect(!SidecarName.isTemp(".DSC00001.ARW.photox-next"))
        #expect(!SidecarName.isTemp("DSC00001.xmp.photox-next"))
    }
}

/// The real Darwin write side, in a scratch folder under the system temp
/// directory (never near photos).
struct LocalSidecarFolderTests {
    @Test func writesThroughTheFolderHandle() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-sidecar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fs = LocalFileSystem()
        let volume = try #require(try fs.volumeIdentity(of: dir))
        #expect(volume.kind == .volumeUUID)
        let location = SidecarLocation(folder: dir, volume: volume, stem: "IMG_0001")
        #expect(try SidecarWriter.write(.label(.blue), expected: .empty, at: location, using: fs)
            == .written(SidecarFields(label: "Blue"), sync: .full))
        #expect(try SidecarWriter.write(.rating(of: Score(isRejected: true)), expected: SidecarFields(label: "Blue"),
                                        at: location, using: fs)
            == .written(SidecarFields(rating: "-1", label: "Blue"), sync: .full))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["IMG_0001.xmp"])

        // The handle refuses any other name.
        try fs.withFolder(dir, on: volume) { folder in
            #expect(throws: FileSystemError(.create, name: "x.txt", code: EPERM)) {
                _ = try folder.createNew("x.txt", contents: Data())
            }
            #expect(throws: FileSystemError(.remove, name: "IMG_0001.jpg", code: EPERM)) {
                try folder.remove("IMG_0001.jpg")
            }
            #expect(throws: FileSystemError(.remove, name: "IMG_0001.xmp", code: EPERM), "never a sidecar") {
                try folder.remove("IMG_0001.xmp")
            }
        }
        // Another volume identity is refused before anything happens.
        #expect(throws: SidecarWriteError.wrongVolume) {
            try SidecarWriter.write(.label(.red), expected: SidecarFields(rating: "-1", label: "Blue"),
                                    at: SidecarLocation(folder: dir, volume: VolumeIdentity(kind: .volumeUUID, value: "NOPE"),
                                                        stem: "IMG_0001"), using: fs)
        }
    }
}
