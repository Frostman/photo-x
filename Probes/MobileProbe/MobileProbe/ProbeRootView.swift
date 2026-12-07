import SwiftUI
import UniformTypeIdentifiers

/// M1 screen: device facts, picked folders (tests 1–2), "Run tests" on a
/// folder (tests 3–7), and the report with Copy / Share. Nothing is written
/// next to the photos unless a folder's "Write XMP" switch is on; then only
/// `<stem>.xmp` sidecars (viewer ratings, XMP test).
struct ProbeRootView: View {
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    let model: ProbeModel
    @State private var picking = false
    @State private var confirmingClose = false
    @State private var windowSize: CGSize = .zero
    /// This window, for the viewer and the log (several windows share one
    /// model). Kept in the scene's storage, so a window iOS reconnects finds
    /// its viewer again.
    @SceneStorage("probe.window") private var storedWindowID = ""
    @State private var newWindowID = UUID()
    private var windowID: UUID { UUID(uuidString: storedWindowID) ?? newWindowID }
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(\.openWindow) private var openWindow

    static let windowGroupID = "probe"
    /// Folder waiting for "turn on Write XMP" to be confirmed.
    @State private var confirmWrite: SavedFolder?
    @State private var confirmClearUnsaved = false
    /// Folder waiting for "Diagnose" (asks for an optional file name first).
    @State private var diagnosing: SavedFolder?
    @State private var lookupName = ""
    @State private var confirmDiscardTest = false

    var body: some View {
        NavigationStack {
            List {
                Section("Device") {
                    LabeledContent("Model", value: DeviceInfo.modelIdentifier)
                    LabeledContent("OS", value: DeviceInfo.osVersion)
                    LabeledContent("RAM", value: DeviceInfo.physicalMemory)
                    LabeledContent("Size class", value: "\(describe(hSize)) × \(describe(vSize))")
                    LabeledContent("Build", value: DeviceInfo.appVersion)
                }
                .accessibilityIdentifier("probe.device")

                Section {
                    // Picking touches no drive: allowed while viewers are open.
                    Button("Pick a folder…", systemImage: "folder.badge.plus") { picking = true }
                        .disabled(model.activityRunning || model.closing)
                        .accessibilityIdentifier("probe.pick")
                    ForEach(Array(model.folders.enumerated()), id: \.element.id) { index, folder in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(folder.title, systemImage: folder.volume.kind.symbol)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .accessibilityLabel("\(folder.title), \(folder.volume.kind.label)")
                                if let w = model.windowShowing(folder) {
                                    Text(w == model.windowNumber(windowID) ? "open here" : "open in window \(w)")
                                        .font(.caption.bold())
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(.blue.opacity(0.2), in: .capsule)
                                        .accessibilityIdentifier("probe.folder.\(index).openIn")
                                }
                            }
                            // Where it lives, then the hash the reports use (when the title isn't already it).
                            Text(([folder.volume.kind.label] + (folder.displayName == nil ? [] : ["folder \(folder.folderHash)"])
                                  + [volumeLine(folder.volume)]).joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                            // One row on wide screens, stacked on narrow ones (the Duo's outer screen).
                            if hSize == .compact {
                                VStack(alignment: .leading, spacing: 8) { folderButtons(folder, index) }
                            } else {
                                HStack { folderButtons(folder, index) }
                            }
                            Button("Diagnose folder", systemImage: "stethoscope") {
                                lookupName = ""
                                diagnosing = folder
                            }
                            .buttonStyle(.borderless)
                            .disabled(model.busy || model.closing)
                            .accessibilityIdentifier("probe.folder.\(index).diagnose")
                            Toggle("Write XMP", isOn: Binding(
                                get: { model.writable.contains(folder.id) },
                                set: { on in if on { confirmWrite = folder } else { model.setWritable(folder, false) } }))
                                .disabled(model.busy || model.closing)
                                .accessibilityIdentifier("probe.folder.\(index).writeXMP")
                            if model.writable.contains(folder.id) {
                                HStack {
                                    Button("XMP test", systemImage: "square.and.pencil") { model.runXMPTest(folder) }
                                        .buttonStyle(.bordered)
                                        .disabled(model.busy || model.closing)
                                        .accessibilityIdentifier("probe.folder.\(index).xmpTest")
                                    if model.xmpTest?.folderID == folder.id {
                                        Button("Check again", systemImage: "checkmark.arrow.trianglehead.counterclockwise") { model.recheckXMPTest(folder) }
                                            .buttonStyle(.bordered)
                                            .disabled(model.busy || model.closing)
                                            .accessibilityIdentifier("probe.folder.\(index).xmpRecheck")
                                    }
                                }
                            }
                        }
                        .swipeActions { Button("Remove", role: .destructive) { model.remove(folder) } }
                    }
                    if !model.folders.isEmpty {
                        Button("Reopen saved folders", systemImage: "arrow.clockwise") { model.reopenAll() }
                            .disabled(model.busy || model.closing)
                            .accessibilityIdentifier("probe.reopen")
                    }
                } header: {
                    Text("Folders")
                } footer: {
                    Text("Pick the folder holding the sample shoot on the card or SSD. “Benchmark” runs every test on it in one go (a few minutes) and copies the report. Use “Reopen saved folders” after relaunching, replugging, rebooting or sleeping. Nothing is written next to the photos unless “Write XMP” is on: then viewer ratings and the XMP test write <name>.xmp files there. Use a spare card or a copy.")
                }

                if let marker = model.xmpInterrupted {
                    Section("XMP test didn't finish") {
                        Text("The XMP test on folder \(marker.folderHash) was cut short (\(marker.at.formatted(date: .abbreviated, time: .shortened))). Test ratings may still be in its XMP files. Plug in that drive and restore the originals.")
                            .font(.callout)
                        if let folder = model.folder(for: marker) {
                            Button("Restore originals", systemImage: "arrow.uturn.backward") { model.restoreXMPTest(folder) }
                                .disabled(model.busy || model.closing)
                                .accessibilityIdentifier("probe.xmpRestore")
                        } else {
                            Text("That folder is no longer saved: pick it again to restore.").font(.caption)
                        }
                        Button("Forget it without restoring", role: .destructive) { confirmDiscardTest = true }
                            .disabled(model.busy || model.closing)
                            .accessibilityIdentifier("probe.xmpDiscard")
                            .confirmationDialog("Forget the unfinished XMP test?", isPresented: $confirmDiscardTest, titleVisibility: .visible) {
                                Button("Forget it", role: .destructive) { model.discardInterruptedTest() }
                            } message: {
                                Text("Its test ratings stay in the XMP files on the card. The original XMPs stay backed up in the app.")
                            }
                    }
                }

                if !model.unsaved.isEmpty {
                    Section("Ratings not saved to XMP") {
                        ForEach(model.unsaved) { u in
                            VStack(alignment: .leading) {
                                Text("\(u.stem) · \(u.rating.map { $0 < 0 ? "reject" : "★\($0)" } ?? "no rating") · folder \(u.folderHash)")
                                    .font(.callout.monospaced())
                                Text(u.reason).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Button("Clear list", systemImage: "xmark.circle") { confirmClearUnsaved = true }
                            .accessibilityIdentifier("probe.unsavedClear")
                            .confirmationDialog("Clear the list?", isPresented: $confirmClearUnsaved, titleVisibility: .visible) {
                                Button("Clear", role: .destructive) { model.clearUnsaved() }
                            } message: {
                                Text("These ratings are not in any XMP file. Clearing forgets them.")
                            }
                    }
                    .accessibilityIdentifier("probe.unsaved")
                }

                Section {
                    NavigationLink {
                        M3ChecksView(model: model)
                    } label: {
                        Label("Layout, background and card-pull checks", systemImage: "checklist")
                    }
                    .accessibilityIdentifier("probe.m3")
                } footer: {
                    Text("M3 (tests 12–14): a short checklist plus three tests.")
                }

                Section {
                    NavigationLink {
                        InputChecksView()
                    } label: {
                        Label("Keyboard and trackpad checks", systemImage: "keyboard")
                    }
                    .accessibilityIdentifier("probe.input")
                } footer: {
                    Text("Mobile M1 step 0: what iPadOS delivers to a UIKit view, SwiftUI and the menu bar. Touches no folder.")
                }

                let others = model.otherViewers(than: windowID)
                if !others.isEmpty {
                    Section("Viewers in other windows") {
                        ForEach(others, id: \.id) { other in
                            HStack {
                                Label(other.title, systemImage: other.symbol).font(.callout).lineLimit(1)
                                Spacer()
                                if model.viewer(in: windowID) == nil {
                                    Button("Show here") { model.moveViewer(other.id, to: windowID) }
                                        .buttonStyle(.bordered)
                                }
                                Button("Close", role: .destructive) { model.closeViewer(id: other.id) }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }

                Section {
                    Button("Open another window", systemImage: "macwindow.badge.plus") {
                        model.windowRequested(supported: supportsMultipleWindows)
                        if supportsMultipleWindows { openWindow(id: Self.windowGroupID) }
                    }
                    .accessibilityIdentifier("probe.newWindow")
                    LabeledContent("Windows open", value: "\(model.openWindows.count) · this is window \(model.windowNumber(windowID))")
                        .font(.caption)
                    if let session = model.viewer(in: windowID) {
                        Label("This window is viewing \(session.title)", systemImage: session.symbol).font(.caption)
                    }
                } header: {
                    Text("Windows")
                } footer: {
                    Text(supportsMultipleWindows
                         ? "Opens a second probe window (iPad, Duo). Each window can open its own viewer on a different folder; tests run only while no viewer is open."
                         : "This device doesn't offer more than one window of an app.")
                }

                Section("Status") {
                    HStack {
                        if model.busy || model.closing { ProgressView().padding(.trailing, 4) }
                        Text(model.status).font(.callout).accessibilityIdentifier("probe.status")
                    }
                    LabeledContent("Golden data", value: model.goldenSummary).font(.caption)
                }

                if model.lastReport == nil, model.lastViewer != nil {
                    Section {
                        Button("Build report", systemImage: "doc.text") { model.buildReport() }
                    }
                }
                if let report = model.lastReport {
                    Section("Report") {
                        Text(report.summary)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        HStack {
                            Button("Copy report", systemImage: "doc.on.doc") { model.copyReport() }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("probe.copy")
                            ShareLink("Share", item: report.pasteText)
                                .buttonStyle(.bordered)
                        }
                        if model.copied {
                            Text("Copied. Paste it into a message to send it.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("PhotoX Probe")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "stop.circle") { confirmingClose = true }
                        .disabled(model.closing || !model.busy)
                        .accessibilityIdentifier("probe.close")
                        .confirmationDialog("Stop and close the folder?", isPresented: $confirmingClose, titleVisibility: .visible) {
                            Button("Stop and close folder", role: .destructive) { model.closeFolder() }
                        } message: {
                            Text("Stops the running test or drive check and releases the drive so it's safe to unplug. The app stays open. Ratings already made are written first.")
                        }
                }
            }
            // Each window shows only its own viewer.
            .fullScreenCover(isPresented: Binding(get: { model.viewer(in: windowID) != nil }, set: { _ in })) {
                if let session = model.viewer(in: windowID) {
                    ViewerView(session: session, closing: model.closing || model.isClosingViewer(in: windowID),
                               onDone: { model.closeViewer(in: windowID) }, othersOpen: model.viewers.count > 1)
                }
            }
            .confirmationDialog("Write XMP files in this folder?", isPresented: Binding(
                get: { confirmWrite != nil }, set: { if !$0 { confirmWrite = nil } }), titleVisibility: .visible) {
                Button("Turn on Write XMP") {
                    if let folder = confirmWrite { model.setWritable(folder, true) }
                    confirmWrite = nil
                }
            } message: {
                Text("Ratings in the viewer and the XMP test will create and change <name>.xmp files next to the photos. Use a spare card or a copy, never a card with a shoot you need. Photos themselves are never changed.")
            }
            .alert("Diagnose folder", isPresented: Binding(get: { diagnosing != nil }, set: { if !$0 { diagnosing = nil } })) {
                TextField("A file name to look up (optional)", text: $lookupName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Run") {
                    if let folder = diagnosing { model.diagnose(folder, name: lookupName) }
                    diagnosing = nil
                }
                Button("Cancel", role: .cancel) { diagnosing = nil }
            } message: {
                Text("Lists the folder every way iOS allows (read only) and records the mount. Optionally type one photo's file name, e.g. DSC01234.HIF, to check it can be opened directly. The report holds no names.")
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { model.picked(url) }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            windowSize = size
            reportLayout()
        }
        .onAppear {
            if UUID(uuidString: storedWindowID) == nil { storedWindowID = newWindowID.uuidString }
            model.windowOpened(windowID)
        }
        .onDisappear { model.windowClosed(windowID) }
        .onChange(of: hSize) { reportLayout() }
        .onChange(of: vSize) { reportLayout() }
    }

    @ViewBuilder
    private func folderButtons(_ folder: SavedFolder, _ index: Int) -> some View {
        Button("Run tests", systemImage: "play.fill") { model.run(folder) }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy || model.closing)
            .accessibilityIdentifier("probe.folder.\(index).run")
        Button("Open viewer", systemImage: "photo") { model.openViewer(folder, window: windowID) }
            .buttonStyle(.bordered)
            // Each window can open its own viewer while another window's is open.
            .disabled(!model.canOpenViewer(in: windowID))
            .accessibilityIdentifier("probe.folder.\(index).viewer")
        Button("Benchmark", systemImage: "speedometer") { model.benchmark(folder) }
            .buttonStyle(.bordered)
            .disabled(model.busy || model.closing)
            .accessibilityIdentifier("probe.folder.\(index).benchmark")
    }

    /// Test 12: window size, size classes, screen and orientation, logged
    /// on every change (rotation, Duo fold, Split View, Stage Manager).
    private func reportLayout() {
        guard windowSize.width > 0 else { return }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let screen = scene.map { "\(Int($0.screen.bounds.width))x\(Int($0.screen.bounds.height))" } ?? "?"
        let orientation = scene.map { name($0.effectiveGeometry.interfaceOrientation) } ?? "?"
        model.layoutChanged("\(Int(windowSize.width))x\(Int(windowSize.height)) pt · \(describe(hSize))×\(describe(vSize)) · screen \(screen) · \(orientation)",
                            window: windowID)
    }

    private func name(_ o: UIInterfaceOrientation) -> String {
        switch o {
        case .portrait: "portrait"
        case .portraitUpsideDown: "upside down"
        case .landscapeLeft: "landscape left"
        case .landscapeRight: "landscape right"
        default: "unknown"
        }
    }

    private func volumeLine(_ v: VolumeIdentity) -> String {
        var parts = [v.fsType ?? v.fileSystem ?? "unknown filesystem"]
        if v.isRemovable == true { parts.append("removable") }
        if v.isInternal == true { parts.append("internal") }
        if let gb = v.capacityGB { parts.append("\(gb) GB") }
        if let u = v.uuidHash { parts.append("vol \(u)") } else if let m = v.mountHash { parts.append("share \(m)") }
        return parts.joined(separator: " · ")
    }

    private func describe(_ s: UserInterfaceSizeClass?) -> String {
        switch s {
        case .compact: return "compact"
        case .regular: return "regular"
        default: return "unknown"
        }
    }
}

/// Device facts that are safe to put in a shared report: the hardware
/// model identifier (e.g. `iPhone18,2`), never the user-set device name.
enum DeviceInfo {
    static var modelIdentifier: String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "\(sim) (simulator)"
        }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static var physicalMemory: String {
        ByteCountFormatter.string(
            fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory),
            countStyle: .memory)
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let describe = info?["GitDescribe"] as? String ?? "?"
        return "\(short) (\(build)) · \(describe)"
    }
}
