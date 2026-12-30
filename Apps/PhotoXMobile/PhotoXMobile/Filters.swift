import PhotoXModel
import PhotoXSidecar
import SwiftUI

/// The grid header's filter button (the Photos app's icon): shows or
/// hides the filter bar. Blue while any filter is on, bar open or not.
struct FilterButton: View {
    @Environment(WindowModel.self) private var model
    var shoot: WindowModel.Shoot
    /// An item in the iPhone Duo's column (the system draws it; a filled
    /// icon says a filter is on).
    var inColumn = false

    var body: some View {
        let active = shoot.filter.isActive
        // Nothing is anchored on this button, so swapping styles is safe.
        Group {
            if inColumn {
                Button("Filter", systemImage: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
                    withAnimation(.snappy(duration: 0.25)) { model.filterBarOpen.toggle() }
                }
                .tint(active ? .accentColor : nil)
            } else if active {
                button.buttonStyle(.glassProminent)
            } else {
                button.buttonStyle(.glass)
            }
        }
        .accessibilityIdentifier("grid.filter")
        .accessibilityValue("\(active ? "on" : "off"), bar \(model.filterBarOpen ? "open" : "closed")")
        // In the column the tour finds it by its ID.
        .tourTarget(inColumn ? nil : .filterButton)
    }

    private var button: some View {
        Button("Filter", systemImage: "line.3.horizontal.decrease") {
            withAnimation(.snappy(duration: 0.25)) { model.filterBarOpen.toggle() }
        }
        .labelStyle(.iconButton)
    }
}

/// The box an icon button's icon sits in, one size for every glyph, so
/// glyphs of different heights (the gear is taller than ✕) make buttons of
/// one size. Grows with the text size.
struct IconBox<Content: View>: View {
    @ScaledMetric(relativeTo: .body) private var width = 24.0
    @ScaledMetric(relativeTo: .body) private var height = 18.0
    @ViewBuilder var content: Content

    var body: some View { content.frame(width: width, height: height) }
}

/// Icon-only, in an `IconBox`: the grid header's and the viewer's buttons.
struct IconButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconBox { Label(configuration).labelStyle(.iconOnly) }
    }
}

extension LabelStyle where Self == IconButtonLabelStyle {
    static var iconButton: IconButtonLabelStyle { IconButtonLabelStyle() }
}

/// The row under the stats: photos and videos (where there are both), date
/// picker, folders (where there are several), ✕ rejected, ○ no rating, 1★–5★,
/// the five labels, Reset. A lit button means "show these"; lit buttons in
/// one group add up, groups narrow each other down.
struct FilterBar: View {
    @Environment(WindowModel.self) private var model
    var shoot: WindowModel.Shoot
    @Binding var showingDays: Bool
    @Binding var showingFolders: Bool
    /// The grid's own (a popover's content always reads compact).
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let filter = shoot.filter
        let counts = shoot.filterCounts
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                if shoot.clips > 0, shoot.clips < shoot.index.photos.count {
                    ForEach(MediaKind.allCases, id: \.self) { kind in
                        let on = filter.media.contains(kind)
                        Button { model.filter.toggle(kind) } label: { Image(systemName: kind == .photo ? "photo" : "video") }
                            .buttonStyle(FilterChipStyle(isOn: on, square: true))
                            .accessibilityLabel(kind == .photo ? "Photos" : "Videos")
                            .accessibilityValue((counts.media[kind] ?? 0).formatted())
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityIdentifier("filter.media.\(kind)")
                    }
                }
                DaysChip(shoot: shoot, isPresented: $showingDays)
                if shoot.groups.count > 1 { FoldersChip(shoot: shoot, isPresented: $showingFolders) }
                divider
                kindChip(.rejected, counts) {
                    Image(systemName: "xmark").foregroundStyle(filter.kinds.contains(.rejected) ? .white : .red)
                }
                kindChip(.unrated, counts) { Image(systemName: "circle") }
                ForEach(1 ... 5, id: \.self) { n in
                    kindChip(.stars(n), counts) {
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .foregroundStyle(filter.kinds.contains(.stars(n)) ? .white : .yellow)
                                .imageScale(.small)
                            Text("\(n)")
                        }
                    }
                }
                divider
                ForEach(ColorLabel.allCases, id: \.self) { label in
                    let on = filter.labels.contains(label)
                    Button { model.filter.toggle(label: label) } label: {
                        // Ringed when lit, so Blue shows on the blue fill.
                        Circle().fill(Tile.color(label)).frame(width: 14, height: 14)
                            .overlay { if on { Circle().stroke(.white, lineWidth: 2) } }
                    }
                    .buttonStyle(FilterChipStyle(isOn: on, square: true))
                    .accessibilityLabel(SidecarFields.labelName(label))
                    .accessibilityValue(Self.photosText(counts.labels[label] ?? 0))
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("filter.label.\(label.rawValue)")
                }
                divider
                Button("Reset") { model.filter = .none }
                    .buttonStyle(.borderless)
                    .disabled(!filter.isActive)
                    .accessibilityIdentifier("filter.reset")
            }
            .font(.subheadline.monospacedDigit())
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("filter.bar")
        // The days list hangs off a stand-in over the date button, outside
        // the sideways scroll view (a popover anchored inside it doesn't
        // open on iPad); it follows the button as the bar scrolls.
        // The folders list the same way.
        .overlayPreferenceValue(DaysAnchorKey.self) { anchor in
            stand(anchor, $showingDays) { DaysList(inPopover: sizeClass == .regular) }
        }
        .overlayPreferenceValue(FoldersAnchorKey.self) { anchor in
            stand(anchor, $showingFolders) { FoldersList(inPopover: sizeClass == .regular) }
        }
    }

    private func stand<List: View>(_ anchor: Anchor<CGRect>?, _ showing: Binding<Bool>, @ViewBuilder list: @escaping () -> List) -> some View {
        GeometryReader { geo in
            let r = anchor.map { geo[$0] } ?? .zero
            Color.clear
                .frame(width: max(r.width, 1), height: max(r.height, 1))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .popover(isPresented: showing, arrowEdge: .top) {
                    list()
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                        .appTextSize()
                }
                // After the popover, or its arrow points where the stand-in
                // would be without it.
                .offset(x: r.minX, y: r.minY)
        }
    }

    private var divider: some View {
        Rectangle().fill(.separator).frame(width: 1, height: 18)
    }

    private func kindChip<Label: View>(_ kind: ScoreKind, _ counts: FilterCounts,
                                       @ViewBuilder label: () -> Label) -> some View {
        let on = shoot.filter.kinds.contains(kind)
        return Button { model.filter.toggle(kind) } label: { label() }
            .buttonStyle(FilterChipStyle(isOn: on, square: kind == .rejected || kind == .unrated))
            .accessibilityLabel(Self.kindName(kind))
            .accessibilityValue(Self.photosText(counts.kinds[kind] ?? 0))
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier("filter.kind.\(kind)")
            .tourTarget(kind == .stars(5) ? .fiveStars : nil)
    }

    static func photosText(_ n: Int) -> String { n == 1 ? "1 photo" : "\(n) photos" }

    static func kindName(_ kind: ScoreKind) -> String {
        switch kind {
        case .stars(let n): n == 1 ? "1 star" : "\(n) stars"
        case .rejected: "Rejected"
        case .unrated: "No rating"
        }
    }
}

/// A filter bar button: a capsule, filled with the tint when lit.
struct FilterChipStyle: ButtonStyle {
    var isOn: Bool
    /// Icon only: as wide as it's tall.
    var square = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, square ? 0 : 11)
            .frame(minWidth: 40, minHeight: 40)
            .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary), in: .capsule)
            .opacity(configuration.isPressed ? 0.7 : isEnabled ? 1 : 0.4)
            .contentShape(.capsule)
    }
}

/// The bar's first button: opens the list of the shoot's days; shows
/// "(2)" with two picked. Disabled on a one-day shoot.
struct DaysChip: View {
    var shoot: WindowModel.Shoot
    @Binding var isPresented: Bool

    var body: some View {
        let picked = shoot.filter.days.count
        Button { isPresented = true } label: {
            HStack(spacing: 3) {
                Image(systemName: "calendar")
                if picked > 0 { Text("(\(picked))") }
            }
        }
        .buttonStyle(FilterChipStyle(isOn: picked > 0, square: picked == 0))
        .disabled(shoot.shootDays.count < 2)
        .anchorPreference(key: DaysAnchorKey.self, value: .bounds) { $0 }
        .accessibilityLabel("Days")
        .accessibilityAddTraits(picked > 0 ? .isSelected : [])
        .accessibilityValue(picked == 0 ? "all days" : picked == 1 ? "1 day" : "\(picked) days")
        .accessibilityIdentifier("filter.days")
    }
}

/// Where the date button is, for the days list's popover.
struct DaysAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// Next to the days: opens the list of the shoot's folders. Only on a shoot
/// of several.
struct FoldersChip: View {
    var shoot: WindowModel.Shoot
    @Binding var isPresented: Bool

    var body: some View {
        let picked = shoot.filter.folders.count
        Button { isPresented = true } label: {
            HStack(spacing: 3) {
                Image(systemName: "folder")
                if picked > 0 { Text("(\(picked))") }
            }
        }
        .buttonStyle(FilterChipStyle(isOn: picked > 0, square: picked == 0))
        .anchorPreference(key: FoldersAnchorKey.self, value: .bounds) { $0 }
        .accessibilityLabel("Folders")
        .accessibilityAddTraits(picked > 0 ? .isSelected : [])
        .accessibilityValue(picked == 0 ? "all folders" : picked == 1 ? "1 folder" : "\(picked) folders")
        .accessibilityIdentifier("filter.folders")
    }
}

/// Where the folder button is, for the folders list's popover.
struct FoldersAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// Every folder of the shoot with its photos that pass the other filters;
/// pick any number. "All Folders" clears the picks.
struct FoldersList: View {
    @Environment(WindowModel.self) private var model
    var inPopover: Bool

    var body: some View {
        if case .shoot(let shoot) = model.screen {
            let counts = shoot.filterCounts, picked = shoot.filter.folders
            let list = List {
                Section {
                    PickRow(title: "All Folders", count: counts.folders.values.reduce(0, +), on: picked.isEmpty) { model.filter.folders = [] }
                        .accessibilityIdentifier("folders.all")
                }
                Section {
                    ForEach(Array(shoot.groups.enumerated()), id: \.element.id) { i, group in
                        PickRow(title: model.title(group), count: counts.folders[group.id] ?? 0, on: picked.contains(group.id)) {
                            model.filter.toggle(folder: group.id)
                        }
                        .accessibilityIdentifier("folders.\(i)")
                    }
                }
            }
            if inPopover {
                list.frame(minWidth: 300, idealWidth: 320, minHeight: 360)
            } else {
                list
            }
        }
    }
}

/// Every day of the shoot with its photos that pass the other filters;
/// pick any number. "All Days" clears the picks.
struct DaysList: View {
    @Environment(WindowModel.self) private var model
    /// Shown as a popover (sized here), not a sheet (fills itself).
    var inPopover: Bool

    var body: some View {
        if case .shoot(let shoot) = model.screen {
            let counts = shoot.filterCounts
            let picked = shoot.filter.days
            let list = List {
                Section {
                    PickRow(title: "All Days", count: counts.days.values.reduce(0, +), on: picked.isEmpty) {
                        model.filter.days = []
                    }
                    .accessibilityIdentifier("days.all")
                }
                Section {
                    ForEach(Self.sorted(shoot.shootDays), id: \.self) { day in
                        PickRow(title: Self.title(day), count: counts.days[day] ?? 0, on: picked.contains(day)) {
                            model.filter.toggle(day: day)
                        }
                        .accessibilityIdentifier("days.\(day?.description ?? "none")")
                    }
                }
            }
            if inPopover {
                list.frame(minWidth: 300, idealWidth: 320, minHeight: 360)
            } else {
                list
            }
        }
    }

    /// Oldest first, "No date" last.
    static func sorted(_ days: Set<ShotDay?>) -> [ShotDay?] {
        days.compactMap(\.self).sorted() + (days.contains(nil) ? [nil] : [])
    }

    /// `Sat 5 Dec 2026` in the device's language; nil: "No date".
    static func title(_ day: ShotDay?) -> String {
        guard let day else { return "No date" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)) else {
            return day.description
        }
        var style = Date.FormatStyle(date: .omitted, time: .omitted, calendar: calendar, timeZone: .gmt)
        style = style.weekday(.abbreviated).day().month(.abbreviated).year()
        return date.formatted(style)
    }
}

/// The header's photos and videos while a filter is on, `▣ 5 of 300
/// ▷ 1 of 7`; opens the bar.
struct ShownCount: View {
    @Environment(WindowModel.self) private var model
    var shoot: WindowModel.Shoot

    var body: some View {
        let clips = shoot.shownClips, photos = shoot.index.photos.count - shoot.clips
        Button {
            withAnimation(.snappy(duration: 0.25)) { model.filterBarOpen = true }
        } label: {
            MediaCounts(photos: photos, clips: shoot.clips, shown: (shoot.shown.count - clips, clips), spacing: 14, keepsRoom: true)
                .font(.footnote.monospacedDigit())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(ClipText.shown(photos: shoot.shown.count - clips, clips: clips, ofPhotos: photos, clips: shoot.clips))
        .accessibilityIdentifier("shoot.shown")
    }
}

/// A row of the days or folders list: picked or not, its name and count.
struct PickRow: View {
    var title: String
    var count: Int
    var on: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                    .opacity(on ? 1 : 0)
                    .accessibilityHidden(true)
                Text(title)
                Spacer()
                Text(count.formatted()).monospacedDigit().foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .accessibilityValue("\(on ? "picked" : "not picked"), \(count)")
    }
}
