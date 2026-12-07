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
