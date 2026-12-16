import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
import Testing
@testable import PhotoXMobile

/// The grid's filter on the open shoot, and the viewer following it.
@MainActor
struct FilterTests {
    /// 12 dated photos with mixed scores (`-PhotoXFixtureScores mixed`):
    /// i % 6 → 1: 5★, 2: rejected, 3: unrated, 4: 3★ Red, 5: unrated,
    /// 0: 1★ Green. 1–6 on 2026-12-05, 7–11 on 2026-12-06, 12 undated.
    private func openShoot(_ count: Int = 12) async throws -> (WindowModel, URL, URL) {
        let dir = try TestLaunch.makeSyntheticFolder(count: count, folderName: "FilterTests-\(UUID().uuidString)",
                                                     dated: true, mixedScores: true)
        let journal = FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString).log")
        let model = WindowModel(journalURL: journal)
        await model.open(dir)
        return (model, dir, journal)
    }

    private func cleanUp(_ dir: URL, _ journal: URL) {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: journal)
    }

    private func shoot(_ model: WindowModel) throws -> WindowModel.Shoot {
        guard case .shoot(let shoot) = model.screen else { throw Missing.shoot }
        return shoot
    }

    enum Missing: Error { case shoot }

    private func stems(_ model: WindowModel) -> [String] {
        guard case .shoot(let shoot) = model.screen else { return [] }
        return shoot.shownPhotos.map { String($0.photo.stem.suffix(2)) }
    }

    @Test func launchFlags() {
        let o = TestLaunch.parse(["app", "-PhotoXFilter", "unrated,rejected,label:none,label:red,5,bogus", "-PhotoXFilterBar", "YES",
                                  "-PhotoXFilterDays", "2026-12-05,none", "-PhotoXFixtureDated", "YES",
                                  "-PhotoXFixtureScores", "mixed"])
        #expect(o.filter.kinds == [.unrated, .rejected, .stars(5)])
        #expect(o.filter.labels == [nil, .red])
        #expect(o.filterBar)
        #expect(o.filterDays == ["2026-12-05", "none"])
        #expect(o.dated && o.mixedScores)
    }

    @Test func datedFixtureHasTwoDaysAndNoDate() async throws {
        let (model, dir, journal) = try await openShoot()
        defer { cleanUp(dir, journal) }
        guard case .shoot(let shoot) = model.screen else { Issue.record("no shoot"); return }
        let d5 = ShotDay(year: 2026, month: 12, day: 5), d6 = ShotDay(year: 2026, month: 12, day: 6)
        #expect(shoot.shootDays == [d5, d6, nil])
        #expect(shoot.filterCounts.days == [d5: 6, d6: 5, nil: 1])
        #expect(shoot.filterCounts.kinds == [.stars(5): 2, .rejected: 2, .unrated: 4, .stars(3): 2, .stars(1): 2])
        #expect(DaysList.sorted(shoot.shootDays) == [d5, d6, nil])
        #expect(DaysList.title(nil) == "No date")
    }

    @Test func filterPicksPhotosAndFollowsScores() async throws {
        let (model, dir, journal) = try await openShoot()
        defer { cleanUp(dir, journal) }
        #expect(stems(model).count == 12)
        model.filter = PhotoFilter(kinds: [.unrated])
        #expect(stems(model) == ["03", "05", "09", "11"])
        // Rating one takes it out; the shown list follows at once.
        #expect(await model.score(.setRating(Rating(2)!), photo: "dsc00003"))
        await model.queue.idle()
        #expect(stems(model) == ["05", "09", "11"])
        // Plus one day.
        model.filter.toggle(day: ShotDay(year: 2026, month: 12, day: 6))
        #expect(stems(model) == ["09", "11"])
        // Labels: any label, then red and green together.
        model.filter = PhotoFilter(labels: [.red])
        #expect(stems(model) == ["04", "10"])
        model.filter.toggle(label: .green)
        #expect(stems(model) == ["04", "06", "10", "12"])
        // Plus 1★: green 1★ photos only.
        model.filter.toggle(.stars(1))
        #expect(stems(model) == ["06", "12"])
        // Reopening the folder starts without a filter.
        await model.open(dir)
        #expect(try shoot(model).filter == .none)
        #expect(try shoot(model).shown.count == 12)
        model.close()
    }

    @Test func nearestShownPhoto() async throws {
        let (model, dir, journal) = try await openShoot()
        defer { cleanUp(dir, journal) }
        model.filter = PhotoFilter(kinds: [.stars(5)])   // 01, 07
        let shoot = try shoot(model)
        #expect(shoot.nearestShown(to: "dsc00001") == "dsc00001")
        #expect(shoot.nearestShown(to: "dsc00003") == "dsc00007")
        #expect(shoot.nearestShown(to: "dsc00012") == "dsc00007")
        #expect(WindowModel.Shoot.insertionPoint(of: 5, in: [1, 3, 7]) == 2)
        #expect(WindowModel.Shoot.insertionPoint(of: 7, in: [1, 3, 7]) == 2)
        #expect(WindowModel.Shoot.insertionPoint(of: 9, in: [1, 3, 7]) == 3)
        #expect(WindowModel.Shoot.insertionPoint(of: 0, in: []) == 0)
    }

    /// With bursts collapsed, the row a filter change keeps at the top is
    /// counted in the tiles the grid showed (one per burst), not in every
    /// photo. Bursts as in `TestLaunch.burstPlan`, scores by i % 6:
    /// collapsed tiles 01 04 06 07 10 12 | 13 16 18 19 22 24 | …
    @Test func aFilterChangeKeepsTheTopRowOfCollapsedBursts() async throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 48, folderName: "FilterTests-\(UUID().uuidString)",
                                                     mixedScores: true, bursts: true)
        let journal = FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString).log")
        defer { cleanUp(dir, journal) }
        let model = WindowModel(journalURL: journal)
        await model.open(dir)
        model.burstsCollapsed = true
        #expect(try shoot(model).collapsedPositions(expanded: []).prefix(8).map { $0 + 1 } == [1, 4, 6, 7, 10, 12, 13, 16])
        // Four across, 13 in the second row: its row starts with 10's burst
        // (10 and 11, 3★ and unrated). 3★ only: 10 stays.
        model.filter = PhotoFilter(kinds: [.stars(3)])
        #expect(model.gridTop(afterFilterChangeFrom: .none, top: "dsc00013", columns: 4) == "dsc00010")
        // One across, 04's burst (02 rejected … 04 3★): rejected only hides
        // its tile's frame but not 02, which now stands for the burst.
        model.filter = PhotoFilter(kinds: [.rejected])
        #expect(model.gridTop(afterFilterChangeFrom: .none, top: "dsc00004", columns: 1) == "dsc00002")
        #expect(model.gridTop(afterFilterChangeFrom: .none, top: "dsc00004", columns: 0) == nil, "no columns: no row")
        model.close()
    }

    @Test func viewerStepsThroughShownPhotosOnly() async throws {
        let (model, dir, journal) = try await openShoot()
        defer { cleanUp(dir, journal) }
        model.filter = PhotoFilter(kinds: [.unrated])    // 03 05 09 11
        model.openViewer(at: "dsc00005", screenPixels: 200)
        let viewer = try #require(model.viewer)
        #expect(viewer.shownPlace == (1, 4, true))
        viewer.go(by: 1)
        #expect(viewer.current.photo.stem == "DSC00009")
        viewer.go(by: -1)
        viewer.go(by: -1)
        #expect(viewer.current.photo.stem == "DSC00003")
        #expect(!viewer.canGo(by: -1))
        viewer.go(by: -1)
        #expect(viewer.current.photo.stem == "DSC00003")
        // ±10 goes as far as there are.
        viewer.go(by: 10)
        #expect(viewer.current.photo.stem == "DSC00011")
        #expect(!viewer.canGo(by: 1))
        viewer.go(toShown: 0)
        #expect(viewer.current.photo.stem == "DSC00003")
        viewer.go(toShown: 2)
        #expect(viewer.current.photo.stem == "DSC00009")
        model.closeViewer(at: viewer.current.id)
    }

    @Test func ratedOutOfTheFilterStaysUntilYouLeave() async throws {
        let (model, dir, journal) = try await openShoot()
        defer { cleanUp(dir, journal) }
        model.filter = PhotoFilter(kinds: [.unrated])    // 03 05 09 11
        model.openViewer(at: "dsc00005", screenPixels: 200)
        let viewer = try #require(model.viewer)
        #expect(await model.score(.setRating(Rating(4)!), photo: "dsc00005"))
        await model.queue.idle()
        // Still on screen, no longer counted.
        #expect(viewer.current.photo.stem == "DSC00005")
        #expect(viewer.shownPlace == (1, 3, false))
        #expect(viewer.canGo(by: -1) && viewer.canGo(by: 1))
        viewer.go(by: 1)
        #expect(viewer.current.photo.stem == "DSC00009")
        // Going back skips it.
        viewer.go(by: -1)
        #expect(viewer.current.photo.stem == "DSC00003")
        // Unrated jumps stay in the filter too.
        #expect(viewer.unrated(forward: true) { model.score(of: $0).isUnrated }.map { viewer.photos[$0].photo.stem } == "DSC00009")
        model.closeViewer(at: viewer.current.id)
    }

    @Test func viewerOnAnUnfilteredShootWalksEverything() async throws {
        let (model, dir, journal) = try await openShoot()
        defer { cleanUp(dir, journal) }
        model.openViewer(at: "dsc00001", screenPixels: 200)
        let viewer = try #require(model.viewer)
        #expect(viewer.shownPlace == (0, 12, true))
        viewer.go(by: 10)
        #expect(viewer.current.photo.stem == "DSC00011")
        viewer.go(toShown: .max)
        #expect(viewer.current.photo.stem == "DSC00012")
        model.closeViewer(at: viewer.current.id)
    }

    @Test func nothingMatches() async throws {
        let (model, dir, journal) = try await openShoot()
        defer { cleanUp(dir, journal) }
        model.filter = PhotoFilter(kinds: [.stars(4)])
        #expect(stems(model).isEmpty)
        #expect(try shoot(model).nearestShown(to: "dsc00001") == nil)
    }

    /// The viewer with nothing left to show: the photo stays, nothing moves.
    @Test func viewerWhenEverythingIsFilteredOut() async throws {
        let (model, dir, journal) = try await openShoot()
        defer { cleanUp(dir, journal) }
        model.filter = PhotoFilter(kinds: [.stars(5)])   // 01, 07
        model.openViewer(at: "dsc00007", screenPixels: 200)
        let viewer = try #require(model.viewer)
        model.filter = PhotoFilter(kinds: [.stars(4)])   // none
        #expect(viewer.shownPlace == (0, 0, false))
        #expect(!viewer.canGo(by: 1) && !viewer.canGo(by: -1) && !viewer.canGoFirst && !viewer.canGoLast)
        viewer.go(by: 1)
        viewer.go(toShown: 0)
        #expect(viewer.current.photo.stem == "DSC00007")
        model.closeViewer(at: viewer.current.id)
    }

    /// The photo on screen isn't shown and lies before the first or after
    /// the last shown one; ±10 stops at the ends.
    @Test func viewerOutsideTheShownRange() async throws {
        let (model, dir, journal) = try await openShoot()
        defer { cleanUp(dir, journal) }
        model.openViewer(at: "dsc00002", screenPixels: 200)
        let viewer = try #require(model.viewer)
        model.filter = PhotoFilter(kinds: [.unrated])    // 03 05 09 11; on 02
        #expect(viewer.shownPlace == (0, 4, false))
        #expect(!viewer.canGo(by: -1))
        #expect(viewer.canGoFirst && viewer.canGoLast)
        viewer.go(by: -10)
        #expect(viewer.current.photo.stem == "DSC00002")
        viewer.go(by: 1)
        #expect(viewer.current.photo.stem == "DSC00003")
        viewer.go(to: 11)                  // 12: after the last shown
        #expect(viewer.shownPlace == (4, 4, false))
        // End goes back to the last shown photo; → has nowhere to go.
        #expect(!viewer.canGo(by: 1) && viewer.canGoLast)
        viewer.go(by: -10)
        #expect(viewer.current.photo.stem == "DSC00003")
        #expect(!viewer.canGoFirst)
        // Backward unrated jump from the end: 11.
        viewer.go(to: 11)
        #expect(viewer.unrated(forward: false) { model.score(of: $0).isUnrated }.map { viewer.photos[$0].photo.stem } == "DSC00011")
        #expect(viewer.unrated(forward: true) { model.score(of: $0).isUnrated } == nil)
        model.closeViewer(at: viewer.current.id)
    }

    /// Unsaved changes stay counted when their photo is filtered out
    /// (invariant 4: a failed write is never hidden).
    @Test func unsavedChangesIgnoreTheFilter() async throws {
        let (model, dir, journal) = try await openShoot()
        defer { cleanUp(dir, journal) }
        var shoot = try shoot(model)
        shoot.statuses["dsc00003"] = .changedElsewhere(onDisk: SidecarFields(rating: "1"), intended: SidecarFields(rating: "2"))
        let before = shoot.problems
        #expect(before == 1)
        shoot.filter = PhotoFilter(kinds: [.stars(5)])
        #expect(!shoot.shown.contains(2))
        #expect(shoot.problems == before)
    }

    /// One pass over a big shoot stays well under a frame.
    @Test func rebuildingTheShownListIsCheap() async throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 1, folderName: "FilterTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var index = try await Indexer.index(dir, using: LocalFileSystem())
        let one = try #require(index.photos.first)
        index.photos = (1 ... 9_000).map { i in
            var copy = one
            copy.photo = Photo(stem: String(format: "DSC%05d", i))
            return copy
        }
        var shoot = WindowModel.Shoot(folder: index.folder, folderName: "x", location: FolderLocation.of(index.folder),
                                   index: index, volume: nil)
        // Scores changed this session too (the dictionary path).
        for i in stride(from: 1, through: 9_000, by: 3) { shoot.scores[String(format: "dsc%05d", i)] = Score(rating: Rating(3)!) }
        let clock = ContinuousClock()
        let took = clock.measure {
            for i in 0 ..< 20 {
                shoot.filter = PhotoFilter(kinds: [i % 2 == 0 ? .unrated : .stars(3)])
            }
        }
        // The last pass: the 3,000 photos rated 3★ this session.
        #expect(shoot.shown.count == 3_000)
        // A guard against a quadratic pass, not a benchmark: loaded
        // simulators vary a lot.
        #expect(took < .seconds(2), "\(took) for 20 rebuilds")
    }
}
