import ImageIO
import PhotoXFiles
import PhotoXImaging
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
import SwiftUI
import UIKit

/// S3: the shoot's photos with their scores, after indexing.
struct GridView: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    var shoot: WindowModel.Shoot
    /// A pinch under way: the count it started from, the count now (saved
    /// when it ends) and the photo kept at the top. Gesture state, so a
    /// pinch cut short (a sheet, a system gesture) can't leave it stuck.
    struct Pinch: Equatable {
        var base: Int
        var columns: Int
        var anchor: String?
    }
    @GestureState private var pinch: Pinch?
    /// The photo at the top of the grid, kept in view when columns change;
    /// fixed when a pinch starts (the top moves while tiles resize).
    @State private var topID: String?
    /// The photo a finished pinch keeps at the top once tiles settle.
    @State private var pinchAnchor: String?
    @State private var showingSettings = false
    @State private var showingFolderInfo = false
    /// How to connect a TV, from the Duo's column (see TVButton.showHelp).
    @State private var showingTVHelp = false
    #if DEBUG
    /// `-PhotoXUnsavedList YES` (UI tests).
    @State private var testUnsavedList = false
    #endif
    /// The filter bar's date list (here, so it survives header relayouts).
    @State private var showingDays = false
    @State private var showingFolders = false
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The closed Duo: its column holds six items, which a shoot with
    /// bursts already needs.
    @State private var smallDuo = false
    /// The side of the screen the iPhone Duo's column is on (nil: none, and
    /// the header keeps its own buttons).
    @Environment(\.barColumn) private var column
    /// Room kept clear of a camera on the screen (the Duo's outer one).
    @State private var occlusion = EdgeInsets()

    var body: some View {
        GeometryReader { geo in
            let place = model.gridPlace
            let saved = place.map(model.gridColumns(for:)) ?? GridColumns.defaultCount(width: geo.size.width)
            let columns = pinch?.columns ?? saved
            // Collapsed: one tile per burst (view only; the shown photos are
            // still every frame).
            let sections = model.gridSections(of: shoot)
            let firstTile = sections.first { !$0.photos.isEmpty }?.photos.first?.id
            // The tile outlined: the last viewed photo's, or its collapsed burst's.
            let lastViewedTile = model.lastViewed.flatMap(model.gridTile(for:))
            let rowGap: CGFloat = 6
            VStack(spacing: 0) {
                header
                if model.filterBarOpen {
                    FilterBar(shoot: shoot, showingDays: $showingDays, showingFolders: $showingFolders)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                // Every photo's unsaved changes, shown by the filter or not.
                UnsavedBanner().padding(.bottom, 6)
                CardNotes(shoot: shoot)
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                    if shoot.shown.isEmpty && shoot.filter.isActive { NothingMatches() }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: rowGap) {
                        ForEach(sections) { section in
                        Section {
                        ForEach(section.photos) { photo in
                            let position = shoot.positions[photo.id]
                            let burst = position.flatMap { shoot.bursts.burst(at: $0) }
                            let stacked = model.burstsCollapsed && burst.map { !model.expandedBursts.contains($0) } == true
                            let full = position.flatMap { shoot.burstMarks[$0] }
                            // A collapsed burst's tile: its own bar with the burst's shown count.
                            let mark = stacked ? full.map { WindowModel.Shoot.BurstMark(joinsPrevious: false, joinsNext: false, frame: 1, count: $0.count) } : full
                            Tile(photo: photo, score: shoot.scores[photo.id] ?? photo.score, image: model.thumbnails.image(for: photo),
                                 isLastViewed: photo.id == lastViewedTile, burst: mark.map { ($0.frame, $0.count) }, stacked: stacked,
                                 saveState: model.tileSaveState(photo.id, stacked: stacked), name: shoot.names.name(photo.photo), zen: model.zen)
                                .onTapGesture {
                                    let longSide = Int(max(geo.size.width, geo.size.height) * displayScale)
                                    model.openViewer(at: photo.id, screenPixels: longSide)
                                }
                                .accessibilityIdentifier("grid.tile.\(shoot.names.name(photo.photo))")
                                .modifier(FirstTileTarget(isFirst: model.tour != nil && photo.id == firstTile))
                                // After the ID: the bar is decoration, not part of the tile's element.
                                .overlay(alignment: .top) {
                                    if let mark {
                                        // While collapsed, a burst's bar opens it in place (and closes it again).
                                        BurstBar(mark: mark, stem: shoot.names.name(photo.photo), expanded: !stacked,
                                                 onTap: model.burstsCollapsed && mark.frame == 1 ? burst.map { b in {
                                            withAnimation(.snappy(duration: 0.25)) {
                                                if model.expandedBursts.contains(b) { model.expandedBursts.remove(b) } else { model.expandedBursts.insert(b) }
                                            }
                                        } } : nil)
                                    }
                                }
                        }
                        } header: {
                            if let group = section.group {
                                FolderDivider(group: group, index: section.groupIndex, shown: section.shown, shownClips: section.shownClips, isFolded: section.isFolded, fold: fold)
                                    .id(section.id)
                            }
                        }
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 8)
                    .padding(.bottom, 16)
                    }
                }
                .scrollPosition(id: $topID, anchor: .top)
                // A TV's grid keeps to where this one is scrolled.
                .onChange(of: topID, initial: true) { _, top in
                    model.tv.gridTop = top.flatMap(model.photo(atGridID:)) ?? model.lastViewed.flatMap(model.gridTile(for:))
                }
                .onAppear {
                    // Back from the viewer (the grid is built anew): the photo
                    // it showed last is in the middle, outlined.
                    // If a rating took it out of the filter: the nearest shown one.
                    guard topID == nil, let last = model.lastViewed, let near = shoot.nearestShown(to: last),
                          let id = model.gridID(for: near) else { return }
                    proxy.scrollTo(id, anchor: .center)
                    // Again once the lazy grid has laid out the rows around it.
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: shoot.filter) { old, _ in
                    // The top row's first photo stays at the top if it's still
                    // shown, else the nearest shown one after it. Right after
                    // coming back from the viewer the grid has no top yet:
                    // then the photo shown last.
                    // A divider at the top stays there if its folder still shows.
                    guard let id = topID ?? model.lastViewed, let keep = model.gridTop(afterFilterChangeFrom: old, gridID: id, columns: columns) else { return }
                    // Through the grid's own position (exact after a big
                    // change in the list, where scrollTo lands on estimates).
                    topID = keep
                    DispatchQueue.main.async { proxy.scrollTo(keep, anchor: .top) }
                }
                .onChange(of: model.burstsCollapsed) {
                    // The same photos stay at the top as bursts fold or unfold.
                    guard let top = topID ?? model.lastViewed, let keep = WindowModel.isDivider(top) ? top : model.gridID(for: top) else { return }
                    topID = keep
                    DispatchQueue.main.async { proxy.scrollTo(keep, anchor: .top) }
                }
                .onChange(of: columns) {
                    // The same photos stay in view as the tiles resize.
                    if let anchor = pinch?.anchor ?? pinchAnchor ?? topID { proxy.scrollTo(anchor, anchor: .top) }
                }
                .onChange(of: model.gridJump) { _, id in
                    guard let id else { return }
                    model.gridJump = nil
                    topID = id
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) }
                }
                .scrollIndicators(.visible)
                .modifier(ScoringErrorAlert())
                .sheet(isPresented: $showingSettings) { SettingsView().appTextSize() }
                .sheet(isPresented: $showingFolderInfo) { FolderInfoView(shoot: shoot).appTextSize() }
                .sheet(isPresented: $showingTVHelp) {
                    // A sheet can't be tapped away like the popover: Done.
                    NavigationStack {
                        // Scrolls at large text sizes on the closed Duo.
                        ScrollView { TVHelp() }.toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                SheetBarButton(title: "Done", systemImage: "checkmark") { showingTVHelp = false }
                                    .accessibilityIdentifier("tv.help.done")
                            }
                        }
                    }
                    .presentationDetents([.medium, .large])
                    .appTextSize()
                }
                // Connected: the how-to is done, as with the popover.
                .onChange(of: model.tv.available) { showingTVHelp = false }
                #if DEBUG
                .sheet(isPresented: $testUnsavedList) { UnsavedList().appTextSize() }
                .onAppear { if TestLaunch.current.unsavedList { testUnsavedList = true } }
                #endif
                .fullScreenCover(isPresented: Binding { model.export != nil } set: { if !$0 { model.closeExport() } }) {
                    if let export = model.export { ColumnBarHost(reportsColumn: false) { ExportView(model: export) }.appTextSize() }
                }
                .accessibilityIdentifier("grid.scroll")
                .simultaneousGesture(MagnifyGesture()
                    .updating($pinch) { value, state, transaction in
                        let start = state ?? Pinch(base: saved, columns: saved, anchor: model.rowStart(of: topID, columns: saved))
                        let next = GridColumns.pinched(from: start.base, scale: value.magnification)
                        if next != start.columns { transaction.animation = .snappy(duration: 0.25) }
                        state = Pinch(base: start.base, columns: next, anchor: start.anchor)
                    }
                    .onEnded { value in
                        let final = GridColumns.pinched(from: saved, scale: value.magnification)
                        if final != saved, let place { model.setGridColumns(final, for: place) }
                        guard let anchor = model.rowStart(of: topID, columns: saved) else { return }
                        pinchAnchor = anchor
                        // Again once the tiles have settled at their new size:
                        // mid-animation the grid's row positions are estimates.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            proxy.scrollTo(anchor, anchor: .top)
                            pinchAnchor = nil
                        }
                    })
                }
            }
            .background { ScreenSizeReader { screen, window in model.gridPlace = GridColumns.place(screen: screen, window: window) } }
        }
        // Close shoot while scores are still saving: over everything, the grid dimmed.
        .overlay { if model.closePrompt != nil { ClosePromptCard() } }
        .onGeometryChange(for: Bool.self) { max($0.size.width, $0.size.height) < 700 } action: { smallDuo = $0 }
        .occlusionInsets(column) { occlusion = $0 }
        .toolbar { columnItems }
        .columnBarVisibility(column)
    }

    /// Close asks (its card dims the grid): the Duo column's buttons, outside
    /// the card's dimming, wait meanwhile.
    private var asking: Bool { model.closePrompt != nil }

    /// The header's buttons in the iPhone Duo's column, where it shows one
    /// (the same IDs as in the header elsewhere): Close on top, where it
    /// never overflows; Bursts and Filter at the bottom, the last to go
    /// into "…".
    @ToolbarContentBuilder private var columnItems: some ToolbarContent {
        if column != nil {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close shoot", systemImage: "xmark") { Task { await model.requestClose() } }
                    .accessibilityIdentifier("shoot.close")
                    .disabled(asking)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showingSettings = true }
                    .accessibilityIdentifier("grid.settings")
                    .disabled(asking)
            }
            .visibilityPriority(.low)
            ToolbarItem(placement: .topBarTrailing) {
                Button("Export", systemImage: "square.and.arrow.up") { model.openExport() }
                    .disabled(shoot.shown.isEmpty || asking)
                    .accessibilityIdentifier("grid.export")
            }
            ToolbarItem(placement: .topBarTrailing) {
                TVButton(tv: model.tv, inColumn: true, showHelp: { showingTVHelp = true })
                    .disabled(asking)
            }
                .visibilityPriority(.low)
            if !shoot.bursts.isEmpty {
                ToolbarItem(placement: .bottomBar) {
                    Button(model.burstsCollapsed ? "Expand bursts" : "Collapse bursts",
                           systemImage: model.burstsCollapsed ? "rectangle.stack.fill" : "rectangle.stack") {
                        withAnimation(.snappy(duration: 0.25)) { model.burstsCollapsed.toggle() }
                    }
                    .tint(model.burstsCollapsed ? .accentColor : nil)
                    .accessibilityValue(model.burstsCollapsed ? "collapsed" : "expanded")
                    .accessibilityIdentifier("grid.bursts")
                    .disabled(asking)
                }
                .visibilityPriority(.high)
            }
            ToolbarItem(placement: .bottomBar) { FilterButton(shoot: shoot, inColumn: true).disabled(asking) }
                .visibilityPriority(.high)
            if !zenInHeader {
                ToolbarItem(placement: .bottomBar) { ZenButton(inColumn: true) }
                    .visibilityPriority(.high)
            }
        }
    }

    /// With a column: Zen in the header where the column has no room for it
    /// (large text, the closed Duo), so nothing goes into "…" for it.
    private var zenInHeader: Bool { column != nil && (typeSize.isAccessibilitySize || smallDuo) }

    /// Folds the folders `ids` away and opens the others. The divider at the
    /// top, or the one over the photo there, stays in view.
    private func fold(_ ids: Set<String>) {
        let top = topID
        withAnimation(.snappy(duration: 0.25)) { model.folded = ids }
        // A photo whose folder folded away: its divider. A divider: itself,
        // as what's above it may have folded.
        guard let top, let keep = WindowModel.isDivider(top) ? top : model.gridID(for: top), WindowModel.isDivider(keep) else { return }
        model.gridJump = keep
    }

    @ViewBuilder private var header: some View {
        // The demo's copy lives in the app's temp folder: no folder card for it.
        let chip = model.isDemo
            ? LocationChip(folderName: WindowModel.demoName, location: shoot.location, symbol: "play.circle", note: "not saved")
            : LocationChip(folderName: shoot.folderName, location: shoot.location) { showingFolderInfo = true }
        let burstButton = Group {
            if !shoot.bursts.isEmpty {
                // The Mac's burst button: one tile per burst, or every frame.
                Button(model.burstsCollapsed ? "Expand bursts" : "Collapse bursts",
                       systemImage: model.burstsCollapsed ? "rectangle.stack.fill" : "rectangle.stack") {
                    withAnimation(.snappy(duration: 0.25)) { model.burstsCollapsed.toggle() }
                }
                .labelStyle(.iconButton)
                .buttonStyle(.glass)
                .tint(model.burstsCollapsed ? .accentColor : nil)
                .foregroundStyle(model.burstsCollapsed ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .accessibilityValue(model.burstsCollapsed ? "collapsed" : "expanded")
                .accessibilityIdentifier("grid.bursts")
            }
        }
        let viewButtons = HStack(spacing: 8) {
            burstButton
            FilterButton(shoot: shoot)
            ZenButton()
            Button("Export", systemImage: "square.and.arrow.up") { model.openExport() }
                .labelStyle(.iconButton)
                .buttonStyle(.glass)
                .disabled(shoot.shown.isEmpty)
                .accessibilityIdentifier("grid.export")
                .tourTarget(.exportButton)
        }
        let shootButtons = HStack(spacing: 8) {
            TVButton(tv: model.tv)
            Button("Settings", systemImage: "gearshape") { showingSettings = true }
                .labelStyle(.iconButton)
                .buttonStyle(.glass)
                .accessibilityIdentifier("grid.settings")
            Button("Close shoot", systemImage: "xmark") { Task { await model.requestClose() } }
                .labelStyle(.iconButton)
                .buttonStyle(.glass)
                .accessibilityIdentifier("shoot.close")
        }
        // In the Duo's column instead, where it shows one.
        let buttons = column == nil
        let close = HStack(spacing: 8) {
            if buttons { viewButtons; shootButtons } else if zenInHeader { ZenButton() }
        }
        // Counted once per render; the layouts below may try several.
        let counts = shoot.stats
        // After the counts the save status, in a slot of fixed width (it
        // never moves or wraps anything when it changes), then the folders.
        // On a row too narrow for all of it at full size (nothing squeezed)
        // those two go under the counts, whatever the status says.
        let line = ShootStats(shoot: shoot, stats: counts, filtering: model.filterBarOpen || shoot.filter.isActive,
                              zen: model.zen)
        let folders = model.dividers
        let allFolded = folders.count > 1 && model.allFolded(folders, of: shoot)
        let foldAll = Group { if folders.count > 1 { FoldAll(groups: folders, allFolded: allFolded, fold: fold).fixedSize() } }
        let stats = ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                line.fixedSize()
                GridSaveStatus().fixedSize()
                foldAll
            }
            VStack(alignment: .leading, spacing: 6) {
                line
                HStack(spacing: 14) {
                    GridSaveStatus().fixedSize()
                    foldAll
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                line
                GridSaveStatus()
                foldAll
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            if typeSize.isAccessibilitySize {
                // Large text: the buttons get their own row.
                if buttons { chip } else { HStack(spacing: 8) { chip; Spacer(minLength: 0); ZenButton() } }
                // Two rows when all the buttons don't fit across.
                if buttons {
                    ViewThatFits(in: .horizontal) {
                        HStack { Spacer(); close }
                        VStack(alignment: .trailing, spacing: 8) {
                            HStack { Spacer(); viewButtons }
                            HStack { Spacer(); shootButtons }
                        }
                    }
                }
                stats
            } else {
                // One row when it fits, else the stats under the chip, else
                // (a narrow phone) the buttons on a row of their own, else
                // (narrower still) half of them beside the chip. Only the
                // buttons decide between the last two: a long name is cut.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { chip; stats; Spacer(minLength: 0); close }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { chip; Spacer(); close }
                        stats
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        chip.frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                        HStack { Spacer(minLength: 0); close }
                        stats.frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) { chip; Spacer(minLength: 0); if buttons { shootButtons.fixedSize() } else { close } }
                        if buttons { HStack { Spacer(minLength: 0); viewButtons } }
                        stats
                    }
                }
            }
            if let left = CardText.leftOut(shoot.index, unreadable: false, name: shoot.folderName) {
                Text("Not shown: \(left)").font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("card.notShown")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .padding(occlusion)
    }
}

/// The filter hides every photo.
struct NothingMatches: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            Text("No photos match these filters").font(.headline)
            Button("Reset") { model.filter = .none }
                .buttonStyle(.glass)
                .accessibilityIdentifier("grid.empty.reset")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("grid.empty")
    }
}

/// The same counts as the Mac's status bar, with icons (as on the filter
/// bar): photos, videos, then ★ rated, ✕ rejected, ○ unrated.
struct ShootStats: View {
    var shoot: WindowModel.Shoot
    var stats: WindowModel.Shoot.Stats
    /// The filter bar is open, or a filter is on: the counts keep the room
    /// that "5 of 300" can take, so that no filter picked there wraps or
    /// moves anything.
    var filtering: Bool
    /// Zen: the scores' counts are hidden, in their room.
    var zen = false

    var body: some View {
        // One line, or two when even that doesn't fit (large text).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { total; scores }
            VStack(alignment: .leading, spacing: 4) { total; scores }
        }
        .lineLimit(1)
        .font(.footnote.monospacedDigit())
    }

    private var photos: Int { shoot.index.photos.count - shoot.clips }
    /// The scores, after the photos and videos where those aren't said by
    /// their own button.
    private var label: String {
        let scores = "\(stats.rated) rated, \(stats.rejected) rejected, \(stats.unrated) unrated"
        return shoot.filter.isActive ? scores : "\(ClipText.count(photos: photos, clips: shoot.clips)), \(scores)"
    }

    /// Photos and videos; while a filter is on, how many of them it shows,
    /// as a button of its own.
    @ViewBuilder private var total: some View {
        if shoot.filter.isActive {
            ShownCount(shoot: shoot)
        } else {
            MediaCounts(photos: photos, clips: shoot.clips, spacing: 14, quietIcons: true, keepsRoom: filtering)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ClipText.count(photos: photos, clips: shoot.clips))
                .accessibilityIdentifier("shoot.total")
                // Said with the scores, unless Zen hides those.
                .accessibilityHidden(!zen)
        }
    }

    private var scores: some View {
        HStack(spacing: 14) {
            Label(stats.rated.formatted(), systemImage: "star.fill").labelStyle(StatLabel(tint: .yellow))
            Label(stats.rejected.formatted(), systemImage: "xmark").labelStyle(StatLabel(tint: .red))
            Label(stats.unrated.formatted(), systemImage: "circle").labelStyle(StatLabel(tint: .secondary))
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier("shoot.stats")
        .hiddenInPlace(zen)
    }

    struct StatLabel: LabelStyle {
        var tint: Color
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 3) { configuration.icon.foregroundStyle(tint).imageScale(.small); configuration.title }
        }
    }
}

/// A burst's bar, over the top edge of its frames (owner, 2026-12-11: in the
/// gap it could belong to the row above or below), in the system accent
/// blue as on the Mac's filmstrip, with a faint dark edge: it runs
/// on under neighbouring frames of the same burst, rounded only at the
/// burst's first and last shown frame, and pulled in there so two bursts in
/// a row don't touch. The burst's first frame carries the frame count.
struct BurstBar: View {
    var mark: WindowModel.Shoot.BurstMark
    /// The tile's stem (the bar's accessibility ID) and whether its burst is
    /// open while the others are collapsed.
    var stem = ""
    var expanded = true
    /// While bursts are collapsed: opens or closes this burst in place.
    var onTap: (() -> Void)? = nil
    /// How far the bar runs past the tile's edges toward a neighbouring
    /// frame (half the gap to it); nil: the grid's column spacing.
    var bleed: (leading: CGFloat, trailing: CGFloat)? = nil
    /// The viewer's filmstrip: a thinner bar and a smaller count.
    var small = false

    static let height: CGFloat = 4
    /// Half the column spacing: bars of neighbouring frames meet.
    static let bleed: CGFloat = 3
    static let inset: CGFloat = 2

    var body: some View {
        // Where a burst wraps to the next row, the bar runs off the row's end
        // and starts again flush, without a rounded end.
        let height = small ? 3 : Self.height
        let chip: CGFloat = small ? 8 : 11
        let lead = mark.joinsPrevious ? bleed?.leading ?? Self.bleed : -Self.inset
        let trail = mark.joinsNext ? bleed?.trailing ?? Self.bleed : -Self.inset
        let round = height / 2
        let shape = UnevenRoundedRectangle(topLeadingRadius: mark.joinsPrevious ? 0 : round,
                                           bottomLeadingRadius: mark.joinsPrevious ? 0 : round,
                                           bottomTrailingRadius: mark.joinsNext ? 0 : round,
                                           topTrailingRadius: mark.joinsNext ? 0 : round)
        // On the photos' top pixels; the count hangs from the bar over the
        // first frame's top-left corner.
        ZStack(alignment: .topLeading) {
            shape.fill(Color.accentColor)
                .frame(height: height)
                .padding(.leading, -lead)
                .padding(.trailing, -trail)
            if mark.frame == 1 {
                Text("\(mark.count)")
                    .font(.system(size: chip, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, small ? 3 : 5)
                    .frame(minWidth: small ? 12 : 18, minHeight: small ? 11 : 15)
                    .background(Capsule().fill(Color.accentColor))
                    .padding(.leading, Self.inset)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 1)
        .frame(height: small ? 11 : 15, alignment: .top)
        .contentShape(.rect.inset(by: -3))
        .onTapGesture { onTap?() }
        .allowsHitTesting(onTap != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(expanded ? "Collapse this burst of \(mark.count)" : "Expand this burst of \(mark.count)")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("grid.burstBar.\(stem)")
        // Decoration, except while collapsed: then a button.
        .accessibilityHidden(onTap == nil)
    }
}

/// One photo: its thumbnail and score badges.
struct Tile: View {
    var photo: IndexedPhoto
    var score: Score
    var image: UIImage?
    var isLastViewed: Bool
    /// Its place among its burst's shown frames, for VoiceOver.
    var burst: (frame: Int, count: Int)? = nil
    /// A collapsed burst's tile: card edges peek out behind it.
    var stacked = false
    /// Not on disk yet: saving (for over a second), waiting or needs you
    /// (a collapsed burst: its frames' worst). Nil: nothing to show.
    var saveState: SaveState? = nil
    /// What it's called on screen (`ShootNames`).
    var name: String
    /// Zen: just the photo, no score or RAW mark (its save state still shows).
    var zen = false

    var body: some View {
        let score = zen ? Score.none : score
        Color(white: 0.12)
            .aspectRatio(3 / 2, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: photo.photo.clip == nil ? "photo" : "video").foregroundStyle(.tertiary)
                }
            }
            // Rejected: the photo dimmed (as before the filter bar); its
            // badges stay bright.
            .opacity(score.isRejected ? 0.4 : 1)
            .overlay(alignment: .bottomLeading) {
                if score.isRejected {
                    // Where the stars go (a rejected photo has none).
                    Image(systemName: "xmark")
                        .font(.caption2.bold()).foregroundStyle(.red)
                        .shadow(color: .black, radius: 2)
                        .padding(4)
                } else if score.rating.stars > 0 {
                    Text(String(repeating: "★", count: score.rating.stars))
                        .font(.caption2).foregroundStyle(.yellow)
                        .shadow(color: .black, radius: 2)
                        .padding(4)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let label = score.label {
                    Circle().fill(Self.color(label)).frame(width: 10, height: 10)
                        .overlay(Circle().stroke(.black.opacity(0.5), lineWidth: 1))
                        .padding(5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let clip = photo.clip { ClipBadge(clip: clip) }
            }
            // The save status, in the corner nothing else uses (over a
            // clip's length).
            .overlay(alignment: .bottomTrailing) {
                if let saveState {
                    SaveGlyph(state: saveState)
                        .font(.caption2)
                        .padding(3)
                        .background(.black.opacity(0.55), in: .circle)
                        .padding(3)
                        .padding(.bottom, photo.clip == nil ? 0 : 16)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: saveState)
            .overlay(alignment: .topLeading) {
                if !zen, photo.photo.compressed == nil, photo.photo.clip == nil {
                    // Below a burst's count, which hangs over this corner.
                    Text("RAW").font(.system(size: 9, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1)
                        .background(.black.opacity(0.6), in: .rect(cornerRadius: 3)).foregroundStyle(.white).padding(4)
                        .padding(.top, burst?.frame == 1 ? 15 : 0)
                }
            }
            .clipShape(.rect(cornerRadius: 4))
            // Outside the clip: two card edges, right and bottom, in the gaps.
            .background {
                if stacked {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.28)).offset(x: 4, y: 4)
                        RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.45)).offset(x: 2, y: 2)
                    }
                }
            }
            .overlay {
                if isLastViewed { RoundedRectangle(cornerRadius: 4).stroke(.tint, lineWidth: 3) }
            }
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessibilityText(photo, name: name, score: score)
                                + (stacked ? burst.map { ", burst of \($0.count), collapsed" } ?? ""
                                           : burst.map { ", burst frame \($0.frame) of \($0.count)" } ?? "")
                                + (saveState.map { ", " + Self.saveWords($0) } ?? ""))
            .accessibilityValue(isLastViewed ? "last viewed" : "")
    }

    /// What VoiceOver adds for a tile not saved yet.
    static func saveWords(_ state: SaveState) -> String {
        switch state {
        case .saved: ""
        case .saving: "not saved yet"
        case .waiting: "waiting to save"
        case .needsYou: "not saved"
        }
    }

    static func color(_ label: ColorLabel) -> Color {
        switch label {
        case .red: .red
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        }
    }

    static func accessibilityText(score s: Score) -> String {
        var parts: [String] = []
        if s.isRejected { parts.append("rejected") } else if s.rating.stars > 0 { parts.append("\(s.rating.stars)★") } else { parts.append("unrated") }
        if let label = s.label { parts.append(SidecarFields.labelName(label)) }
        return parts.joined(separator: " ")
    }

    static func accessibilityText(_ photo: IndexedPhoto, name: String, score s: Score) -> String {
        var parts = [name]
        if photo.photo.clip != nil { parts.append("video" + (photo.clip.map { " " + ClipText.length($0.duration) } ?? "")) }
        if s.isRejected { parts.append("rejected") } else if s.rating.stars > 0 { parts.append("\(s.rating.stars) stars") }
        if let label = s.label { parts.append(label.rawValue) }
        return parts.joined(separator: ", ")
    }
}

/// Decoded embedded thumbnails, without the camera's black bands
/// (`ThumbnailBands`), kept while the shoot is open (one per shoot, held by
/// `WindowModel`, so a trip to the viewer doesn't decode them all again).
/// Capped by bytes: a 5,000-photo shoot scrolled end to end would
/// otherwise keep every one.
@MainActor @Observable
final class ThumbnailCache {
    /// The shoot's folder: a clip without the camera's thumbnail gets one
    /// frame of its own (`ClipStill`).
    @ObservationIgnored private let folder: URL?
    /// Bumped with each such frame, for the views that asked.
    private var stills = 0
    /// Clips still to do, the latest asked for last (done first: the ones on
    /// screen). One that failed isn't tried again; one the cache let go is.
    @ObservationIgnored private var wanted: [(clip: Clip, key: String)] = []
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var making = 0
    /// When each was made: not again at once, or more tiles on screen than
    /// the cache holds would keep each other out for ever.
    @ObservationIgnored private var made: [String: ContinuousClock.Instant] = [:]
    static let remakeAfter: Duration = .seconds(5)
    /// The most waiting: a fast scroll past hundreds doesn't make them all.
    static let maxWanted = 60

    @ObservationIgnored private let fs: any FileSystem

    init(folder: URL? = nil, fs: any FileSystem = LocalFileSystem()) {
        self.folder = folder
        self.fs = fs
    }

    private func wantStill(_ clip: Clip, key: String) {
        _ = stills
        if let last = made[key], .now - last < Self.remakeAfter { return }
        guard folder != nil, asked.insert(key).inserted else { return }
        wanted.append((clip, key))
        if wanted.count > Self.maxWanted { asked.remove(wanted.removeFirst().key) }
        makeStills()
    }

    /// Two at a time: each reads a few megabytes.
    private func makeStills() {
        guard let folder, making < 2, let next = wanted.popLast() else { return }
        making += 1
        Task { [weak self, fs] in
            let image = try? await ClipStill.make(next.clip, in: folder, maxPixelSize: 480, using: fs)
            guard let self else { return }
            if let image {
                self.cache.setObject(UIImage(cgImage: image), forKey: next.key as NSString, cost: image.bytesPerRow * image.height)
                self.made[next.key] = .now
                self.asked.remove(next.key)
                self.stills += 1
            }
            self.making -= 1
            self.makeStills()
        }
    }

    @ObservationIgnored private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    func image(for photo: IndexedPhoto) -> UIImage? {
        let key = photo.id as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let data = photo.thumbnail, let decoded = ThumbnailBands.decode(data) else {
            if let clip = photo.photo.clip, photo.clip != nil { wantStill(clip, key: key as String) }
            return nil
        }
        let cg = ThumbnailBands.cropped(decoded, photoSize: photo.metadata?.pixelSize)
        let image = UIImage(cgImage: cg, scale: 1, orientation: Self.orientation(photo.metadata?.displayOrientation ?? .up))
        cache.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }

    static func orientation(_ o: Orientation) -> UIImage.Orientation {
        switch o {
        case .up: .up
        case .upMirrored: .upMirrored
        case .down: .down
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .right: .right
        case .rightMirrored: .rightMirrored
        case .left: .left
        }
    }
}

/// Grid column counts: a default per window size, and the user's pinch
/// result remembered on this device for each window width and orientation.
enum GridColumns {
    static let range = 2 ... 12

    /// Where the grid is: which screen (its size; the Duo's inner and outer
    /// screens differ), turned which way, and the window's width when it's
    /// narrower than the screen (a resized iPad window). Columns are saved
    /// for each.
    struct Place: Equatable {
        /// Saved under this.
        var key: String
        /// Settings shows this.
        var title: String
        /// Columns before any pinch, from the window's width.
        var defaultCount: Int
    }

    static func place(screen: CGSize, window: CGSize) -> Place {
        let long = Int(max(screen.width, screen.height).rounded())
        let short = Int(min(screen.width, screen.height).rounded())
        let landscape = window.width > window.height
        let turn = landscape ? "landscape" : "portrait"
        let screenWide = CGFloat(landscape ? long : short)
        var key = "\(long)x\(short)-\(turn)"
        var title = "\(long) × \(short) pt screen, \(turn)"
        if window.width < screenWide - 20 {
            let bucket = Int(window.width / 50) * 50
            key += "-w\(bucket)"
            title += ", window about \(bucket) pt wide"
        }
        return Place(key: key, title: title, defaultCount: defaultCount(width: window.width))
    }

    /// iPad Pro 11″: 8 landscape, 6 portrait; iPad mini: 7 and 5; iPhone Duo
    /// open: 6 and 4, closed: 4 and 3 (even counts open, as Apple advises for
    /// the fold); iPhone 17 Pro Max: 6 landscape, 3 portrait.
    static func defaultCount(width: CGFloat) -> Int {
        switch width {
        case ..<500: 3
        case ..<700: 4
        case ..<800: 5
        case ..<1000: 6
        case ..<1180: 7
        default: 8
        }
    }

    /// The count a pinch shows: spreading the fingers (scale > 1) makes the
    /// tiles bigger, so fewer columns.
    static func pinched(from base: Int, scale: CGFloat) -> Int {
        guard scale > 0 else { return base }
        return min(max(Int((CGFloat(base) / scale).rounded()), range.lowerBound), range.upperBound)
    }
}

/// Reports the grid's window size and the size of the screen it's on
/// (the window's own bounds: SwiftUI's sizes leave out the safe area).
struct ScreenSizeReader: UIViewRepresentable {
    var onChange: (_ screen: CGSize, _ window: CGSize) -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.onChange = onChange
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) { probe.onChange = onChange }

    final class Probe: UIView {
        var onChange: (CGSize, CGSize) -> Void = { _, _ in }
        private var last: [CGSize] = []

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        private func report() {
            guard let window, let screen = window.windowScene?.screen.bounds.size,
                  [screen, window.bounds.size] != last else { return }
            last = [screen, window.bounds.size]
            let send = onChange, size = window.bounds.size
            DispatchQueue.main.async { send(screen, size) }
        }
    }
}

/// The grid's first photo, for the demo tour's "Tap a photo".
private struct FirstTileTarget: ViewModifier {
    let isFirst: Bool

    func body(content: Content) -> some View {
        if isFirst { content.tourTarget(.firstTile) } else { content }
    }
}
