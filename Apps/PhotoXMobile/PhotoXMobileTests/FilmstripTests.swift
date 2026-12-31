import Foundation
import PhotoXModel
import Testing
@testable import PhotoXMobile

/// The viewer filmstrip's list, layout and place in the bottom row.
struct FilmstripTests {
    typealias Layout = Filmstrip.Layout

    static func meta(_ size: PixelSize?, _ orientation: Orientation? = nil) -> PhotoMetadata {
        var m = PhotoMetadata()
        m.pixelSize = size
        m.orientation = orientation
        return m
    }

    /// Every photo 3:2 (no size known).
    static func layout(_ count: Int, place: Double) -> Layout {
        Layout(list: Array(0 ..< count), place: place) { _ in Layout.wide(nil) }
    }

    @Test func theListIsTheShownPhotosPlusThePhotoOnScreen() {
        #expect(Filmstrip.list(shown: [0, 2, 4, 6], current: 4) == [0, 2, 4, 6])
        // A rating took photo 3 out of the filter: it stays on screen, so on the strip.
        #expect(Filmstrip.list(shown: [0, 2, 4, 6], current: 3) == [0, 2, 3, 4, 6])
        #expect(Filmstrip.list(shown: [], current: 5) == [5])
    }

    @Test func thePhotoOnScreenIsWholeInTheMiddle() {
        let layout = Self.layout(10, place: 4)
        let here = layout.frame(4)
        #expect(here.mid == 0)
        #expect(here.width == Filmstrip.height * 1.5, "no size known: 3:2")
        let next = layout.frame(5), before = layout.frame(3)
        #expect(next.width == Filmstrip.tileWidth && before.width == Filmstrip.tileWidth)
        // A gap of 2 + 4 pt either side of the photo on screen, 2 pt between the others.
        #expect(abs((next.mid - next.width / 2) - (here.mid + here.width / 2) - (Filmstrip.gap + Filmstrip.currentGap)) < 0.001)
        #expect(abs((here.mid - here.width / 2) - (before.mid + before.width / 2) - (Filmstrip.gap + Filmstrip.currentGap)) < 0.001)
        let after = layout.frame(6)
        #expect(abs((after.mid - after.width / 2) - (next.mid + next.width / 2) - Filmstrip.gap) < 0.001)
    }

    @Test func halfwayBothNeighboursAreHalfWideAndNothingOverlaps() {
        let layout = Self.layout(10, place: 4.5)
        let a = layout.frame(4), b = layout.frame(5)
        #expect(abs(a.width - b.width) < 0.001)
        #expect(a.width > Filmstrip.tileWidth && a.width < Filmstrip.height * 1.5)
        for k in 0 ..< 9 {
            let l = layout.frame(k), r = layout.frame(k + 1)
            #expect(r.mid - r.width / 2 >= l.mid + l.width / 2 + Filmstrip.gap - 0.001, "tiles \(k) and \(k + 1) overlap")
        }
        let gaps = layout.gaps(4)
        #expect(gaps.leading > 0 && gaps.trailing > 0)
    }

    @Test func betweenALandscapeAndAnUprightPhotoNothingJumpsOrOverlaps() {
        // Photo 4 landscape (57 pt whole), photo 5 upright (25.3 pt).
        let wide: (Int) -> CGFloat = { $0 == 5 ? Layout.wide(Self.meta(PixelSize(width: 4000, height: 6000))) : Layout.wide(nil) }
        var previous: [CGFloat]?
        for step in 0 ... 20 {
            let layout = Layout(list: Array(0 ..< 10), place: 4 + Double(step) / 20, wide: wide)
            for k in 0 ..< 9 {
                let l = layout.frame(k), r = layout.frame(k + 1)
                #expect(r.mid - r.width / 2 >= l.mid + l.width / 2 + Filmstrip.gap - 0.001, "step \(step): \(k) and \(k + 1) overlap")
            }
            let mids = (0 ..< 10).map { layout.frame($0).mid }
            if let previous {
                // A 1/20 step moves each tile at most a little more than 1/20 of a slot plus the room change.
                for (a, b) in zip(previous, mids) { #expect(abs(a - b) < 6, "step \(step): a tile jumped \(abs(a - b)) pt") }
            }
            previous = mids
        }
    }

    @Test func whereFoldersBegin() {
        // Folders at 0, 30 and 38 of 50 photos.
        let folders = [0, 30, 38]
        #expect(Filmstrip.folderStarts(in: Array(0 ..< 50), folders: folders) == [30, 38])
        #expect(Filmstrip.folderStarts(in: [3, 4, 40, 41], folders: folders) == [2], "the middle one shows nothing: one gap")
        #expect(Filmstrip.folderStarts(in: [31, 32, 45], folders: folders) == [2], "none before the first")
        #expect(Filmstrip.folderStarts(in: [31, 32], folders: folders).isEmpty)
        #expect(Filmstrip.folderStarts(in: Array(0 ..< 50), folders: []).isEmpty, "no dividers, no gaps")
    }

    @Test func aGapBetweenFolders() {
        let starts = [3, 5, 6]
        var previous: [CGFloat]?
        // Wherever the strip is, also halfway across a gap.
        for step in 0 ... 180 {
            let place = Double(step) / 20, last = min(Int(place), 9), part = CGFloat(place - Double(last))
            let layout = Layout(list: Array(0 ..< 10), place: place, folderStarts: starts) { $0 == 4 ? Filmstrip.height * 2 / 3 : Layout.wide(nil) }
            for k in 0 ..< 9 {
                let l = layout.frame(k), r = layout.frame(k + 1)
                func near(_ j: Int) -> CGFloat { j == last ? 1 - part : j == last + 1 ? part : 0 }
                let space = Filmstrip.gap + Filmstrip.currentGap * (near(k) + near(k + 1)) + (starts.contains(k + 1) ? Filmstrip.folderGap : 0)
                #expect(abs((r.mid - r.width / 2) - (l.mid + l.width / 2) - space) < 0.001, "place \(place): \(k) and \(k + 1)")
            }
            let mids = (0 ..< 10).map { layout.frame($0).mid }
            if let previous { for (a, b) in zip(previous, mids) { #expect(abs(a - b) < 6, "place \(place): a tile jumped \(abs(a - b)) pt") } }
            previous = mids
        }
    }

    @Test func scrubbingMovesOneTilePerSlotAndStaysOnTheStrip() {
        #expect(Filmstrip.scrubPlace(start: 4, translation: -Filmstrip.slot * 2, count: 10) == 6, "dragging left goes forward")
        #expect(Filmstrip.scrubPlace(start: 4, translation: Filmstrip.slot, count: 10) == 3)
        #expect(Filmstrip.scrubPlace(start: 4, translation: -1000, count: 10) == 9)
        #expect(Filmstrip.scrubPlace(start: 4, translation: 1000, count: 10) == 0)
        #expect(Filmstrip.scrubPlace(start: 0, translation: -50, count: 1) == 0)
    }

    @Test func uprightPhotosAreNarrow() {
        #expect(abs(Layout.wide(Self.meta(PixelSize(width: 6000, height: 4000), .right)) - Filmstrip.height * 2 / 3) < 0.001)
        #expect(abs(Layout.wide(Self.meta(PixelSize(width: 4000, height: 6000))) - Filmstrip.height * 2 / 3) < 0.001)
        #expect(abs(Layout.wide(Self.meta(PixelSize(width: 6000, height: 4000))) - Filmstrip.height * 1.5) < 0.001)
    }

    @Test func onlyTilesOnScreenAreDrawn() {
        let layout = Self.layout(1000, place: 500)
        let shown = layout.visible(width: 280)
        #expect(shown.count < 20)
        #expect(shown.contains(500) && shown.first! < 495 && shown.last! > 505)
        #expect(Self.layout(3, place: 0).visible(width: 280) == [0, 1, 2])
    }

    @Test func betweenTheButtonsOnlyWithRoomElseAbove() {
        // An iPad: plenty of room between the buttons and the score pill.
        #expect(ViewerView.stripPlace(above: false, width: 1194, row: 300, score: 110) == .between)
        // An iPhone upright: too little, so its own row.
        #expect(ViewerView.stripPlace(above: false, width: 440, row: 300, score: 110) == .above)
        // The iPad mini upright: the row on both sides leaves too little.
        #expect(ViewerView.stripPlace(above: false, width: 744, row: 290, score: 80) == .above)
        // The setting puts it above anyway.
        #expect(ViewerView.stripPlace(above: true, width: 1194, row: 300, score: 110) == .above)
    }
}
