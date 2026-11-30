import SwiftUI
import UniformTypeIdentifiers

/// M1 screen: device facts, picked folders (tests 1–2), "Run tests" on a
/// folder (tests 3–7), and the report with Copy / Share. Read-only with
/// respect to the photos: the probe never writes next to them.
struct ProbeRootView: View {
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    let model: ProbeModel
    @State private var picking = false
    @State private var confirmingClose = false
    @State private var windowSize: CGSize = .zero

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
                    Button("Pick a folder…", systemImage: "folder.badge.plus") { picking = true }
                        .disabled(model.busy || model.closing)
                        .accessibilityIdentifier("probe.pick")
                    ForEach(Array(model.folders.enumerated()), id: \.element.id) { index, folder in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Folder \(folder.folderHash)").font(.headline.monospaced())
                            Text(volumeLine(folder.volume)).font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Button("Run tests", systemImage: "play.fill") { model.run(folder) }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(model.busy || model.closing)
                                    .accessibilityIdentifier("probe.folder.\(index).run")
                                Button("Open viewer", systemImage: "photo") { model.openViewer(folder) }
                                    .buttonStyle(.bordered)
                                    .disabled(model.busy || model.closing)
                                    .accessibilityIdentifier("probe.folder.\(index).viewer")
                                Button("Benchmark", systemImage: "speedometer") { model.benchmark(folder) }
                                    .buttonStyle(.bordered)
                                    .disabled(model.busy || model.closing)
                                    .accessibilityIdentifier("probe.folder.\(index).benchmark")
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
                    Text("Pick the folder holding the sample shoot on the card or SSD. “Benchmark” runs every test on it in one go (a few minutes) and copies the report. Use “Reopen saved folders” after relaunching, replugging, rebooting or sleeping. Nothing is written next to the photos.")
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
                            Text("Stops the running test or drive check and releases the drive so it's safe to unplug. The app stays open. Nothing is ever written to the drive.")
                        }
                }
            }
            .fullScreenCover(isPresented: Binding(get: { model.viewer != nil }, set: { _ in })) {
                if let session = model.viewer {
                    ViewerView(session: session, closing: model.closing) { model.closeViewer() }
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { model.picked(url) }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            windowSize = size
            reportLayout()
        }
        .onChange(of: hSize) { reportLayout() }
        .onChange(of: vSize) { reportLayout() }
    }

    /// Test 12: window size, size classes, screen and orientation, logged
    /// on every change (rotation, Duo fold, Split View, Stage Manager).
    private func reportLayout() {
        guard windowSize.width > 0 else { return }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let screen = scene.map { "\(Int($0.screen.bounds.width))x\(Int($0.screen.bounds.height))" } ?? "?"
        let orientation = scene.map { name($0.effectiveGeometry.interfaceOrientation) } ?? "?"
        model.layoutChanged("\(Int(windowSize.width))x\(Int(windowSize.height)) pt · \(describe(hSize))×\(describe(vSize)) · screen \(screen) · \(orientation)")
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
        if let u = v.uuidHash { parts.append("vol \(u)") }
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
