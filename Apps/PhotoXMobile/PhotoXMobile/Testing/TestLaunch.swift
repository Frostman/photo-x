#if DEBUG
import Foundation
import ImageIO
import PhotoXExport
import PhotoXFiles
import PhotoXModel
import PhotoXSidecar
import UIKit
import UniformTypeIdentifiers

/// Launch arguments for UI tests (Debug builds only; Release and TestFlight
/// builds don't contain this file's code).
///
/// - `-PhotoXUITest YES`: show the test snapshot element.
/// - `-PhotoXFixture synthetic:<count>`: generate `<count>` empty ARW + HIF
///   photos in the app's own temp folder and open it without the picker.
/// - `-PhotoXFixture demo`: open a fresh run of the demo shoot (as
///   Settings → Demo → Open the demo shoot does), generating it first if needed;
///   `-PhotoXDemoTour YES` with it starts the guided tour.
/// - `-PhotoXStillHints YES`: the tour's hints hold still.
/// - `-PhotoXFixture <absolute path>`: open that folder without the picker,
///   read-only: scoring is off there (e.g. `sample/` from the host).
/// - `-PhotoXFixture videos:<m4root|merged|bare>:<count>`: small playable
///   clips, as the camera's folders or side by side.
/// - `-PhotoXLabsFolder synthetic:<count>` or `<absolute path>`: Labs on
///   the start screen starts with that folder chosen (no picker).
/// - `-PhotoXFixtureSidecars <count>`: the first `<count>` synthetic photos
///   also get a sidecar (2★), e.g. for Labs' card test.
/// - `-PhotoXSlowReads <ms>`: every file read waits that long first, so UI
///   tests can see and cancel the indexing screen.
/// - `-PhotoXSlowWrites <ms>`: every sidecar write waits that long before
///   it starts (local files only: the fixtures), so UI tests can see the
///   save status while a score is saving.
/// - `-PhotoXResetGrid YES`: forget every saved grid column count first.
/// - `-PhotoXFixtureDated YES`: synthetic photos are small JPGs (no ARW)
///   taken on 2026-12-05 (first half) and 2026-12-06; the last has no date.
/// - `-PhotoXFixtureScores mixed`: synthetic photo i gets, by i % 6:
///   5★, rejected, nothing, 3★ + Red, nothing, 1★ + Green.
/// - `-PhotoXFilter <picks>`: the shoot opens showing only these, e.g.
///   `5,4,label:red` (kinds: 1…5, rejected, unrated; labels: red …
///   purple, none).
/// - `-PhotoXFilterDays <days>`: and only these days, e.g. `2026-12-05,none`.
/// - `-PhotoXFilterBar YES`: the filter bar starts open.
/// - `-PhotoXUnsavedList YES`: the grid opens the unsaved-scores list (its
///   bar's buttons are checked in every pose).
/// - `-PhotoXEarlierChanges YES`: with a synthetic fixture, the fresh
///   journal starts with three changes from "earlier": two for photos not
///   in the folder (DSC09001, DSC09002) and one for DSC00001 made when its
///   capture time couldn't be read (can't be matched for certain).
/// - `-PhotoXEarlierElsewhere YES`: the fresh journal starts with two
///   changes from "earlier" (DSC07001 4★, DSC07002 4★) for a folder no window
///   opens (`PhotoXEarlier-elsewhere`): the start screen lists them.
/// - `-PhotoXOnlyCopy YES`: with a synthetic fixture, DSC00001 has no
///   sidecar but an interrupted save's temp file that's a whole sidecar
///   (3★ Red, keywords), and once the shoot is open it's rated 5★: its
///   write finds the temp file, the sidecar's only copy (Restore it).
/// - `-PhotoXExportTarget empty|existing|clash|complete|ratings|source`: the Export page starts
///   with a target chosen (no picker): a fresh empty folder in the app's
///   temp directory; one holding a copy of DSC00001.HIF (identical), a
///   different DSC00001.xmp and notes.txt; the same, but with another
///   photo's DSC00002.ARW for the sidecar; one holding every file of the
///   shoot; the same, but DSC00001.xmp with 5★ Red; or the shoot's own folder.
/// - `-PhotoXExportCheck missing|gone`: once the files are copied, and
///   before they're checked, DSC00004.HIF is removed from the target, or the
///   target itself.
/// - `-PhotoXExportScoreLands saving|unsaved|conflict`: as the Export page's
///   confirm alert opens (the first time), a score change lands: still being
///   saved, or one that couldn't be saved (the first photo's); or another
///   photo's DSC00003.ARW lands in the target.
/// - `-PhotoXExportReaskDelay <ms>`: the confirm alert asked for again
///   waits that much longer before it shows (time to leave the app).
/// - `-PhotoXPhotosFake YES`: export to Photos goes to an in-memory fake
///   (two albums, access granted), with a fresh record of what was added.
/// - `-PhotoXToday <yyyy-MM-dd>`: the holiday theme goes by this date, and
///   only then may the app icon change. Without it UI tests run on a day
///   outside the season (15 June) and never change the icon.
/// - `-PhotoXServer host:port:user:password`: a saved server ("Test
///   server"), signed in this launch; with no password
///   (`host:port:user:`) it waits for Sign In ("Password needed").
///   Passwords never go in the Keychain in UI tests: remembered ones go in
///   a file in the app's temp directory instead.
/// - `-PhotoXServerID <32 hex digits>`: that server's pinned ID (another
///   one than the test server's: "Not the same server").
/// - `-PhotoXCardID <UUID>`: the card fixture has this volume ID, so it can
///   be named; `-PhotoXKeepCardNames YES`: names given earlier stay.
/// - `-PhotoXKeepServers YES`: the saved servers and remembered passwords
///   from the last launch stay (a relaunch test), and `-PhotoXServer` adds
///   nothing; without it UI tests start with none. (Remembered passwords
///   go in a file on simulators only; a device keeps them in memory.)
/// - `-PhotoXIconDelay <seconds>`: the start screen waits this long (not
///   1 s) before it changes the app icon (time to open a sheet first).
/// - `-PhotoXWidth <points>`: the app in a strip this wide in the middle of
///   the screen, for iPhones narrower than the test simulators' (375, 402).
/// - `-PhotoXSmallSpeedTest YES`: a server's speed test writes small files
///   (the test server is slow), every setting and round as usual.
enum TestLaunch {
    enum Fixture: Equatable {
        case synthetic(count: Int)
        /// A fresh run of the demo shoot.
        case demo
        /// Small playable clips.
        case videos(count: Int, TestClips.Layout)
        /// A camera card (`makeCard`); `locked`: one camera folder can't be
        /// read when it opens, and can right after; `videos`: with clips
        /// taken between the photos (`makeMixedCard`).
        case card(locked: Bool, videos: Bool)
        /// A folder with subfolders (`makeTree`); `own`: and photos of its
        /// own; `long`: more of them than fit on any screen.
        case tree(own: Bool, long: Bool)
        /// A folder with a mixed card (`makeMixedCard`) in it, `Card`.
        case cardInside
        case path(String)
    }

    struct Options: Equatable {
        var uiTest = false
        var fixture: Fixture?
        var slowReadsMs: Int?
        var slowWritesMs: Int?
        var labsFolder: Fixture?
        var fixtureSidecars = 0
        var resetGrid = false
        var dated = false
        var mixedScores = false
        var filter = PhotoFilter.none
        var filterDays: [String] = []
        var filterBar = false
        var unsavedList = false
        var earlierChanges = false
        var earlierElsewhere = false
        var onlyCopy = false
        var exportTarget: String?
        var exportScoreLands: String?
        var exportCheck: String?
        var exportReaskDelayMs = 0
        var photosFake = false
        var server: String?
        var serverID: String?
        var keepServers = false
        /// `-PhotoXCardID`: the card fixture is a card with this volume ID
        /// (in a simulator it's a plain folder).
        var cardID: String?
        /// `-PhotoXKeepCardNames YES`: cards keep the names an earlier launch
        /// gave them.
        var keepCardNames = false
        /// The synthetic fixture's photos come in bursts (`burstPlan`).
        var bursts = false
        /// `-PhotoXDemoTour YES`: the demo fixture starts with the guided tour.
        var demoTour = false
        /// `-PhotoXStillHints YES`: the tour's hints don't animate (XCUITest
        /// never sees a looping animation idle).
        var stillHints = false
        /// Opens a second window after the first: "empty" (start screen) or
        /// "same" (it tries the first window's fixture folder too).
        var secondWindow: String?
        /// `-PhotoXToday`: noon on that day, local time.
        var today: Date?
        /// `-PhotoXIconDelay`, in seconds (0 ... 60).
        var iconDelay: Int?
        var smallSpeedTest = false
        /// `-PhotoXWidth`, in points.
        var width: CGFloat?
    }

    static func parse(_ arguments: [String]) -> Options {
        var options = Options()
        var i = arguments.startIndex
        while i < arguments.endIndex {
            let value = arguments.index(after: i) < arguments.endIndex ? arguments[arguments.index(after: i)] : nil
            switch arguments[i] {
            case "-PhotoXUITest":
                options.uiTest = value == "YES" || value == "1" || value == "true"
            case "-PhotoXSlowReads":
                if let value, let ms = Int(value), (1 ... 5_000).contains(ms) { options.slowReadsMs = ms }
            case "-PhotoXSlowWrites":
                if let value, let ms = Int(value), (1 ... 10_000).contains(ms) { options.slowWritesMs = ms }
            case "-PhotoXFixture":
                options.fixture = value.flatMap(fixture)
            case "-PhotoXFixtureSidecars":
                if let value, let n = Int(value), (0 ... 1_000).contains(n) { options.fixtureSidecars = n }
            case "-PhotoXResetGrid":
                options.resetGrid = value == "YES" || value == "1" || value == "true"
            case "-PhotoXLabsFolder":
                options.labsFolder = value.flatMap(fixture)
            case "-PhotoXFixtureDated":
                options.dated = value == "YES" || value == "1" || value == "true"
            case "-PhotoXFixtureScores":
                options.mixedScores = value == "mixed"
            case "-PhotoXFilter":
                for item in (value ?? "").split(separator: ",") { pick(String(item), in: &options.filter) }
            case "-PhotoXFilterBar":
                options.filterBar = value == "YES" || value == "1" || value == "true"
            case "-PhotoXUnsavedList":
                options.unsavedList = value == "YES" || value == "1" || value == "true"
            case "-PhotoXEarlierChanges":
                options.earlierChanges = value == "YES" || value == "1" || value == "true"
            case "-PhotoXEarlierElsewhere":
                options.earlierElsewhere = value == "YES" || value == "1" || value == "true"
            case "-PhotoXOnlyCopy":
                options.onlyCopy = value == "YES" || value == "1" || value == "true"
            case "-PhotoXServer":
                options.server = value
            case "-PhotoXServerID":
                options.serverID = value
            case "-PhotoXCardID":
                options.cardID = value
            case "-PhotoXKeepCardNames":
                options.keepCardNames = value == "YES" || value == "1" || value == "true"
            case "-PhotoXKeepServers":
                options.keepServers = value == "YES" || value == "1" || value == "true"
            case "-PhotoXPhotosFake":
                options.photosFake = value == "YES" || value == "1" || value == "true"
            case "-PhotoXExportTarget":
                options.exportTarget = value
            case "-PhotoXExportScoreLands":
                if ["saving", "unsaved", "conflict"].contains(value) { options.exportScoreLands = value }
            case "-PhotoXExportCheck":
                if value == "missing" || value == "gone" { options.exportCheck = value }
            case "-PhotoXExportReaskDelay":
                if let value, let ms = Int(value), (0 ... 10_000).contains(ms) { options.exportReaskDelayMs = ms }
            case "-PhotoXDemoTour":
                options.demoTour = value == "YES" || value == "1" || value == "true"
            case "-PhotoXStillHints":
                options.stillHints = value == "YES" || value == "1" || value == "true"
            case "-PhotoXFixtureBursts":
                options.bursts = value == "YES" || value == "1" || value == "true"
            case "-PhotoXSecondWindow":
                if value == "empty" || value == "same" { options.secondWindow = value }
            case "-PhotoXFilterDays":
                options.filterDays = (value ?? "").split(separator: ",").map(String.init)
            case "-PhotoXToday":
                options.today = value.flatMap(day)
            case "-PhotoXSmallSpeedTest":
                options.smallSpeedTest = value == "YES" || value == "1" || value == "true"
            case "-PhotoXIconDelay":
                options.iconDelay = value.flatMap { Int($0) }.flatMap { (0 ... 60).contains($0) ? $0 : nil }
            case "-PhotoXWidth":
                options.width = value.flatMap { Double($0) }.flatMap { (300 ... 2000).contains($0) ? CGFloat($0) : nil }
            default:
                break
            }
            i = arguments.index(after: i)
        }
        return options
    }

    private static func pick(_ item: String, in filter: inout PhotoFilter) {
        if item.hasPrefix("label:") {
            let name = item.dropFirst("label:".count)
            if name == "none" {
                filter.labels.insert(nil)
            } else if let label = ColorLabel(rawValue: String(name)) {
                filter.labels.insert(label)
            }
        } else if let kind = ScoreKind.all.first(where: { $0.description == item }) {
            filter.kinds.insert(kind)
        }
    }

    /// Noon on `yyyy-MM-dd`, local time, in the holiday's (Gregorian)
    /// calendar. Nil for a day that doesn't exist (2026-02-30).
    private static func day(_ value: String) -> Date? {
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let calendar = HolidayModel.calendar
        let wanted = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              calendar.dateComponents([.year, .month, .day], from: date) == wanted else { return nil }
        return date
    }

    /// Today for the holiday theme: in UI tests the pinned day, or one
    /// outside the season.
    static var today: () -> Date {
        guard current.uiTest else { return Date.init }
        let day = current.today ?? Self.day("2026-06-15")!
        return { day }
    }

    /// The app icon changes only outside tests, or in a UI test that pins
    /// the date (`-PhotoXToday`).
    static var switchesIcon: Bool {
        guard !AppModel.inUnitTests else { return false }
        return !current.uiTest || current.today != nil
    }

    private static func fixture(_ value: String) -> Fixture? {
        if value.hasPrefix("synthetic:"), let n = Int(value.dropFirst("synthetic:".count)), (0 ... 100_000).contains(n) {
            return .synthetic(count: n)
        }
        if value == "demo" { return .demo }
        if ["card", "card:locked", "card:videos"].contains(value) { return .card(locked: value == "card:locked", videos: value == "card:videos") }
        if value == "tree:videos" { return .cardInside }
        if ["tree", "tree:own", "tree:long"].contains(value) { return .tree(own: value == "tree:own", long: value == "tree:long") }
        // videos:<layout>:<count>
        let parts = value.split(separator: ":")
        if parts.count == 3, parts[0] == "videos", let layout = TestClips.Layout(rawValue: String(parts[1])), let n = Int(parts[2]), (1 ... 20).contains(n) {
            return .videos(count: n, layout)
        }
        return value.hasPrefix("/") ? .path(value) : nil
    }

    static let current = parse(ProcessInfo.processInfo.arguments)

    /// The folder Labs starts with in UI tests.
    static func labsFolder() -> URL? {
        switch current.labsFolder {
        case .synthetic(let count)?: try? makeSyntheticFolder(count: count, folderName: "PhotoXFixture-labs")
        case .path(let path)?: URL(filePath: path, directoryHint: .isDirectory)
        case .card?: try? makeCard(folderName: "PhotoXFixture-labs-card")
        case .demo?, .videos?, .tree?, .cardInside?, nil: nil
        }
    }

    /// Where the card test keeps its saved ratings: a fresh temp file in UI
    /// tests, so a test killed mid-run doesn't block the next one.
    static let cardTestURL: URL = {
        guard current.uiTest else { return CardTestModel.defaultURL }
        let url = FileManager.default.temporaryDirectory.appending(path: "PhotoXUITest-card-test.json")
        try? FileManager.default.removeItem(at: url)
        return url
    }()

    /// The settings store: in UI tests, the settings (and recent albums) a
    /// previous test changed are cleared first (a test that failed mid-way can't leave them set
    /// for the next). Launch arguments still pin values for one launch.
    /// Saved grid columns are kept (a test checks they survive a relaunch).
    @MainActor static let defaults: UserDefaults = {
        if current.uiTest {
            for key in AppSettings.keys + [RecentAlbums.key, HolidayModel.snowKey, HolidayModel.iconKey]
                + (current.keepCardNames ? [] : [CardNames.listKey, CardNames.cardsKey]) {
                UserDefaults.standard.removeObject(forKey: key)
            }
            // The start screen's demo card stays away unless a test asks
            // for it (`-demoCardDone NO`).
            UserDefaults.standard.set(true, forKey: AppModel.demoCardKey)
        }
        return .standard
    }()

    /// The journal of unsaved scores: a fresh temp file in UI tests, so a
    /// change one test left unsaved can't replay into the next test's
    /// fixture (they share folder paths and photo names).
    @MainActor static let journalURL: URL = {
        guard current.uiTest else { return AppModel.defaultJournalURL }
        let url = FileManager.default.temporaryDirectory.appending(path: "PhotoXUITest-pending-scores.log")
        try? FileManager.default.removeItem(at: url)
        if current.earlierChanges, case .synthetic? = current.fixture { seedEarlierChanges(in: url) }
        if current.earlierElsewhere { seedEarlierElsewhere(in: url) }
        return url
    }()

    /// `-PhotoXEarlierElsewhere`: journal records for a folder no window
    /// opens, as an earlier session left them.
    @MainActor private static func seedEarlierElsewhere(in url: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoXEarlier-elsewhere", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let volume = try? LocalFileSystem().volumeIdentity(of: dir), let journal = try? PendingScoresJournal(url: url) else {
            assertionFailure("earlier elsewhere: no journal")
            return
        }
        let four = SidecarIntent.rating(of: Score(rating: Rating(4)!))
        for (i, name) in ["DSC07001.xmp", "DSC07002.xmp"].enumerated() {
            let check = PhotoCheck(captureTime: CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: i), imageSize: 999)
            do {
                try journal.record(four, at: SidecarLocation(folder: dir, volume: volume, sidecarName: name), photo: check, baseline: .empty)
            } catch {
                assertionFailure("earlier elsewhere: \(error)")
            }
        }
    }

    /// `-PhotoXEarlierChanges`: journal records for the synthetic fixture's
    /// folder (the same path each launch), as an earlier session left them.
    @MainActor private static func seedEarlierChanges(in url: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoXFixture-synthetic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let volume = try? LocalFileSystem().volumeIdentity(of: dir), let journal = try? PendingScoresJournal(url: url) else {
            assertionFailure("earlier changes: no journal")
            return
        }
        let four = SidecarIntent.rating(of: Score(rating: Rating(4)!))
        let arw = Int64("PhotoX test ARW".utf8.count)
        let records: [(String, PhotoCheck)] = [
            ("DSC09001.xmp", PhotoCheck(captureTime: nil, imageSize: 999)),
            ("DSC09002.xmp", PhotoCheck(captureTime: nil, imageSize: 999)),
            ("DSC00001.xmp", PhotoCheck(captureTime: nil, imageSize: arw)),
        ]
        for (name, check) in records {
            do {
                try journal.record(four, at: SidecarLocation(folder: dir, volume: volume, sidecarName: name), photo: check, baseline: .empty)
            } catch {
                assertionFailure("earlier changes: \(error)")
            }
        }
    }

    /// Labs' saved results: fresh in UI tests (the history is capped, so a
    /// simulator that has run many tests would otherwise stop counting).
    @MainActor static let labsURL: URL? = {
        guard current.uiTest else { return LabsModel.defaultHistoryURL }
        let url = FileManager.default.temporaryDirectory.appending(path: "PhotoXUITest-labs.json")
        try? FileManager.default.removeItem(at: url)
        return url
    }()

    static var photosLibrary: any PhotosLibrary {
        current.photosFake ? FakePhotos.shared : PhotoKitLibrary()
    }

    static var photosAlbums: any PhotosAlbums {
        current.photosFake ? FakePhotos.shared : PhotoKitLibrary()
    }

    /// A fresh record in UI tests with the fake, so each launch starts with
    /// nothing added.
    static let photosRecordURL: URL = {
        guard current.photosFake else { return ExportModel.recordURL }
        let url = FileManager.default.temporaryDirectory.appending(path: "PhotoXUITest-photos-exports.log")
        try? FileManager.default.removeItem(at: url)
        return url
    }()

    /// The file system the app reads with: its own (nil), or local files
    /// slowed down on request.
    static var fileSystem: (any FileSystem)? {
        guard let ms = current.slowReadsMs else { return nil }
        return SlowFileSystem(delay: .milliseconds(ms))
    }

    /// The file system sidecars are written with: the app's own (nil), or
    /// local files slowed down on request.
    static var writeFS: (any SidecarFileSystem)? {
        // UI tests only: never the real journal and folders.
        guard current.uiTest, let ms = current.slowWritesMs else { return nil }
        return SlowSidecarFileSystem(delay: .milliseconds(ms))
    }

    /// Saved servers: a fresh list in UI tests (unless kept), with the
    /// `-PhotoXServer` one in it.
    @MainActor static let serversURL: URL? = {
        guard current.uiTest else { return ServerStore.defaultURL }
        let url = FileManager.default.temporaryDirectory.appending(path: "PhotoXUITest-servers.json")
        if !current.keepServers { try? FileManager.default.removeItem(at: url) }
        return url
    }()

    /// Passwords: never the Keychain in UI tests; remembered ones go in a
    /// file in the temp directory (fresh unless kept), so a relaunch test
    /// sees what a real relaunch would.
    static let passwords: ServerPasswords = {
        guard current.uiTest else { return ServerPasswords() }
        #if !targetEnvironment(simulator)
        // A real device's typed password never goes in a file.
        return ServerPasswords(keychain: MemoryPasswords())
        #else
        let url = FileManager.default.temporaryDirectory.appending(path: "PhotoXUITest-passwords.json")
        if !current.keepServers { try? FileManager.default.removeItem(at: url) }
        return ServerPasswords(keychain: FilePasswords(url: url))
        #endif
    }()

    /// `-PhotoXServer host:port:user:password`: a saved server ("Test
    /// server") for UI tests, added at launch (not when kept from the last
    /// launch); signed in unless the password is empty.
    @MainActor static func addServer(to app: AppModel) {
        guard current.uiTest, let spec = current.server, !current.keepServers else { return }
        let parts = spec.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, let port = Int(parts[1]) else { return }
        // Few connections: the local test server takes only a few at once.
        var server = SavedServer(name: "Test server", host: parts[0], port: port, user: parts[2],
                                 plan: .oneAtATime, indexInFlight: 2)
        server.serverID = current.serverID
        if !parts[3].isEmpty { try? app.servers.passwords.signedIn(server, password: parts[3]) }
        app.serverStore.save(server)
    }

    /// The launch arguments' fixture opens in the first window only.
    @MainActor private static var applied = false

    /// The fixture folder the first window opened.
    @MainActor private static var openedFixture: URL?

    /// Applies the launch arguments to the first window; false for later
    /// windows (`applySecondWindow`).
    @MainActor @discardableResult
    static func apply(to model: WindowModel) async -> Bool {
        guard !applied else { return false }
        applied = true
        if current.secondWindow != nil { closeOtherWindowsOnLeaving() }
        defer { openedFixture = model.openFolder }
        if current.resetGrid { model.resetAllGridColumns() }
        guard let fixture = current.fixture else { return true }
        switch fixture {
        case .synthetic(let count):
            do {
                let folder = try makeSyntheticFolder(count: count, sidecars: current.fixtureSidecars,
                                                     dated: current.dated, mixedScores: current.mixedScores,
                                                     bursts: current.bursts)
                if current.onlyCopy { seedOnlyCopy(in: folder) }
                await model.open(folder)
            } catch {
                assertionFailure("fixture: \(error)")
            }
        case .demo:
            // The real way in: a fresh run of the demo shoot.
            await model.openDemo(tour: current.demoTour)
        case .videos(let count, let layout):
            do {
                await model.open(try await TestClips.makeFolder(count: count, layout: layout))
            } catch {
                assertionFailure("fixture: \(error)")
            }
        case .card(let locked, let videos):
            do {
                let card = videos ? try await makeMixedCard() : try makeCard(lockedFolder: locked)
                if let id = current.cardID { FolderName.remember(["Untitled"], id: id, root: card.path) }
                await model.open(card)
                if locked {
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: card.appendingPathComponent("DCIM/102MSDCF").path)
                }
            } catch {
                assertionFailure("fixture: \(error)")
            }
        case .cardInside:
            do {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoXFixture-tree-videos", isDirectory: true)
                try? FileManager.default.removeItem(at: folder)
                let card = try await makeMixedCard()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: card, to: folder.appendingPathComponent("Card"))
                await model.open(folder)
            } catch {
                assertionFailure("fixture: \(error)")
            }
        case .tree(let own, let long):
            do {
                await model.open(try makeTree(own: own, long: long))
            } catch {
                assertionFailure("fixture: \(error)")
            }
        case .path(let path):
            // A host folder (the local sample shoot): never written to.
            let url = URL(filePath: path, directoryHint: .isDirectory)
            model.readOnlyFolders.insert(url.folderKey)
            // The sample shoot has videos in a folder beside its photos: not
            // asked about here.
            await model.open(url, answer: .thisFolder)
        }
        guard case .shoot(let shoot) = model.screen else { return true }
        var filter = current.filter
        filter.days = Set(shoot.shootDays.filter { day in current.filterDays.contains(day?.description ?? "none") })
        model.filter = filter
        model.filterBarOpen = current.filterBar
        if current.onlyCopy, case .synthetic = fixture, let id = shoot.index.photos.first(where: { $0.photo.stem == "DSC00001" })?.id {
            _ = await model.score(.setRating(Rating(5)!), photo: id)
        }
        return true
    }

    /// `-PhotoXOnlyCopy`: DSC00001 with no sidecar, only an interrupted
    /// save's temp file holding a whole sidecar (in the app's own temp
    /// folder, as the synthetic fixture).
    private static func seedOnlyCopy(in folder: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: folder.appendingPathComponent("DSC00001.xmp"))
        let sidecar = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"
                xmlns:dc="http://purl.org/dc/elements/1.1/" xmp:Rating="3" xmp:Label="Red">
               <dc:subject><rdf:Bag><rdf:li>heron</rdf:li></rdf:Bag></dc:subject>
              </rdf:Description>
             </rdf:RDF>
            </x:xmpmeta>
            """
        fm.createFile(atPath: folder.appendingPathComponent(".DSC00001.xmp.photox-next").path, contents: Data(sidecar.utf8))
    }

    /// Windows tests (`-PhotoXSecondWindow`): leaving the app closes every
    /// window but one while they're all still connected. iPadOS would
    /// otherwise bring them back hidden at the next launch, where the
    /// "Hidden Windows" pill covers the start screen, and it can't close a
    /// window that isn't connected.
    @MainActor
    private static func closeOtherWindowsOnLeaving() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let app = UIApplication.shared
                guard let keep = app.openSessions.first(where: { $0.scene != nil }) else { return }
                for session in app.openSessions where session !== keep {
                    app.requestSceneSessionDestruction(session, options: nil)
                }
            }
        }
    }

    /// A later window: with `-PhotoXSecondWindow same` it tries the first
    /// window's fixture folder.
    @MainActor
    static func applySecondWindow(to model: WindowModel) async {
        guard current.secondWindow == "same", let url = openedFixture else { return }
        await model.open(url)
    }

    /// Chooses the Export page's target for UI tests (once).
    @MainActor
    static func applyExportTarget(to model: ExportModel) {
        guard model.target == nil, let kind = current.exportTarget, kind != "none" else { return }
        model.testScoreLands = current.exportScoreLands
        model.testCheckFault = current.exportCheck
        if kind == "source" {
            model.choose(model.folder)
            return
        }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("PhotoXExport-target", isDirectory: true)
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if kind == "complete" || kind == "ratings" {
            for name in (try? fm.contentsOfDirectory(atPath: model.folder.path)) ?? [] {
                try? fm.copyItem(at: model.folder.appendingPathComponent(name), to: dir.appendingPathComponent(name))
            }
        }
        if kind == "ratings" {
            let sidecar = dir.appendingPathComponent("DSC00001.xmp")
            try? Data(sidecarText(rating: "5", label: "Red").utf8).write(to: sidecar)
        }
        if kind == "existing" || kind == "clash" {
            try? fm.copyItem(at: model.folder.appendingPathComponent("DSC00001.HIF"), to: dir.appendingPathComponent("DSC00001.HIF"))
            // The same photo's other sidecar; or another photo's RAW.
            fm.createFile(atPath: dir.appendingPathComponent(kind == "existing" ? "DSC00001.xmp" : "DSC00002.ARW").path, contents: Data([1]))
            fm.createFile(atPath: dir.appendingPathComponent("notes.txt").path, contents: Data("notes".utf8))
        }
        model.choose(dir)
    }

    /// `DSC00001.ARW` + `DSC00001.HIF` … in a fresh folder `folderName` under
    /// the app's own temp directory. Nothing outside the app container is
    /// written. Unit tests pass their own name so parallel tests don't share
    /// a folder.
    /// `dated`: small JPGs with a capture date instead (see `-PhotoXFixtureDated`).
    /// `mixedScores`: sidecars by i % 6 (see `-PhotoXFixtureScores`).
    static func makeSyntheticFolder(count: Int, folderName: String = "PhotoXFixture-synthetic",
                                    sidecars: Int = 0, dated: Bool = false, mixedScores: Bool = false,
                                    bursts: Bool = false) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in stride(from: 1, through: count, by: 1) {
            let stem = String(format: "DSC%05d", i)
            if bursts {
                let (sequence, t) = burstFrame(i)
                fm.createFile(atPath: dir.appendingPathComponent("\(stem).JPG").path, contents: burstJPEG(seconds: t, sequence: sequence))
            } else if dated {
                let day = i <= count / 2 ? "2026:12:05" : "2026:12:06"
                let time = String(format: "%02d:%02d:%02d", 10 + i / 3600, (i / 60) % 60, i % 60)
                let data = i == count ? Data() : datedJPEG("\(day) \(time)")
                fm.createFile(atPath: dir.appendingPathComponent("\(stem).JPG").path, contents: data)
            } else {
                for ext in ["ARW", "HIF"] {
                    // Not empty: an empty photo file can't be told apart (`PhotoCheck.isKnown`).
                    fm.createFile(atPath: dir.appendingPathComponent("\(stem).\(ext)").path, contents: Data("PhotoX test \(ext)".utf8))
                }
            }
            let rating: (String, String?)? = mixedScores ? mixedScore(i) : i <= sidecars ? ("2", nil) : nil
            if let (value, label) = rating {
                fm.createFile(atPath: dir.appendingPathComponent("\(stem).xmp").path,
                              contents: Data(sidecarText(rating: value, label: label).utf8))
            }
        }
        return dir
    }

    /// What a camera leaves on a card: `100MSDCF` with DSC00001–3 and
    /// `101MSDCF` with DSC00001 and DSC00002 (the names started over; the
    /// second DSC00001 has 2★), and a folder of the user's own next to
    /// them. `lockedFolder`: also a
    /// `102MSDCF` that can't be read.
    static func makeCard(lockedFolder: Bool = false, folderName: String = "PhotoXFixture-card") throws -> URL {
        let fm = FileManager.default
        let card = fm.temporaryDirectory.appendingPathComponent(folderName, isDirectory: true)
        let locked = card.appendingPathComponent("DCIM/102MSDCF", isDirectory: true)
        // An earlier run's locked folder can't be removed as it is.
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        try? fm.removeItem(at: card)
        func write(_ text: String, _ path: String) throws {
            let url = card.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        for (folder, count) in [("100MSDCF", 3), ("101MSDCF", 2)] {
            for i in 1 ... count {
                for ext in ["ARW", "HIF"] {
                    try write("PhotoX test \(folder) \(i) \(ext)", "DCIM/\(folder)/DSC0000\(i).\(ext)")
                }
            }
        }
        try write(sidecarText(rating: "2", label: nil), "DCIM/101MSDCF/DSC00001.xmp")
        try write("PhotoX test", "DCIM/Keepers/DSC00009.ARW")
        if lockedFolder {
            try write("PhotoX test", "DCIM/102MSDCF/DSC00001.ARW")
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        }
        return card
    }

    /// A card with photos and playable clips taken in turns: 100/DSC00001,
    /// C0001, 100/DSC00002, 101/DSC00001, C0004 (it has a proxy),
    /// 101/DSC00002.
    static func makeMixedCard(folderName: String = "PhotoXFixture-card-videos") async throws -> URL {
        let fm = FileManager.default
        let card = fm.temporaryDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? fm.removeItem(at: card)
        for (folder, name, second) in [("100MSDCF", "DSC00001", 0), ("100MSDCF", "DSC00002", 2), ("101MSDCF", "DSC00001", 2), ("101MSDCF", "DSC00002", 5)] {
            let dir = card.appendingPathComponent("DCIM/\(folder)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try datedJPEG(String(format: "2026:12:05 10:00:%02d", second)).write(to: dir.appendingPathComponent("\(name).JPG"))
        }
        // Clip n is from second n; two are taken out again.
        let clips = try await TestClips.makeFolder(count: 4, layout: .m4root, folderName: folderName + "-m4root")
        for file in ["CLIP/C0002.MP4", "CLIP/C0002M01.XML", "SUB/C0002S03.MP4", "THMBNL/C0002T01.JPG", "CLIP/C0003.MP4", "CLIP/C0003M01.XML", "THMBNL/C0003T01.JPG"] { try fm.removeItem(at: clips.appending(path: file)) }
        try fm.createDirectory(at: card.appendingPathComponent("PRIVATE"), withIntermediateDirectories: true)
        try fm.moveItem(at: clips, to: card.appendingPathComponent("PRIVATE/M4ROOT"))
        return card
    }

    /// `Day 1` with DSC00001–30, `Day 2/Sunset` with DSC00001–8 (DSC00001
    /// has 4★) and `Day 10` with DSC00001–12; `own`: two more right in the
    /// folder; `long`: 150, 80 and 60 instead.
    static func makeTree(own: Bool = false, long: Bool = false, folderName: String = "PhotoXFixture-tree") throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? fm.removeItem(at: root)
        for (folder, count) in [("Day 1", long ? 150 : 30), ("Day 2/Sunset", long ? 80 : 8), ("Day 10", long ? 60 : 12)] + (own ? [("", 2)] : []) {
            let dir = root.appendingPathComponent(folder, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 1 ... count {
                try datedJPEG(String(format: "2026:12:%02d 10:%02d:%02d", folder == "Day 1" ? 5 : 6, i / 60, i % 60)).write(to: dir.appendingPathComponent(String(format: "DSC%05d.JPG", i)))
            }
        }
        try Data(sidecarText(rating: "4", label: nil).utf8).write(to: root.appendingPathComponent("Day 2/Sunset/DSC00001.xmp"))
        return root
    }

    /// 5★, rejected, nothing, 3★ + Red, nothing, 1★ + Green, by i % 6.
    private static func mixedScore(_ i: Int) -> (String, String?)? {
        switch i % 6 {
        case 1: ("5", nil)
        case 2: ("-1", nil)
        case 4: ("3", "Red")
        case 0: ("1", "Green")
        default: nil
        }
    }

    /// Bursts for `-PhotoXFixtureBursts`, repeating every 12 photos: a single
    /// shot, a burst of 4, a single, then bursts of 3 and 2 back to back,
    /// and a single. Returns the frame's sequence number (0: single) and
    /// its time in seconds.
    static let burstPlan = [0, 1, 2, 3, 4, 0, 1, 2, 3, 1, 2, 0]

    static func burstFrame(_ i: Int) -> (sequence: Int, seconds: Double) {
        let k = (i - 1) % burstPlan.count, round = (i - 1) / burstPlan.count
        // Bursts 0.2 s a frame; the back-to-back pair 0.4 s apart; singles 5 s.
        let times = [0, 5, 5.2, 5.4, 5.6, 10, 15, 15.2, 15.4, 15.8, 16.0, 21]
        return (burstPlan[k], Double(round) * 30 + times[k])
    }

    /// A tiny JPEG whose EXIF has a capture time to the hundredth and a Sony
    /// maker note with only the drive mode (0xb049: 2 continuous, 0 single)
    /// and the sequence number (0xb04a): the detector's fallback without
    /// block 0x9400.
    static func burstJPEG(seconds: Double, sequence: Int) -> Data {
        let whole = Int(seconds), hundredths = Int(((seconds - Double(whole)) * 100).rounded())
        let dateTime = String(format: "2026:12:05 10:%02d:%02d", whole / 60, whole % 60)
        var tiff = TinyTIFF()
        let note = tiff.directory([(0xB049, .short(sequence > 0 ? 2 : 0)), (0xB04A, .short(UInt16(sequence)))], header: Array("SONY DSC ".utf8) + [0, 0, 0])
        let exif = tiff.directory([(0x9003, .ascii(dateTime)), (0x9291, .ascii(String(format: "%02d", hundredths))), (0x927C, .undefined(note))])
        let ifd0 = tiff.directory([(0x010F, .ascii("SONY")), (0x0110, .ascii("ILCE-1M2")), (0x8769, .pointer(exif))])
        let block = tiff.finish(first: ifd0)
        let app1 = Array("Exif".utf8) + [0, 0] + block
        let length = UInt16(app1.count + 2)
        return Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + app1
                    + [0xFF, 0xDB, 0x00, 0x04, 0x00, 0x00, 0xFF, 0xDA, 0x00, 0x02])
    }

    /// Writes a little-endian TIFF block for `burstJPEG`. Directories are
    /// laid out one after another; values over 4 bytes follow their entries.
    struct TinyTIFF {
        enum Value {
            case short(UInt16)
            case ascii(String)
            /// A maker note: header bytes then its directory, at this offset.
            case undefined(Int)
            /// Offset of a sub-directory written earlier.
            case pointer(Int)
        }

        /// Written blocks, in order, with their offsets once laid out.
        private var parts: [[UInt8]] = []
        private var fixups: [(part: Int, at: Int, target: Int)] = []
        private var headers: [Int: Int] = [:]
        private var notes: [Int: Int] = [:]

        /// Adds a directory (with an optional header before it); returns its id.
        mutating func directory(_ entries: [(UInt16, Value)], header: [UInt8] = []) -> Int {
            let id = parts.count
            var out = header
            let start = out.count
            headers[id] = start
            out += u16(UInt16(entries.count))
            var tail: [UInt8] = []
            let tailStart = start + 2 + 12 * entries.count + 4
            for (tag, value) in entries {
                switch value {
                case .short(let v):
                    out += u16(tag) + u16(3) + u32(1) + u16(v) + [0, 0]
                case .ascii(let s):
                    let b = Array(s.utf8) + [0]
                    if b.count <= 4 {
                        out += u16(tag) + u16(2) + u32(UInt32(b.count)) + b + [UInt8](repeating: 0, count: 4 - b.count)
                    } else {
                        fixups.append((id, out.count + 8, -(tailStart + tail.count) - 1))
                        out += u16(tag) + u16(2) + u32(UInt32(b.count)) + [0, 0, 0, 0]
                        tail += b
                        if tail.count % 2 == 1 { tail.append(0) }
                    }
                case .undefined(let note):
                    notes[id] = note
                    fixups.append((id, out.count + 8, note))
                    out += u16(tag) + u16(7) + u32(0) + [0, 0, 0, 0]
                case .pointer(let child):
                    fixups.append((id, out.count + 8, child))
                    out += u16(tag) + u16(4) + u32(1) + [0, 0, 0, 0]
                }
            }
            out += [0, 0, 0, 0] + tail
            parts.append(out)
            return id
        }

        /// The block: header, then every directory; `first` is IFD0.
        func finish(first: Int) -> [UInt8] {
            var offsets: [Int] = []
            var position = 8
            for part in parts {
                offsets.append(position)
                position += part.count + part.count % 2
            }
            var out: [UInt8] = Array("II".utf8) + [42, 0] + u32(UInt32(offsets[first]))
            var laid = parts
            for (part, at, target) in fixups {
                // Negative: a value in the same directory's tail (offset within the part).
                let value = target < 0 ? offsets[part] + (-target - 1) : offsets[target]
                laid[part].replaceSubrange(at ..< at + 4, with: u32(UInt32(value)))
                if target >= 0, notes[part] == target {
                    // A maker note's count is its whole length.
                    laid[part].replaceSubrange(at - 4 ..< at, with: u32(UInt32(parts[target].count)))
                }
            }
            for part in laid { out += part; if part.count % 2 == 1 { out.append(0) } }
            return out
        }

        private func u16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
        private func u32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)] }
    }

    /// A 48×32 grey JPG whose EXIF says it was taken at `dateTime`
    /// (`yyyy:MM:dd HH:mm:ss`).
    static func datedJPEG(_ dateTime: String) -> Data {
        let width = 48, height = 32
        let pixels = [UInt8](repeating: 128, count: width * height)
        let out = NSMutableData()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            return Data()
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: dateTime],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "SONY", kCGImagePropertyTIFFModel: "ILCE-1M2"],
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return out as Data
    }
}

/// A minimal sidecar with `xmp:Rating` and, if given, `xmp:Label`.
func sidecarText(rating: String, label: String?) -> String {
    let labelAttribute = label.map { " xmp:Label=\"\($0)\"" } ?? ""
    return """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="\(rating)"\(labelAttribute)/></rdf:RDF></x:xmpmeta>
        """
}

/// `LocalFileSystem` with a delay before every read.
struct SlowFileSystem: FileSystem {
    let base = LocalFileSystem()
    let delay: Duration
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        let (s, a) = delay.components
        Thread.sleep(forTimeInterval: Double(s) + Double(a) / 1e18)
        return try base.read(file, offset: offset, length: length)
    }
}

/// Local files, each sidecar write waiting `delay` before it starts.
struct SlowSidecarFileSystem: SidecarFileSystem {
    let base = LocalFileSystem()
    let delay: Duration
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        try base.read(file, offset: offset, length: length)
    }
    func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? { try base.volumeIdentity(of: folder) }
    func withFolder<T>(_ folder: URL, on volume: VolumeIdentity, _ body: (any SidecarFolder) throws -> T) throws -> T {
        let (s, a) = delay.components
        Thread.sleep(forTimeInterval: Double(s) + Double(a) / 1e18)
        return try base.withFolder(folder, on: volume, body)
    }
}
#endif
