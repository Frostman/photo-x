#if DEBUG
import Foundation
import PhotoXOverlay
import SwiftUI

/// What UI tests read about the model, alongside the visible controls
/// (Debug builds only). Published as the accessibility value of an invisible
/// element `test.snapshot`, as JSON. Grows with the app: shoot, index,
/// current photo, scores, pending writes.
struct TestSnapshot: Codable, Equatable {
    var screen: String
    var folderName: String?
    var message: String?
    var done: Int?
    var total: Int?
    var photoCount: Int?
    var rated: Int?
    var rejected: Int?
    var unrated: Int?
    /// Photos the filter shows, and the filter's picked kinds and labels and
    /// days (sorted, e.g. `5,label:red`), and whether its bar shows.
    var shown: Int?
    var filter: String?
    var filterDays: String?
    var filterFolders: String?
    /// The grid's parts as `<folder>:<tiles>`, and folded folders.
    var sections: String?
    var folded: String?
    var filterBarOpen: Bool?
    /// The viewer's place among shown photos (1-based; 0 before the first
    /// when the photo isn't shown) and whether the photo is shown.
    var viewerShownPosition: Int?
    var viewerIsShown: Bool?
    var viewerStem: String?
    /// Video clips in the shoot, and whether the viewer shows one.
    var clipCount: Int?
    var viewerIsClip: Bool?
    /// The clip on screen: playing, its place in seconds, the full video
    /// (not the proxy), and with sound.
    var clipPlaying: Bool?
    var clipPosition: Double?
    var clipShowsFull: Bool?
    var clipSound: Bool?
    /// Whether its focus frame is drawn now.
    var clipFocus: Bool?
    var viewerZoomPercent: Int?
    /// RAW on screen, and RAW asked for.
    var viewerShowsRAW: Bool?
    var viewerWantsRAW: Bool?
    var viewerAFPoints: Int?
    var viewerAFFrame: Bool?
    /// Viewer settings the details panel's quick toggles change.
    var showAFOverlay: Bool?
    var showExposurePill: Bool?
    var showFilmstrip: Bool?
    /// Zen, and its photo alone after a tap in the viewer.
    var zen: Bool?
    var zenPhotoOnly: Bool?
    var detailsOpen: Bool?
    /// The iPhone Duo's column of toolbar items: "leading", "trailing", or nil (none).
    var barColumn: String?
    /// A foldable's hinge: "closed", "partiallyOpen", "fullyOpen"; nil: none.
    var hinge: String?
    /// The screen's cameras and other occluded regions, in the window:
    /// x, y, width, height each (the Duo's outer screen has its camera).
    var occlusions: [[Double]]?
    /// The app's windows, open or hidden (iPad).
    var windowSessions: Int?
    /// The last key press the viewer's key responder saw.
    var lastPress: String?
    /// How far the details panel was pulled past its top, at most.
    var detailsDrag: String?
    /// Viewer commands run by key commands, by key presses and on key-up.
    var keyRuns: String?
    var lastViewed: String?
    /// The grid's place (screen and orientation) and its columns.
    var gridPlace: String?
    var gridColumns: Int?
    var gridDefaultColumns: Int?
    /// Photos with changes not yet confirmed on disk.
    var unsaved: Int?
    /// Close shoot's prompt ("asking", "whenSaved") and the scores it counts.
    var closePrompt: String?
    var savesLeft: Int?
    /// The open shoot is the demo; folders elsewhere with unsaved changes.
    var demo: Bool?
    var unsavedElsewhere: Int?
    /// Earlier sessions' changes listed for other folders.
    var earlierElsewhere: Int?
    /// The guided tour: "1.2" (chapter.step), "done:1" at a chapter's end.
    var demoStep: String?
    /// A TV: connected, photos on it chosen, showing PhotoX's picture.
    var tvAvailable: Bool?
    var tvOn: Bool?
    var tvPresenting: Bool?
    /// What the phone shows of its photo for the TV: x, y, width, height in
    /// unit coordinates, to 3 places ([0, 0, 1, 1] at fit); its photo.
    var tvViewport: [Double]?
    var tvViewportPhoto: String?
    /// Labs: results kept, whether a benchmark runs, the newest run's counts.
    var labsRuns: Int
    var labsOpens: Int
    var labsRunning: Bool
    var labsLastIndexed: Int?
    var labsLastLoads: Int?
    /// RAW loads tried in the newest run (decoded, failed or unsupported).
    var labsLastRAWLoads: Int?
    var labsLastError: String?
    /// Labs' card test: state, changes sent, a test waiting for Restore.
    var cardTestState: String
    var cardTestSent: Int
    var cardTestUnrestored: Int?
    /// The Export page: what it would copy, its target and the run.
    var exportPhotos: Int?
    var exportFiles: Int?
    var exportKind: String?
    var exportTarget: String?
    var exportScanning: Bool?
    var exportReading: String?
    var exportSameFolder: Bool?
    var exportExisting: Int?
    var exportIdentical: Int?
    var exportDiffering: Int?
    var exportClashes: Int?
    var exportRenamed: [String]?
    var exportSameNamed: Int?
    var exportBlocked: String?
    var exportWaiting: Bool?
    var exportReconfirm: Int?
    var exportAlertUp: Bool?
    var exportAlertsShown: Int?
    var exportState: String?
    var exportCopied: Int?
    var exportReplaced: Int?
    var exportKept: Int?
    var exportLeftOut: Int?
    var exportRemoved: Int?
    var exportUnconfirmed: Int?
    var exportSecondQuestion: String?
    var exportChecked: Int?
    var exportCheckProblems: Int?
    var exportAllThere: Bool?
    var exportRatings: [String]?
    var exportFailure: String?
    var exportDestination: String?
    var exportAlbum: String?
    var exportAlreadyInPhotos: Int?
    var exportPhotosToAdd: Int?
    var exportSentBefore: Int?
    var exportAddAgain: Bool?
    var exportAdded: Int?
    var photosFakeAdded: Int?
    /// The start screen shows snow (in season, switch on).
    var holidaySnow: Bool
    /// The holiday theme's season, by the (pinned) date.
    var holidaySeason: Bool
    /// The app icon as PhotoX last read it (nil: the usual one).
    var appIcon: String?
    /// Servers: how many are saved, and the first one's last connection
    /// ("connected", …) and whether it was encrypted.
    var servers: Int
    var serverOutcome: String?
    var serverEncrypted: Bool?
    /// The first server's last speed test: settings measured, and its plan.
    var serverSpeedSamples: Int?
    var serverPlan: String?
    /// The first saved server's name, whether it remembers its password,
    /// its pinned ID, and whether it waits for Sign In.
    var serverName: String?
    var serverRemembers: Bool?
    var serverID: String?
    var serverSignInNeeded: Bool?
    /// The open shoot is on a saved server.
    var shootOnServer: Bool

    @MainActor init(_ model: WindowModel) {
        cardTestState = switch model.cardTest.state {
        case .idle: "idle"
        case .starting: "starting"
        case .running: "running"
        case .stopped: "stopped"
        case .restoring: "restoring"
        case .restored: "restored"
        case .failed: "failed"
        }
        cardTestSent = model.cardTest.sent
        cardTestUnrestored = model.cardTest.unrestored?.entries.count
        if let export = model.export {
            exportPhotos = export.photos.count
            exportFiles = export.sidecars == nil ? nil : export.plan.files.count
            exportKind = export.kind.rawValue
            exportTarget = export.target?.lastPathComponent
            exportScanning = export.scanning
            exportReading = export.readingProgress.map { "\($0.done)/\($0.total)" }
            exportSameFolder = export.sameFolder
            exportExisting = export.check?.existingFiles
            exportIdentical = export.check?.identical.count
            exportDiffering = export.check?.differing.count
            exportClashes = export.check?.otherPhotos.count
            exportRenamed = export.naming.names.values.sorted()
            exportSameNamed = export.check?.sameNamed.count
            exportBlocked = export.blocked
            exportWaiting = export.waiting != nil
            exportReconfirm = export.reconfirm
            exportAlertUp = export.testAlertUp
            exportAlertsShown = export.testAlertsShown
            exportSecondQuestion = export.testSecondQuestion
            exportAllThere = export.allThere == .yes
            exportRatings = export.changes?.map(RatingsText.line)
            exportDestination = export.destination == .photos ? "photos" : "folder"
            exportAlbum = export.album?.title
            exportAlreadyInPhotos = export.alreadyInPhotos.count
            exportPhotosToAdd = export.photosToAdd
            exportSentBefore = export.sentBefore.count
            exportAddAgain = export.addAgain
            switch export.run {
            case .idle: exportState = "idle"
            case .copying, .adding: exportState = "running"
            case .copied(let o):
                exportState = "done"
                exportCopied = o.copied
                exportReplaced = o.replaced
                exportKept = o.kept.count
                exportLeftOut = o.leftOut.count
                exportRemoved = o.removed
                exportUnconfirmed = o.unconfirmed.count
                if case .done(let report) = o.check {
                    exportChecked = report.checked
                    exportCheckProblems = report.problems.count
                }
                exportFailure = o.failure
            case .added(let o):
                exportState = "done"
                exportAdded = o.added
                exportFailure = o.failure
            }
        }
        if TestLaunch.current.photosFake { photosFakeAdded = FakePhotos.shared.added }
        labsRuns = model.labs.contents.runs.count
        labsOpens = model.labs.contents.opens.count
        labsRunning = model.labs.running
        labsLastIndexed = model.labs.contents.runs.first?.indexed
        labsLastLoads = model.labs.contents.runs.first.map { $0.screenLoadMs.n + $0.loadFailures }
        labsLastRAWLoads = model.labs.contents.runs.first.map {
            ($0.rawScreenLoadMs?.n ?? 0) + ($0.rawFailures ?? 0) + ($0.rawUnsupported ?? 0)
        }
        labsLastError = model.labs.contents.runs.first?.error
        unsavedElsewhere = model.unsavedElsewhere.count
        earlierElsewhere = model.unsavedElsewhere.reduce(0) { $0 + $1.earlier.count }
        holidaySnow = model.app.holiday.showsSnow
        holidaySeason = model.app.holiday.inSeason
        appIcon = model.app.holiday.currentIcon
        servers = model.app.serverStore.servers.count
        serverOutcome = model.app.serverStore.servers.first?.last?.outcome.rawValue
        serverEncrypted = model.app.serverStore.servers.first?.last?.encrypted
        serverSpeedSamples = model.app.serverStore.servers.first?.speedTest?.samples.count
        serverPlan = model.app.serverStore.servers.first?.plan.label
        if let first = model.app.serverStore.servers.first {
            serverName = first.name
            serverRemembers = first.remembersPassword
            serverID = first.serverID
            serverSignInNeeded = model.app.needsSignIn(first.id)
        }
        shootOnServer = model.openFolder.map(SMBLocation.isServerURL) ?? false
        demoStep = model.tour?.stateID
        tvAvailable = model.tv.available
        tvOn = model.tv.on
        tvPresenting = model.tv.presenting
        if let viewport = model.tv.viewport {
            let r = viewport.rect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            tvViewport = [r.minX, r.minY, r.width, r.height].map { (Double($0) * 1000).rounded() / 1000 }
            tvViewportPhoto = viewport.photoID
        }
        switch model.screen {
        case .start(let message):
            screen = "start"
            self.message = message
        case .indexing(let state):
            screen = "indexing"
            folderName = state.folderName
            done = state.done
            total = state.total
        case .shoot(let shoot):
            screen = "shoot"
            folderName = shoot.folderName
            photoCount = shoot.index.photos.count
            clipCount = shoot.clips
            let stats = shoot.stats
            rated = stats.rated
            rejected = stats.rejected
            unrated = stats.unrated
            shown = shoot.shown.count
            filter = (shoot.filter.kinds.map(\.description)
                + shoot.filter.labels.map { "label:\($0?.rawValue ?? "none")" }).sorted().joined(separator: ",")
            filterDays = shoot.filter.days.map { $0?.description ?? "none" }.sorted().joined(separator: ",")
            filterBarOpen = model.filterBarOpen
            zen = model.zen
            zenPhotoOnly = model.zenPhotoOnly
            filterFolders = shoot.filter.folders.sorted().joined(separator: ",")
            sections = model.gridSections(of: shoot).map { "\($0.group?.id ?? "-"):\($0.photos.count)" }.joined(separator: ",")
            folded = model.folded.sorted().joined(separator: ",")
            lastViewed = model.lastViewed
            barColumn = model.barColumn.map { $0 == .leading ? "leading" : "trailing" }
            if let place = model.gridPlace {
                gridPlace = place.key
                gridColumns = model.gridColumns(for: place)
                gridDefaultColumns = place.defaultCount
            }
            unsaved = shoot.problems + shoot.statuses.values.count { if case .pending = $0 { return true }; return false }
            demo = model.isDemo
            closePrompt = model.closePrompt.map { if case .whenSaved = $0 { "whenSaved" } else { "asking" } }
            savesLeft = model.savesLeft
            if let viewer = model.viewer {
                viewerStem = model.shownName(viewer.current.photo)
                viewerIsClip = viewer.current.photo.clip != nil
                if let player = viewer.clipPlayer {
                    clipPlaying = player.isPlaying
                    clipPosition = (player.position * 100).rounded() / 100
                    clipShowsFull = player.showsFull
                    clipSound = !player.isMuted
                    clipFocus = player.focus?.focusFrame != nil
                }
                let place = viewer.shownPlace
                viewerShownPosition = place.position + (place.isShown ? 1 : 0)
                viewerIsShown = place.isShown
                viewerZoomPercent = viewer.zoom > 0 ? Int((viewer.zoom * 100).rounded()) : nil
                viewerShowsRAW = viewer.showsRAW
                viewerWantsRAW = viewer.variant == .raw
                let af = viewer.current.metadata.flatMap(AFOverlay.init(metadata:))
                viewerAFPoints = af?.points.count ?? 0
                viewerAFFrame = af?.focusFrame != nil
                showAFOverlay = model.settings.showAFOverlay
                showFilmstrip = model.settings.showFilmstrip
                showExposurePill = model.settings.showExposurePill
                detailsOpen = model.detailsOpen
                lastPress = KeyResponderView.lastPress
                detailsDrag = DetailsPanel.lowestOffset.map { "lowest offset \(Int($0))" }
                keyRuns = "command \(KeyResponderView.commandRuns) press \(KeyResponderView.pressRuns) fallback \(KeyResponderView.fallbacks)"
            }
        }
    }

    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? "{}"
    }
}

/// Present only when launched with `-PhotoXUITest YES`.
struct TestSnapshotView: View {
    @Environment(WindowModel.self) private var model
    @State private var hinge: String?
    @State private var occlusions: [[Double]]?
    /// Read when a window comes to the front or closes: not model state.
    @State private var windowSessions = 0

    var body: some View {
        if TestLaunch.current.uiTest {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("test.snapshot")
                .accessibilityValue(json)
                .allowsHitTesting(false)
                .background(HingeReader { hinge = $0 })
                .background(OcclusionReader { occlusions = $0 })
                .onAppear(perform: readWindows)
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in readWindows() }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { _ in readWindows() }
        }
    }

    private var json: String {
        var snapshot = TestSnapshot(model)
        snapshot.hinge = hinge
        snapshot.occlusions = occlusions
        snapshot.windowSessions = windowSessions
        return snapshot.json
    }

    private func readWindows() {
        windowSessions = UIApplication.shared.openSessions.count
    }
}

/// The window's occluded regions from UIKit: read when the probe joins a
/// window and when the size classes change (a fold or a turn), then again a
/// few times over the next seconds while it reads none, as the screen
/// settles (the closed Duo can report its camera late). No repeating timer:
/// UI tests wait for the app to be idle.
private struct OcclusionReader: UIViewRepresentable {
    let report: ([[Double]]?) -> Void

    func makeUIView(context: Context) -> Probe { Probe(report: report) }
    func updateUIView(_ probe: Probe, context: Context) { probe.report = report }

    final class Probe: UIView {
        var report: ([[Double]]?) -> Void
        private var last: [[Double]]?

        init(report: @escaping ([[Double]]?) -> Void) {
            self.report = report
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (probe: Probe, _) in
                probe.readSoon()
            }
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            readSoon()
        }

        private func readSoon() {
            read()
            Task { [weak self] in
                for delay in [0.5, 1, 1, 2, 2] {
                    try? await Task.sleep(for: .seconds(delay))
                    guard let self else { return }
                    self.read()
                    if self.last?.isEmpty == false { return }
                }
            }
        }

        private func read() {
            guard let window else { return }
            let now = window.reservedRegions(kind: .occlusion).map {
                [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height].map { Double(($0 * 10).rounded() / 10) }
            }
            guard now != last else { return }
            last = now
            report(now)
        }
    }
}

/// The hinge's status from UIKit, which reports it once the interaction is
/// in a window (and again on every change). Added when the probe joins a
/// window: added before, its first report can be "no hinge".
private struct HingeReader: UIViewRepresentable {
    let report: (String?) -> Void

    func makeUIView(context: Context) -> Probe { Probe(report: report) }
    func updateUIView(_ probe: Probe, context: Context) { probe.report = report }

    final class Probe: UIView {
        var report: (String?) -> Void
        private var interaction: UIHingeInteraction?

        init(report: @escaping (String?) -> Void) {
            self.report = report
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let interaction { removeInteraction(interaction) }
            interaction = nil
            guard window != nil else { return }
            let added = UIHingeInteraction { [weak self] _, update in
                let status: String? = switch update.hinge?.status {
                case .closed?: "closed"
                case .partiallyOpen?: "partiallyOpen"
                case .fullyOpen?: "fullyOpen"
                default: nil
                }
                self?.report(status)
            }
            addInteraction(added)
            interaction = added
        }
    }
}
#endif
