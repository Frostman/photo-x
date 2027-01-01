import Foundation
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
import Testing
@testable import PhotoXMobile

/// Zen's state: per window, view only, off again with each new shoot.
@MainActor struct ZenTests {
    /// On the shoot, it changes what shows and nothing else.
    @Test func itOnlyChangesWhatShows() async throws {
        let card = try await MixedShootTests.Card()
        let window = card.window
        defer { window.close() }
        let photo = Photo.id(folder: "DCIM/101MSDCF", stem: "DSC00001")
        #expect(await window.score(.setRating(Rating(5)!), photo: photo))
        window.filter = PhotoFilter(kinds: [.stars(5)])
        let shown = try card.names
        #expect(!window.zen && window.canToggleZen)
        window.toggleZen()
        #expect(window.zen)
        #expect(window.currentScore(photo).rating.stars == 5 && window.filter.isActive)
        #expect(try card.names == shown)
        // The filter still works.
        window.filter = .none
        #expect(try card.names == MixedShootTests.inTime)
        window.toggleZen()
        #expect(!window.zen)
        await card.app.queue.idle()
    }

    /// The AF overlay is hidden in Zen; its setting stays as it was.
    @Test func theAFOverlayGoesAndItsSettingStays() async throws {
        let card = try await MixedShootTests.Card()
        let window = card.window
        defer { window.close() }
        let setting = window.settings.showAFOverlay
        #expect(window.showAFOverlay == setting)
        window.zen = true
        #expect(!window.showAFOverlay && window.settings.showAFOverlay == setting)
        window.zen = false
        #expect(window.showAFOverlay == setting)
    }

    /// The photo alone (a tap in the viewer) ends with Zen and with the viewer.
    @Test func thePhotoAloneEndsWithZenAndWithTheViewer() async throws {
        let card = try await MixedShootTests.Card()
        let window = card.window
        defer { window.close() }
        let photo = Photo.id(folder: "DCIM/101MSDCF", stem: "DSC00001")
        window.zen = true
        window.openViewer(at: photo, screenPixels: 1000)
        window.zenPhotoOnly = true
        window.zen = false
        #expect(!window.zenPhotoOnly)
        window.zen = true
        window.zenPhotoOnly = true
        window.closeViewer(at: photo)
        window.openViewer(at: photo, screenPixels: 1000)
        #expect(window.zen && !window.zenPhotoOnly)
        window.closeViewer(at: photo)
    }

    /// A shoot opens with its scores showing; reading the same one again
    /// (Try Again) keeps Zen.
    @Test func aNewShootOpensWithoutItAndReadingAgainKeepsIt() async throws {
        let card = try await MixedShootTests.Card()
        let window = card.window
        defer { window.close() }
        window.zen = true
        // Told apart from a reopen that never ran by the file it now finds.
        let photos = try card.shoot.index.photos.count
        let folder = card.url.appending(path: "DCIM/101MSDCF")
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasPrefix("DSC00001.") {
            try FileManager.default.removeItem(at: folder.appending(path: name))
        }
        await window.reopen()
        #expect(try card.shoot.index.photos.count == photos - 1)
        #expect(window.zen)
        window.close()
        #expect(!window.canToggleZen, "no shoot, nothing to turn on")
        await window.open(card.url)
        #expect(!window.zen)
    }

    /// Where the position pill leaves the viewer's row: iPhones, an iPad held
    /// upright, the Duo open in portrait; not an iPad on its side.
    @Test func whichWidthsAreNarrow() {
        for width in [375.0, 402, 440, 669, 744, 834, 956] { #expect(ViewerView.isNarrow(width)) }
        for width in [0.0, 1133, 1210] { #expect(!ViewerView.isNarrow(width)) }
    }

    /// Not while Export is open over the grid.
    @Test func notWhileExportIsOpen() async throws {
        let card = try await MixedShootTests.Card()
        let window = card.window
        defer { window.close() }
        window.openExport()
        #expect(window.export != nil && !window.canToggleZen)
        window.toggleZen()
        #expect(!window.zen)
        window.closeExport()
        window.toggleZen()
        #expect(window.zen)
    }
}
