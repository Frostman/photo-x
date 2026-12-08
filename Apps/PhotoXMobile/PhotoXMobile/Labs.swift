import Foundation
import Observation
import PhotoXFiles
import PhotoXLabs
import SwiftUI
import UIKit

/// Labs: benchmarks and checks for cards, drives, shares and devices.
/// Read-only for now; nothing here writes next to the photos. Results stay
/// in the app's own container.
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

    func wasRead(_ folder: URL) -> Bool { readThisLaunch.contains(folder.standardizedFileURL.path) }

    /// A real folder open finished: its time is the cold number.
    func recordOpen(_ folder: URL, location: FolderLocation, photos: Int, seconds: Double, thermalStart: String) {
        let first = !wasRead(folder)
        readThisLaunch.insert(folder.standardizedFileURL.path)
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
        readThisLaunch.insert(folder.standardizedFileURL.path)
        task = Task {
            let access = scoped && folder.startAccessingSecurityScopedResource()
            let result = await Task.detached(priority: .userInitiated) {
                await Benchmark.run(folder, using: LocalFileSystem(uncachedReads: true), context: context,
                                    repeatRun: repeatRun, screenPixels: screenPixels,
                                    progress: { phase in Task { @MainActor in self.show(phase) } })
            }.value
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
        let access = scoped && folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let identity = try? LocalFileSystem().volumeIdentity(of: folder)
        lastCheck = (folder.lastPathComponent, history.checkVolume(folderName: folder.lastPathComponent, identity: identity))
    }

    func clear() {
        history.clear()
        contents = history.current
        lastCheck = nil
    }

    static func context(_ folder: URL, _ location: FolderLocation) -> LabsContext {
        LabsContext(device: DeviceModel.identifier, system: UIDevice.current.systemVersion,
                    location: location.kind.rawValue, folderName: folder.lastPathComponent,
                    volumeName: location.volumeName)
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

/// Settings → Labs, or Labs on the start screen. `shootFolder`: the open
/// shoot's folder (Labs from Settings); nil: pick a folder just for Labs.
struct LabsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var displayScale
    var shootFolder: URL?
    @State private var picked: URL?
    @State private var picking = false
    @State private var includeNames = false
    @State private var confirmClear = false

    private var labs: LabsModel { app.labs }
    private var folder: URL? { shootFolder ?? picked }

    var body: some View {
        Form {
            folderSection
            readOnlySection
            resultsSection
        }
        .navigationTitle("Labs")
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
                        Text(folder.lastPathComponent).fontWeight(.semibold)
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
                : "The open shoot. It was read when it opened, so runs here count as repeats; for fresh numbers, use Labs on the start screen.")
        }
    }

    private var readOnlySection: some View {
        Section {
            if labs.running {
                HStack {
                    ProgressView()
                    Text(phaseText).monospacedDigit()
                    Spacer()
                    Button("Stop", role: .cancel) { labs.stop() }
                        .accessibilityIdentifier("labs.stop")
                }
                .accessibilityIdentifier("labs.progress")
            } else {
                Button("Run benchmark", systemImage: "speedometer") {
                    if let folder { labs.run(folder, scoped: shootFolder == nil, screenPixels: screenPixels) }
                }
                .disabled(folder == nil)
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
        } header: {
            Text("Read-only")
        } footer: {
            Text("""
                Benchmark: indexes the whole folder as opening it would, loads a few photos as the viewer does, \
                times whole-file reads, then indexes up to \(Benchmark.compareCount) photos again with different \
                numbers read at a time. Folder location: whether the card, drive or share looks the same as \
                the last time a folder of this name was opened or checked (try it after replugging). \
                Both only read; nothing is written on the card, drive or share.
                """)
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
