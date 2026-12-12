import Foundation
import PhotoXModel
import Testing
@testable import PhotoXIndexing

/// The folder info's counts, from the index.
struct ShootContentsTests {
    static func file(_ name: String, _ size: Int64, _ role: PhotoFile.Role) -> PhotoFile {
        PhotoFile(fingerprint: FileFingerprint(name: name, size: size, modificationTimeNanos: 0), role: role)
    }

    static func photo(_ n: Int, raw: Bool, hif: Bool, xmp: Bool, time: CaptureTime?, model: String? = nil, lens: String? = nil) -> IndexedPhoto {
        let stem = String(format: "DSC%05d", n)
        let p = Photo(stem: stem, raw: raw ? file(stem + ".ARW", 100, .raw) : nil,
                      compressed: hif ? file(stem + ".HIF", 10, .compressed) : nil,
                      sidecar: xmp ? file(stem + ".xmp", 1, .sidecar) : nil)
        var m: PhotoMetadata?
        if time != nil || model != nil {
            m = PhotoMetadata()
            m?.captureTime = time
            m?.model = model
            m?.lensModel = lens
        }
        return IndexedPhoto(photo: p, metadata: m, thumbnail: nil, embeddedJPEGs: [], sidecar: .none, problem: nil)
    }

    @Test func countsPairsSizesDaysAndGear() {
        let t = { (d: Int, h: Int) in CaptureTime(year: 2026, month: 11, day: d, hour: h, minute: 0, second: 0) }
        let index = ShootIndex(folder: URL(filePath: "/x"), photos: [
            Self.photo(1, raw: true, hif: true, xmp: true, time: t(17, 9), model: "ILCE-1M2", lens: "FE 600mm F4 GM"),
            Self.photo(2, raw: true, hif: false, xmp: false, time: t(16, 8), model: "ILCE-1M2", lens: "FE 24-70mm F2.8 GM II"),
            Self.photo(3, raw: false, hif: true, xmp: true, time: t(17, 18)),
            Self.photo(4, raw: true, hif: true, xmp: false, time: nil),
        ], otherFiles: 2)
        let c = ShootContents(index)
        #expect(c.photos == 4 && c.pairs == 2 && c.rawOnly == 1 && c.compressedOnly == 1 && c.sidecars == 2)
        #expect(c.bytes == 100 + 10 + 1 + 100 + 10 + 1 + 100 + 10)
        #expect(c.first?.day == 16 && c.first?.hour == 8)
        #expect(c.last?.day == 17 && c.last?.hour == 18)
        #expect(c.days == 2)
        #expect(c.cameras == ["ILCE-1M2"])
        #expect(c.lenses == ["FE 24-70mm F2.8 GM II", "FE 600mm F4 GM"])
    }
}
