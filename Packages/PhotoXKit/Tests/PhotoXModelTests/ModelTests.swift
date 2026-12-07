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

    @Test(arguments: ["DSC00001", ".ARW", "DSC00001.MP4", "DSC00001.ARW.xmp.photox-next", "notes.txt", ""])
    func notPartOfAPhoto(name: String) {
        #expect(PhotoFile.Role(fileName: name) == nil)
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

    @Test func displayOrientationPrefersIFD0ThenMakerNoteThenHEIF() {
        var m = PhotoMetadata()
        #expect(m.displayOrientation == .up)
        m.heifRotation = 1
        #expect(m.displayOrientation == .left)
        m.heifRotation = 3
        #expect(m.displayOrientation == .right)
        var sony = SonyMakerNote()
        sony.cameraOrientation = .down
        m.sony = sony
        #expect(m.displayOrientation == .down)
        m.orientation = .up
        #expect(m.displayOrientation == .up)
    }

    @Test func fractionValue() {
        #expect(Fraction(1, 250).value == 0.004)
        #expect(Fraction(1, 0).value == nil)
    }
}
