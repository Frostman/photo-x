import CoreGraphics
import Foundation
import ImageIO
import PhotoXFiles
import PhotoXIndexing
import Testing
@testable import PhotoXMobile

@MainActor
struct TVModelTests {
    private func image() -> CGImage {
        let context = CGContext(data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    @Test func onlyThePhotoOnThePhoneGoesToTheTV() {
        let tv = TVModel()
        tv.show(image(), photoID: "A", currentID: "A", caption: "A · 1 of 3")
        #expect(tv.photoID == "A" && tv.image != nil && tv.captionToken == 1)
        // The phone moved on to B while A's image was still on its way: A stays.
        tv.show(image(), photoID: "A", currentID: "B", caption: "A · 1 of 3")
        #expect(tv.photoID == "A" && tv.captionToken == 1)
        tv.show(image(), photoID: "B", currentID: "B", caption: "B · 2 of 3")
        #expect(tv.photoID == "B" && tv.caption == "B · 2 of 3" && tv.captionToken == 2)
        // The same photo, sharper (zoomed in, or its RAW): the caption doesn't show again.
        tv.show(image(), photoID: "B", currentID: "B", caption: "B · 2 of 3")
        #expect(tv.captionToken == 2)
        tv.clear()
        #expect(tv.image == nil && tv.photoID == nil && tv.caption.isEmpty)
    }

    @Test func captionAndSize() {
        #expect(TVModel.caption(name: "DSC01234", position: 11, count: 340, isShown: true) == "DSC01234 · 12 of 340")
        // A photo the filter hides: just its name.
        #expect(TVModel.caption(name: "DSC01234", position: 0, count: 0, isShown: false) == "DSC01234")
        #expect(TVModel.gridColumns(width: 1920) == 8 && TVModel.gridColumns(width: 640) == 4
                && TVModel.gridColumns(width: 3840) == 10)
    }

    /// Photos are decoded for the TV only while it shows PhotoX's picture;
    /// once it's gone, back to the phone's size.
    @Test func decodeSizeFollowsTheTVPicture() {
        let tv = TVModel()
        tv.pixels = CGSize(width: 3840, height: 2160)
        #expect(tv.decodePixels == 0 && tv.sizeText == nil, "not showing yet")
        tv.began()
        #expect(tv.decodePixels == 3840 && tv.sizeText == "3840 × 2160")
        tv.setAvailable(false)
        #expect(!tv.presenting && tv.decodePixels == 0 && tv.sizeText == nil)
        // Back without a new size (its view kept): the size from before.
        tv.began()
        #expect(tv.decodePixels == 3840)
        tv.ended()
        #expect(!tv.presenting, "ending twice is fine")
    }

    /// Opening the viewer on another photo: the TV doesn't show the old one meanwhile.
    @Test func openingAnotherPhotoDropsTheOldOne() {
        let tv = TVModel()
        tv.show(image(), photoID: "A", currentID: "A", caption: "A")
        tv.willShow("A")
        #expect(tv.photoID == "A" && tv.image != nil)
        tv.willShow("B")
        #expect(tv.photoID == nil && tv.image == nil && tv.caption.isEmpty)
    }

    /// The TV shows all of what the phone shows, as large as fits, never
    /// below fit, stopping at the photo's edges.
    @Test func theTVZoomsToWhatThePhoneShows() {
        let tv = CGSize(width: 1920, height: 1080)
        // At fit: a 3:2 photo fills the height, centred.
        let fit = TVModel.placement(aspect: 1.5, region: nil, in: tv)
        #expect(fit == CGRect(x: 0, y: 0, width: 1620, height: 1080).offsetBy(dx: 150, dy: 0))
        // The whole photo as the region: the same.
        #expect(TVModel.placement(aspect: 1.5, region: CGRect(x: 0, y: 0, width: 1, height: 1), in: tv) == fit)
        // A quarter across and down, in the middle: 4× fit, centred on it.
        let middle = TVModel.placement(aspect: 1.5, region: CGRect(x: 0.375, y: 0.375, width: 0.25, height: 0.25), in: tv)
        #expect(middle.width == 6480 && middle.height == 4320)
        #expect(middle.midX == 960 && middle.midY == 540)
        #expect(TVModel.visible(middle, in: tv).contains(CGRect(x: 0.375, y: 0.375, width: 0.25, height: 0.25)))
        // A portrait phone's tall region: its height decides; the TV shows more on the sides.
        let tall = TVModel.placement(aspect: 1.5, region: CGRect(x: 0.4, y: 0.25, width: 0.1, height: 0.5), in: tv)
        #expect(tall.height == 2160)
        let seen = TVModel.visible(tall, in: tv)
        #expect(abs(seen.height - 0.5) < 1e-9 && seen.width > 0.1)
        // At the top left corner: the picture stops at the photo's edges.
        let corner = TVModel.placement(aspect: 1.5, region: CGRect(x: 0, y: 0, width: 0.2, height: 0.2), in: tv)
        #expect(corner.minX == 0 && corner.minY == 0)
        let far = TVModel.placement(aspect: 1.5, region: CGRect(x: 0.8, y: 0.8, width: 0.2, height: 0.2), in: tv)
        #expect(abs(far.maxX - 1920) < 1e-9 && abs(far.maxY - 1080) < 1e-9)
    }

    /// The phone's visible part, from the scroll view's bounds in the image.
    @Test func thePhonesVisiblePart() {
        let size = CGSize(width: 4000, height: 3000)
        #expect(ZoomableImage.unitRect(CGRect(x: 1000, y: 750, width: 2000, height: 1500), of: size)
                == CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        // Black around the photo isn't part of it.
        #expect(ZoomableImage.unitRect(CGRect(x: -500, y: 0, width: 2500, height: 3000), of: size)
                == CGRect(x: 0, y: 0, width: 0.5, height: 1))
        #expect(ZoomableImage.unitRect(CGRect(x: 5000, y: 0, width: 100, height: 100), of: size) == nil)
    }

    /// The sharp part: the right pixels, no bigger than the TV needs.
    @Test func theSharpPartIsCutFromTheFullSize() throws {
        // 100×100, left half red, right half blue.
        let context = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 50, height: 100))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 50, y: 0, width: 50, height: 100))
        let full = context.makeImage()!
        let (part, rect) = try #require(TVModel.render(full, unit: CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.3),
                                                       pixels: CGSize(width: 1000, height: 1000)))
        #expect(part.width == 20 && part.height == 30, "never more pixels than the photo has")
        #expect(abs(rect.minX - 0.6) < 1e-9 && abs(rect.width - 0.2) < 1e-9)
        let (small, _) = try #require(TVModel.render(full, unit: CGRect(x: 0, y: 0, width: 1, height: 1),
                                                     pixels: CGSize(width: 10, height: 10)))
        #expect(small.width == 10 && small.height == 10, "no more than the TV shows")
        // The right half is blue: its middle pixel.
        let data = try #require(part.dataProvider?.data as Data?)
        let row = part.bytesPerRow, x = 10, y = 15
        let blue = data[y * row + x * 4], red = data[y * row + x * 4 + 2]  // BGRA
        #expect(blue > 200 && red < 50)
        #expect(TVModel.render(full, unit: CGRect(x: 2, y: 2, width: 1, height: 1), pixels: CGSize(width: 10, height: 10)) == nil)

        // Top and bottom the right way up: 100×100, top half green, bottom half white.
        let tall = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        tall.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        tall.fill(CGRect(x: 0, y: 0, width: 100, height: 50))  // (the context's origin is at the bottom)
        tall.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        tall.fill(CGRect(x: 0, y: 50, width: 100, height: 50))
        let (top, _) = try #require(TVModel.render(tall.makeImage()!, unit: CGRect(x: 0, y: 0, width: 1, height: 0.4),
                                                   pixels: CGSize(width: 100, height: 100)))
        let topData = try #require(top.dataProvider?.data as Data?)
        let middle = 20 * top.bytesPerRow + 50 * 4
        #expect(topData[middle] < 50 && topData[middle + 1] > 200 && topData[middle + 2] < 50, "the top part is green")
    }

    /// A portrait photo on a landscape TV: fitted to the height, then zoomed the same way.
    @Test func aPortraitPhoto() {
        let tv = CGSize(width: 1920, height: 1080)
        let fit = TVModel.placement(aspect: 2.0 / 3, region: nil, in: tv)
        #expect(fit.height == 1080 && fit.width == 720 && fit.minX == 600)
        let zoomed = TVModel.placement(aspect: 2.0 / 3, region: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.25), in: tv)
        #expect(zoomed.height == 4320, "the region's height fills the TV")
        #expect(abs(TVModel.visible(zoomed, in: tv).midY - 0.375) < 1e-9)
    }

    /// The full size goes over the TV's image only when it's the same kind
    /// and shape: a RAW, cropped differently, never over the HIF/JPG.
    @Test func theFullSizeMatchesTheTVsImage() {
        func sized(_ w: Int, _ h: Int) -> CGImage {
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
        let tv = TVModel()
        tv.show(sized(30, 20), photoID: "A", currentID: "A", caption: "A")
        tv.showDetail(sized(300, 200), photoID: "A", currentID: "A", raw: true)
        #expect(tv.matchingDetail == nil, "a RAW over the HIF")
        tv.showDetail(sized(300, 200), photoID: "A", currentID: "A")
        #expect(tv.matchingDetail != nil)
        tv.showDetail(sized(300, 190), photoID: "A", currentID: "A")
        #expect(tv.matchingDetail == nil, "another shape")
        tv.show(sized(30, 19), photoID: "A", currentID: "A", caption: "A")
        #expect(tv.matchingDetail != nil)
        tv.show(sized(30, 19), photoID: "B", currentID: "B", caption: "B")
        #expect(tv.matchingDetail == nil, "another photo")
    }

    /// The full-size image only while the phone shows it, and the
    /// phone's zoom only for its own photo.
    @Test func theFullSizeIsLetGo() {
        let tv = TVModel()
        tv.show(image(), photoID: "A", currentID: "A", caption: "A")
        tv.showDetail(image(), photoID: "A", currentID: "B")
        #expect(tv.detail == nil, "not the photo on the phone")
        tv.showDetail(image(), photoID: "A", currentID: "A")
        #expect(tv.detail != nil && tv.detailPhotoID == "A")
        tv.dropDetail()
        #expect(tv.detail == nil && tv.detailPhotoID == nil)
        for drop in [{ tv.viewerClosed() }, { tv.willShow("A") }, { tv.clear() }] {
            tv.show(image(), photoID: "A", currentID: "A", caption: "A")
            tv.showDetail(image(), photoID: "A", currentID: "A")
            tv.follow(CGRect(x: 0, y: 0, width: 0.5, height: 0.5), photoID: "A", animated: false)
            drop()
            #expect(tv.detail == nil && tv.viewport == nil)
        }
        tv.follow(nil, photoID: "A", animated: true)
        #expect(tv.viewport == TVModel.Viewport(photoID: "A", rect: nil, animated: true))
    }

    /// JPEGs `DSC00001.JPG` … in a scratch folder, 1000 × 600 (`bad`: those
    /// that aren't JPEGs inside, so they can't be decoded).
    private func folder(count: Int, bad: Set<Int> = []) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "PhotoXTVModelTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0 ..< count {
            let url = dir.appending(path: String(format: "DSC%05d.JPG", i + 1))
            if bad.contains(i) {
                try Data("not a JPEG".utf8).write(to: url)
                continue
            }
            let ctx = try #require(CGContext(data: nil, width: 1000, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
            #expect(CGImageDestinationFinalize(dest))
        }
        return dir
    }

    private func settle(_ model: ViewerModel) async throws {
        for _ in 0 ..< 300 where model.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isLoading)
    }

    /// The next photo can't be read: the TV doesn't keep the photo before
    /// as if it were this one (it may only while this one is still loading).
    @Test func aPhotoThatCantBeReadIsntShownAsThePhotoBefore() async throws {
        let dir = try folder(count: 3, bad: [1])
        defer { try? FileManager.default.removeItem(at: dir) }
        let photos = try await Indexer.index(dir, using: LocalFileSystem()).photos
        try #require(photos.count == 3)
        let model = ViewerModel(folder: dir, photos: photos, startAt: photos[0].id, fs: LocalFileSystem(), screenPixels: 400)
        defer { model.close() }
        let tv = TVModel()
        try await settle(model)
        _ = ViewerView.sendToTV(model, tv)
        #expect(tv.photoID == photos[0].id && tv.image != nil)

        model.go(by: 1)
        _ = ViewerView.sendToTV(model, tv)
        #expect(tv.photoID == photos[0].id && !tv.failed, "kept while the next one loads")
        let loading = ViewerView.tvKey(model)
        try await settle(model)
        #expect(model.problem != nil && model.image == nil)
        #expect(ViewerView.tvKey(model) != loading, "the failure reaches the TV")
        _ = ViewerView.sendToTV(model, tv)
        #expect(tv.photoID == photos[1].id && tv.image == nil && tv.failed, "not the photo before")
        #expect(tv.caption == TVModel.caption(name: photos[1].id, position: 1, count: 3, isShown: true))
    }

    /// Zoomed in on the phone, the photo's place changes (a filter): the
    /// TV's caption follows.
    @Test func theCaptionFollowsWhileZoomedIn() async throws {
        let dir = try folder(count: 3)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photos = try await Indexer.index(dir, using: LocalFileSystem()).photos
        final class Shown { var list: [Int]? }
        let shown = Shown()
        let model = ViewerModel(folder: dir, photos: photos, startAt: photos[1].id, fs: LocalFileSystem(), screenPixels: 400,
                                shown: { shown.list })
        defer { model.close() }
        let tv = TVModel()
        try await settle(model)
        _ = ViewerView.sendToTV(model, tv)
        #expect(tv.caption == TVModel.caption(name: photos[1].id, position: 1, count: 3, isShown: true))

        model.needFullSize()
        try await settle(model)
        #expect(model.shown?.fullSize == true)
        _ = ViewerView.sendToTV(model, tv)
        let token = tv.captionToken
        // Filtered out while zoomed in.
        shown.list = [0, 2]
        _ = ViewerView.sendToTV(model, tv)
        #expect(tv.caption == TVModel.caption(name: photos[1].id, position: 1, count: 2, isShown: false))
        #expect(tv.photoID == photos[1].id && tv.image != nil)
        #expect(tv.captionToken == token + 1, "the new caption shows again")
    }

    /// The viewer opens again at a photo the TV said couldn't be read: the
    /// TV doesn't say so again while it's read once more.
    @Test func reopeningAFailedPhotoClearsTheFailure() {
        let tv = TVModel()
        tv.showProblem(photoID: "A", currentID: "A", caption: "A")
        #expect(tv.failed)
        tv.willShow("A")
        #expect(!tv.failed && tv.photoID == nil && tv.caption.isEmpty)
    }

    /// The TV says a photo couldn't be read, then the phone shows its full
    /// size: the TV gets an image of its own made from it.
    @Test func aFullSizeAfterAFailureReachesTheTV() async throws {
        let dir = try folder(count: 3)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photos = try await Indexer.index(dir, using: LocalFileSystem()).photos
        let model = ViewerModel(folder: dir, photos: photos, startAt: photos[1].id, fs: LocalFileSystem(), screenPixels: 400)
        defer { model.close() }
        try await settle(model)
        model.needFullSize()
        try await settle(model)
        #expect(model.shown?.fullSize == true)
        let tv = TVModel()
        tv.pixels = CGSize(width: 1920, height: 1080)
        tv.began()
        defer { tv.ended() }
        tv.showProblem(photoID: photos[1].id, currentID: photos[1].id, caption: "x")
        #expect(ViewerView.sendToTV(model, tv) != nil, "an image for the TV is made")
    }
}
