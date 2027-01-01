import Foundation
import Observation
import PhotoXFiles
import PhotoXLabs
import SwiftUI
import UIKit

/// Labs: benchmarks and checks for cards, drives, shares and devices. The
/// read-only part never writes next to the photos; the Dangerous card test
/// (`CardTestModel`) writes only existing sidecars, through the app's queue.
/// Results stay in the app's own container.
@MainActor @Observable
final class LabsModel {
    enum Entry: Identifiable, Equatable {
        case run(BenchmarkResult)
        case open(OpenRecord)

        var id: UUID {
            switch self {
            case .run(let r): r.id
            case .open(let o): o.id
            }
        }

        var date: Date {
            switch self {
            case .run(let r): r.date
            case .open(let o): o.date
            }
        }
    }

    private let history: LabsHistory
    private(set) var contents: LabsHistory.Contents
    /// The running benchmark's step; nil when none runs.
    private(set) var phase: Benchmark.Phase?
    private(set) var running = false
    /// The last folder check: folder name and what it found.
    private(set) var lastCheck: (folderName: String, result: VolumeCheck)?
    /// The last listing check's report (or why it failed); nil before one.
    private(set) var lastListing: String?
    private(set) var listingSuspicious = false
    private(set) var checkingListing = false
    private(set) var readingCard = false
    /// Folders read since launch (opened as a shoot or benchmarked): a later
    /// run there counts as a repeat, since some reads may come from memory.
    private var readThisLaunch: Set<String> = []
    private var task: Task<Void, Never>?

    init(historyURL: URL?) {
        history = LabsHistory(url: historyURL)
        contents = history.current
    }

    static var defaultHistoryURL: URL {
        URL.applicationSupportDirectory.appending(path: "PhotoX/labs.json")
    }

    var entries: [Entry] {
        (contents.runs.map(Entry.run) + contents.opens.map(Entry.open)).sorted { $0.date > $1.date }
    }

    func wasRead(_ folder: URL) -> Bool { readThisLaunch.contains(folder.folderKey) }

    /// A real folder open finished: its time is the cold number.
    func recordOpen(_ folder: URL, location: FolderLocation, photos: Int, seconds: Double, thermalStart: String) {
        let first = !wasRead(folder)
        readThisLaunch.insert(folder.folderKey)
        history.add(OpenRecord(date: Date(), context: Self.context(folder, location), photos: photos, seconds: seconds,
                               firstThisLaunch: first, thermalStart: thermalStart, thermalEnd: Benchmark.thermalState()))
        contents = history.current
    }

    /// Runs the benchmark on `folder`. `scoped`: the folder came from the
    /// picker for Labs alone, so Labs holds its access while it reads.
    func run(_ folder: URL, scoped: Bool, screenPixels: Int) {
        guard !running else { return }
        running = true
        phase = .indexing(done: 0, total: 0)
        let location = FolderLocation.of(folder)
        let context = Self.context(folder, location)
        let repeatRun = wasRead(folder)
        readThisLaunch.insert(folder.folderKey)
        task = Task {
            let access = scoped && folder.startAccessingSecurityScopedResource()
            let work = Task.detached(priority: .userInitiated) {
                await Benchmark.run(folder, using: LocalFileSystem(uncachedReads: true), context: context,
                                    repeatRun: repeatRun, screenPixels: screenPixels,
                                    progress: { phase in Task { @MainActor in self.show(phase) } })
            }
            // Stop cancels this task; the detached run has to hear it too.
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if access { folder.stopAccessingSecurityScopedResource() }
            history.add(result)
            contents = history.current
            running = false
            phase = nil
        }
    }

    private func show(_ phase: Benchmark.Phase) {
        if running { self.phase = phase }
    }

    func stop() { task?.cancel() }

    /// Compares the folder's volume with the last time a folder of this name
    /// was opened or checked (a card replugged, a share reconnected).
    func check(_ folder: URL, scoped: Bool) {
        // Read off the main thread: a stalled share mustn't freeze the screen.
        Task {
            let identity = await BlockingIO.run { () -> VolumeIdentity? in
                let access = scoped && folder.startAccessingSecurityScopedResource()
                defer { if access { folder.stopAccessingSecurityScopedResource() } }
                return try? LocalFileSystem().volumeIdentity(of: folder)
            }
            lastCheck = (FolderName.of(folder), history.checkVolume(folderName: folder.lastPathComponent, identity: identity))
        }
    }

    /// Lists the folder several ways and compares (`ListingCheck`): counts
    /// only, nothing read or written.
    func checkListing(_ folder: URL, scoped: Bool) {
        guard !checkingListing else { return }
        checkingListing = true
        lastListing = nil
        Task {
            let access = scoped && folder.startAccessingSecurityScopedResource()
            let result = await Task.detached(priority: .userInitiated) { ListingCheck.run(folder) }.value
            if access { folder.stopAccessingSecurityScopedResource() }
            switch result {
            case .success(let report):
                lastListing = "“\(FolderName.of(folder))”\n" + report.text
                listingSuspicious = report.suspicious
            case .failure(let error):
                lastListing = "Couldn’t list “\(FolderName.of(folder))”: \(String(cString: strerror(error.code)))."
                listingSuspicious = true
            }
            checkingListing = false
        }
    }

    /// The card check: what the card `folder` is on says about itself, kept
    /// to compare with later readings (`CardReading`).
    func readCard(_ folder: URL, label: String, scoped: Bool) {
        guard !readingCard else { return }
        readingCard = true
        Task {
            let reading = await BlockingIO.run { () -> CardReading in
                let access = scoped && folder.startAccessingSecurityScopedResource()
                defer { if access { folder.stopAccessingSecurityScopedResource() } }
                return CardReading.read(folder, label: label)
            }
            history.add(reading)
            contents = history.current
            readingCard = false
        }
    }

    func clearCards() {
        history.clearCards()
        contents = history.current
    }

    func clear() {
        history.clear()
        contents = history.current
        lastCheck = nil
    }

    /// PhotoX windows open now (nil when just one).
    static var windowCount: Int? {
        let count = UIApplication.shared.connectedScenes.count { $0.session.role == .windowApplication }
        return count > 1 ? count : nil
    }

    static func context(_ folder: URL, _ location: FolderLocation) -> LabsContext {
        LabsContext(device: DeviceModel.identifier, system: UIDevice.current.systemVersion,
                    location: location.kind.rawValue, folderName: FolderName.of(folder),
                    volumeName: location.volumeName, windows: windowCount)
    }
}

/// The hardware model identifier (`iPhone18,2`), never the device's name,
/// which is personal.
enum DeviceModel {
    static var identifier: String {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"].map { "\($0) (Simulator)" } ?? "Simulator"
        #else
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
    }
}

/// Settings → Labs, or Labs from the start screen's version. `shootFolder`: the open
/// shoot's folder (Labs from Settings); nil: pick a folder just for Labs.
struct LabsView: View {
    @Environment(WindowModel.self) private var app
    @Environment(\.displayScale) private var displayScale
    var shootFolder: URL?
    @State private var picked: URL?
    @State private var picking = false
    @State private var includeNames = false
    @State private var confirmClear = false
    @State private var confirmCardTest = false
    @State private var confirmForget = false
    @State private var cardLabel = ""
    @State private var confirmClearCards = false

    private var labs: LabsModel { app.labs }
    private var cardTest: CardTestModel { app.cardTest }
    private var folder: URL? { shootFolder ?? picked }

    var body: some View {
        Form {
            folderSection
            readOnlySection
            cardSection
            // A saved test stays restorable even where Start is hidden.
            if cardTest.allowed || cardTest.unrestored != nil || cardTest.unreadable { dangerousSection }
            resultsSection
        }
        .navigationTitle("Labs")
        .task { await cardTest.checkAllowed() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { picked = url }
        }
        #if DEBUG
        .task {
            if shootFolder == nil, picked == nil, let url = TestLaunch.labsFolder() { picked = url }
        }
        #endif
    }

    private var folderSection: some View {
        Section {
            if let folder {
                let location = FolderLocation.of(folder)
                HStack {
                    Image(systemName: LocationChip.symbol(location.kind))
                    VStack(alignment: .leading) {
                        Text(FolderName.of(folder)).fontWeight(.semibold)
                        Text(LocationChip.label(location.kind)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("labs.folder")
            }
            if shootFolder == nil {
                Button(folder == nil ? "Choose a folder…" : "Choose another folder…", systemImage: "folder") { picking = true }
                    .disabled(labs.running)
                    .accessibilityIdentifier("labs.chooseFolder")
            }
        } header: {
            Text("Folder")
        } footer: {
            Text(shootFolder == nil
                ? "Labs reads this folder without opening it as a shoot, so the numbers are close to a fresh card."
                : "The open shoot. It was read when it opened, so runs here count as repeats; for fresh numbers, close it and tap the version on the start screen, then Labs.")
        }
    }

    private var readOnlySection: some View {
        Section {
            if labs.running {
                HStack {
                    ProgressView()
                    Text(phaseText).monospacedDigit()
                        .accessibilityIdentifier("labs.progress")
                    Spacer()
                    Button("Stop", role: .cancel) { labs.stop() }
                        .accessibilityIdentifier("labs.stop")
                }
            } else {
                Button("Run benchmark", systemImage: "speedometer") {
                    if let folder { labs.run(folder, scoped: shootFolder == nil, screenPixels: screenPixels) }
                }
                .disabled(folder == nil || labs.checkingListing)
                .accessibilityIdentifier("labs.run")
            }
            Button("Check folder location", systemImage: "externaldrive.badge.checkmark") {
                if let folder { labs.check(folder, scoped: shootFolder == nil) }
            }
            .disabled(folder == nil || labs.running)
            .accessibilityIdentifier("labs.check")
            if let check = labs.lastCheck {
                Text(checkText(check))
                    .font(.callout)
                    .foregroundStyle(check.result == .changed ? .orange : .secondary)
                    .accessibilityIdentifier("labs.checkResult")
            }
            if labs.checkingListing {
                HStack {
                    ProgressView()
                    Text("Listing the folder…")
                }
            } else {
                Button("Check folder listing", systemImage: "list.bullet.rectangle") {
                    if let folder { labs.checkListing(folder, scoped: shootFolder == nil) }
                }
                .disabled(folder == nil || labs.running)
                .accessibilityIdentifier("labs.listing")
            }
            if let listing = labs.lastListing {
                Text(listing)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(labs.listingSuspicious ? .orange : .secondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("labs.listingResult")
            }
        } header: {
            Text("Read-only")
        } footer: {
            Text("""
                Benchmark: indexes the whole folder as opening it would, loads a few photos as the viewer does, \
                times whole-file reads, then indexes up to \(Benchmark.compareCount) photos again with different \
                numbers read at a time. Folder location: whether the card, drive or share looks the same as \
                the last time a folder of this name was opened or checked (try it after replugging). \
                Folder listing: lists the folder a few times and checks that every file shows up each time \
                (photos shown as RAW only although their HIF/JPG is there); counts only, no photo names. \
                All three only read; nothing is written on the card, drive or share.
                """)
        }
    }

    /// TestFlight and Debug builds only (`LabsGate`).
    private var dangerousSection: some View {
        Section {
            if shootFolder == nil {
                if cardTest.unrestored != nil || cardTest.unreadable {
                    unrestoredNotice
                } else {
                    Text("The card test runs on an open shoot: open a folder on a spare card or share, then Settings → Labs.")
                        .foregroundStyle(.secondary)
                }
            } else {
                cardTestControls
            }
        } header: {
            Text("Dangerous")
        } footer: {
            Text("""
                Card test: changes the star rating of up to \(CardTest.photoCount) photos that already have a \
                sidecar, about four times a second, the way your taps do. Pull the card, replug it, swap cards or \
                drop the share while it runs, then reopen the folder and tap Restore to put every rating back. \
                Until then those photos can’t be rated. Only their sidecars are written; the photos never are. Restore brings back the ratings, not the \
                files byte for byte (each sidecar keeps a new modification date). Use a spare card or a copy of a shoot.
                """)
        }
    }

    @ViewBuilder private var cardTestControls: some View {
        if case .shoot(let shoot) = app.screen {
            let picks = cardTest.candidates(shoot)
            if cardTest.state == .running {
                HStack {
                    ProgressView()
                    Text("Changing ratings: \(cardTest.sent) changes sent").monospacedDigit()
                        .accessibilityIdentifier("labs.cardTest.progress")
                    Spacer()
                    Button("Stop", role: .cancel) { cardTest.stop() }
                        .accessibilityIdentifier("labs.cardTest.stop")
                }
            } else if cardTest.allowed {
                Button("Start card test", systemImage: "sdcard") { confirmCardTest = true }
                    .disabled(cardTest.blocked(app) != nil || cardTest.busy || labs.running)
                    .accessibilityIdentifier("labs.cardTest.start")
                    .confirmationDialog("Change the ratings of these sidecars?", isPresented: $confirmCardTest,
                                        titleVisibility: .visible) {
                        Button("Start card test", role: .destructive) { Task { await cardTest.start(app) } }
                            .accessibilityIdentifier("labs.cardTest.confirm")
                    } message: {
                        Text(picks.map(\.photo.sidecarName).joined(separator: ", ")
                            + ": star ratings change until you stop. Restore puts them back.")
                    }
            }
            if cardTest.allowed, let reason = cardTest.blocked(app), cardTest.state != .running {
                Text(reason).font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("labs.cardTest.blocked")
            }
            if let status = cardTestStatus {
                Text(status).font(.callout)
                    .foregroundStyle(isRestored ? Color.secondary : Color.orange)
                    .accessibilityIdentifier("labs.cardTest.status")
            }
            if cardTest.unrestored != nil {
                if cardTest.isTested(shoot) {
                    Button("Restore ratings", systemImage: "arrow.uturn.backward") { Task { await cardTest.restore(app) } }
                        .disabled(cardTest.state == .restoring || cardTest.state == .starting)
                        .accessibilityIdentifier("labs.cardTest.restore")
                } else {
                    unrestoredNotice
                }
            } else if cardTest.unreadable {
                unrestoredNotice
            }
        }
    }

    private var isRestored: Bool {
        if case .restored = cardTest.state { true } else { false }
    }

    private var cardTestStatus: String? {
        switch cardTest.state {
        case .idle, .starting, .running: nil
        case .stopped(let why): "Stopped after \(cardTest.sent) changes. \(why)"
        case .restoring: "Putting ratings back…"
        case .restored(let n): "All \(n) ratings are back."
        case .failed(let why): why
        }
    }

    /// A test whose ratings aren't back (or can't be read), seen from
    /// another folder or the start screen.
    @ViewBuilder private var unrestoredNotice: some View {
        Group {
            if let record = cardTest.unrestored {
                Text("A card test on “\(FolderName.of(name: record.folderName))” changed \(record.entries.count) ratings that aren’t back yet. Open that folder, then Settings → Labs → Restore ratings.")
            } else {
                Text("The last card test’s saved ratings can’t be read right now.")
            }
        }
        .font(.callout)
        .foregroundStyle(.orange)
        .accessibilityIdentifier("labs.cardTest.unrestored")
        if cardTest.unreadable {
            Button("Try reading it again", systemImage: "arrow.clockwise") { cardTest.readSavedAgain() }
                .disabled(cardTest.busy)
                .accessibilityIdentifier("labs.cardTest.readAgain")
        }
        Button("Forget the test", systemImage: "xmark.circle", role: .destructive) { confirmForget = true }
            .disabled(cardTest.busy)
            .accessibilityIdentifier("labs.cardTest.forget")
            .confirmationDialog("Forget the card test?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { Task { await cardTest.forget() } }
            } message: {
                Text("Its photos keep the ratings the test left, and can be rated again; PhotoX won’t put the old ratings back.")
            }
    }

    /// What a card says about itself, before and after a format.
    private var cardSection: some View {
        let cards = labs.contents.cards ?? []
        return Section {
            TextField("What you call this card, such as A", text: $cardLabel)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .accessibilityIdentifier("labs.card.label")
            Button("Read this card", systemImage: "sdcard") {
                if let folder { labs.readCard(folder, label: cardLabel, scoped: shootFolder == nil) }
            }
            .disabled(folder == nil || labs.readingCard || labs.running)
            .accessibilityIdentifier("labs.card.read")
            if let newest = cards.first {
                Text(newest.summary(Array(cards.dropFirst())))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("labs.card.summary")
            }
            ForEach(Array(cards.prefix(20).enumerated()), id: \.element.id) { i, card in
                NavigationLink {
                    CardReadingView(card: card, earlier: Array(cards.dropFirst(i + 1)))
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.title).fontWeight(.medium)
                        Text(card.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .accessibilityIdentifier("labs.card.\(i)")
            }
            if !cards.isEmpty {
                ShareLink(item: cards.map(\.text).joined(separator: "\n\n")) { Label("Share card readings", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("labs.card.share")
                Button("Clear card readings", systemImage: "trash", role: .destructive) { confirmClearCards = true }
                    .accessibilityIdentifier("labs.card.clear")
                    .confirmationDialog("Clear all card readings on this device?", isPresented: $confirmClearCards, titleVisibility: .visible) {
                        Button("Clear card readings", role: .destructive) { labs.clearCards() }
                    }
            }
        } header: {
            Text("Card check")
        } footer: {
            Text("To see what stays when the camera formats a card: choose the card itself as the folder, read it, format it in the camera, record a photo and a short video, then read it again under the same name. Formatting erases everything on a card: use a spare one, or copy it first. Only reads; nothing is written on the card. Readings stay on this device. Shared text includes the card’s IDs, and the camera’s ID for it.")
        }
    }

    private var resultsSection: some View {
        Section {
            if labs.entries.isEmpty {
                Text("No results yet. Every folder you open adds its opening time here too.")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(labs.entries.prefix(30).enumerated()), id: \.element.id) { i, entry in
                NavigationLink {
                    LabsResultView(entry: entry)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(entry)).fontWeight(.medium)
                        Text(subtitle(entry)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .accessibilityIdentifier("labs.result.\(i)")
            }
            if !labs.entries.isEmpty {
                Toggle("Include folder and volume names", isOn: $includeNames)
                    .accessibilityIdentifier("labs.includeNames")
                ShareLink(item: LabsReport.text(labs.contents, includeNames: includeNames)) {
                    Label("Share all results", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("labs.share")
                Button("Clear results", systemImage: "trash", role: .destructive) { confirmClear = true }
                    .disabled(labs.running)
                    .accessibilityIdentifier("labs.clear")
                    .confirmationDialog("Clear all Labs results on this device?", isPresented: $confirmClear,
                                        titleVisibility: .visible) {
                        Button("Clear results", role: .destructive) { labs.clear() }
                    } message: {
                        Text("Card readings stay.")
                    }
            }
        } header: {
            Text("Results")
        } footer: {
            Text("Kept on this device. Shared text has the device model, iOS version, location kind and timings; folder and volume names only if you include them.")
        }
    }

    /// The viewer's screen-size decode: the window's long side in pixels.
    private var screenPixels: Int {
        let bounds = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds }.first
            ?? CGRect(x: 0, y: 0, width: 1000, height: 1000)
        return Int(max(bounds.width, bounds.height) * displayScale)
    }

    private var phaseText: String {
        switch labs.phase {
        case .indexing(let done, let total)?: total > 0 ? "Indexing \(done.formatted()) / \(total.formatted())" : "Listing…"
        case .loading(let done, let total)?: "Loading photos \(done + 1) / \(total)"
        case .decodingRAW(let done, let total)?: "Decoding RAW \(done + 1) / \(total)"
        case .reading(let done, let total)?: "Reading files \(done + 1) / \(total)"
        case .comparing(let inFlight, let done, let total)?:
            "Indexing again, \(inFlight) at a time: \(done.formatted()) / \(total.formatted())"
        case nil: ""
        }
    }

    private func checkText(_ check: (folderName: String, result: VolumeCheck)) -> String {
        switch check.result {
        case .first: "“\(check.folderName)”: first check, remembered for next time."
        case .same: "“\(check.folderName)”: same card, drive or share as last time."
        case .changed: "“\(check.folderName)”: looks like a different card, drive or share than last time."
        case .unknown: "“\(check.folderName)”: this location doesn’t say which volume it is."
        }
    }

    private func title(_ entry: LabsModel.Entry) -> String {
        switch entry {
        case .run(let r): "Benchmark · " + LabsReport.locationName(r.context.location) + (r.stopped ? " · stopped" : "")
        case .open(let o): "Folder open · " + LabsReport.locationName(o.context.location)
        }
    }

    private func subtitle(_ entry: LabsModel.Entry) -> String {
        let date = entry.date.formatted(date: .abbreviated, time: .shortened)
        switch entry {
        case .run(let r):
            if let error = r.error { return "\(date) · \(error)" }
            return "\(date) · \(r.indexed.formatted()) photos · \(Int(r.photosPerSecond.rounded())) photos/s"
                + (r.rawReadMBps.n > 0 ? " · RAW \(Int(r.rawReadMBps.p50.rounded())) MB/s" : "")
        case .open(let o):
            return "\(date) · \(o.photos.formatted()) photos in \(String(format: "%.1f", o.seconds)) s"
                + (o.firstThisLaunch ? "" : " · repeat")
        }
    }
}

/// One card reading, and how it compares with earlier ones.
struct CardReadingView: View {
    var card: CardReading
    var earlier: [CardReading]

    var body: some View {
        Form {
            Section {
                ForEach(card.fields) { field in
                    LabeledContent(field.name) { Text(field.value ?? "–").textSelection(.enabled) }
                }
            }
            Section("Compared with earlier readings") {
                Text(card.summary(earlier)).textSelection(.enabled).accessibilityIdentifier("labs.card.compared")
            }
            Section { ShareLink(item: card.text) { Label("Share", systemImage: "square.and.arrow.up") } }
        }
        .navigationTitle(card.title)
    }
}

/// One result as text, to read or share.
struct LabsResultView: View {
    var entry: LabsModel.Entry
    @State private var includeNames = false

    private var text: String {
        switch entry {
        case .run(let r): LabsReport.text(r, includeNames: includeNames)
        case .open(let o): LabsReport.text(o, includeNames: includeNames)
        }
    }

    var body: some View {
        Form {
            Section {
                Text(text)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("labs.resultText")
            }
            Section {
                Toggle("Include folder and volume names", isOn: $includeNames)
                ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
        .navigationTitle("Result")
    }
}
