import PhotoXFiles
import PhotoXIndexing
import SwiftUI

/// Picks the screen for the app's state.
struct RootView: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        switch model.screen {
        case .start(let message):
            // In the column's stack: on the iPhone Duo its Settings button
            // goes in the system's column, like the grid's.
            ColumnBarHost { StartView(message: message) }
        case .indexing(let state):
            IndexingView(state: state)
        case .shoot:
            ShootRoot()
        }
    }
}

/// An open shoot: the grid or the viewer in the column's stack. Nothing is
/// passed in: the shoot and the viewer are read inside the stack, so a
/// change (a score, a filter) reaches what shows it directly instead of
/// being handed down through the stack, where it was sometimes drawn only
/// with the next change.
struct ShootRoot: View {
    var body: some View {
        // One stack for both: on the iPhone Duo their buttons go in the
        // system's column (see ColumnBar.swift).
        ColumnBarHost { ShootScreen() }
            .modifier(ShootChrome())
    }
}

/// What a shoot's screens set outside the stack.
private struct ShootChrome: ViewModifier {
    @Environment(WindowModel.self) private var model

    func body(content: Content) -> some View {
        content
            // The viewer hides the clock. Outside the stack: inside, it
            // would take the Duo's column with it.
            .statusBarHidden(model.viewer != nil)
            // While a shoot is open a TV shows it: the grid, or the photo
            // the phone shows.
            .tvAccessory(model.tv) { model.tvContent() }
    }
}

/// The grid, or the viewer over it, with the tour's layer.
struct ShootScreen: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        Group {
            if let viewer = model.viewer {
                ViewerView(model: viewer)
            } else if case .shoot(let shoot) = model.screen {
                GridView(shoot: shoot)
            }
        }
        .demoTourLayer(model)
    }
}

/// S1: one Open folder button; the Files picker covers cards, NAS shares
/// and folders on the device.
struct StartView: View {
    @Environment(WindowModel.self) private var model
    var message: String?
    @State private var picking = false
    @State private var showingAbout = false
    @State private var showingServers = false
    @State private var showingSettings = false
    /// The side of the iPhone Duo's column (nil: none).
    @Environment(\.barColumn) private var column
    @Environment(\.scenePhase) private var phase

    var body: some View {
        // Scrolls only when it doesn't fit (iPhone landscape, large text).
        GeometryReader { proxy in
            ScrollView {
                content
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        // In season: snow behind it all (Settings → Holiday).
        .background {
            if model.app.holiday.showsSnow {
                HolidaySnow(paused: covered || phase != .active)
            }
        }
        .overlay(alignment: .topTrailing) {
            if column == nil {
                settingsButton
                    .labelStyle(.iconButton)
                    .buttonStyle(.glass)
                    .padding(.trailing, 16)
                    .padding(.top, 8)
            }
        }
        .toolbar {
            if column != nil {
                ToolbarItem(placement: .topBarTrailing) { settingsButton }
            }
        }
        .columnBarVisibility(column)
        .sheet(isPresented: $showingSettings) { SettingsView().appTextSize() }
        .task(id: phase == .active && !covered) {
            // The holiday icon changes only here, with the start screen on
            // the front and nothing over it, never during launch: iOS's
            // message about it then never covers a photo, the folder picker
            // or a sheet.
            guard phase == .active, !covered else { return }
            try? await Task.sleep(for: iconDelay)
            if !Task.isCancelled { model.app.holiday.applyIcon() }
        }
    }

    /// How long the start screen waits before it changes the icon.
    private var iconDelay: Duration {
        #if DEBUG
        if let seconds = TestLaunch.current.iconDelay { return .seconds(seconds) }
        #endif
        return .seconds(1)
    }

    /// A sheet or the folder picker is over the start screen.
    private var covered: Bool { picking || showingAbout || showingSettings || showingServers }

    private var settingsButton: some View {
        Button("Settings", systemImage: "gearshape") { showingSettings = true }
            .accessibilityIdentifier("start.settings")
    }

    private var content: some View {
        VStack(spacing: 18) {
            Spacer()
            Text("PhotoX").font(.largeTitle.bold())
            Text("Cull straight from the card, NAS or this device.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Open folder", systemImage: "plus") { picking = true }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .accessibilityIdentifier("start.openFolder")
            Button("Servers", systemImage: "server.rack") { showingServers = true }
                .buttonStyle(.glass)
                .controlSize(.large)
                .accessibilityIdentifier("start.servers")
            Text("Open folder reaches cards, drives, this device and shares added in Files. Servers connects to a NAS or Mac directly.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !model.app.demoCardDone {
                DemoCard(start: startDemo, dismiss: { model.app.demoCardDone = true })
                    .padding(.top, 6)
            }
            if let message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 8)
                    .accessibilityIdentifier("start.message")
            }
            if model.openElsewhere != nil {
                Button("Show that window", systemImage: "macwindow.on.rectangle") { model.showOpenElsewhere() }
                    .accessibilityIdentifier("start.showWindow")
            }
            UnsavedElsewhereBanner()
            Spacer()
            HStack(spacing: 12) {
                Button("Demo", systemImage: "play.circle", action: startDemo)
                    .font(.footnote)
                    .accessibilityIdentifier("start.demo")
                // Just the version (v0.547.0); tapping it shows the build
                // number and commit too, Copy version and Labs.
                Button { showingAbout = true } label: {
                    Text(BuildInfo.shortDescribe)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Version \(BuildInfo.shortDescribe)")
                .accessibilityHint("Shows the version, Copy version and Labs")
                .accessibilityIdentifier("start.version")
            }
        }
        .padding()
        .frame(maxWidth: 520)
        .sheet(isPresented: $showingServers) {
            ServersSheet(app: model.app, window: model, choose: { url, name in
                showingServers = false
                Task { await model.open(url, displayName: name) }
            }, close: { showingServers = false })
            .appTextSize()
        }
        .sheet(isPresented: $showingAbout) {
            AboutSheet(close: { showingAbout = false }).appTextSize()
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { Task { await model.open(url) } }
        }
        .onAppear {
            // From the tour's finish card: on to the user's own folder.
            if model.pickFolderOnStart {
                model.pickFolderOnStart = false
                picking = true
            }
        }
    }

    /// The demo shoot with the guided tour over it.
    private func startDemo() {
        Task { await model.openDemo(tour: true) }
    }
}

/// The start screen's version, tapped: the full version, Copy version
/// and Labs (benchmarks and checks, opened inside this sheet).
private struct AboutSheet: View {
    var close: () -> Void
    @State private var detent: PresentationDetent = .medium
    @State private var path: [Page] = []
    @State private var copied = false
    @State private var copies = 0

    enum Page: Hashable { case labs, licenses }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    Text(BuildInfo.label)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("about.version")
                    Button(copied ? "Copied" : "Copy version", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = BuildInfo.label
                        copied = true
                        copies += 1
                        let mine = copies
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            // A later tap keeps its own full time.
                            if copies == mine { copied = false }
                        }
                    }
                    .accessibilityIdentifier("about.copy")
                } footer: {
                    Text("Include it when you report a problem.")
                }
                Section {
                    NavigationLink(value: Page.labs) {
                        Label("Labs", systemImage: "flask")
                    }
                    .accessibilityIdentifier("about.labs")
                } footer: {
                    Text("Benchmarks and checks for cards, drives, shares and this device.")
                }
                Section {
                    NavigationLink(value: Page.licenses) {
                        Label("Open-Source Licences", systemImage: "doc.text")
                    }
                    .accessibilityIdentifier("about.licenses")
                }
            }
            .navigationTitle("PhotoX")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    SheetBarButton(title: "Done", systemImage: "checkmark", action: close).accessibilityIdentifier("about.done")
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .labs:
                    LabsView(shootFolder: nil)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                SheetBarButton(title: "Done", systemImage: "checkmark", action: close).accessibilityIdentifier("labs.done")
                            }
                        }
                case .licenses:
                    LicensesView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                SheetBarButton(title: "Done", systemImage: "checkmark", action: close)
                            }
                        }
                }
            }
        }
        // Small for the version; Labs gets the whole height and keeps it
        // (a swipe down in its list never shrinks the sheet).
        .presentationDetents(path.isEmpty ? [.medium, .large] : [.large], selection: $detent)
        .onChange(of: path) { _, now in if !now.isEmpty { detent = .large } }
    }
}

/// E3: shown on the start screen until dismissed, the demo started or a
/// folder opened (once, existing users too).
private struct DemoCard: View {
    var start: () -> Void
    var dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "play.rectangle.on.rectangle.fill")
                .font(.title)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("New to PhotoX?").font(.headline)
                Text("Try it on a made-up shoot: a short tour where you do each step yourself.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Start the demo · 2 min", action: start)
                    .buttonStyle(.glass)
                    .padding(.top, 4)
                    .accessibilityLabel("Start the demo, about 2 minutes")
                    .accessibilityIdentifier("start.demoCard.start")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
                .padding(-12)
                .accessibilityLabel("Dismiss the demo card")
                .accessibilityIdentifier("start.demoCard.dismiss")
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("start.demoCard")
    }
}

/// The folder's name after its location's icon; VoiceOver also says
/// where it is.
struct LocationChip: View {
    var folderName: String
    var location: FolderLocation
    /// In the grid: a tap shows where the folder is and what's in it.
    var onTap: (() -> Void)? = nil
    /// Instead of the location's symbol and name (the demo shoot's).
    var symbol: String? = nil
    var note: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    private var spoken: String { "\(folderName), \(note ?? Self.label(location.kind))" }

    var body: some View {
        if let onTap {
            // A real button: pressed state, keyboard focus, the iPad pointer's hover.
            Button(action: onTap) {
                chip.glassEffect(.regular.interactive())
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .hoverEffect()
            .accessibilityLabel(spoken)
            .accessibilityHint("Shows where the folder is and what's in it")
            .accessibilityIdentifier("location.chip")
        } else {
            chip.glassEffect()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
                .accessibilityIdentifier("location.chip")
        }
    }

    private var chip: some View {
        // The note goes first when the header is short of room.
        ViewThatFits(in: .horizontal) {
            chipRow(note: note)
            if note != nil { chipRow(note: nil) }
        }
    }

    private func chipRow(note: String?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol ?? Self.symbol(location.kind))
            // One line beside the header's buttons (a long name shortens in
            // the middle; VoiceOver reads it whole).
            Text(folderName).fontWeight(.semibold)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                .truncationMode(.middle)
            if let note { Text("· \(note)").foregroundStyle(.secondary).lineLimit(1) }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    static func symbol(_ kind: FolderLocation.Kind) -> String {
        switch kind {
        case .card: "sdcard"
        case .networkShare: "network"
        case .onDevice: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        }
    }

    static func label(_ kind: FolderLocation.Kind) -> String {
        switch kind {
        case .card: "card or drive"
        case .networkShare: "network share"
        case .onDevice: UIDevice.current.userInterfaceIdiom == .pad ? "this iPad" : "this iPhone"
        }
    }
}

/// S2: full screen until indexing is done, with Cancel.
/// Asked before any photo is read: this folder only, or with its
/// subfolders; or whether to open this many.
struct FolderQuestionView: View {
    @Environment(WindowModel.self) private var model
    var state: WindowModel.Indexing
    var question: FolderQuestion

    var body: some View {
        // Large text on a small screen: it scrolls.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
    }

    private var content: some View {
        let folders = question.folders == 1 ? "1 subfolder" : "\(question.folders.formatted()) subfolders", clips = question.ownClips + question.deeperClips
        return VStack(spacing: 18) {
            Spacer()
            LocationChip(folderName: state.folderName, location: state.location)
            Text(question.own > 0 ? clips > 0 ? "This folder has subfolders with photos or videos" : "This folder has subfolders with photos"
                : question.own + question.deeper > FolderQuestion.manyPhotos ? (clips > 0 ? "That’s a lot of photos and videos" : "That’s a lot of photos") : "That’s a lot of folders")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("ask.title")
            VStack(spacing: 10) {
                if question.own > 0 {
                    choice("This Folder Only", ClipText.count(photos: question.own - question.ownClips, clips: question.ownClips), "ask.thisFolder", .thisFolder)
                }
                choice(question.own > 0 ? "With Subfolders" : "Open All",
                       "\(ClipText.count(photos: question.own + question.deeper - clips, clips: clips)), \(folders)", "ask.withSubfolders", .withSubfolders)
            }
            .frame(maxWidth: 360)
            if question.isBig {
                Text("Opening them all can take a while.").font(.footnote).foregroundStyle(.secondary)
            }
            Button("Cancel", role: .cancel) { model.answer(.cancel) }
                .buttonStyle(.glass)
                .accessibilityIdentifier("indexing.cancel")
            Spacer()
        }
        .padding()
    }

    private func choice(_ title: String, _ detail: String, _ id: String, _ choice: FolderChoice) -> some View {
        Button { model.answer(choice) } label: {
            VStack(spacing: 2) {
                Text(title).fontWeight(.semibold)
                // Wraps at large text sizes: the counts are what decides.
                Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .accessibilityIdentifier(id)
    }
}

struct IndexingView: View {
    @Environment(WindowModel.self) private var model
    var state: WindowModel.Indexing

    var body: some View {
        if let question = state.question {
            FolderQuestionView(state: state, question: question)
        } else {
            progress
        }
    }

    private var progress: some View {
        VStack(spacing: 18) {
            Spacer()
            LocationChip(folderName: state.folderName, location: state.location)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(state.done.formatted()).font(.system(size: 56, weight: .bold).monospacedDigit())
                if state.total > 0 {
                    Text("/ " + state.total.formatted()).font(.title2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("indexing.count")
            ProgressView(value: Double(state.done), total: Double(max(state.total, 1)))
                .frame(maxWidth: 360)
            Text(timeLine).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityIdentifier("indexing.time")
            Group {
                if state.preparing {
                    Text("Making the demo shoot on this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"), once")
                } else {
                    HStack(spacing: 6) {
                        Text(state.listing ? "Listing" : "Listing ✓").fontWeight(state.listing ? .semibold : .regular)
                        Text("·")
                        Text("Reading photo info and ratings").fontWeight(state.listing ? .regular : .semibold)
                    }
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            // Its own photos needn't wait for a long look through the rest.
            if state.listing, state.looked.own > 0 {
                Button("This Folder Only") { Task { await model.openThisFolderOnly() } }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("indexing.thisFolder")
            }
            Button("Cancel", role: .cancel) { model.cancel() }
                .buttonStyle(.glass)
                .accessibilityIdentifier("indexing.cancel")
            UnsavedElsewhereBanner()
            Spacer()
        }
        .padding()
    }

    private var timeLine: String {
        if state.preparing { return state.total > 0 ? "Drawing photos…" : "Getting ready…" }
        guard let left = state.secondsLeft else {
            guard state.listing else { return "Estimating…" }
            guard state.looked.folders > 0 else { return "Listing…" }
            return "\(state.looked.folders.formatted()) \(state.looked.folders == 1 ? "folder" : "folders") · \(state.looked.photos.formatted()) photos and videos so far"
        }
        var text = left < 1 ? "Almost done" : "About \(Int(left.rounded(.up))) s left"
        if let rate = state.photosPerSecond { text += " · \(Int(rate.rounded()))/s" }
        return text
    }
}

/// Changes not on disk yet in folders that aren't open (a shoot closed
/// while saving, or with a failed save): on the start and indexing screens,
/// so they're seen before a card is taken out.
struct UnsavedElsewhereBanner: View {
    @Environment(WindowModel.self) private var app
    @State private var showingEarlier = false

    var body: some View {
        let folders = app.unsavedElsewhere
        if !folders.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(folders.enumerated()), id: \.offset) { _, entry in
                    if entry.count > 0 {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            // The save status's colours: red needs you, amber
                            // waits for a card, drive or share to answer.
                            SaveGlyph(state: Self.state(entry))
                            Text(Self.line(entry))
                        }
                    }
                    if !entry.earlier.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            SaveGlyph(state: .needsYou)
                            Text(Self.earlierLine(entry))
                        }
                    }
                }
                HStack(spacing: 16) {
                    // A failed save, or one waiting for its card, drive or
                    // share (looked at again now).
                    if folders.contains(where: { ($0.failed || ($0.stuck && !$0.needsChoice)) && !$0.openElsewhere }) {
                        Button("Try again") { app.retryUnsaved() }
                            .accessibilityIdentifier("banner.unsavedElsewhere.retry")
                    }
                    if folders.contains(where: { !$0.earlier.isEmpty }) {
                        Button("Show…") { showingEarlier = true }
                            .accessibilityIdentifier("banner.unsavedElsewhere.earlier")
                    }
                }
            }
            .font(.footnote)
            .padding(12)
            .frame(maxWidth: 420, alignment: .leading)
            .background(.fill.tertiary, in: .rect(cornerRadius: 12))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("banner.unsavedElsewhere")
            .sheet(isPresented: $showingEarlier) { EarlierElsewhereList().appTextSize() }
        }
    }

    /// A folder's earlier sessions' changes: saved once it's opened (if
    /// they still match their photos), or discarded by the user.
    static func earlierLine(_ entry: WindowModel.UnsavedFolder) -> String {
        let n = entry.earlier.count
        return "\(scores(n)) in \(entry.name) from earlier \(n == 1 ? "isn’t" : "aren’t") saved yet. Open the folder to save \(n == 1 ? "it" : "them"), or discard \(n == 1 ? "it" : "them")."
    }

    static func scores(_ n: Int) -> String { n == 1 ? "1 score" : "\(n) scores" }

    /// A folder's worst: needs a choice there, waits for its card, drive
    /// or share, or is just saving.
    static func state(_ entry: WindowModel.UnsavedFolder) -> SaveState {
        entry.needsChoice ? .needsYou : entry.stuck ? .waiting : .saving
    }

    static func line(_ entry: WindowModel.UnsavedFolder) -> String {
        let notSaved = "\(scores(entry.count)) in \(entry.name) \(entry.count == 1 ? "isn’t" : "aren’t") saved."
        if entry.openElsewhere { return notSaved + " It’s open in another window: see there." }
        if entry.needsChoice { return notSaved + " Keep its card, drive or share connected and open the folder again to see why." }
        if entry.stuck {
            return "\(scores(entry.count)) in \(entry.name) \(entry.count == 1 ? "waits" : "wait") for a card, drive or share that isn’t answering. PhotoX tries again by itself; if it’s connected and this stays, open the folder again."
        }
        return "Saving \(scores(entry.count)) in \(entry.name)…"
    }
}

/// Earlier sessions' unsaved changes for folders not open (from the start
/// screen's banner): each with Discard, and each folder's "Discard them
/// all", which asks first. Opening a folder saves those that still match
/// their photos.
struct EarlierElsewhereList: View {
    @Environment(WindowModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// The folder (its `key`: names repeat across cards) whose "Discard
    /// them all" waits for its confirmation.
    @State private var confirming: String?

    var body: some View {
        NavigationStack {
            List {
                // Saving stopped on this device: nothing can be removed either.
                if let stopped = app.scoringUnavailable {
                    Text(stopped).font(.footnote).foregroundStyle(.red)
                }
                let folders = app.unsavedElsewhere.filter { !$0.earlier.isEmpty }
                let names = Dictionary(grouping: folders, by: \.name)
                ForEach(Array(folders.enumerated()), id: \.element.key) { i, entry in
                    // Two cards' folders of one name: told apart by number.
                    let same = names[entry.name] ?? []
                    let title = same.count > 1 ? "\(entry.name) (\((same.firstIndex { $0.key == entry.key } ?? 0) + 1) of \(same.count))" : entry.name
                    Section(title) {
                        Text("Open \(entry.name) to save these, if they still match their photos; or discard them. They’re never written by themselves.")
                            .font(.footnote)
                        ForEach(entry.earlier, id: \.location) { record in
                            let name = String(record.location.sidecarName.dropLast(4))
                            HStack {
                                Text("\(name): \(Tile.accessibilityText(score: record.intent.applied(to: record.baseline).score))")
                                    .font(.footnote)
                                Spacer()
                                Button("Discard", role: .destructive) { app.discardEarlierElsewhere([record]) }
                                    .buttonStyle(.bordered)
                                    .accessibilityIdentifier("earlierElsewhere.discard.\(name)")
                            }
                            .accessibilityIdentifier("earlierElsewhere.\(name)")
                        }
                        Button("Discard them all", role: .destructive) { confirming = entry.key }
                            .accessibilityIdentifier("earlierElsewhere.discardAll")
                            .confirmationDialog("Discard \(entry.earlier.count) unsaved \(entry.earlier.count == 1 ? "score" : "scores")?",
                                                isPresented: Binding(get: { confirming == entry.key }, set: { if !$0 { confirming = nil } }),
                                                titleVisibility: .visible) {
                                Button("Discard them all", role: .destructive) { app.discardEarlierElsewhere(entry.earlier) }
                                    .accessibilityIdentifier("earlierElsewhere.discardAll.confirm")
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("They’re never written to the photos, and this can’t be undone.")
                            }
                    }
                    .disabled(app.scoringUnavailable != nil)
                }
            }
            .navigationTitle("Unsaved scores")
            .modifier(ScoringErrorAlert())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { SheetBarButton(title: "Done", systemImage: "checkmark") { dismiss() } }
            }
            // All gone: nothing left to show.
            .onChange(of: app.unsavedElsewhere.contains { !$0.earlier.isEmpty }) { _, any in if !any { dismiss() } }
        }
    }
}
