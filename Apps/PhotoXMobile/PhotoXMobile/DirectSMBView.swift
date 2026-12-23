import PhotoXLabs
import PhotoXSMB
import SwiftUI

/// Labs → Direct SMB (prototype). See `DirectSMBModel`.
struct DirectSMBView: View {
    @Environment(WindowModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    /// Which row the Files picker is for. Kept apart from `showingPicker`:
    /// SwiftUI closes the picker (clearing its binding) before it hands over
    /// the folder.
    @State private var picking: Pick?
    @State private var showingPicker = false
    @State private var soakMinutes = 15

    private enum Pick: Identifiable {
        case folder, scratch
        var id: Self { self }
    }

    private var model: DirectSMBModel { app.app.directSMB }
    private var dangerous: Bool { model.dangerousAllowed }

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                field("Server", "name or IP address", $model.host, id: "smb.host")
                field("Port", "usually 445", $model.port, id: "smb.port")
                    .keyboardType(.numberPad)
                field("Share", "e.g. photos", $model.share, id: "smb.share")
                field("User", "user name", $model.user, id: "smb.user")
                    .textContentType(.username)
                LabeledContent("Password") {
                    SecureField("Password", text: $model.password, prompt: Text("password"))
                        .multilineTextAlignment(.trailing)
                        .textContentType(.password)
                        .accessibilityIdentifier("smb.password")
                }
                field("Domain", "usually empty", $model.domain, id: "smb.domain")
                field("Photo folder", "path in the share", $model.folder, id: "smb.folder")
                Button("Browse Server…", systemImage: "folder.badge.gearshape") { model.startBrowsing() }
                    .disabled(!model.canBrowse)
                    .accessibilityIdentifier("smb.browse")
                connectRow
            } header: {
                Text("Server")
            } footer: {
                Text("Browse Server lists the server’s shared folders and lets you go folder by folder, then fills in Share and Photo folder (reads only). The password stays in memory only until PhotoX quits; the rest is remembered on this device. Messages are encrypted (AES-128-CCM) when the server or the share asks for it, and signed otherwise. A server that allows only AES-GCM refuses PhotoX.")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            Section {
                pickRow("Photo folder in Files", model.nativeFolder, .folder)
                if dangerous {
                    field("Scratch folder", "path in the share", $model.scratch, id: "smb.scratch")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    pickRow("Scratch folder in Files", model.nativeScratch, .scratch)
                }
            } header: {
                Text("The same folders through Files")
            } footer: {
                Text(dangerous
                     ? "Pick the same photo folder through Files (Browse → your server). For the export, pick an empty scratch folder on the same share, both ways: never the photo folder, never a card. The benchmark writes only inside a photox-bench-… folder it makes there and removes exactly what it made."
                     : "Pick the same photo folder through Files (Browse → your server).")
            }

            benchmarkSection
            soakSection
            leftoverSection
            resultsSection

            Section {
                Link("libsmb2 (LGPL 2.1)", destination: URL(string: "https://github.com/sahlberg/libsmb2")!)
            } footer: {
                Text("Direct SMB uses libsmb2 by Ronnie Sahlberg, under the GNU Lesser General Public License 2.1, built from commit \(String(SMBLibrary.commit.prefix(9))) into its own framework, with PhotoX’s \(SMBLibrary.patches.count == 1 ? "change" : "changes") (\(SMBLibrary.patches.joined(separator: "; ")); their source is in PhotoX’s repository, Packages/PhotoXSMB/patches). Includes the RSA Data Security, Inc. MD4 Message-Digest Algorithm.")
            }
        }
        .navigationTitle("Direct SMB")
        .sheet(item: Binding(get: { model.browser }, set: { if $0 == nil { model.endBrowsing() } })) { browser in
            SMBBrowserSheet(browser: browser, model: model)
        }
        .task { await model.checkAllowed() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.becameActive() } }
        .fileImporter(isPresented: $showingPicker, allowedContentTypes: [.folder]) { result in
            defer { picking = nil }
            guard case .success(let url) = result else { return }
            switch picking {
            case .folder: model.nativeFolder = url
            case .scratch: model.nativeScratch = url
            case nil: break
            }
        }
    }

    /// A labelled text field: the label stays when it's filled in.
    private func field(_ label: String, _ prompt: String, _ text: Binding<String>, id: String) -> some View {
        LabeledContent(label) {
            TextField(label, text: text, prompt: Text(prompt))
                .multilineTextAlignment(.trailing)
                .accessibilityIdentifier(id)
        }
    }

    @ViewBuilder private var connectRow: some View {
        switch model.status {
        case .connecting:
            HStack { ProgressView(); Text("Connecting…") }
        case .connected(let info, let photos, let ms):
            VStack(alignment: .leading, spacing: 4) {
                Label("Connected · SMB \(info.dialect) · \(photos.formatted()) photos · \(Int(ms)) ms", systemImage: "checkmark.circle")
                    .accessibilityIdentifier("smb.status")
            }
            connectionDetails(info)
            Button("Disconnect", role: .destructive) { model.disconnect() }
                .disabled(model.running != nil)
        case .failed(let message):
            Text(message).foregroundStyle(.red).accessibilityIdentifier("smb.status")
            connectButton
        case .idle:
            connectButton
        }
    }

    /// What the server agreed to, one row each.
    @ViewBuilder private func connectionDetails(_ info: SMBSessionInfo) -> some View {
        LabeledContent("Protocol", value: "SMB \(info.dialect)")
        LabeledContent("Encryption") {
            Text("\(Image(systemName: info.encrypted ? "lock.fill" : "lock.open")) \(info.encrypted ? "On · \(info.cipher ?? "?")" : "Off")")
                .accessibilityIdentifier("smb.encryption")
        }
        LabeledContent("Signing", value: info.signing ?? (info.encrypted ? "Covered by encryption" : "Off"))
        LabeledContent("Sign-in", value: info.authentication)
        LabeledContent("Largest read", value: "\(info.maxRead / 1024) KB")
        LabeledContent("Largest write", value: "\(info.maxWrite / 1024) KB")
        // The server's own ID (it decides "the same server" later): compare
        // it after reconnecting and after the server restarts.
        LabeledContent("Server ID") {
            VStack(alignment: .trailing) {
                Text(info.serverGuid.map(Self.grouped) ?? "None")
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("smb.serverID")
                // Some servers build it from their name: then it isn't
                // unique, and changes when the server is renamed.
                if let text = info.serverGuid.flatMap(Self.asText) {
                    Text("Reads as “\(text)”").font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    /// The ID's bytes as text, when most of them are printable ASCII (a
    /// name padded with zeros); nil for a random ID.
    static func asText(_ hex: String) -> String? {
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex, let next = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex),
              let byte = UInt8(hex[i ..< next], radix: 16) {
            bytes.append(byte)
            i = next
        }
        let printable = bytes.filter { (0x20 ..< 0x7F).contains($0) }
        guard printable.count >= 4, bytes.allSatisfy({ $0 == 0 || (0x20 ..< 0x7F).contains($0) }) else { return nil }
        return String(decoding: printable, as: UTF8.self)
    }

    /// 32 hex digits in groups of 8, so two can be compared by eye.
    static func grouped(_ hex: String) -> String {
        stride(from: 0, to: hex.count, by: 8).map { i in
            String(hex.dropFirst(i).prefix(8))
        }.joined(separator: " ")
    }

    private var connectButton: some View {
        Button("Connect", systemImage: "network") { model.connect() }
            .disabled(!model.canConnect)
            .accessibilityIdentifier("smb.connect")
    }

    private func pickRow(_ title: String, _ url: URL?, _ pick: Pick) -> some View {
        Button { picking = pick; showingPicker = true } label: {
            LabeledContent(title, value: url?.lastPathComponent ?? "Choose…")
        }
        .disabled(model.running != nil)
        .accessibilityIdentifier("smb.pick.\(pick)")
    }

    private var benchmarkSection: some View {
        Section {
            if ["transfer", "full", "reads", "writes", "saves"].contains(model.running) {
                HStack {
                    ProgressView()
                    Text(model.phase).monospacedDigit().accessibilityIdentifier("smb.progress")
                    Spacer()
                    Button("Stop", role: .cancel) { model.stop() }
                }
            } else {
                let exportProblem = model.exportProblem
                Button("Compare reads", systemImage: "speedometer") { model.runTransfer(export: false) }
                    .disabled(!model.connected || model.nativeFolder == nil || model.running != nil)
                    .accessibilityIdentifier("smb.compareReads")
                if dangerous {
                    Button("Compare reads and export", systemImage: "square.and.arrow.up.on.square") { model.runTransfer(export: true) }
                        .disabled(!model.connected || model.nativeFolder == nil || model.running != nil || exportProblem != nil)
                    Button("Compare write settings", systemImage: "square.and.pencil") { model.runWriteSweep() }
                        .disabled(!model.connected || model.running != nil || exportProblem != nil)
                        .accessibilityIdentifier("smb.compareWriteSettings")
                    Button("Test sidecar saves", systemImage: "star.square.on.square") { model.runSidecarTest() }
                        .disabled(!model.connected || model.running != nil || exportProblem != nil)
                        .accessibilityIdentifier("smb.testSaves")
                    Button("Keep saving for \(soakMinutes) minutes", systemImage: "clock.arrow.circlepath") {
                        model.runSidecarTest(minutes: Double(soakMinutes))
                    }
                    .disabled(!model.connected || model.running != nil || exportProblem != nil)
                    .accessibilityIdentifier("smb.keepSaving")
                    if let problem = model.writeProblem {
                        Text("Not run: \(problem).").font(.caption).foregroundStyle(.orange)
                    }
                    if let exportProblem, model.connected {
                        Text(exportProblem).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button("Whole-app benchmark over direct SMB", systemImage: "gauge.with.dots.needle.67percent") {
                    model.runFullBenchmark(screenPixels: screenPixels)
                }
                .disabled(!model.connected || model.running != nil)
                Button("Compare read settings", systemImage: "slider.horizontal.3") { model.runReadSweep() }
                    .disabled(!model.connected || model.nativeFolder == nil || model.running != nil)
                    .accessibilityIdentifier("smb.compareReadSettings")
            }
            Picker("Whole files", selection: Bindable(model).readPlan) {
                ForEach(DirectSMBModel.choosablePlans, id: \.self) { plan in
                    Text(plan == .oneAtATime ? "One at a time" : plan.label).tag(plan)
                }
            }
            .disabled(model.running != nil)
            .accessibilityIdentifier("smb.readPlan")
            if let saves = model.lastSidecarTest {
                NavigationLink("Last sidecar save test") {
                    SidecarSaveTestView(result: saves, header: model.sweepHeader)
                }
                .accessibilityIdentifier("smb.savesResult")
            }
            if let writes = model.lastWriteSweep {
                NavigationLink("Last write settings comparison") {
                    WriteSweepView(result: writes, header: model.sweepHeader)
                }
            }
            if let sweep = model.lastReadSweep {
                NavigationLink("Last read settings comparison") {
                    ReadSweepView(sweep: sweep, header: model.sweepHeader, current: model.readPlan)
                }
                .accessibilityIdentifier("smb.readSweepResult")
            }
            if let run = model.lastFullRun {
                NavigationLink("Last whole-app run over direct SMB") {
                    LabsResultView(entry: .run(run))
                }
            }
        } header: {
            Text("Benchmark")
        } footer: {
            Text("""
                Compare: the same steps through Files and through direct SMB, \(TransferPlan().rounds) rounds, taking turns, on different \
                photos each time: listing, file sizes, the first 256 KB of a photo (what indexing reads) one and four at \
                a time, and whole HIF/JPG and RAW files. The server's cache is warmed first, the same for both. Export \
                writes synthetic files of your photos' sizes the way Export does, reads them back and removes them. \
                Whole-app: Labs' own benchmark (indexing, viewer, RAW) through direct SMB; run Labs → Run benchmark on \
                the same folder through Files to compare. Read settings: each photo read whole through Files and with every \
                direct setting (one request at a time, or in pieces on several connections at once), back to back, \
                before the next photo, so the Wi-Fi affects them alike. Write settings (TestFlight): synthetic files of your photos' sizes written through Files and with \
                each direct setting, side by side, into the scratch folder both ways, read back and removed. Sidecar saves (TestFlight): ratings saved \
                as the app saves them (its real write queue and writer) into synthetic sidecars in the scratch folder, Files and direct taking turns; \
                an interrupted save and a change made elsewhere are checked too; Keep saving runs one save every 2 seconds (as long as Reliability’s Length) to lock the \
                phone or leave Wi-Fi meanwhile. Whole files: how Compare reads, the export and \
                the whole-app run read and write whole files (not the reliability test); the whole-app run indexes \
                \(DirectSMBModel.directIndexInFlight) photos at a time.
                """)
        }
    }

    private var soakSection: some View {
        Section {
            if model.running == "soak" {
                Button("Stop", role: .cancel) { model.stop() }
            } else {
                Picker("Length", selection: $soakMinutes) {
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                    Text("1 hour").tag(60)
                }
                Button("Start reliability test", systemImage: "waveform.path.ecg") { model.startSoak(minutes: soakMinutes) }
                    .disabled(!model.connected || model.running != nil)
            }
            if let soak = model.soak {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(soak.rounds) rounds · \(soak.ok) reads OK · \(soak.errors) failed")
                    Text("\(soak.timeouts) timeouts · \(soak.reconnects) reconnects · slowest round \(Int(soak.slowestMs)) ms")
                    Text("\(ByteCountFormatter.string(fromByteCount: soak.bytes, countStyle: .file)) since \(soak.started.formatted(date: .omitted, time: .shortened))")
                    if let error = soak.lastError { Text("Last error: \(error)").foregroundStyle(.orange) }
                }
                .font(.callout.monospacedDigit())
                .accessibilityIdentifier("smb.soak")
            }
        } header: {
            Text("Reliability")
        } footer: {
            Text("Every 2 seconds: lists the folder, reads four photos’ first 256 KB at once and one whole photo. Lock the phone, switch apps, walk out of Wi-Fi range and back: it counts what fails and how often it reconnects. Reads only.")
        }
    }

    @ViewBuilder private var leftoverSection: some View {
        if let record = model.leftover {
            Section {
                Text("A benchmark from \(record.started.formatted(date: .abbreviated, time: .shortened)) didn’t finish cleaning up.")
                ForEach(record.made.keys.sorted(), id: \.self) { key in
                    Button(key == "direct" ? "Clean up through direct SMB" : "Clean up through Files (pick the scratch folder first)") {
                        model.cleanUpLeftover(key)
                    }
                    .disabled(model.running != nil || (key == "direct" ? !model.connected : model.nativeScratch == nil))
                }
                Button("Forget it (remove nothing)", role: .destructive) { model.forgetLeftover() }
                    .disabled(model.running != nil)
                if let report = model.cleanupReport { Text(report).font(.caption) }
            } header: {
                Text("Unfinished benchmark")
            } footer: {
                Text("Removes only the folders and files that benchmark recorded making in its photox-bench-… folder; anything else there is left.")
            }
        }
    }

    private var resultsSection: some View {
        Section {
            ForEach(model.results) { result in
                NavigationLink {
                    TransferResultView(result: result)
                } label: {
                    VStack(alignment: .leading) {
                        Text(result.exported ? "Reads and export" : "Reads").fontWeight(.semibold)
                        Text(result.date.formatted(date: .abbreviated, time: .shortened)
                             + " · \(result.photoCount.formatted()) photos" + (result.stopped ? " · stopped" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !model.results.isEmpty {
                Button("Clear results", role: .destructive) { model.clearResults() }
                    .disabled(model.running != nil)
            }
        } header: {
            Text("Results")
        }
    }

    private var screenPixels: Int {
        let bounds = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds }.first
            ?? CGRect(x: 0, y: 0, width: 1000, height: 1000)
        return Int(max(bounds.width, bounds.height) * displayScale)
    }
}

/// A sidecar save test, as text to read and share.
struct SidecarSaveTestView: View {
    let result: SidecarSaveTest.Result
    let header: [(String, String)]

    var body: some View {
        let text = SidecarSaveTest.text(result, header: header)
        ScrollView([.vertical, .horizontal]) {
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding()
                .accessibilityIdentifier("smb.savesText")
        }
        .navigationTitle("Sidecar saves")
        .toolbar {
            ShareLink(item: text)
        }
    }
}

/// A write-settings comparison, as text to read and share.
struct WriteSweepView: View {
    let result: WriteSweep.Result
    let header: [(String, String)]

    var body: some View {
        let text = WriteSweep.text(result, header: header)
        ScrollView([.vertical, .horizontal]) {
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding()
        }
        .navigationTitle("Write settings")
        .toolbar {
            ShareLink(item: text)
        }
    }
}

/// A read-settings comparison, as text to read and share.
struct ReadSweepView: View {
    let sweep: ReadSweep
    let header: [(String, String)]
    let current: SMBReadPlan

    var body: some View {
        let text = sweep.text(header: header, current: current)
        ScrollView([.vertical, .horizontal]) {
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding()
                .accessibilityIdentifier("smb.readSweepText")
        }
        .navigationTitle("Read settings")
        .toolbar {
            ShareLink(item: text)
        }
    }
}

/// One transfer benchmark, as text to read and share.
struct TransferResultView: View {
    let result: TransferResult

    var body: some View {
        let text = TransferReport.text(result)
        ScrollView([.vertical, .horizontal]) {
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding()
        }
        .navigationTitle("Transfer benchmark")
        .toolbar {
            ShareLink(item: text)
        }
    }
}
