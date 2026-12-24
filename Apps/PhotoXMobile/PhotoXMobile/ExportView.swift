import PhotoXExport
import PhotoXFiles
import PhotoXModel
import SwiftUI
import UIKit

/// The Export page, full screen over the grid: what's exported (the photos
/// the grid showed), which files, where to (a folder, or Photos: the
/// library or an album), then the run with progress and Stop. Notes fold
/// away behind Details.
struct ExportView: View {
    @Environment(WindowModel.self) private var app
    @Bindable var model: ExportModel
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.scenePhase) private var phase
    /// The side of the screen the iPhone Duo's column is on (nil: none, and
    /// the page keeps its own ✕).
    @Environment(\.barColumn) private var column
    @State private var picking = false
    /// Export → Saved Server: the Servers sheet, choosing a folder (SR18).
    @State private var choosingServer = false
    @Environment(WindowModel.self) private var window
    @State private var choosingAlbum = false
    @State private var confirming = false
    /// A view in this page's window (to see its alerts).
    @State private var anchor = Anchor()
    @State private var missingOpen = false
    @State private var unsavedOpen = false
    @State private var targetOpen = false
    @State private var photosOpen = false
    /// The open folder's path inside its card, share or this device.
    @State private var source: FolderDetails?

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                content
                    .frame(maxWidth: 900)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom) {
            footer
                .frame(maxWidth: 420)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.choose(url) }
        }
        .sheet(isPresented: $choosingServer) {
            ServersSheet(app: window.app, window: window, purpose: .exportTarget, choose: { url, _ in
                choosingServer = false
                model.choose(url)
            }, close: { choosingServer = false })
            .appTextSize()
        }
        .sheet(isPresented: $choosingAlbum) {
            AlbumPicker(photos: model.photosAlbums, current: model.album?.id) { model.chooseAlbum($0) }
                .appTextSize()
        }
        .alert(confirmTitle, isPresented: $confirming) {
            if model.destination == .folder, let check = model.confirming, !check.differing.isEmpty {
                let n = check.differing.count
                Button("Skip \(n == 1 ? "it" : "those \(n)")") { model.start(.keep) }
                if model.replaceShort == nil {
                    Button("Replace \(n == 1 ? "it" : "those \(n)")", role: .destructive) { model.start(.replace) }
                }
            } else {
                Button("Export") { model.start(.keep) }   // it showed nothing to replace
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
        // Cancelled with the page (and by a newer ask).
        .task(id: model.reconfirm) { await reask() }
        .background(WindowAnchor(anchor: anchor).accessibilityHidden(true))
        #if DEBUG
        .onChange(of: confirming) {
            model.testAlertUp = confirming
            if confirming { model.testAlertsShown += 1 }
        }
        #endif
        // A choice waiting when the user leaves never starts behind their back.
        .onChange(of: phase) { if phase == .background { model.leftApp() } }
        .onChange(of: picking) {
            // The page is locked while a choice waits; should the picker
            // open anyway, the choice is dropped.
            if picking { model.cancelWaiting() }
        }
        .onChange(of: choosingServer) { if choosingServer { model.cancelWaiting() } }
        .interactiveDismissDisabled(model.isRunning)
        .toolbar {
            // Close in the Duo's column, where it shows one.
            if column != nil {
                ToolbarItem(placement: .cancellationAction) { closeButton }
            }
        }
        .columnBarVisibility(column)
        .task {
            let folder = model.folder
            source = await FolderDetailsReader.read(folder)
        }
        #if DEBUG
        .task { TestLaunch.applyExportTarget(to: model) }
        // A full-screen cover hides the app's own snapshot element.
        .overlay(alignment: .topLeading) { TestSnapshotView() }
        #endif
    }

    private var header: some View {
        HStack {
            if column == nil {
                closeButton
                    .labelStyle(.iconButton)
                    .buttonStyle(.glass)
            }
            Spacer()
            Text("Export").font(.headline)
            Spacer()
            // Balances the close button so the title stays centred.
            if column == nil { IconBox { Color.clear }.padding(8).hidden() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var closeButton: some View {
        Button("Close", systemImage: "xmark") { app.closeExport() }
            .disabled(model.isRunning)
            .accessibilityIdentifier("export.close")
    }

    private var locked: Bool { model.locksPage }
    private var toPhotos: Bool { model.destination == .photos }

    @ViewBuilder private var content: some View {
        let sections = Group {
            if widthClass == .regular {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 18) { what; from }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 18) { files; destination }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 18) { what; from; files; destination }
            }
        }
        sections
            .disabled(locked)
            .opacity(locked ? 0.45 : 1)
    }

    // MARK: From

    /// The open folder's card, short: its path and, for a share, the server.
    private var from: some View {
        Section("From") {
            if model.isDemo {
                // The run's copy sits in the app's temp folder: no path to show.
                FolderCard(name: WindowModel.demoName, kind: openKind, details: nil, short: true,
                           status: "Made up on this device, not saved", id: "export.source")
            } else {
                FolderCard(name: model.folder.lastPathComponent, kind: source?.kind ?? openKind,
                           details: source, short: true, id: "export.source")
            }
        }
    }

    /// The open shoot's kind, known since it opened (no volume read here).
    private var openKind: FolderLocation.Kind {
        if case .shoot(let shoot) = app.screen { return shoot.location.kind }
        return .onDevice
    }

    // MARK: What

    private var what: some View {
        let all = model.everything
        return Section("What") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(model.photos.count.formatted()).font(.title.bold().monospacedDigit())
                    Text(model.photos.count == 1 ? "photo" : "photos").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("export.photos")
                FilterChips(filter: model.filter)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                    row("HIF/JPG", all.count(.compressed), on: toPhotos || model.kind != .raw)
                    row("RAW", all.count(.raw), on: !toPhotos && model.kind != .compressed)
                    row(".xmp", model.sidecars == nil ? nil : all.count(.sidecar), on: !toPhotos)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    totalRow.fontWeight(.semibold)
                }
                .font(.subheadline.monospacedDigit())
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("export.table")
                if let missing = missingText {
                    Note(text: missing, tint: .orange, open: $missingOpen, id: "export.missing") {
                        if toPhotos {
                            NameList(title: "No HIF/JPG", names: model.photosPlan.withoutImage)
                        } else {
                            if !all.missingRAW.isEmpty { NameList(title: "No RAW", names: all.missingRAW) }
                            if !all.missingCompressed.isEmpty { NameList(title: "No HIF/JPG", names: all.missingCompressed) }
                        }
                    }
                }
                if !model.unsaved.isEmpty, !toPhotos {
                    let n = model.unsaved.count
                    Note(text: model.saving ? (model.writesStalled ? "Waiting: a card, drive or share isn’t answering…" : "Saving score changes…")
                            : "\(n) \(n == 1 ? "photo has" : "photos have") score changes not saved",
                         tint: .orange, open: $unsavedOpen, id: "export.unsaved") {
                        NameList(title: "Their .xmp may be older", names: model.unsaved)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.tertiary, in: .rect(cornerRadius: 14))
        }
    }

    @ViewBuilder private var totalRow: some View {
        if toPhotos {
            let n = model.photosPlan.items.count
            GridRow {
                Text("Total")
                Text("\(n.formatted()) \(n == 1 ? "photo" : "photos")").gridColumnAlignment(.trailing)
                Text(ExportModel.size(model.photosPlan.bytes)).gridColumnAlignment(.trailing)
            }
        } else {
            row("Total", model.sidecars == nil ? nil : model.plan.total, on: true)
        }
    }

    private func row(_ title: String, _ count: ExportPlan.Count?, on: Bool) -> some View {
        GridRow {
            Text(title)
            Text(count.map { $0.files.formatted() } ?? "…").gridColumnAlignment(.trailing)
            Text(count.map { ExportModel.size($0.bytes) } ?? "").gridColumnAlignment(.trailing)
        }
        .foregroundStyle(on ? .primary : .tertiary)
    }

    /// "3 missing RAW · 1 missing HIF/JPG"; to Photos: who has no HIF/JPG.
    private var missingText: String? {
        if toPhotos {
            let n = model.photosPlan.withoutImage.count
            return n == 0 ? nil : "\(n) \(n == 1 ? "photo has" : "photos have") no HIF/JPG: skipped"
        }
        let all = model.everything
        var parts: [String] = []
        if !all.missingRAW.isEmpty { parts.append("\(all.missingRAW.count) missing RAW") }
        if !all.missingCompressed.isEmpty { parts.append("\(all.missingCompressed.count) missing HIF/JPG") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Files

    private var files: some View {
        Section("Files") {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Files", selection: toPhotos ? .constant(ExportKind.compressed) : $model.kind) {
                    Text("HIF/JPG").tag(ExportKind.compressed)
                    Text("RAW").tag(ExportKind.raw)
                    Text("Both").tag(ExportKind.both)
                }
                .pickerStyle(.segmented)
                .disabled(toPhotos)
                .accessibilityIdentifier("export.kind")
                Text(toPhotos ? "Photos gets the HIF/JPG, with its stars." : "Plus their .xmp sidecars, always.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: To

    private var destination: some View {
        Section("To") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("To", selection: $model.destination) {
                    Label("Folder", systemImage: "folder").tag(ExportModel.Destination.folder)
                    Label("Photos", systemImage: "photo.on.rectangle").tag(ExportModel.Destination.photos)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("export.destination")
                if toPhotos {
                    photosTarget
                } else {
                    folderTarget
                }
            }
        }
    }

    @ViewBuilder private var folderTarget: some View {
        if let target = model.target {
            targetRow(target)
            if model.sameFolder {
                Text("That’s the folder these photos are in. Choose another one.")
                    .font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("export.sameFolder")
            } else if let problem = model.targetProblem {
                Text(problem).font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("export.targetProblem")
            } else if let check = model.check {
                targetSummary(check, leftovers: model.listing?.leftovers.count ?? 0)
            }
        } else {
            Button { picking = true } label: {
                Label("Choose folder…", systemImage: "folder").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("export.choose")
            Button { choosingServer = true } label: {
                Label("Saved Server…", systemImage: "server.rack").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("export.chooseServer")
            Text("An SSD, a NAS share, iCloud Drive or a folder on this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone").")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var photosTarget: some View {
        VStack(spacing: 0) {
            Button { model.chooseAlbum(nil) } label: {
                HStack {
                    Text("Library only")
                    Spacer()
                    if model.album == nil { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }
                .padding(12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("export.libraryOnly")
            .accessibilityValue(model.album == nil ? "chosen" : "")
            Divider().padding(.leading, 12)
            Button { choosingAlbum = true } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.album.map { "Album: \($0.path)" } ?? "Album")
                        if model.album == nil {
                            Text("Asks for full Photos access").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if model.album != nil {
                        Image(systemName: "checkmark").foregroundStyle(.tint)
                    } else {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("export.album")
            .accessibilityValue(model.album?.title ?? "")
        }
        .background(.fill.tertiary, in: .rect(cornerRadius: 14))
        let there = model.alreadyInPhotos
        if model.album != nil, model.inAlbum == nil {
            HStack(spacing: 8) { ProgressView(); Text("Checking the album…") }.font(.caption).foregroundStyle(.secondary)
        } else {
            if !there.isEmpty {
                let maybe = Set(model.maybeInPhotos.map(\.key))
                Note(text: "\(there.count) already in Photos, skipped", tint: .primary, open: $photosOpen, id: "export.alreadyInPhotos") {
                    NameList(title: model.addAgain ? "In the album" : model.album == nil ? "Sent before" : "Sent before or in the album",
                             names: there.filter { model.addAgain || !maybe.contains($0.key) }.map(\.file.name))
                    if !model.addAgain, !maybe.isEmpty {
                        NameList(title: "Maybe in Photos (PhotoX was stopped while adding them; check Photos)",
                                 names: model.maybeInPhotos.map(\.file.name))
                    }
                }
            }
            let sent = model.sentBefore.count
            if sent > 0 {
                Toggle(isOn: $model.addAgain) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add the \(sent) sent before again")
                        Text(model.album == nil
                             ? "If you deleted them in Photos. Otherwise Photos gets a second copy."
                             : "If you deleted them in Photos. Those already in the album stay skipped.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.fill.tertiary, in: .rect(cornerRadius: 10))
                .accessibilityIdentifier("export.addAgain")
            }
        }
        Text("Stars go along as Photos ratings, labels as keywords (photox-green…).")
            .font(.caption).foregroundStyle(.secondary)
    }

    /// The target's folder card: path, server, space and format, each on
    /// its own row; Change on the right.
    private func targetRow(_ target: URL) -> some View {
        FolderCard(name: target.lastPathComponent, kind: model.targetDetails?.kind ?? model.targetLocation?.kind ?? .onDevice,
                   details: model.targetDetails, status: model.scanning ? "Reading the folder…" : nil, id: "export.target") {
            if model.scanning {
                ProgressView()
            } else {
                Menu("Change") {
                    Button("Folder in Files…", systemImage: "folder") { picking = true }
                        .accessibilityIdentifier("export.change.files")
                    Button("Saved Server…", systemImage: "server.rack") { choosingServer = true }
                        .accessibilityIdentifier("export.change.server")
                }
                .accessibilityIdentifier("export.change")
            }
        }
        .overlay { if model.sameFolder { RoundedRectangle(cornerRadius: 14).stroke(.red, lineWidth: 1.5) } }
    }

    @ViewBuilder private func targetSummary(_ check: TargetCheck, leftovers: Int) -> some View {
        if check.isEmpty && leftovers == 0 {
            Text("The folder is empty.").font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("export.targetEmpty")
        } else {
            // The folded line says what happens; the details only add to it.
            let other = Self.otherFiles(check)
            Note(text: Self.targetLine(check, leftovers: leftovers), tint: .primary, open: $targetOpen, id: "export.targetSummary") {
                VStack(alignment: .leading, spacing: 6) {
                    if !check.identical.isEmpty {
                        Text("**Already there**: same name, size and date.")
                    }
                    if check.existingFiles > 0 {
                        let newest = check.newest.map { ", newest \(Self.date($0))" } ?? ""
                        let count = other > 0 ? "\(check.existingFiles.formatted()) files, " : ""
                        Text("**In the folder**: \(count)\(ExportModel.size(check.existingBytes))\(newest)")
                    }
                    if !check.differing.isEmpty {
                        Text("**Differ**: same name, but not the same file. Export asks first:").foregroundStyle(.orange)
                        ForEach(Array(check.differing.prefix(20).enumerated()), id: \.offset) { _, d in
                            Text("\(Text(d.ours.name).monospaced()) \(ExportModel.size(d.ours.size)) · \(Self.date(d.ours.modificationTimeNanos)), there \(ExportModel.size(d.theirs.size)) · \(Self.date(d.theirs.modificationTimeNanos))")
                        }
                        if check.differing.count > 20 { Text("and \(check.differing.count - 20) more") }
                    }
                    if leftovers > 0 {
                        Text("**\(leftovers) unfinished \(leftovers == 1 ? "copy" : "copies")** from an earlier export (hidden .photox-part files), left as they are")
                    }
                }
            }
        }
    }

    /// Files in the target that share no name with what's exported.
    static func otherFiles(_ check: TargetCheck) -> Int {
        max(0, check.existingFiles - check.identical.count - check.differing.count)
    }

    /// "32 already there, skipped · 4 differ · 5 other files".
    static func targetLine(_ check: TargetCheck, leftovers: Int) -> String {
        let other = otherFiles(check)
        var parts: [String] = []
        if !check.identical.isEmpty { parts.append("\(check.identical.count.formatted()) already there, skipped") }
        if !check.differing.isEmpty { parts.append("\(check.differing.count.formatted()) \(check.differing.count == 1 ? "differs" : "differ")") }
        if other > 0 { parts.append("\(other.formatted()) other \(other == 1 ? "file" : "files")") }
        if parts.isEmpty { parts.append("\(leftovers) unfinished \(leftovers == 1 ? "copy" : "copies")") }
        return parts.joined(separator: " · ")
    }

    static func date(_ nanos: Int64) -> String {
        Date(timeIntervalSince1970: Double(nanos) / 1e9).formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    // MARK: Footer

    @ViewBuilder private var footer: some View {
        switch model.run {
        case .idle:
            VStack(spacing: 6) {
                Button { export() } label: {
                    Text(exportLabel).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(model.blocked != nil)
                .accessibilityIdentifier("export.start")
                if let why = model.blocked {
                    Text(why).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .accessibilityIdentifier("export.blocked")
                }
                if model.waiting != nil {
                    HStack {
                        Text("Exports once that’s done.").font(.caption)
                            .accessibilityIdentifier("export.waiting")
                        Button("Cancel") { model.cancelWaiting() }
                            .buttonStyle(.bordered)
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("export.waitingCancel")
                    }
                }
            }
        case .copying(let p):
            running(done: p.filesDone, total: p.filesTotal, unit: "files",
                    sizes: "\(ExportModel.size(p.bytesDone)) of \(ExportModel.size(p.bytesTotal))",
                    fraction: Double(p.bytesDone) / Double(max(p.bytesTotal, 1)), current: p.current,
                    left: model.secondsLeft(done: Double(p.bytesDone), total: Double(p.bytesTotal)))
        case .adding(let p):
            running(done: p.done, total: p.total, unit: "photos", sizes: nil,
                    fraction: Double(p.done) / Double(max(p.total, 1)), current: p.current,
                    left: model.secondsLeft(done: Double(p.done), total: Double(p.total)))
        case .copied(let outcome):
            finished(copiedResult(outcome))
        case .added(let outcome):
            finished(addedResult(outcome))
        }
    }

    private func running(done: Int, total: Int, unit: String, sizes: String?, fraction: Double, current: String?, left: Double?) -> some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(Text(done.formatted()).font(.title3.bold())) / \(total.formatted()) \(unit)")
                Spacer()
                if let sizes { Text(sizes) }
            }
            .font(.subheadline.monospacedDigit())
            ProgressView(value: fraction)
            HStack {
                Text(current ?? "").font(.caption.monospaced()).lineLimit(1)
                Spacer()
                if let left { Text(Self.timeLeft(left)).font(.caption.monospacedDigit()) }
            }
            .foregroundStyle(.secondary)
            Button(role: .destructive) { model.requestStop() } label: {
                Text("Stop").fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .tint(.red)
            .accessibilityIdentifier("export.stop")
            Text("Stay in PhotoX until it’s done. Switching to another app or locking the screen can stop the export.")
                .font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
                .accessibilityIdentifier("export.warning")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("export.progress")
    }

    private struct Summary {
        var ok: Bool
        var title: String
        var failure: String?
        var lines: [String]
    }

    private func finished(_ r: Summary) -> some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(r.ok ? .green : .orange)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.title).fontWeight(.semibold)
                    if let failure = r.failure { Text(failure).font(.caption).foregroundStyle(.red) }
                    ForEach(r.lines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("export.result")
            Button { app.closeExport() } label: {
                Text("Done").fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .accessibilityIdentifier("export.done")
        }
    }

    private func copiedResult(_ o: Exporter.Outcome) -> Summary {
        let ok = o.failure == nil && !o.stopped
        let files = "\(o.copied.formatted()) \(o.copied == 1 ? "file" : "files")"
        var extra: [String] = model.target.map { ["to \($0.lastPathComponent)"] } ?? []
        if o.identical > 0 { extra.append("\(o.identical) identical skipped") }
        if o.replaced > 0 { extra.append("\(o.replaced) replaced") }
        if !o.skipped.isEmpty { extra.append("\(o.skipped.count) kept as they were") }
        var lines = [extra.joined(separator: " · ")]
        if !ok { lines.insert("\(files) exported before that.", at: 0) }
        return Summary(ok: ok, title: ok ? "\(files) exported · \(ExportModel.size(o.bytes))" : o.failure != nil ? "Export stopped" : "Stopped",
                       failure: o.failure, lines: lines.filter { !$0.isEmpty })
    }

    private func addedResult(_ o: PhotosExporter.Outcome) -> Summary {
        let ok = o.failure == nil && !o.stopped
        let photos = "\(o.added.formatted()) \(o.added == 1 ? "photo" : "photos")"
        var extra = ["to \(model.album?.path ?? "Photos")"]
        if o.alreadyThere > 0 { extra.append("\(o.alreadyThere) already there, skipped") }
        var lines = [extra.joined(separator: " · ")]
        if !ok { lines.insert("\(photos) added before that.", at: 0) }
        if o.scoreRefused { lines.append("Photos didn’t take the stars and keywords, so they were added without them.") }
        return Summary(ok: ok, title: ok ? "\(photos) added" : o.failure != nil ? "Export stopped" : "Stopped",
                       failure: o.failure, lines: lines)
    }

    /// "Export 236 files · 5.8 GB" (files already there unchanged are left
    /// out); "Add 95 photos to Photos".
    private var exportLabel: String {
        if toPhotos {
            let n = model.photosToAdd
            return "Add \(n.formatted()) \(n == 1 ? "photo" : "photos") to \(model.album?.title ?? "Photos")"
        }
        let files = model.filesToCopy(.replace) ?? model.plan.files
        let bytes = files.reduce(0) { $0 + $1.fingerprint.size }
        return "Export \(files.count.formatted()) \(files.count == 1 ? "file" : "files") · \(ExportModel.size(bytes))"
    }

    /// Shows the confirm alert again (`ExportModel.reconfirm`): never over
    /// the folder picker or the album list, and not while an alert is still
    /// closing (asked for from its own button), but a turn after it's gone.
    private func reask() async {
        // Taken once, here: whatever happens below, a page appearing again
        // never asks unprompted.
        guard let ask = model.takeReask() else { return }
        // UIKit drops an alert asked for while another is still closing
        // (asked for from its own button): wait until it's gone (at most
        // 3 s), and let SwiftUI see it closed before showing it again.
        var waited = 0
        while alertOnScreen(), waited < 60 {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            waited += 1
        }
        // Still one up: never close an alert that isn't ours.
        guard !alertOnScreen() else { return }
        confirming = false
        #if DEBUG
        let settle = 100 + TestLaunch.current.exportReaskDelayMs
        #else
        let settle = 100
        #endif
        do { try await Task.sleep(for: .milliseconds(settle)) } catch { return }
        // Only while this window's page is open and in front now.
        guard model.stillAsks(ask), app.export === model, anchor.view?.window?.windowScene?.activationState == .foregroundActive,
              !picking, !choosingServer, !choosingAlbum else { return }
        model.askToConfirm()
        confirming = true
    }

    /// An alert is up or still closing in this page's window.
    private func alertOnScreen() -> Bool {
        var next = anchor.view?.window?.rootViewController?.presentedViewController
        while let shown = next {
            if shown is UIAlertController { return true }
            next = shown.presentedViewController
        }
        return false
    }

    @MainActor final class Anchor {
        weak var view: UIView?
    }

    private struct WindowAnchor: UIViewRepresentable {
        let anchor: Anchor
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            anchor.view = view
            return view
        }
        func updateUIView(_ view: UIView, context: Context) { anchor.view = view }
    }

    private func export() {
        if model.needsConfirmation {
            model.askToConfirm()
            confirming = true
        } else {
            model.start(.keep)   // nothing there to replace
        }
    }

    private var confirmTitle: String {
        if !toPhotos, let check = model.confirming, !check.isEmpty, let target = model.target {
            return "Export into “\(target.lastPathComponent)”?"
        }
        return "Export now?"
    }

    private var confirmMessage: String {
        var parts: [String] = []
        if !toPhotos, let check = model.confirming, !check.isEmpty {
            parts.append("It already has \(check.existingFiles.formatted()) \(check.existingFiles == 1 ? "file" : "files").")
            if !check.identical.isEmpty { parts.append("\(check.identical.count) identical \(check.identical.count == 1 ? "one is" : "ones are") skipped.") }
            if !check.differing.isEmpty {
                let n = check.differing.count
                parts.append("\(n) \(n == 1 ? "file with the same name differs" : "files with the same names differ").")
                if let short = model.replaceShort {
                    parts.append("There isn’t space to replace \(n == 1 ? "it" : "them") as well: that export needs \(ExportModel.size(short.need)) in all, and \(ExportModel.size(short.free)) is free.")
                }
            }
        }
        if !model.unsaved.isEmpty, !toPhotos {
            let n = model.unsaved.count
            parts.append("\(n) \(n == 1 ? "photo has" : "photos have") score changes not saved; \(n == 1 ? "its" : "their") .xmp may be older.")
        }
        return parts.joined(separator: " ")
    }

    static func timeLeft(_ seconds: Double) -> String {
        if seconds < 60 { return "about \(max(1, Int(seconds.rounded()))) s left" }
        return "about \(Int((seconds / 60).rounded(.up))) min left"
    }
}

/// A titled part of the page.
private struct Section<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            content
        }
    }
}

/// One line with Details; tapping it unfolds the full list.
private struct Note<Details: View>: View {
    var text: String
    var tint: Color
    @Binding var open: Bool
    var id: String
    @ViewBuilder var details: Details

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(text).foregroundStyle(tint).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Text(open ? "Hide" : "Details").foregroundStyle(.tint)
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.tint)
                }
                .font(.footnote)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(tint == .primary ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(tint.opacity(0.14)),
                            in: .rect(cornerRadius: 10))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
            .accessibilityValue(open ? "open" : "folded")
            if open {
                details
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .accessibilityIdentifier(id + ".details")
            }
        }
    }
}

/// "No RAW DSC04102 DSC04177 …", at most 60 names.
private struct NameList: View {
    var title: String
    var names: [String]

    var body: some View {
        let shown = names.prefix(60).joined(separator: " ")
        let more = names.count > 60 ? " and \(names.count - 60) more" : ""
        Text("**\(title)** \(Text(shown).monospaced())\(more)")
    }
}

/// The grid's filter as chips: stars, ✕, ○, labels, days; "All photos"
/// when there's none.
struct FilterChips: View {
    var filter: PhotoFilter

    var body: some View {
        FlowLayout(spacing: 6) {
            if !filter.isActive {
                chip { Text("All photos") }
            }
            ForEach(ScoreKind.all.filter(filter.kinds.contains), id: \.self) { kind in
                chip {
                    switch kind {
                    case .stars(let n): Text("\(Text("★").foregroundStyle(.yellow)) \(n)")
                    case .rejected: Text("\(Text("✕").foregroundStyle(.red)) Rejected")
                    case .unrated: Text("○ Unrated")
                    }
                }
            }
            ForEach(ColorLabel.allCases.filter { filter.labels.contains($0) }, id: \.self) { label in
                chip { HStack(spacing: 4) { Circle().fill(Tile.color(label)).frame(width: 8, height: 8); Text(label.rawValue.capitalized) } }
            }
            if filter.labels.contains(nil) { chip { Text("No label") } }
            if !filter.days.isEmpty {
                chip { Label(DaysList.sorted(filter.days).map(DaysList.title).joined(separator: ", "), systemImage: "calendar") }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("export.filter")
    }

    private func chip<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(filter.isActive ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(.fill.secondary), in: .capsule)
    }
}

/// Lays its children out in rows, wrapping when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [], row = Row()
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.items.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(i)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}
