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
    /// The choice made in the first alert, asked about once more.
    @State private var second: ConflictChoice?
    @State private var secondQuestion: ConflictQuestion?
    @State private var confirmingSecond = false
    /// A view in this page's window (to see its alerts).
    @State private var anchor = Anchor()
    @State private var missingOpen = false
    @State private var unsavedOpen = false
    @State private var targetOpen = false
    @State private var clashesOpen = false
    @State private var sameNamedOpen = false
    @State private var suffixedOpen = false
    @State private var keptBothOpen = false
    @State private var alreadyNamedOpen = false
    @State private var maybeThereOpen = false
    @State private var photosOpen = false
    /// The open folder's path inside its card, share or this device.
    @State private var source: FolderDetails?

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { scroll in
                ScrollView {
                    content
                        .frame(maxWidth: 900)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                }
                // What was found in the folder is at the page's end, on an
                // iPhone below the edge: brought into view as it comes.
                .task(id: targetNews) {
                    guard targetNews != .none, !toPhotos else { return }
                    try? await Task.sleep(for: .milliseconds(100))
                    withAnimation { scroll.scrollTo("export.to", anchor: .bottom) }
                }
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
            firstChoices
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
        .alert(secondQuestion?.title ?? "", isPresented: $confirmingSecond, presenting: secondQuestion) { question in
            Button(question.button, role: question.replaces ? .destructive : nil) { model.start(question.choice) }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
        // Asked from the first alert's own button; cancelled with the page.
        .task(id: second) { await askAgain() }
        // Cancelled with the page (and by a newer ask).
        .task(id: model.reconfirm) { await reask() }
        .background(WindowAnchor(anchor: anchor).accessibilityHidden(true))
        #if DEBUG
        .onChange(of: confirming) {
            model.testAlertUp = confirming
            if confirming { model.testAlertsShown += 1 }
        }
        .onChange(of: confirmingSecond) { model.testSecondQuestion = confirmingSecond ? secondQuestion.map { $0.title + "\n" + $0.message } : nil }
        #endif
        // A choice waiting when the user leaves never starts behind their back.
        .onChange(of: phase) { if phase == .background { model.leftApp(); if !confirmingSecond { second = nil } } }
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

    private enum TargetNews { case none, reading, read }
    private var targetNews: TargetNews {
        model.readingProgress != nil ? .reading : !model.scanning && (model.check != nil || model.targetProblem != nil) ? .read : .none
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
    private var noun: ExportNoun { model.noun }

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
                if model.folders > 1 {
                    Text("From \(model.folders) folders, into one." + (model.collapsed == 0 ? "" : model.collapsed == 1 ? " One is collapsed in the grid." : " \(model.collapsed) are collapsed in the grid.")).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("export.folders")
                }
                // So "everything is here" is never read as "the whole card is".
                if let left = model.notIncluded {
                    Text("Not included: \(left)").font(.caption).foregroundStyle(.orange).accessibilityIdentifier("export.notIncluded")
                }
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
                    Text(model.photos.count == 1 ? noun.one : noun.many).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("export.photos")
                FilterChips(filter: model.filter, all: "All \(noun.many)")
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                    if noun != .clip {
                        row("HIF/JPG", all.count(.compressed), on: toPhotos || model.kind != .raw)
                        row("RAW", all.count(.raw), on: !toPhotos && model.kind != .compressed)
                    }
                    if model.hasClips {
                        row("Video", all.count(.video), on: !toPhotos)
                        row("Proxy", all.count(.proxy), on: !toPhotos)
                        row("Thumbnail", all.count(.clipThumbnail), on: !toPhotos)
                        row("Camera XML", all.count(.clipInfo), on: !toPhotos)
                    }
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
                            : "\(noun.count(n)) \(n == 1 ? "has" : "have") score changes not saved",
                         tint: .orange, open: $unsavedOpen, id: "export.unsaved") {
                        NameList(title: "Their .xmp may be older", names: model.unsavedNames)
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

    @ViewBuilder private var files: some View {
        if noun == .clip {
            Section("Files") { clipFiles }
        } else {
            imageFiles
        }
    }

    private var clipFiles: some View {
        Text("Every file of each video: the full one, the proxy, the camera’s thumbnail and XML, and the .xmp with your rating. All side by side in one folder.")
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityIdentifier("export.clipFiles")
    }

    private var imageFiles: some View {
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
                if model.hasClips, !toPhotos { clipFiles }
            }
        }
    }

    // MARK: To

    private var destination: some View {
        Section("To") {
            VStack(alignment: .leading, spacing: 8) {
                // Photos takes no videos from here yet.
                if noun != .clip {
                    Picker("To", selection: $model.destination) {
                        Label("Folder", systemImage: "folder").tag(ExportModel.Destination.folder)
                        Label("Photos", systemImage: "photo.on.rectangle").tag(ExportModel.Destination.photos)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("export.destination")
                }
                if toPhotos, model.photosPlan.clips > 0 {
                    let n = model.photosPlan.clips
                    Text("\(n == 1 ? "The video isn’t" : "The \(n.formatted()) videos aren’t") added: Photos gets only photos from PhotoX for now.")
                        .font(.caption).foregroundStyle(.orange)
                        .accessibilityIdentifier("export.photosNoVideos")
                }
                if toPhotos {
                    photosTarget
                } else {
                    sharedNamesNote
                    folderTarget
                }
            }
            .id("export.to")
        }
    }

    @ViewBuilder private var folderTarget: some View {
        if let target = model.target {
            targetRow(target)
            if let progress = model.readingProgress { readingTarget(progress) }
            if model.sameFolder {
                Text("That’s the folder that’s open, or one inside it. Choose another one.")
                    .font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("export.sameFolder")
            } else if let problem = model.targetProblem {
                Text(problem).font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("export.targetProblem")
            } else if let check = model.check {
                if !check.otherPhotos.isEmpty { otherPhotosNote(check.otherPhotos) }
                otherNamesNotes
                if !check.sameNamed.isEmpty {
                    Note(text: "\(check.sameNamed.count.formatted()) \(noun.many) left out: they share names with each other", tint: .orange,
                         open: $sameNamedOpen, id: "export.sameNamed") {
                        VStack(alignment: .leading, spacing: 6) {
                            NameList(title: "Left out", names: check.sameNamed, most: .max)
                            Text(model.hasClips ? "One folder can’t hold two files with the same name. Export them into different folders." : "They’re in different subfolders, and one folder can’t hold two photos with the same name. Export each subfolder on its own.")
                        }
                    }
                }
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

    /// How far reading the target is, as when a shoot opens.
    private func readingTarget(_ p: ExportModel.ReadingProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if p.total > 0 {
                    Text("\(Text(p.done.formatted()).font(.title3.bold())) / \(p.total.formatted()) files")
                } else {
                    Text("Listing…")
                }
                Spacer()
                if p.total > 0 {
                    Text(Self.readingTime(p)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline.monospacedDigit())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("export.reading.count")
            if p.total > 0 {
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
            } else {
                ProgressView(value: 0)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(model.hasClips ? "Reading what’s in the folder: sizes, dates, and which videos are there." : "Reading what’s in the folder: sizes, dates, and when the photos were taken.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("Cancel") { model.cancelReading() }
                    .font(.caption.weight(.semibold))
                    .accessibilityIdentifier("export.reading.cancel")
            }
        }
        .padding(12)
        .background(.fill.tertiary, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("export.reading")
    }

    /// "About 12 s left · 340 files/s", as on the indexing screen.
    static func readingTime(_ p: ExportModel.ReadingProgress) -> String {
        guard let left = p.secondsLeft else { return "Estimating…" }
        let rate = p.filesPerSecond.map { " · \(Int($0.rounded()).formatted()) files/s" } ?? ""
        return (left < 1 ? "Almost done" : "About \(Int(left.rounded(.up))) s left") + rate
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

    /// Photos of the shoot that share a name: what they're called there.
    @ViewBuilder private var sharedNamesNote: some View {
        let n = model.naming.suffixed.count
        if n > 0 {
            Note(text: "\(noun.count(n)) \(n == 1 ? "shares its name" : "share names") in this shoot: capture time added", tint: .primary,
                 open: $suffixedOpen, id: "export.suffixed") {
                VStack(alignment: .leading, spacing: 6) {
                    RenamedList(lines: suffixedOpen ? model.renamed(model.naming.suffixed) : [])
                    Text("The same for all files of a \(noun.one), and the same in every export. Your originals keep their names.")
                    Button("Leave Them Out") { model.addsSuffixes = false }
                        .accessibilityIdentifier("export.leaveOut")
                }
            }
        } else if !model.addsSuffixes, model.sharingNames > 0 {
            Note(text: "\(noun.count(model.sharingNames)) share a name with another \(noun.one) of this shoot", tint: .orange,
                 open: $suffixedOpen, id: "export.notSuffixed") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("One folder can’t hold two \(noun.many) with the same name. With the capture time in their names, all of them can go.")
                    Button("Add the Capture Time") { model.addsSuffixes = true }
                        .accessibilityIdentifier("export.addSuffixes")
                }
            }
        }
    }

    /// Photos called something else in this folder than the camera calls them.
    @ViewBuilder private var otherNamesNotes: some View {
        let naming = model.naming, both = model.keepsBoth ? naming.keepBoth.count : 0
        if both > 0 {
            Note(text: "\(both.formatted()) \(both == 1 ? "name is" : "names are") used by \(both == 1 ? "another \(noun.one)" : "other \(noun.many)") there: capture time added to yours", tint: .primary,
                 open: $keptBothOpen, id: "export.keptBoth") {
                VStack(alignment: .leading, spacing: 6) {
                    RenamedList(lines: keptBothOpen ? model.renamed(naming.keepBoth.keys) : [])
                    Button("Ask Again") { model.dontKeepBoth() }
                }
            }
        }
        if !naming.alreadyNamed.isEmpty {
            let n = naming.alreadyNamed.count
            Note(text: "\(noun.count(n)) \(n == 1 ? "is" : "are") already here and \(n == 1 ? "keeps its name" : "keep their names") there", tint: .primary,
                 open: $alreadyNamedOpen, id: "export.alreadyNamed") {
                VStack(alignment: .leading, spacing: 6) {
                    NameList(title: "There as", names: naming.alreadyNamed.values.sorted(), most: .max)
                }
            }
        }
        if !naming.maybeThere.isEmpty {
            let n = naming.maybeThere.count
            Note(text: "\(noun.count(n)) may already be here under another name", tint: .orange,
                 open: $maybeThereOpen, id: "export.maybeThere") {
                VStack(alignment: .leading, spacing: 6) {
                    NameList(title: "Maybe the same:", names: naming.maybeThere.values.sorted(), most: .max)
                    Text("Their capture times have no fractions of a second, so PhotoX can’t be certain. Yours \(n == 1 ? "is" : "are") exported under \(n == 1 ? "its" : "their") own name, and what’s there isn’t touched.")
                }
            }
        }
    }

    /// Photos whose name another photo has there: Export asks, twice.
    private func otherPhotosNote(_ photos: [PhotoConflict]) -> some View {
        let n = photos.count, stuck = photos.filter { !$0.canReplace }
        return Note(text: "\(n.formatted()) \(n == 1 ? "name is" : "names are") used by \(n == 1 ? "another \(noun.one)" : "other \(noun.many)") there", tint: .orange,
                    open: $clashesOpen, id: "export.clashes") {
            VStack(alignment: .leading, spacing: 6) {
                NameList(title: "Different \(noun.many), same names", names: photos.map(\.stem), most: .max)
                Text("Export asks first. Skip leaves these \(noun.many) out. Replace puts yours in and takes the other \(noun.one) out, with its old .xmp: files of two \(noun.many) are never mixed.")
                let both = photos.compactMap { model.naming.keepBoth[$0.id] }
                if !both.isEmpty { NameList(title: "Keep Both leaves theirs alone and exports yours as", names: both, most: .max) }
                let over = photos.filter(\.canReplace).flatMap(\.overwritten), old = photos.filter(\.canReplace).flatMap(\.removed)
                if !over.isEmpty { NameList(title: "Replace overwrites", names: over, most: .max) }
                if !old.isEmpty { NameList(title: "Replace deletes", names: old, most: .max) }
                if !stuck.isEmpty {
                    NameList(title: "Can’t be replaced, other files are in the way:", names: stuck.flatMap(\.inTheWay), most: .max)
                    Text("Export those into a new folder.")
                }
            }
        }
    }

    /// Everything is in the folder already: said clearly, not as a grey line.
    private func allThereCard(_ there: ExportModel.AllThere) -> some View {
        let files = model.plan.files.count, photos = model.plan.items.count, unsaved = model.unsaved.count
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: there == .yes ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(there == .yes ? .green : .orange).font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    if there == .yes {
                        Text("Everything is already here").fontWeight(.semibold)
                        Text("\(files == 1 ? "The file" : "All \(files.formatted()) files") of \(photos == 1 ? "this \(noun.one)" : "these \(noun.count(photos))") \(files == 1 ? "matches" : "match") by name, size, and \(noun == .photo ? "date or capture time" : noun == .clip ? "date or video ID" : "date, capture time or video ID").")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("All files are here, but score changes aren’t saved").fontWeight(.semibold)
                        Text("\(unsaved == 0 ? "Some \(noun.many) have" : "\(noun.count(unsaved)) \(unsaved == 1 ? "has" : "have")") changes that aren’t in the .xmp yet, so the .xmp here may be older.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                Button("Check Again") { model.rescan() }
                    .font(.caption.weight(.semibold))
                    .accessibilityIdentifier("export.checkAgain")
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background((there == .yes ? Color.green : .orange).opacity(0.14), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("export.allThere")
    }

    /// Every photo is there, and only ratings (.xmp files) differ.
    private var ratingsDiffer: RatingsText? {
        guard model.sidecars != nil, let ratings = RatingsText(model.check, model.changes, photos: model.plan.items.count, noun: noun), ratings.newFiles == 0 else { return nil }
        return ratings
    }

    /// "Comparing ratings… 120 of 400".
    private var comparingText: String {
        "Comparing ratings…" + (model.comparedCount.map { " \($0.done.formatted()) of \($0.total.formatted())" } ?? "")
    }

    private func ratingsCard(_ ratings: RatingsText) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "star.circle.fill").foregroundStyle(.tint).font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    Text(ratings.allHere).fontWeight(.semibold)
                    Text(model.isComparing ? comparingText : [ratings.differ + ".", ratings.alsoLost].compactMap(\.self).joined(separator: " ")).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                Button("Check Again") { model.rescan() }
                    .font(.caption.weight(.semibold))
                    .accessibilityIdentifier("export.checkAgain")
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("export.ratingsDiffer")
    }

    @ViewBuilder private func targetSummary(_ check: TargetCheck, leftovers: Int) -> some View {
        let all = model.allThere, ratings = ratingsDiffer
        if let all { allThereCard(all) }
        if let ratings { ratingsCard(ratings) }
        if all != nil && Self.otherFiles(check) == 0 && leftovers == 0 {
            EmptyView()
        } else if check.isEmpty && leftovers == 0 {
            Text("The folder is empty.").font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("export.targetEmpty")
        } else {
            // The folded line says what happens; the details only add to it.
            let other = Self.otherFiles(check)
            Note(text: Self.targetLine(check, of: all == nil ? model.plan.files.count : nil, changes: model.changes, leftovers: leftovers), tint: .primary, open: $targetOpen, id: "export.targetSummary") {
                VStack(alignment: .leading, spacing: 6) {
                    if !check.identical.isEmpty {
                        Text("**Already there**: same name, size and date, \(noun == .photo ? "images with the same capture time" : noun == .clip ? "videos with the same video ID" : "with the same capture time or video ID") too.")
                    }
                    if check.existingFiles > 0 {
                        let newest = check.newest.map { ", newest \(Self.date($0))" } ?? ""
                        let count = other > 0 ? "\(check.existingFiles.formatted()) files, " : ""
                        Text("**In the folder**: \(count)\(ExportModel.size(check.existingBytes))\(newest)")
                    }
                    if check.sidecarPairs.count > 0, let changes = model.changes {
                        Text("**The \(noun.many) are the same**, their .xmp files differ. There → yours:")
                        // All of them: the question names only a few.
                        Text(changes.map(RatingsText.line).joined(separator: "\n"))
                        if let lost = RatingsText.lost(changes) { Text(lost).foregroundStyle(.orange) }
                    }
                    if check.differing.count > check.sidecarPairs.count {
                        Text("**Differ**: the same \(noun.one), but not the same file. Export asks first:").foregroundStyle(.orange)
                        let sidecars = Set(check.sidecarPairs.map(\.theirs.name)), differing = check.differing.filter { !sidecars.contains($0.theirs.name) }
                        ForEach(Array(differing.prefix(20).enumerated()), id: \.offset) { _, d in
                            Text("\(Text(d.ours.name).monospaced()) \(ExportModel.size(d.ours.size)) · \(Self.date(d.ours.modificationTimeNanos)), there \(ExportModel.size(d.theirs.size)) · \(Self.date(d.theirs.modificationTimeNanos))")
                        }
                        if differing.count > 20 {
                            NameList(title: "And \(differing.count - 20) more", names: differing.dropFirst(20).map(\.ours.name), most: .max)
                        }
                        let old = check.changed.flatMap(\.removed)
                        if !old.isEmpty { NameList(title: "Old sidecars Replace deletes", names: old, most: .max) }
                    }
                    if leftovers > 0 {
                        Text("**\(leftovers) unfinished \(leftovers == 1 ? "copy" : "copies")** from an earlier export (hidden .photox-part files), left as they are")
                    }
                }
            }
        }
    }

    /// Files in the target that aren't what's exported, another photo's
    /// under the same name included.
    static func otherFiles(_ check: TargetCheck) -> Int {
        max(0, check.existingFiles - check.identical.count - check.differing.count)
    }

    /// "32 of 284 already there · 4 ratings differ · 5 other files"; without the
    /// first part when the card above says that all are (`total` nil).
    static func targetLine(_ check: TargetCheck, of total: Int?, changes: [SidecarChange]?, leftovers: Int) -> String {
        let other = otherFiles(check)
        var parts: [String] = []
        if let total, !check.identical.isEmpty { parts.append("\(check.identical.count.formatted()) of \(total.formatted()) already there") }
        let sidecars = check.sidecarPairs.count, files = check.differing.count - sidecars
        if sidecars > 0 { parts.append("\(RatingsText.count(sidecars, changes)) \(sidecars == 1 ? "differs" : "differ")") }
        if files > 0 { parts.append("\(files.formatted()) \(files == 1 ? "file differs" : "files differ")") }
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
                .disabled(model.blocked != nil || model.isComparing)
                .accessibilityIdentifier("export.start")
                // The card above says it already.
                if let why = model.blocked ?? (model.isComparing ? comparingText : nil), model.allThere != .yes {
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
        case .copying(let p) where p.phase != .copying:
            running(done: p.filesDone, total: p.filesTotal, unit: "files", doing: p.phase == .checking ? "Checking " : "Looking at the folder: ", sizes: nil,
                    fraction: Double(p.filesDone) / Double(max(p.filesTotal, 1)), current: nil, left: nil)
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

    private func running(done: Int, total: Int, unit: String, doing: String = "", sizes: String?, fraction: Double, current: String?, left: Double?) -> some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(doing)\(Text(done.formatted()).font(.title3.bold())) / \(total.formatted()) \(unit)")
                Spacer()
                if let sizes { Text(sizes) }
            }
            .font(.subheadline.monospacedDigit())
            ProgressView(value: fraction)
            HStack {
                Text(current ?? " ").font(.caption.monospaced()).lineLimit(1)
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
        /// Photos left alone because of a conflict the user hasn't seen.
        var review = false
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
            if r.review {
                Button { app.reviewExport() } label: {
                    Text("Review").fontWeight(.semibold).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("export.review")
            }
            Button { app.closeExport() } label: {
                Text("Done").fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .accessibilityIdentifier("export.done")
        }
    }

    private func copiedResult(_ o: Exporter.Outcome) -> Summary {
        let ended = o.failure == nil && !o.stopped
        let files = "\(o.copied.formatted()) \(o.copied == 1 ? "file" : "files")"
        var extra: [String] = model.target.map { ["to \($0.lastPathComponent)"] } ?? []
        if o.identical > 0 { extra.append("\(o.identical) identical skipped") }
        let updated = RatingsText.count(o.updatedSidecars, model.confirmingChanges), onlyUpdated = o.copied > 0 && o.copied == o.updatedSidecars
        if o.updatedSidecars > 0, !onlyUpdated { extra.append("\(updated) updated") }
        if o.replaced > o.updatedSidecars { extra.append("\(o.replaced - o.updatedSidecars) replaced") }
        if o.removed > 0 { extra.append("\(o.removed) old \(o.removed == 1 ? "sidecar" : "sidecars") deleted") }
        if !o.kept.isEmpty { extra.append("\(o.kept.count) kept as they were") }
        var lines = [extra.joined(separator: " · ")]
        if !ended { lines.insert("\(files) exported before that.", at: 0) }
        let left = o.leftOut + o.sameNamed
        if !left.isEmpty { lines.append("Not exported: \(ConflictQuestion.names(left)).") }
        let open = o.unconfirmed + o.unfinished
        if !o.unconfirmed.isEmpty {
            lines.append("Not touched, something changed since you were asked: \(ConflictQuestion.names(o.unconfirmed)).")
        }
        if !o.unfinished.isEmpty { lines.append("Not finished, check \(o.unfinished.count == 1 ? "it" : "them") in the folder: \(ConflictQuestion.names(o.unfinished)).") }
        let done = onlyUpdated ? "\(updated) updated" : "\(files) exported"
        var title = ended ? onlyUpdated ? done : "\(files) exported · \(ExportModel.size(o.bytes))" : o.failure != nil ? "Export stopped" : "Stopped"
        let checked = CheckedText(o.check, clips: model.hasClips)
        if ended, let checked {
            if let problem = checked.title { title = problem == CheckedText.notChecked ? "\(done), not checked" : problem }
            lines += checked.lines
        }
        let good = open.isEmpty && checked?.good != false
        return Summary(ok: ended && good, title: title, failure: o.failure, lines: lines.filter { !$0.isEmpty }, review: !good)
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
        let files = [.replaceChanged, .replaceAll].lazy.compactMap { model.filesToCopy($0) }.first { !$0.isEmpty }
            ?? (model.check == nil ? model.plan.files : [])
        if files.isEmpty, model.allThere != nil { return "Nothing to export" }
        if let ratings = ratingsDiffer { return ratings.update }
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
        guard await alertsGone() else { return }
        confirming = false
        // What changes is said, so it has to be read first.
        while model.isComparing, model.stillAsks(ask) {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard await settled() else { return }
        // Only while this window's page is open and in front now.
        guard model.stillAsks(ask), canAsk else { return }
        model.askToConfirm()
        confirming = true
    }

    /// The second question, once the first alert is gone. Nothing is
    /// copied, skipped or replaced until it's answered.
    private func askAgain() async {
        guard second != nil else { return }
        guard await alertsGone(), await settled(), canAsk, let second, !model.locksPage, !model.closed,
              let check = model.confirming, let target = model.target else {
            if !Task.isCancelled { self.second = nil }
            return
        }
        secondQuestion = ConflictQuestion(check, choice: second, target: target.lastPathComponent, changes: model.confirmingChanges, noun: noun)
        confirmingSecond = true
        // Until it's answered: the same choice made again asks again.
        while confirmingSecond { do { try await Task.sleep(for: .milliseconds(100)) } catch { return } }
        self.second = nil
    }

    /// UIKit drops an alert asked for while another is still closing (asked
    /// for from its own button): waits until it's gone, at most 3 s. False
    /// when one is still up: never close an alert that isn't ours.
    private func alertsGone() async -> Bool {
        var waited = 0
        while alertOnScreen(), waited < 60 {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
            waited += 1
        }
        return !alertOnScreen()
    }

    /// Lets SwiftUI see the last alert closed before showing the next.
    private func settled() async -> Bool {
        #if DEBUG
        let settle = 100 + TestLaunch.current.exportReaskDelayMs
        #else
        let settle = 100
        #endif
        do { try await Task.sleep(for: .milliseconds(settle)) } catch { return false }
        return true
    }

    /// This window's page is open and in front, with nothing over it.
    private var canAsk: Bool {
        app.export === model && anchor.view?.window?.windowScene?.activationState == .foregroundActive
            && !picking && !choosingServer && !choosingAlbum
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
            model.start(.skip)   // nothing there to skip or replace
        }
    }

    /// The first alert's choices. With conflicts, each leads to the second
    /// question.
    @ViewBuilder private var firstChoices: some View {
        if model.destination == .folder, let ratings = RatingsText(model.confirming, model.confirmingChanges) {
            // The photos are the same: it's about their ratings.
            if model.tooBig[.replaceChanged] == nil { Button(ratings.update) { second = .replaceChanged } }
            if ratings.newFiles > 0 { Button(ratings.keep) { second = .skip } }
        } else if model.destination == .folder, let check = model.confirming, check.asksTwice {
            let changed = check.changed.flatMap(\.overwritten).count, others = check.otherPhotos
            let replaceable = others.filter(\.canReplace).count, conflicts = changed + others.count
            if conflicts == 0 {
                Button("Export the Rest") { second = .skip }
            } else {
                let both = model.canKeepBoth
                if both > 0 {
                    // The only yes for these: nothing there changes.
                    Button(both == others.count ? "Keep Both" : "Keep Both for \(both) of them") { if model.keepBoth() { model.start(.skip) } }
                }
                Button(conflicts == 1 ? "Skip it" : changed > 0 && !others.isEmpty ? "Skip All" : "Skip those \(conflicts)") { second = .skip }
            }
            if changed > 0, model.tooBig[.replaceChanged] == nil {
                Button(others.isEmpty ? changed == 1 ? "Replace it" : "Replace those \(changed)"
                       : check.sidecarPairs.count == changed ? "Update the \(RatingsText.count(changed, model.confirmingChanges))"
                       : "Replace the \(changed == 1 ? "changed file" : "\(changed) changed files")", role: .destructive) { second = .replaceChanged }
            }
            if replaceable > 0, model.tooBig[.replaceAll] == nil {
                Button(changed > 0 ? "Replace All, also \(replaceable == 1 ? "the other \(noun.one)" : "\(replaceable) other \(noun.many)")"
                       : replaceable == 1 && others.count == 1 ? "Replace it" : "Replace \(replaceable == others.count ? "those \(replaceable)" : "\(replaceable) of them")",
                       role: .destructive) { second = .replaceAll }
            }
        } else {
            Button("Export") { model.start(.skip) }   // it showed nothing to skip or replace
        }
    }

    private var confirmTitle: String {
        if !toPhotos, let ratings = RatingsText(model.confirming, model.confirmingChanges), let target = model.target {
            return ratings.question(target.lastPathComponent)
        }
        if !toPhotos, let check = model.confirming, !check.isEmpty, let target = model.target {
            return "Export into “\(target.lastPathComponent)”?"
        }
        return "Export now?"
    }

    private var confirmMessage: String {
        var parts: [String] = []
        if !toPhotos, let ratings = RatingsText(model.confirming, model.confirmingChanges, photos: model.plan.items.count, noun: noun) {
            parts.append(ratings.message)
            if let short = model.tooBig[.replaceChanged] {
                parts.append("There isn’t space to update them: it needs \(ExportModel.size(short.need)), and \(ExportModel.size(short.free)) is free.")
            }
        } else if !toPhotos, let check = model.confirming {
            if !check.isEmpty {
                parts.append("It already has \(check.existingFiles.formatted()) \(check.existingFiles == 1 ? "file" : "files").")
                if !check.identical.isEmpty { parts.append("\(check.identical.count) identical \(check.identical.count == 1 ? "one is" : "ones are") skipped.") }
            }
            let changed = check.changed.flatMap(\.overwritten).count, others = check.otherPhotos
            if changed > 0 {
                parts.append(check.sidecarPairs.count == changed ? "\(noun.many.capitalized) that are the same: \(RatingsText.count(changed, model.confirmingChanges)) \(changed == 1 ? "differs" : "differ")."
                    : "\(changed) \(changed == 1 ? "file of the same \(noun.one) differs" : "files of the same \(noun.many) differ").")
            }
            if !others.isEmpty {
                parts.append("\(others.count) \(others.count == 1 ? "name is used by a different \(noun.one)" : "names are used by different \(noun.many)") there.")
                let stuck = others.filter { !$0.canReplace }.count
                if let example = others.lazy.compactMap({ model.naming.keepBoth[$0.id] }).first, model.canKeepBoth > 0 { parts.append("Keep Both adds the capture time to yours: \(example).") }
                if let short = model.keepBothShort { parts.append("There isn’t space to keep both: that needs \(ExportModel.size(short.need)), and \(ExportModel.size(short.free)) is free.") }
                if stuck > 0 { parts.append("\(stuck == others.count ? stuck == 1 ? "It" : "They" : "\(stuck) of them") can’t be replaced: other files are in the way.") }
            }
            if !check.sameNamed.isEmpty { parts.append("\(check.sameNamed.count) \(noun.many) share names with each other and aren’t exported.") }
            if let short = model.tooBig[.replaceChanged] ?? model.tooBig[.replaceAll], !check.conflicts.isEmpty {
                parts.append("There isn’t space to replace \(model.tooBig[.replaceChanged] == nil && changed > 0 ? "the other \(noun.many)" : "them") as well: that export needs \(ExportModel.size(short.need)) in all, and \(ExportModel.size(short.free)) is free.")
            }
        }
        if !model.unsaved.isEmpty, !toPhotos {
            let n = model.unsaved.count
            parts.append("\(noun.count(n)) \(n == 1 ? "has" : "have") score changes not saved; \(n == 1 ? "its" : "their") .xmp may be older.")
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

/// "100MSDCF/DSC00012 → DSC00012-091540", a line each.
private struct RenamedList: View {
    var lines: [String]
    var most = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines.prefix(most), id: \.self) { Text($0).monospaced() }
            if lines.count > most { Text("and \((lines.count - most).formatted()) more") }
        }
    }
}

/// "No RAW DSC04102 DSC04177 …", at most `most` names.
private struct NameList: View {
    var title: String
    var names: [String]
    var most = 60

    var body: some View {
        let shown = names.prefix(most).joined(separator: " ")
        let more = names.count > most ? " and \(names.count - most) more" : ""
        Text("**\(title)** \(Text(shown).monospaced())\(more)")
    }
}

/// The grid's filter as chips: stars, ✕, ○, labels, days; "All photos"
/// when there's none.
struct FilterChips: View {
    var filter: PhotoFilter
    /// What it says when nothing is filtered out.
    var all = "All photos"
    @Environment(WindowModel.self) private var app

    var body: some View {
        FlowLayout(spacing: 6) {
            if !filter.isActive {
                chip { Text(all) }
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
            ForEach(MediaKind.allCases.filter(filter.media.contains), id: \.self) { kind in
                chip { Label(kind == .photo ? "Photos" : "Videos", systemImage: kind == .photo ? "photo" : "video") }
            }
            if !filter.folders.isEmpty {
                chip { Label(app.folderTitles(filter.folders), systemImage: "folder") }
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
