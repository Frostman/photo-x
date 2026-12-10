import Foundation
import PhotoXFiles
import PhotoXIndexing
import Testing
@testable import PhotoXMobile

/// RAW in the viewer: the auto-switch rule, and the real decode route on
/// the simulator (needs the local `sample/` shoot, read-only).
@MainActor
struct RawViewerTests {
    @Test func switchesOnlyOnTheCrossingUpTo100() {
        func sw(_ p: Double, _ n: Double, standard: Bool = true, setting: Bool = true, raw: Bool = true) -> Bool {
            ViewerModel.switchesToRAW(previous: p, now: n, showingStandard: standard, setting: setting, hasRAW: raw)
        }
        #expect(sw(0.3, 1.0))
        #expect(sw(0.99, 1.4), "a pinch past 100% in one step")
        #expect(!sw(1.0, 1.5), "already above: no crossing")
        #expect(!sw(1.5, 0.3), "never back on zooming out")
        #expect(!sw(0.3, 0.8), "below 100%")
        #expect(!sw(0.3, 1.0, setting: false), "off by default")
        #expect(!sw(0.3, 1.0, standard: false), "RAW already asked for")
        #expect(!sw(0.3, 1.0, raw: false), "no ARW")
    }

    nonisolated static let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "sample")
    nonisolated static let hasSample = FileManager.default.fileExists(atPath: sample.appending(path: "DSC04176.ARW").path)

    private func settle(_ model: ViewerModel) async throws {
        for _ in 0 ..< 1000 where model.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!model.isLoading)
    }

    @Test(.enabled(if: hasSample, "needs the local sample/ shoot"))
    func showRAWDecodesTheARWAndSwitchesBack() async throws {
        let photos = try await Indexer.index(Self.sample, using: LocalFileSystem()).photos
        let start = try #require(photos.first { $0.photo.stem == "DSC04176" })
        let model = ViewerModel(folder: Self.sample, photos: photos, startAt: start.id, fs: LocalFileSystem(), screenPixels: 1200)
        try await settle(model)
        #expect(!model.showsRAW)
        #expect(model.hasRAW)
        let hif = try #require(model.image)

        model.toggleRAW()
        #expect(model.variant == .raw)
        #expect(model.image === hif, "the HIF stays on screen while the RAW decodes")
        try await settle(model)
        #expect(model.showsRAW, "\(model.rawProblem ?? "")")
        #expect(model.rawProblem == nil)
        #expect(max(model.image?.width ?? 0, model.image?.height ?? 0) <= 1200)

        // Zoomed in: the full-size RAW.
        model.needFullSize()
        try await settle(model)
        #expect(model.shown == .init(photoID: start.id, fullSize: true, raw: true))
        #expect(model.image?.width == 8640)

        // Back to the HIF at once (its screen-size image is still there).
        model.toggleRAW()
        #expect(!model.showsRAW)
        #expect(model.image != nil)
        try await settle(model)

        // The next photo opens as its HIF/JPG.
        model.toggleRAW()
        model.go(by: 1)
        #expect(model.variant == .standard)
    }

    @Test(.enabled(if: hasSample, "needs the local sample/ shoot"))
    func zoomingUpTo100SwitchesOnlyWithTheSettingOn() async throws {
        let photos = try await Indexer.index(Self.sample, using: LocalFileSystem()).photos
        let start = try #require(photos.first { $0.photo.stem == "DSC04176" })
        let model = ViewerModel(folder: Self.sample, photos: photos, startAt: start.id, fs: LocalFileSystem(), screenPixels: 800)
        model.zoomChanged(to: 0.2, autoRAW: false)
        model.zoomChanged(to: 1.0, autoRAW: false)
        #expect(model.variant == .standard, "off: nothing changes")
        model.zoomChanged(to: 0.2, autoRAW: true)
        model.zoomChanged(to: 1.0, autoRAW: true)
        #expect(model.variant == .raw)
        // The first report on a photo is only a starting point.
        model.go(by: 1)
        model.zoomChanged(to: 1.2, autoRAW: true)
        #expect(model.variant == .standard)
        // "100% is" changed while zoomed: the number jumps (0.5 → 1.5) with
        // no gesture; that's a new start, not a crossing.
        model.go(by: 1)
        model.zoomChanged(to: 0.5, autoRAW: true, perPoint: true)
        model.zoomChanged(to: 1.5, autoRAW: true, perPoint: false)
        #expect(model.variant == .standard)
        model.zoomChanged(to: 0.9, autoRAW: true, perPoint: false)
        model.zoomChanged(to: 1.0, autoRAW: true, perPoint: false)
        #expect(model.variant == .raw, "a real crossing afterwards still switches")
        try await settle(model)
    }
}
