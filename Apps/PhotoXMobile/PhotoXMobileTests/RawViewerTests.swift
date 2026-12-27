import CoreGraphics
import Foundation
import SwiftUI
import UIKit
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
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

    /// A HIF smaller than its RAW (shot at M or S size): 100% is the
    /// shown image's pixels, the RAW's once it shows. The jump in the
    /// number when the image changes never fires the switch to RAW again,
    /// and nothing switches back.
    @Test(.enabled(if: hasSample, "needs the local sample/ shoot"))
    func hundredPercentIsTheShownImages() async throws {
        var photos = try await Indexer.index(Self.sample, using: LocalFileSystem()).photos
        let i = try #require(photos.firstIndex { $0.photo.stem == "DSC04176" })
        // As if its HIF were S size; the RAW stays 8640 wide.
        photos[i].metadata?.pixelSize = PixelSize(width: 4320, height: 2880)
        let model = ViewerModel(folder: Self.sample, photos: photos, startAt: photos[i].id, fs: LocalFileSystem(), screenPixels: 800)
        try await settle(model)
        #expect(model.photoWidth == 4320, "the HIF shows")

        // Up to 100% of the HIF: the RAW comes in.
        model.zoomChanged(to: 0.2, autoRAW: true)
        model.zoomChanged(to: 1.0, autoRAW: true)
        #expect(model.variant == .raw)
        try await settle(model)
        #expect(model.showsRAW, "\(model.rawProblem ?? "")")
        #expect(model.photoWidth == 8640, "100% is the RAW's pixels while it shows")
        // The same zoom measured by the RAW is 50%, then out to fit: still RAW.
        model.zoomChanged(to: 0.5, autoRAW: true)
        model.zoomChanged(to: 0.1, autoRAW: true)
        #expect(model.variant == .raw && model.showsRAW, "never back on its own")

        // Back to the HIF by hand, zoomed in: the number jumps from 50% to
        // 100% with no gesture. A new start, not a crossing.
        model.zoomChanged(to: 0.5, autoRAW: true)
        model.toggleRAW()
        #expect(!model.showsRAW && model.photoWidth == 4320)
        model.zoomChanged(to: 1.0, autoRAW: true)
        #expect(model.variant == .standard, "no second switch to RAW")
        // A real crossing afterwards still switches.
        model.zoomChanged(to: 0.9, autoRAW: true)
        model.zoomChanged(to: 1.1, autoRAW: true)
        #expect(model.variant == .raw)
        try await settle(model)
        #expect(model.showsRAW, "the RAW, let go of on the way back, is decoded again")
        model.close()
    }

    /// The ARW reads as it is; anything else fails (a HIF/JPG that can't be read).
    final class RAWOnlyFileSystem: FileSystem {
        private let base = LocalFileSystem()
        func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            guard file.pathExtension.uppercased() == "ARW" else { throw FileSystemError(.read, name: file.lastPathComponent, code: EIO) }
            return try base.read(file, offset: offset, length: length)
        }
    }

    /// "Show RAW" and back before anything showed: the RAW, decoded late,
    /// isn't shown while the HIF/JPG is the one asked for.
    @Test(.enabled(if: hasSample, "needs the local sample/ shoot"))
    func aRAWNoLongerAskedForIsntShown() async throws {
        let photos = try await Indexer.index(Self.sample, using: LocalFileSystem()).photos
        let i = try #require(photos.firstIndex { $0.photo.stem == "DSC04176" })
        // Only this photo is shown (a filter): no neighbours take the loads.
        let model = ViewerModel(folder: Self.sample, photos: photos, startAt: photos[i].id, fs: RAWOnlyFileSystem(), screenPixels: 800,
                                shown: { [i] }, retryDelays: [])
        #expect(model.image == nil && model.hasRAW)
        model.toggleRAW()
        model.toggleRAW()
        #expect(model.variant == .standard)
        try await settle(model)
        #expect(!model.showsRAW, "a RAW shown while its HIF is the one asked for")
        #expect(model.problem != nil, "the HIF's failure is said")
        model.close()
    }

    /// Back to a smaller HIF/JPG by hand while zoomed in: a report still
    /// measured by the RAW's width (the image view not updated yet), then
    /// the HIF/JPG's, isn't a crossing.
    @Test(.enabled(if: hasSample, "needs the local sample/ shoot"))
    func aReportMeasuredByTheWidthBeforeIsntACrossing() async throws {
        var photos = try await Indexer.index(Self.sample, using: LocalFileSystem()).photos
        let i = try #require(photos.firstIndex { $0.photo.stem == "DSC04176" })
        photos[i].metadata?.pixelSize = PixelSize(width: 4320, height: 2880)
        let model = ViewerModel(folder: Self.sample, photos: photos, startAt: photos[i].id, fs: LocalFileSystem(), screenPixels: 800)
        try await settle(model)
        model.zoomChanged(to: 0.2, autoRAW: true, width: 4320)
        model.zoomChanged(to: 1.0, autoRAW: true, width: 4320)
        try await settle(model)
        #expect(model.showsRAW && model.photoWidth == 8640)
        model.zoomChanged(to: 0.6, autoRAW: true, width: 8640)

        model.toggleRAW()
        #expect(!model.showsRAW && model.photoWidth == 4320)
        model.zoomChanged(to: 0.61, autoRAW: true, width: 8640)
        model.zoomChanged(to: 1.22, autoRAW: true, width: 4320)
        #expect(model.variant == .standard, "no switch to RAW on the width's jump")
        try await settle(model)
        model.close()
    }

    /// The ARW can't be read; everything else reads as it is.
    final class NoRAWFileSystem: FileSystem {
        private let base = LocalFileSystem()
        func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            if file.pathExtension.uppercased() == "ARW" { throw FileSystemError(.read, name: file.lastPathComponent, code: EIO) }
            return try base.read(file, offset: offset, length: length)
        }
    }

    /// "Show RAW" and back, then the RAW fails: no RAW error under the
    /// HIF/JPG asked for, and the switch at 100% still works.
    @Test(.enabled(if: hasSample, "needs the local sample/ shoot"))
    func aRAWNoLongerAskedForFailingSaysNothing() async throws {
        let photos = try await Indexer.index(Self.sample, using: LocalFileSystem()).photos
        let i = try #require(photos.firstIndex { $0.photo.stem == "DSC04176" })
        let model = ViewerModel(folder: Self.sample, photos: photos, startAt: photos[i].id, fs: NoRAWFileSystem(), screenPixels: 800,
                                shown: { [i] })
        model.toggleRAW()
        model.toggleRAW()
        try await settle(model)
        #expect(model.image != nil && !model.showsRAW)
        #expect(model.rawProblem == nil, "\(model.rawProblem ?? "")")
        model.zoomChanged(to: 0.2, autoRAW: true)
        model.zoomChanged(to: 1.0, autoRAW: true)
        #expect(model.variant == .raw, "the switch at 100% isn't blocked")
        try await settle(model)
        #expect(model.rawProblem != nil && model.variant == .standard, "the RAW asked for this time fails, and says so")
        model.close()
    }

    /// The image view reports each zoom with the width it measured it by,
    /// as one value: the RAW's width coming in gives a new pair, never a
    /// new zoom read with the old width (or the other way round).
    @Test func theImageViewReportsTheZoomWithItsWidth() throws {
        final class Reports { var all: [ViewerModel.ZoomReport] = [] }
        let reports = Reports()
        let context = try #require(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        func view(width: CGFloat) -> ZoomableImage {
            ZoomableImage(image: image, photoWidth: width, overlay: nil, zoom: .constant(0),
                          zoomReport: Binding(get: { reports.all.last ?? .init(zoom: 0, width: 0) },
                                              set: { reports.all.append($0) }),
                          zoomedIn: .constant(false), onNeedFullSize: {}, onSwipe: { _ in })
        }
        let coordinator = ZoomableImage.Coordinator(view(width: 4320))
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        coordinator.set(image, in: scroll)
        let hif = try #require(reports.all.last)
        #expect(hif.width == 4320 && hif.zoom > 0)

        // The RAW comes in: twice as wide, so the same scale is half the zoom.
        coordinator.parent = view(width: 8640)
        coordinator.layout(scroll, resetZoom: false)
        let raw = try #require(reports.all.last)
        #expect(raw.width == 8640)
        #expect(abs(raw.zoom - hif.zoom / 2) < 1e-9)
    }
}
