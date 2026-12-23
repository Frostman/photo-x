import PhotoXFiles
import PhotoXSMB
import SwiftUI

enum SpeedFormat {
    /// "112 MB/s".
    static func mbps(_ value: Double) -> String { "\(Int(value.rounded())) MB/s" }
}

/// Server → Test Speed… (SV12): what the test does, the last result, and an
/// earlier test's files to remove first, if any.
struct ServerSpeedTestView: View {
    let app: AppModel
    let id: UUID
    @Binding var path: [ServersRoute]
    @State private var leftover: SpeedTestRecord?
    @State private var foreign: [String] = []
    @State private var cleanupNote: String?

    var body: some View {
        let server = app.serverStore.server(id)
        let busy = app.speedTestsRunning.contains(id)
        List {
            Section {
                Text("PhotoX writes 48 MB of test files with each read and write setting and reads them back, three rounds (about a minute on Wi-Fi). It works inside a folder of its own (photox-speed-…) in an empty folder you pick, and removes exactly what it made.")
                    .font(.callout)
            }
            if let leftover {
                Section {
                    Text("An earlier test didn’t finish removing its files. They’re in \(ServerSpeedTest.prefix)\(leftover.run), in “\(leftover.folder.split(separator: "/").last.map(String.init) ?? leftover.folder)” on \(leftover.share).")
                        .accessibilityIdentifier("servers.speed.leftover")
                    Button(busy ? "Removing…" : "Remove Them") { removeLeftover(leftover) }
                        .disabled(busy)
                        .accessibilityIdentifier("servers.speed.removeLeftover")
                    if let cleanupNote { Text(cleanupNote).foregroundStyle(.red) }
                    if !foreign.isEmpty {
                        // Only its own folder is left, holding something else:
                        // that stays (PhotoX never removes what it didn't make).
                        Text("Its folder also holds \(foreign.joined(separator: ", ")), which PhotoX didn’t make and leaves alone. Remove those on the server, or forget this test and leave the folder there.")
                            .accessibilityIdentifier("servers.speed.foreign")
                        Button("Forget This Test", role: .destructive) {
                            app.speedTestStore(id).clear()
                            self.leftover = nil
                            foreign = []
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("servers.speed.forgetLeftover")
                    }
                }
            } else {
                Section {
                    Button("Choose an Empty Folder…") { path.append(.speedShares(id)) }
                        .disabled(busy)
                        .accessibilityIdentifier("servers.speed.choose")
                } footer: {
                    Text(busy ? "A speed test is running on this server." : "Not a shared folder’s top level, and nothing in it (hidden files count): New Folder makes one.")
                }
            }
            if let server, let test = server.speedTest {
                Section {
                    SpeedResultTable(result: test, current: server.plan)
                } header: {
                    Text("Last test · \(test.date.formatted(date: .abbreviated, time: .shortened))")
                }
            }
        }
        .navigationTitle("Test Speed")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { leftover = app.speedTestStore(id).load() }
    }

    private func removeLeftover(_ record: SpeedTestRecord) {
        guard !app.speedTestsRunning.contains(id) else { return }
        cleanupNote = nil
        let store = app.speedTestStore(id)
        switch app.speedTestPool(id, share: record.share) {
        case .failure(let problem):
            cleanupNote = problem.message
        case .success(let pool):
            app.speedTestsRunning.insert(id)
            Task {
                let cleanup = await BlockingIO.run {
                    defer { pool.disconnect() }
                    return ServerSpeedTest.cleanUp(record, pool: pool, store: store)
                }
                app.speedTestsRunning.remove(id)
                if let failure = cleanup.failure { app.browsingFailed(id, failure) }
                leftover = store.load()
                foreign = cleanup.foreign
                if !cleanup.leftOver.isEmpty, cleanup.foreign.isEmpty {
                    cleanupNote = "Couldn’t remove \(cleanup.leftOver.count == 1 ? "1 item" : "\(cleanup.leftOver.count) items")"
                        + (cleanup.failure.map { ": \(SpeedTestWords.explain($0))" } ?? ". Try again later.")
                }
            }
        }
    }
}

/// The test in the folder picked: progress with Stop, then the results
/// (remembered at once), Use (the fastest) or Keep Current.
struct ServerSpeedRunView: View {
    let app: AppModel
    let id: UUID
    let place: SMBPlace
    @Binding var path: [ServersRoute]
    @State private var phase: ServerSpeedTest.Phase?
    @State private var test: ServerSpeedTest?
    @State private var outcome: ServerSpeedTest.Outcome?
    @State private var started = false
    @State private var stopping = false
    @State private var cleaning = false
    @State private var cleanupNote: String?
    @State private var background = SpeedTestBackground()

    var body: some View {
        let server = app.serverStore.server(id)
        let running = outcome == nil
        List {
            if running {
                Section {
                    HStack {
                        ProgressView()
                        Text(stopping ? "Stopping, then removing the test files…" : progressWords)
                            .accessibilityIdentifier("servers.speed.progress")
                    }
                    Button(stopping ? "Stopping…" : "Stop", role: .destructive) {
                        stopping = true
                        test?.stop()
                    }
                    .disabled(test == nil || stopping)
                    .accessibilityIdentifier("servers.speed.stop")
                } footer: {
                    Text("In “\(place.name)” on \(server?.title ?? ""). Stop removes the test files before it closes.")
                }
            }
            if let outcome {
                if let error = outcome.error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("servers.speed.error")
                    }
                } else if outcome.stopped {
                    Section {
                        Text(outcome.leftOver.isEmpty ? "Stopped. Its files are removed; no setting changed." : "Stopped. No setting changed.")
                            .accessibilityIdentifier("servers.speed.stopped")
                    }
                }
                cleanupSection(outcome)
                if let result = outcome.result, let server {
                    Section {
                        SpeedResultTable(result: result, current: server.plan)
                    } header: {
                        Text("MB/s · middle of three rounds")
                    } footer: {
                        Text("Fastest: the best read speed (culling is mostly reading); writes break a tie. The result is remembered.")
                    }
                    decision(result, server)
                }
            }
        }
        .navigationTitle("Test Speed")
        .navigationBarTitleDisplayMode(.inline)
        // Stop is the way out while it runs (it cleans up first).
        .navigationBarBackButtonHidden(running)
        .interactiveDismissDisabled(running)
        .task {
            guard !started else { return }
            started = true
            await start()
        }
        .onDisappear { test?.stop() }
    }

    private var progressWords: String {
        switch phase {
        case nil, .checking: "Checking the folder…"
        case .round(let round, let of, let plan, let step):
            "Round \(round) of \(of) · \(plan.label) · \(step == .writing ? "writing" : "reading")"
        case .cleaning: "Removing the test files…"
        }
    }

    @ViewBuilder private func cleanupSection(_ outcome: ServerSpeedTest.Outcome) -> some View {
        if !outcome.leftOver.isEmpty || !outcome.foreign.isEmpty {
            Section {
                if !outcome.leftOver.isEmpty {
                    let files = outcome.leftOver.count
                    Text("Couldn’t remove \(files == 1 ? "1 test item" : "\(files) test items"). They’re in \(ServerSpeedTest.prefix)… in “\(place.name)” on the server; Test Speed… offers to remove them later.")
                        .accessibilityIdentifier("servers.speed.leftOver")
                    Button(cleaning ? "Removing…" : "Try Again") { retryCleanup() }
                        .disabled(cleaning)
                    if let cleanupNote { Text(cleanupNote).foregroundStyle(.red) }
                }
                if !outcome.foreign.isEmpty {
                    Text("Left alone: \(outcome.foreign.count == 1 ? "1 item" : "\(outcome.foreign.count) items") PhotoX didn’t make, in its test folder: \(outcome.foreign.joined(separator: ", ")).")
                }
            }
        }
    }

    @ViewBuilder private func decision(_ result: SpeedTestResult, _ server: SavedServer) -> some View {
        Section {
            if let fastest = result.fastest, fastest != server.plan {
                Button("Use \(fastest.label)") {
                    app.useSpeedPlan(id, fastest)
                    close()
                }
                .accessibilityIdentifier("servers.speed.use")
                Button("Keep \(server.plan.label)") { close() }
                    .accessibilityIdentifier("servers.speed.keep")
            } else {
                Button("Done") { close() }
                    .accessibilityIdentifier("servers.speed.done")
            }
        }
    }

    /// Back to the server's page.
    private func close() {
        if let i = path.lastIndex(of: .speedTest(id)) { path.removeSubrange(i...) }
    }

    private func start() async {
        guard !app.speedTestsRunning.contains(id) else {
            outcome = ServerSpeedTest.Outcome(error: "A speed test is already running on this server.")
            return
        }
        let store = app.speedTestStore(id)
        switch app.speedTestPool(id, share: place.share) {
        case .failure(let problem):
            outcome = ServerSpeedTest.Outcome(error: problem.message)
        case .success(let pool):
            var sizes = ServerSpeedTest.fileSizes
            #if DEBUG
            if TestLaunch.current.smallSpeedTest { sizes = [300_000, 100_000] }
            #endif
            let test = ServerSpeedTest(pool: pool, store: store, server: id, share: place.share, folder: place.path, sizes: sizes)
            self.test = test
            hold(true, stopping: test)
            let outcome = await BlockingIO.run {
                defer { pool.disconnect() }
                return test.run { phase in Task { @MainActor in self.phase = phase } }
            }
            hold(false, stopping: test)
            if let failure = outcome.failure { app.browsingFailed(id, failure) }
            if let result = outcome.result { app.speedTested(id, result) }
            self.outcome = outcome
        }
    }

    /// While it runs: the server is busy for other tests, the screen stays
    /// on, and if PhotoX goes to the background the test stops and cleans up
    /// in the time iOS gives.
    private func hold(_ on: Bool, stopping test: ServerSpeedTest) {
        if on { app.speedTestsRunning.insert(id) } else { app.speedTestsRunning.remove(id) }
        KeepAwake.set(ObjectIdentifier(ServerSpeedTest.self), on)
        if on { background.begin { test.stop() } } else { background.end() }
    }

    private func retryCleanup() {
        cleanupNote = nil
        guard !app.speedTestsRunning.contains(id) else { return }
        let store = app.speedTestStore(id)
        guard let record = store.load() else {
            outcome?.leftOver = []
            return
        }
        switch app.speedTestPool(id, share: record.share) {
        case .failure(let problem):
            cleanupNote = problem.message
        case .success(let pool):
            cleaning = true
            app.speedTestsRunning.insert(id)
            Task {
                let cleanup = await BlockingIO.run {
                    defer { pool.disconnect() }
                    return ServerSpeedTest.cleanUp(record, pool: pool, store: store)
                }
                app.speedTestsRunning.remove(id)
                cleaning = false
                if let failure = cleanup.failure {
                    app.browsingFailed(id, failure)
                    cleanupNote = SpeedTestWords.explain(failure)
                }
                outcome?.leftOver = cleanup.leftOver
                outcome?.foreign = cleanup.foreign
            }
        }
    }
}

/// The speed test's background time: begun once, ended once (by the test
/// finishing or by iOS taking it back, after asking the test to stop).
@MainActor
final class SpeedTestBackground {
    private var task: UIBackgroundTaskIdentifier = .invalid

    func begin(expired: @escaping @MainActor () -> Void) {
        end()
        task = UIApplication.shared.beginBackgroundTask(withName: "Speed test") { [weak self] in
            MainActor.assumeIsolated {
                expired()
                self?.end()
            }
        }
    }

    func end() {
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        task = .invalid
    }
}

/// Each setting's write and read speed (middle round, with the range);
/// the current setting in blue, the fastest in green.
struct SpeedResultTable: View {
    let result: SpeedTestResult
    let current: SMBReadPlan

    var body: some View {
        let fastest = result.fastest
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("Setting").frame(maxWidth: .infinity, alignment: .leading)
                Text("Write").gridColumnAlignment(.trailing)
                Text("Read").gridColumnAlignment(.trailing)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach(Array(result.samples.enumerated()), id: \.offset) { index, sample in
                let tint: Color? = sample.plan == fastest ? .green : sample.plan == current ? .blue : nil
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(sample.plan.label)
                        if sample.plan == fastest || sample.plan == current {
                            Text([sample.plan == current ? "Current" : nil, sample.plan == fastest ? "Fastest" : nil]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption2)
                        }
                    }
                    .foregroundStyle(tint ?? .primary)
                    cell(sample.write, sample.writeMBps)
                    cell(sample.read, sample.readMBps)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("servers.speed.row.\(index)")
            }
        }
        .monospacedDigit()
    }

    private func cell(_ middle: Double?, _ all: [Double]) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(middle.map { "\(Int($0.rounded()))" } ?? "–")
            if let low = all.min(), let high = all.max(), all.count > 1 {
                Text("\(Int(low.rounded()))–\(Int(high.rounded()))").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
