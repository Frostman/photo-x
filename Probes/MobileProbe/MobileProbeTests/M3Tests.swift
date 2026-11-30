import XCTest
@testable import PhotoXProbe

/// M3 plumbing that doesn't need a person: the crash marker survives a
/// relaunch, held keys count as repeats, the report section stays out
/// until something M3 happened, and the pull loop stops at the first read
/// error. Each log lives in its own temporary folder.
@MainActor
final class M3Tests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func freshDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "m3-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    func testCrashMarkerIsReportedOnTheNextLaunch() {
        let dir = freshDirectory()
        let first = M3Log(directory: dir)
        first.setMarker("pull test: read")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.markerURL.path))

        let second = M3Log(directory: dir)
        XCTAssertEqual(second.state.launches, 2)
        let crash = second.state.events.filter { $0.kind == "crash-marker" }
        XCTAssertEqual(crash.count, 1)
        XCTAssertTrue(crash.first?.detail.contains("pull test: read") == true, crash.first?.detail ?? "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.markerURL.path), "marker not cleared")
        XCTAssertNotNil(M3Summary(second.state), "a crash marker alone must put M3 in the report")

        let third = M3Log(directory: dir)
        XCTAssertEqual(third.state.events.filter { $0.kind == "crash-marker" }.count, 1, "reported twice")
    }

    func testHeldKeysCountAsRepeats() {
        let log = M3Log(directory: freshDirectory())
        log.key("right")
        log.key("right")
        log.key("left")
        log.key("x")
        XCTAssertEqual(log.state.keys.arrows, 3)
        XCTAssertEqual(log.state.keys.toggles, 1)
        XCTAssertEqual(log.state.keys.repeats, 1)
        XCTAssertEqual(log.state.keys.repeatMs.count, 1)
    }

    func testSummaryOnlyOnceSomethingHappened() {
        let log = M3Log(directory: freshDirectory())
        log.add("background", "idle")
        log.add("layout", "402x874 pt")
        XCTAssertNil(M3Summary(log.state), "launch, lifecycle and window layout alone stay out of the report")
        log.mark("12-rotate", .pass)
        let lines = M3Summary(log.state)?.lines ?? []
        XCTAssertTrue(lines.first?.contains("12-rotate pass") == true, lines.joined(separator: "\n"))
        XCTAssertTrue(lines.first?.contains("14-pull –") == true, lines.joined(separator: "\n"))
    }

    func testPullStopsAtTheFirstReadError() async throws {
        let sample = Self.repo.appending(path: "sample")
        let files = M3Runner.images(in: sample).filter { $0.pathExtension.lowercased() != "arw" }
        guard let first = files.first else { throw XCTSkip("no sample/") }
        let missing = sample.appending(path: "m3-missing-\(UUID().uuidString).HIF")
        let log = M3Log(directory: freshDirectory())
        let result = await M3Runner.pull([first, missing], cancel: CancelFlag(), live: M3Runner.Live(), log: log, limit: 30)
        print("M3-PULL \(result.outcome) step=\(result.errorStep ?? "-") error=\(result.error ?? "-") files=\(result.files)")
        XCTAssertEqual(result.outcome, "error")
        XCTAssertEqual(result.errorStep, "read")
        XCTAssertEqual(result.files, 1)
        XCTAssertNotNil(result.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.markerURL.path), "marker left behind")
    }

    func testPullStopsOnCancel() async throws {
        let files = M3Runner.images(in: Self.repo.appending(path: "sample"))
        guard !files.isEmpty else { throw XCTSkip("no sample/") }
        let cancel = CancelFlag()
        cancel.set()
        let result = await M3Runner.pull(files, cancel: cancel, live: M3Runner.Live(),
                                         log: M3Log(directory: freshDirectory()))
        XCTAssertEqual(result.outcome, "stopped")
        XCTAssertEqual(result.files, 0)
    }
}
