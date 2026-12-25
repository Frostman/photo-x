import Foundation
import Testing
@testable import PhotoXModel

struct FileFingerprintTests {
    @Test func differsWhenAnyPartDiffers() {
        let a = FileFingerprint(name: "DSC00001.HIF", size: 100, modificationTimeNanos: 5)
        #expect(a == FileFingerprint(name: "DSC00001.HIF", size: 100, modificationTimeNanos: 5))
        #expect(a != FileFingerprint(name: "DSC00002.HIF", size: 100, modificationTimeNanos: 5))
        #expect(a != FileFingerprint(name: "DSC00001.HIF", size: 101, modificationTimeNanos: 5))
        #expect(a != FileFingerprint(name: "DSC00001.HIF", size: 100, modificationTimeNanos: 6))
    }

    @Test func roundTripsThroughJSON() throws {
        let a = FileFingerprint(name: "DSC00001.ARW", size: 52_000_123, modificationTimeNanos: 1_764_000_000_123_456_789)
        let b = try JSONDecoder().decode(FileFingerprint.self, from: JSONEncoder().encode(a))
        #expect(a == b)
    }
}

struct FileFingerprintTimeTests {
    /// A server's 1601 (FILETIME 0) or a date past 2262 is clamped, never a
    /// trap, and two clamped times still compare without overflowing.
    @Test func oddDatesAreClampedNotTrapped() {
        let limit = FileFingerprint.timeLimit
        #expect(FileFingerprint.nanos(Date(timeIntervalSince1970: -11_644_473_600)) == -limit)
        #expect(FileFingerprint.nanos(Date(timeIntervalSince1970: 1e12)) == limit)
        #expect(FileFingerprint.nanos(Date(timeIntervalSince1970: .infinity)) == limit)
        #expect(FileFingerprint.nanos(seconds: .max, nanoseconds: 0) == limit)
        #expect(FileFingerprint.nanos(seconds: .min, nanoseconds: 0) == -limit)
        #expect(FileFingerprint.nanos(seconds: 9_223_372_036, nanoseconds: 999_999_999) == limit)
        let old = FileFingerprint(name: "a", size: 1, modificationTimeNanos: -limit)
        let new = FileFingerprint(name: "a", size: 1, modificationTimeNanos: limit)
        #expect(!old.sameContents(as: new))
    }

    @Test func ordinaryDatesAreExact() {
        #expect(FileFingerprint.nanos(seconds: 1_764_000_000, nanoseconds: 123_456_789) == 1_764_000_000_123_456_789)
        #expect(FileFingerprint.nanos(seconds: -1, nanoseconds: 500_000_000) == -500_000_000)
        // A Date is a Double: within a microsecond.
        #expect(abs(FileFingerprint.nanos(Date(timeIntervalSince1970: 1_764_000_000.25)) - 1_764_000_000_250_000_000) < 1_000)
    }
}
