import Testing
@testable import PhotoXModel

struct PhotoFilterTests {
    static let d5 = ShotDay(year: 2026, month: 12, day: 5)
    static let d6 = ShotDay(year: 2026, month: 12, day: 6)

    static func score(_ stars: Int = 0, label: ColorLabel? = nil, rejected: Bool = false) -> Score {
        Score(rating: Rating(stars)!, label: label, isRejected: rejected)
    }

    @Test func kinds() {
        #expect(ScoreKind(Self.score()) == .unrated)
        #expect(ScoreKind(Self.score(3)) == .stars(3))
        #expect(ScoreKind(Self.score(rejected: true)) == .rejected)
        // A label alone is still unrated.
        #expect(ScoreKind(Self.score(label: .green)) == .unrated)
        #expect(ScoreKind.all.count == 7)
        #expect(ScoreKind.all.map(\.description) == ["5", "4", "3", "2", "1", "rejected", "unrated"])
    }

    @Test func noFilterShowsEverything() {
        let f = PhotoFilter.none
        #expect(!f.isActive)
        for kind in [Self.score(), Self.score(5), Self.score(rejected: true), Self.score(label: .red)] {
            #expect(f.matches(kind, day: Self.d5))
            #expect(f.matches(kind, day: nil))
        }
    }

    @Test func picksWithinAPartAddUp() {
        var f = PhotoFilter()
        f.toggle(.stars(5))
        f.toggle(.stars(4))
        #expect(f.isActive)
        #expect(f.matches(Self.score(5), day: nil))
        #expect(f.matches(Self.score(4, label: .red), day: nil))
        #expect(!f.matches(Self.score(3), day: nil))
        #expect(!f.matches(Self.score(), day: nil))
        #expect(!f.matches(Self.score(rejected: true), day: nil))
        f.toggle(.stars(4))
        #expect(!f.matches(Self.score(4), day: nil))
        f.toggle(.stars(5))
        #expect(!f.isActive)
    }

    @Test func rejectedAndUnrated() {
        var f = PhotoFilter()
        f.toggle(.rejected)
        #expect(f.matches(Self.score(rejected: true), day: nil))
        #expect(!f.matches(Self.score(), day: nil))
        f.toggle(.unrated)
        #expect(f.matches(Self.score(), day: nil))
        // A label alone is still unrated.
        #expect(f.matches(Self.score(label: .blue), day: nil))
        #expect(!f.matches(Self.score(1), day: nil))
    }

    @Test func partsNarrowEachOtherDown() {
        var f = PhotoFilter()
        f.toggle(.stars(5))
        f.toggle(label: .red)
        #expect(f.matches(Self.score(5, label: .red), day: nil))
        #expect(!f.matches(Self.score(5), day: nil))
        #expect(!f.matches(Self.score(3, label: .red), day: nil))
        f.toggle(label: nil)
        #expect(f.matches(Self.score(5), day: nil))
        f.toggle(day: Self.d6)
        #expect(!f.matches(Self.score(5), day: Self.d5))
        #expect(f.matches(Self.score(5), day: Self.d6))
        #expect(!f.matches(Self.score(5), day: nil))
        f.toggle(day: nil)
        #expect(f.matches(Self.score(5), day: nil))
        f = .none
        #expect(!f.isActive)
    }

    @Test func dayFromCaptureTime() {
        // The camera's own date, whatever its UTC offset.
        let late = CaptureTime(year: 2026, month: 12, day: 5, hour: 23, minute: 59, second: 59, utcOffsetMinutes: -480)
        let early = CaptureTime(year: 2026, month: 12, day: 6, hour: 0, minute: 0, second: 1, utcOffsetMinutes: 600)
        #expect(ShotDay(late) == Self.d5)
        #expect(ShotDay(early) == Self.d6)
        #expect(ShotDay(nil) == nil)
        #expect(Self.d5 < Self.d6 && ShotDay(year: 2025, month: 12, day: 31) < Self.d5)
        #expect(Self.d5.description == "2026-12-05")
    }

    @Test func countsAreFacets() {
        let photos: [(score: Score, day: ShotDay?, folder: String, media: MediaKind)] = [
            (Self.score(5), Self.d5, "A", .photo), (Self.score(5, label: .red), Self.d6, "B", .photo), (Self.score(3), Self.d5, "A", .photo),
            (Self.score(), Self.d5, "A", .photo), (Self.score(label: .red), Self.d6, "B", .photo), (Self.score(rejected: true), nil, "B", .photo),
        ]
        var f = PhotoFilter()
        var c = FilterCounts(photos, filter: f)
        #expect(c.shown == 6)
        #expect(c.kinds == [.stars(5): 2, .stars(3): 1, .unrated: 2, .rejected: 1])
        #expect(c.labels == [nil: 4, .red: 2])
        #expect(c.days == [Self.d5: 3, Self.d6: 2, nil: 1])

        // Only 5★: day and label counts follow it; kind counts don't.
        f.toggle(.stars(5))
        c = FilterCounts(photos, filter: f)
        #expect(c.shown == 2)
        #expect(c.days == [Self.d5: 1, Self.d6: 1])
        #expect(c.kinds[.unrated] == 2 && c.kinds[.stars(5)] == 2)
        #expect(c.labels == [nil: 1, .red: 1])

        // And one day: kinds and labels count within it; days don't.
        f.toggle(day: Self.d6)
        c = FilterCounts(photos, filter: f)
        #expect(c.shown == 1)
        #expect(c.kinds == [.stars(5): 1, .unrated: 1])
        #expect(c.labels == [.red: 1])
        #expect(c.days == [Self.d5: 1, Self.d6: 1])

        // Only no label: label counts still count red (what picking it adds).
        f.toggle(label: nil)
        c = FilterCounts(photos, filter: f)
        #expect(c.shown == 0)
        #expect(c.labels == [.red: 1])
        #expect(c.kinds.isEmpty)
    }

    /// Folders narrow the others down, and are counted within them.
    @Test func foldersAreAFourthPart() {
        let photos: [(score: Score, day: ShotDay?, folder: String, media: MediaKind)] = [
            (Self.score(5), Self.d5, "A", .photo), (Self.score(5), Self.d6, "B", .photo), (Self.score(3), Self.d5, "B", .photo), (Self.score(), nil, "", .photo),
        ]
        var f = PhotoFilter(folders: ["B"])
        #expect(f.isActive && photos.map { f.matches($0.score, day: $0.day, folder: $0.folder) } == [false, true, true, false])
        var c = FilterCounts(photos, filter: f)
        #expect(c.shown == 2 && c.kinds == [.stars(5): 1, .stars(3): 1] && c.days == [Self.d5: 1, Self.d6: 1])
        #expect(c.folders == ["A": 1, "B": 2, "": 1], "what picking it would show")
        f.toggle(.stars(5))
        c = FilterCounts(photos, filter: f)
        #expect(c.shown == 1 && c.folders == ["A": 1, "B": 1])
        f.toggle(folder: "B")
        #expect(f.folders.isEmpty)
    }

    /// Photos or videos only, with their counts under the other parts.
    @Test func photosAndVideosAreAPart() {
        let photos: [(score: Score, day: ShotDay?, folder: String, media: MediaKind)] = [
            (Self.score(5), Self.d5, "", .photo), (Self.score(5), Self.d5, "", .video), (Self.score(), Self.d6, "", .video),
        ]
        var f = PhotoFilter(media: [.video])
        #expect(f.isActive && !f.matches(Self.score(5), day: nil, media: .photo) && f.matches(Self.score(5), day: nil, media: .video))
        var c = FilterCounts(photos, filter: f)
        #expect(c.shown == 2 && c.days == [Self.d5: 1, Self.d6: 1] && c.media == [.photo: 1, .video: 2])
        f.toggle(.stars(5))
        c = FilterCounts(photos, filter: f)
        #expect(c.shown == 1 && c.media == [.photo: 1, .video: 1])
        f.toggle(MediaKind.video)
        #expect(f.media.isEmpty)
    }
}
