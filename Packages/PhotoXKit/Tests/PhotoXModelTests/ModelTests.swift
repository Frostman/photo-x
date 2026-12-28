import Foundation
import Testing
@testable import PhotoXModel

struct ScoreTests {
    @Test func rateAndRejectExcludeEachOther() {
        var s = Score.none
        #expect(s.isUnrated)
        s.rate(Rating(4)!)
        #expect(s.rating == Rating(4) && !s.isRejected)
        s.reject()
        #expect(s.isRejected && s.rating == .unrated)
        s.rate(Rating(2)!)
        #expect(!s.isRejected && s.rating == Rating(2))
        s.label = .green
        s.clearRating()
        #expect(s.isUnrated && s.label == .green)
    }

    @Test func aRejectedScoreHasNoStars() {
        #expect(Score(rating: Rating(5)!, isRejected: true).rating == .unrated)
    }

    @Test func ratingRange() throws {
        #expect(Rating(-1) == nil)
        #expect(Rating(6) == nil)
        #expect(Rating(0) == .unrated)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Rating.self, from: Data("7".utf8)) }
        let s = Score(rating: Rating(3)!, label: .purple)
        #expect(try JSONDecoder().decode(Score.self, from: JSONEncoder().encode(s)) == s)
    }
}

struct PhotoFileTests {
    @Test(arguments: [
        ("DSC00001.ARW", PhotoFile.Role.raw), ("dsc00001.arw", .raw),
        ("DSC00001.HIF", .compressed), ("x.heic", .compressed), ("x.HEIF", .compressed),
        ("DSC00001.JPG", .compressed), ("x.jpeg", .compressed),
        ("DSC00001.xmp", .sidecar), ("DSC00001.XMP", .sidecar), ("DSC00001.WAV", .voiceMemo),
    ])
    func rolesFromNames(name: String, role: PhotoFile.Role) {
        #expect(PhotoFile.Role(fileName: name) == role)
    }

    @Test(arguments: ["DSC00001", ".ARW", "DSC00001.MP4", "DSC00001.ARW.xmp.photox-next", "notes.txt", "", "IMG_0001.DNG"])
    func notPartOfAPhoto(name: String) {
        #expect(PhotoFile.Role(fileName: name) == nil)
    }

    @Test func aDNGIsARAWOnlyWhereAskedFor() {
        #expect(PhotoFile.Role(fileName: "DSC00101.DNG", dngIsRAW: true) == .raw)
        #expect(PhotoFile.Role(fileName: "x.dng", dngIsRAW: true) == .raw)
        #expect(PhotoFile.Role(fileName: "DSC00101.ARW", dngIsRAW: true) == .raw)
        #expect(PhotoFile.Role(fileName: "DSC00101.DNG") == nil)
    }
}

/// A photo's identity and its files' URLs, with and without a subfolder.
struct PhotoFolderTests {
    func file(_ name: String, _ role: PhotoFile.Role, in folder: String = "") -> PhotoFile {
        PhotoFile(fingerprint: FileFingerprint(name: name, size: 1, modificationTimeNanos: 1), role: role, folder: folder)
    }

    let root = URL(filePath: "/shoot/", directoryHint: .isDirectory)

    @Test func aPhotoDirectlyInTheFolderKeepsItsPlainID() {
        let photo = Photo(stem: "DSC00001", raw: file("DSC00001.ARW", .raw))
        #expect(photo.id == "dsc00001" && photo.folder == "")
        #expect(photo.raw?.url(in: root).path == "/shoot/DSC00001.ARW")
        #expect(photo.sidecarURL(in: root).path == "/shoot/DSC00001.xmp")
        #expect(ShootFolder.url("", in: root) == root)
    }

    @Test func theSameNameInTwoFoldersIsTwoPhotos() {
        let a = Photo(stem: "DSC00001", raw: file("DSC00001.ARW", .raw, in: "100MSDCF"))
        var b = Photo(stem: "DSC00001", compressed: file("DSC00001.HIF", .compressed, in: "101MSDCF"),
                      sidecar: file("DSC00001.XMP", .sidecar, in: "101MSDCF"))
        #expect(a.id == "100MSDCF/dsc00001" && b.id == "101MSDCF/dsc00001")
        #expect(a.sidecarURL(in: root).path == "/shoot/100MSDCF/DSC00001.xmp")
        #expect(b.sidecarURL(in: root).path == "/shoot/101MSDCF/DSC00001.XMP")
        b.stem = "DSC00002"
        #expect(b.id == "101MSDCF/dsc00002")
        // A server can hold both `A` and `a`.
        #expect(Photo.id(folder: "A", stem: "X") != Photo.id(folder: "a", stem: "X"))
    }

    @Test func theMainFileIsTheRAWElseTheHIFOrJPG() {
        let raw = file("DSC00001.ARW", .raw), hif = file("DSC00001.HIF", .compressed)
        #expect(Photo(stem: "DSC00001", raw: raw, compressed: hif).mainFile == raw)
        #expect(Photo(stem: "DSC00001", compressed: hif).mainFile == hif)
        #expect(Photo(stem: "DSC00001").mainFile == nil)
    }
}

struct MetadataModelTests {
    @Test func captureTimeInstant() {
        let t = CaptureTime(year: 2025, month: 1, day: 2, hour: 3, minute: 4, second: 5,
                            subsecondDigits: "123", utcOffsetMinutes: -480)
        let utc = ISO8601DateFormatter().date(from: "2025-01-02T11:04:05Z")!
        #expect(abs(t.date!.timeIntervalSince(utc) - 0.123) < 1e-6)
        #expect(CaptureTime(year: 2025, month: 1, day: 2, hour: 3, minute: 4, second: 5).date == nil)
        let next = CaptureTime(year: 2025, month: 1, day: 2, hour: 3, minute: 4, second: 5, subsecondDigits: "323")
        #expect(abs(next.cameraClockSeconds - t.cameraClockSeconds - 0.2) < 1e-6)
    }

    @Test func displayOrientationPrefersIFD0ThenHEIFThenMakerNote() {
        var m = PhotoMetadata()
        #expect(m.displayOrientation == .up)
        var sony = SonyMakerNote()
        sony.cameraOrientation = .down
        m.sony = sony
        #expect(m.displayOrientation == .down, "no HEIF rotation: the maker note")
        m.heifRotation = 1
        #expect(m.displayOrientation == .left, "a HEIF shows by its irot")
        m.heifRotation = 0
        #expect(m.displayOrientation == .up)
        m.heifRotation = 3
        #expect(m.displayOrientation == .right)
        m.orientation = .up
        #expect(m.displayOrientation == .up)
    }

    @Test func fractionValue() {
        #expect(Fraction(1, 250).value == 0.004)
        #expect(Fraction(1, 0).value == nil)
    }
}

/// The scoring table: taps never clear or un-reject; clearing is explicit.
struct ScoreActionTests {
    static let d = Rating(3)!
    static let rejected = Score(isRejected: true)
    static let unrated = Score.none
    static let rated2 = Score(rating: Rating(2)!)
    static let rated3 = Score(rating: Rating(3)!)

    @Test func starTap() {
        #expect(Self.rejected.applying(.starTap(default: Self.d)) == Self.rated3, "un-rejects and sets the stars")
        #expect(Self.unrated.applying(.starTap(default: Self.d)) == Self.rated3)
        #expect(Self.rated2.applying(.starTap(default: Self.d)) == Self.rated3)
        #expect(Self.rated3.applying(.starTap(default: Self.d)) == Self.rated3, "no toggle off")
    }

    @Test func rejectTap() {
        #expect(Self.rejected.applying(.rejectTap) == Self.rejected, "never un-rejects")
        #expect(Self.unrated.applying(.rejectTap) == Self.rejected)
        #expect(Self.rated2.applying(.rejectTap) == Self.rejected, "stars gone")
    }

    @Test func unreject() {
        #expect(Self.rejected.applying(.unreject) == .none)
        #expect(Score(label: .red, isRejected: true).applying(.unreject) == Score(label: .red), "the label stays")
        #expect(Self.rated2.applying(.unreject) == Self.rated2, "only a rejected photo changes")
        #expect(Self.unrated.applying(.unreject) == Self.unrated)
    }

    @Test func valueListAndKeys() {
        for start in [Self.rejected, Self.unrated, Self.rated2, Self.rated3] {
            #expect(start.applying(.setRating(Rating(5)!)) == Score(rating: Rating(5)!))
            #expect(start.applying(.clearRating) == .none)
            #expect(start.applying(.setRating(.unrated)) == .none)
        }
    }

    @Test func labelsAreIndependentAndNeverToggle() {
        let green3 = Score(rating: Rating(3)!, label: .green)
        #expect(Self.rated3.applying(.labelTap(default: .green)) == green3)
        #expect(green3.applying(.labelTap(default: .green)) == green3, "same label: no change")
        #expect(green3.applying(.setLabel(nil)) == Self.rated3, "None removes it")
        #expect(Score(label: .red, isRejected: true).applying(.labelTap(default: .blue)) == Score(label: .blue, isRejected: true))
    }

    @Test func whichActionsMoveOn() {
        #expect(ScoreAction.starTap(default: Self.d).movesToNextPhoto)
        #expect(ScoreAction.rejectTap.movesToNextPhoto)
        #expect(!ScoreAction.unreject.movesToNextPhoto, "fixing this photo stays on it")
        #expect(!ScoreAction.labelTap(default: .green).movesToNextPhoto)
        #expect(!ScoreAction.setLabel(.red).movesToNextPhoto)
    }
}
