import SwiftUI
import PhotoXModel
import Testing
@testable import PhotoXMobile

/// Serialized: the launch-argument test changes the process's argument domain.
@MainActor @Suite(.serialized)
struct SettingsTests {
    private func freshDefaults() -> (UserDefaults, String) {
        let name = "PhotoXSettingsTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    /// A launch-only value (tests pass `-textSize`) is used but never saved.
    @Test func textSizeFromALaunchArgumentIsNotSaved() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        // As `-textSize accessibility3` on the command line.
        let arguments = UserDefaults.argumentDomain
        let before = defaults.volatileDomain(forName: arguments)
        defaults.setVolatileDomain(before.merging(["textSize": "accessibility3"]) { $1 }, forName: arguments)
        defer { defaults.setVolatileDomain(before, forName: arguments) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.textSize == .accessibility3)
        #expect(defaults.persistentDomain(forName: name)?["textSize"] == nil)
    }

    /// UI tests clear settings by `AppSettings.keys`: every setting set
    /// here must be saved under a listed key. (A new setting has to be added
    /// both here and to the list.)
    @Test func everySavedSettingIsInTheKeyList() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        settings.leftHanded = true
        settings.showExposurePill = false
        settings.showAFOverlay = false
        settings.nextPhotoAfterRating = false
        settings.defaultRating = Rating(5)!
        settings.defaultLabel = .red
        settings.switchToRAWAbove100 = true
        settings.hundredPercentPerPoint = true
        settings.autoplayClips = false
        settings.ratingButtons = [.star]
        settings.textSize = .xxLarge
        settings.gRejectsAll = true
        settings.showFilmstrip = false
        settings.filmstripAbove = true
        settings.filmstripBursts = false
        settings.filmstripMarks = false
        settings.ratingButtonsInColumn = true
        let saved = Set(defaults.persistentDomain(forName: name)?.keys.map { $0 } ?? [])
        #expect(saved == Set(AppSettings.keys))
    }

    /// The tour's settings: the app's defaults but your hand and text
    /// size, and nothing the tour changes is saved or reaches yours.
    @Test func tourSettingsStartAtDefaultsAndSaveNothing() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let yours = AppSettings(defaults: defaults)
        yours.leftHanded = true
        yours.textSize = .xxLarge
        yours.showAFOverlay = false
        yours.nextPhotoAfterRating = false
        yours.ratingButtons = [.reject]
        let savedBefore = defaults.persistentDomain(forName: name) as NSDictionary?

        let tour = AppSettings.forTour(from: yours)
        #expect(tour.leftHanded && tour.textSize == .xxLarge, "your hand and text size")
        #expect(tour.showAFOverlay && tour.nextPhotoAfterRating && tour.ratingButtons == RatingButton.standard,
                "the rest at the app's defaults")
        tour.showAFOverlay.toggle()
        tour.leftHanded = false
        tour.textSize = nil
        tour.ratingButtons = []
        #expect(!yours.showAFOverlay && yours.leftHanded && yours.textSize == .xxLarge && yours.ratingButtons == [.reject])
        #expect(defaults.persistentDomain(forName: name) as NSDictionary? == savedBefore, "nothing saved")
    }

    @Test func filmstripSettingsDefaultsAndSaving() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.showFilmstrip, "on by default")
        #expect(!settings.filmstripAbove, "between the buttons by default")
        #expect(settings.filmstripBursts && settings.filmstripMarks)
        settings.showFilmstrip = false
        settings.filmstripAbove = true
        settings.filmstripBursts = false
        settings.filmstripMarks = false
        let again = AppSettings(defaults: defaults)
        #expect(!again.showFilmstrip && again.filmstripAbove && !again.filmstripBursts && !again.filmstripMarks)
    }

    @Test func textSizeChoiceIsSavedAndSystemClearsIt() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.textSize == nil, "System by default")
        settings.textSize = .xxLarge
        #expect(AppSettings(defaults: defaults).textSize == .xxLarge)
        settings.textSize = nil
        #expect(AppSettings(defaults: defaults).textSize == nil)
    }

    @Test func ratingButtonsDefaultSaveAndHide() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.ratingButtons == [.label, .star, .reject], "Label · Star · Reject by default")
        settings.ratingButtons = [.reject, .star]
        #expect(AppSettings(defaults: defaults).ratingButtons == [.reject, .star])
        settings.ratingButtons = []
        #expect(AppSettings(defaults: defaults).ratingButtons.isEmpty, "all hidden stays hidden")
    }

    @Test func ratingButtonsParseAndToggle() {
        #expect(RatingButton.parse("star,label,star,bogus,reject") == [.star, .label, .reject], "known, each once")
        #expect(RatingButton.parse("").isEmpty)
        #expect(RatingButton.parse(RatingButton.stored([.reject, .label])) == [.reject, .label])
        #expect(RatingButton.setting(.star, shown: false, in: [.label, .star, .reject]) == [.label, .reject])
        #expect(RatingButton.setting(.star, shown: true, in: [.label, .reject]) == [.label, .reject, .star], "back at the bottom")
        #expect(RatingButton.setting(.label, shown: true, in: [.label]) == [.label], "never twice")
    }

    @Test func hundredPercentModeIsSaved() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        #expect(!settings.hundredPercentPerPoint, "per screen pixel by default, as on the Mac")
        settings.hundredPercentPerPoint = true
        #expect(AppSettings(defaults: defaults).hundredPercentPerPoint)
    }

    @Test func hundredPercentInBothModes() {
        // A 9,504-pixel-wide photo shown 2,376 points wide unzoomed on a 3× screen.
        let pixel = ZoomableImage.hundredPercentScale(pixelsAcross: 9504, viewWidth: 2376, screenScale: 3, perPoint: false)
        let point = ZoomableImage.hundredPercentScale(pixelsAcross: 9504, viewWidth: 2376, screenScale: 3, perPoint: true)
        #expect(abs(pixel - 4.0 / 3) < 1e-9, "one photo pixel per screen pixel")
        #expect(abs(point - 4) < 1e-9, "one photo pixel per point: 3× further in")
        #expect(ZoomableImage.hundredPercentScale(pixelsAcross: 100, viewWidth: 0, screenScale: 2, perPoint: false) == 50,
                "no divide by zero before layout")
    }

    @Test func commandScrollZoom() {
        let range: ClosedRange<CGFloat> = 0.2 ... 4
        #expect(ZoomableImage.scrollZoomScale(1, dy: 0, range: range) == 1)
        #expect(ZoomableImage.scrollZoomScale(1, dy: 50, range: range) > 1, "scrolling up zooms in")
        #expect(ZoomableImage.scrollZoomScale(1, dy: -50, range: range) < 1, "down zooms out")
        let there = ZoomableImage.scrollZoomScale(1, dy: 80, range: range)
        #expect(abs(ZoomableImage.scrollZoomScale(there, dy: -80, range: range) - 1) < 1e-9, "the same way back")
        #expect(ZoomableImage.scrollZoomScale(1, dy: 10_000, range: range) == 4)
        #expect(ZoomableImage.scrollZoomScale(1, dy: -10_000, range: range) == 0.2)
    }

    @Test func aDecodeOfAnotherShapeRelaysOut() {
        #expect(ZoomableImage.sameAspect(CGSize(width: 9504, height: 6336), CGSize(width: 2048, height: 1365)),
                "a downsampled decode of the same photo")
        #expect(!ZoomableImage.sameAspect(CGSize(width: 9504, height: 6336), CGSize(width: 6336, height: 9504)), "turned")
        #expect(!ZoomableImage.sameAspect(CGSize(width: 9504, height: 6336), CGSize(width: 2048, height: 1152)), "16:9 crop")
        #expect(!ZoomableImage.sameAspect(CGSize(width: 9504, height: 6336), CGSize(width: 2048, height: 2048)), "1:1 crop")
        #expect(!ZoomableImage.sameAspect(.zero, CGSize(width: 1, height: 1)), "nothing laid out yet")
    }

    @Test func everyTextSizeHasAStableName() {
        for (size, stored) in TextSize.names {
            #expect(TextSize.size(named: stored) == size)
            #expect(TextSize.name(size) == stored)
            #expect(!TextSize.title(size).isEmpty)
        }
        #expect(TextSize.names.count == DynamicTypeSize.allCases.count)
        #expect(TextSize.size(named: "huge") == nil)
    }
}
