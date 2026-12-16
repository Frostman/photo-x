import CoreGraphics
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
}
