import Foundation
import PhotoXFiles
@testable import PhotoXIndexing
@testable import PhotoXLabs
import PhotoXModel
import PhotoXSidecar
import Testing

struct CardTestTests {
    static let volume = VolumeIdentity(kind: .volumeUUID, value: "A")

    static func photo(_ n: Int, _ sidecar: SidecarState) -> IndexedPhoto {
        var p = Photo(stem: String(format: "DSC%05d", n))
        p.compressed = PhotoFile(fingerprint: FileFingerprint(name: p.stem + ".HIF", size: 1, modificationTimeNanos: 0), role: .compressed)
        if sidecar != .none {
            p.sidecar = PhotoFile(fingerprint: FileFingerprint(name: p.stem + ".xmp", size: 1, modificationTimeNanos: 0), role: .sidecar)
        }
        return IndexedPhoto(photo: p, metadata: nil, thumbnail: nil, embeddedJPEGs: [], sidecar: sidecar, problem: nil)
    }

    @Test func picksOnlyPhotosWithAReadableSidecar() {
        var photos: [IndexedPhoto] = []
        for n in 1 ... 20 {
            photos.append(Self.photo(n, n % 2 == 0 ? .fields(SidecarFields(rating: "2")) : .none))
        }
        photos.append(Self.photo(21, .unreadable("damaged")))
        let picks = CardTest.candidates(photos)
        #expect(picks.count == CardTest.photoCount)
        #expect(picks.allSatisfy { if case .fields = $0.sidecar { true } else { false } })
        #expect(picks.first?.photo.stem == "DSC00002" && picks.last?.photo.stem == "DSC00020")
        #expect(CardTest.candidates([Self.photo(1, .none), Self.photo(2, .unreadable("x"))]).isEmpty)
        var unidentified = Self.photo(3, .fields(SidecarFields(rating: "2")))
        unidentified.unidentified = true
        #expect(CardTest.candidates([unidentified]).isEmpty, "a photo that can't be told apart is never tested")
    }

    @Test func ratingsCycleSoEachChangeDiffers() {
        let ratings = (0 ..< 10).map { CardTest.rating(round: $0).stars }
        #expect(ratings == [1, 2, 3, 4, 5, 1, 2, 3, 4, 5])
    }

    static let check = PhotoCheck(captureTime: nil, imageSize: 100)

    @Test func recordKeepsAbsentRatingsAndKnowsItsPhotos() throws {
        let folder = URL(fileURLWithPath: "/Volumes/CARD/DCIM/100MSDCF")
        let record = CardTestRecord(started: Date(timeIntervalSince1970: 0), folder: folder, volume: Self.volume,
                                    entries: ["DSC00001.xmp": .init(original: "2", photo: Self.check),
                                              "DSC00002.xmp": .init(original: nil, photo: Self.check)])
        let decoded = try JSONDecoder().decode(CardTestRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded == record)
        #expect(decoded.entries["DSC00002.xmp"]?.original == nil)
        #expect(record.matches(folder: folder, volume: Self.volume))
        // Replugged under another mount path: still the same folder.
        #expect(record.matches(folder: URL(fileURLWithPath: "/private/var/mnt/CARD 1/DCIM/100MSDCF"), volume: Self.volume))
        #expect(!record.matches(folder: folder, volume: VolumeIdentity(kind: .volumeUUID, value: "B")))
        #expect(!record.matches(folder: URL(fileURLWithPath: "/Volumes/CARD/DCIM/101MSDCF"), volume: Self.volume))
        #expect(!record.matches(folder: folder, volume: nil))
        // A same-named folder elsewhere on the share.
        #expect(!record.matches(folder: URL(fileURLWithPath: "/Volumes/CARD/Backup/100MSDCF"), volume: Self.volume))
        #expect(record.holds(sidecarName: "DSC00001.xmp", photo: Self.check))
        // Same name, another photo (another card's numbering): not the test's.
        #expect(!record.holds(sidecarName: "DSC00001.xmp", photo: PhotoCheck(captureTime: nil, imageSize: 1)))
        #expect(!record.holds(sidecarName: "DSC00003.xmp", photo: Self.check))
        // A photo under a tested name that can't be told apart may be the tested one.
        #expect(record.holds(sidecarName: "DSC00001.xmp", photo: PhotoCheck(captureTime: nil, imageSize: PhotoCheck.unknownSize)))
    }

    @Test func storeSavesLoadsAndClears() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-cardtest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "card-test.json")
        let store = CardTestStore(url: url)
        #expect(store.load() == nil)
        #expect(!store.unreadable)
        let record = CardTestRecord(started: Date(timeIntervalSince1970: 0), folder: URL(fileURLWithPath: "/c/100MSDCF"), volume: Self.volume,
                                    entries: ["DSC00001.xmp": .init(original: nil, photo: Self.check)])
        try store.save(record)
        #expect(CardTestStore(url: url).load() == record)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["card-test.json"], "no temp file left")
        try store.clear()
        #expect(CardTestStore(url: url).load() == nil)
        try store.clear()

        try Data("not json".utf8).write(to: url)
        #expect(CardTestStore(url: url).unreadable)
        #expect(CardTestStore(url: url).load() == nil)

        let memory = CardTestStore(url: nil)
        try memory.save(record)
        #expect(memory.load() == record)
        #expect(!memory.unreadable)
    }
}
