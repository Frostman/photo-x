import ImageIO
import PhotoXImaging
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
import SwiftUI

/// Settings kept on this device, or the guided tour's own (`forTour`),
/// which are never saved.
@MainActor @Observable
final class AppSettings {
    /// nil: not saved anywhere (the tour's).
    private let defaults: UserDefaults?

    var leftHanded: Bool { didSet { defaults?.set(leftHanded, forKey: "leftHanded") } }
    var showExposurePill: Bool { didSet { defaults?.set(showExposurePill, forKey: "showExposurePill") } }
    var showAFOverlay: Bool { didSet { defaults?.set(showAFOverlay, forKey: "showAFOverlay") } }
    var nextPhotoAfterRating: Bool { didSet { defaults?.set(nextPhotoAfterRating, forKey: "nextPhotoAfterRating") } }
    var defaultRating: Rating { didSet { defaults?.set(defaultRating.stars, forKey: "defaultRating") } }
    var defaultLabel: ColorLabel { didSet { defaults?.set(defaultLabel.rawValue, forKey: "defaultLabel") } }
    /// Zooming up to 100% switches the HIF/JPG to the RAW (off by default).
    var switchToRAWAbove100: Bool { didSet { defaults?.set(switchToRAWAbove100, forKey: "switchToRAWAbove100") } }
    /// 100% is one photo pixel per point instead of per screen pixel (off:
    /// per screen pixel, as on the Mac).
    var hundredPercentPerPoint: Bool { didSet { defaults?.set(hundredPercentPerPoint, forKey: "hundredPercentPerPoint") } }
    /// G rejects every other frame of the burst, not just the unrated ones
    /// (stars protect a frame by default; a colour label alone doesn't).
    var gRejectsAll: Bool { didSet { defaults?.set(gRejectsAll, forKey: "gRejectsAll") } }
    /// A video clip starts by itself, muted, when the viewer comes to it.
    var autoplayClips: Bool { didSet { defaults?.set(autoplayClips, forKey: "autoplayClips") } }
    /// The viewer's filmstrip (on by default, as in Photos and on the Mac).
    var showFilmstrip: Bool { didSet { defaults?.set(showFilmstrip, forKey: "showFilmstrip") } }
    /// The filmstrip in its own full-width row above the bottom buttons
    /// instead of between them (off by default).
    var filmstripAbove: Bool { didSet { defaults?.set(filmstripAbove, forKey: "filmstripAbove") } }
    /// Bursts on the filmstrip, drawn as in the grid.
    var filmstripBursts: Bool { didSet { defaults?.set(filmstripBursts, forKey: "filmstripBursts") } }
    /// Stars, labels and dimmed rejects on the filmstrip.
    var filmstripMarks: Bool { didSet { defaults?.set(filmstripMarks, forKey: "filmstripMarks") } }
    /// The viewer's rating buttons, top to bottom; the ones left out are hidden.
    var ratingButtons: [RatingButton] {
        didSet { defaults?.set(RatingButton.stored(ratingButtons), forKey: "ratingButtons") }
    }
    /// On the iPhone Duo: Label, Star and Reject as items in the system's
    /// column instead of PhotoX's own buttons beside it (off by default).
    var ratingButtonsInColumn: Bool { didSet { defaults?.set(ratingButtonsInColumn, forKey: "ratingButtonsInColumn") } }
    /// nil: the system's text size.
    var textSize: DynamicTypeSize? {
        didSet {
            // Optionals start as nil, so loading it in init lands here too:
            // save only a real change (a test's launch-only value never).
            let name = textSize.map(TextSize.name)
            if defaults?.string(forKey: "textSize") != name { defaults?.set(name, forKey: "textSize") }
        }
    }

    /// Every key the settings are saved under.
    static let keys = ["leftHanded", "showExposurePill", "showAFOverlay", "nextPhotoAfterRating", "defaultRating",
                       "defaultLabel", "switchToRAWAbove100", "hundredPercentPerPoint", "ratingButtons", "textSize", "gRejectsAll",
                       "autoplayClips", "showFilmstrip", "filmstripAbove", "filmstripBursts", "filmstripMarks", "ratingButtonsInColumn"]

    /// A saved switch, or `fallback` when there's none. Read with `bool`,
    /// which also takes a launch argument's "NO" (a test's), unlike `as? Bool`.
    private static func bool(_ defaults: UserDefaults?, _ key: String, else fallback: Bool) -> Bool {
        guard let defaults, defaults.object(forKey: key) != nil else { return fallback }
        return defaults.bool(forKey: key)
    }

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        leftHanded = Self.bool(defaults, "leftHanded", else: false)
        showExposurePill = defaults?.object(forKey: "showExposurePill") as? Bool ?? true
        showAFOverlay = defaults?.object(forKey: "showAFOverlay") as? Bool ?? true
        nextPhotoAfterRating = defaults?.object(forKey: "nextPhotoAfterRating") as? Bool ?? true
        defaultRating = Rating(defaults?.object(forKey: "defaultRating") as? Int ?? 3) ?? Rating(3)!
        defaultLabel = ColorLabel(rawValue: defaults?.string(forKey: "defaultLabel") ?? "") ?? .green
        switchToRAWAbove100 = Self.bool(defaults, "switchToRAWAbove100", else: false)
        hundredPercentPerPoint = Self.bool(defaults, "hundredPercentPerPoint", else: false)
        gRejectsAll = Self.bool(defaults, "gRejectsAll", else: false)
        autoplayClips = Self.bool(defaults, "autoplayClips", else: true)
        showFilmstrip = Self.bool(defaults, "showFilmstrip", else: true)
        filmstripAbove = Self.bool(defaults, "filmstripAbove", else: false)
        filmstripBursts = Self.bool(defaults, "filmstripBursts", else: true)
        filmstripMarks = Self.bool(defaults, "filmstripMarks", else: true)
        ratingButtons = defaults?.string(forKey: "ratingButtons").map(RatingButton.parse) ?? RatingButton.standard
        ratingButtonsInColumn = Self.bool(defaults, "ratingButtonsInColumn", else: false)
        textSize = defaults?.string(forKey: "textSize").flatMap(TextSize.size(named:))
    }

    /// The guided tour's settings: the app's own defaults, so every step
    /// works as its hint says, but your hand and text size. Never saved;
    /// they go with the tour.
    static func forTour(from yours: AppSettings) -> AppSettings {
        let tour = AppSettings(defaults: nil)
        tour.leftHanded = yours.leftHanded
        tour.textSize = yours.textSize
        return tour
    }
}

/// One of the viewer's rating buttons.
enum RatingButton: String, CaseIterable, Hashable {
    case label, star, reject

    /// Label · Star · Reject, top to bottom.
    static let standard: [RatingButton] = [.label, .star, .reject]

    var title: String {
        switch self {
        case .label: "Label"
        case .star: "Star"
        case .reject: "Reject"
        }
    }

    static func stored(_ buttons: [RatingButton]) -> String { buttons.map(\.rawValue).joined(separator: ",") }

    /// Known names in order, each once; anything else is dropped. An empty
    /// string is "all hidden".
    static func parse(_ text: String) -> [RatingButton] {
        var seen: [RatingButton] = []
        for name in text.split(separator: ",") {
            if let b = RatingButton(rawValue: String(name)), !seen.contains(b) { seen.append(b) }
        }
        return seen
    }

    /// `buttons` with `button` shown (added at the bottom) or hidden.
    static func setting(_ button: RatingButton, shown: Bool, in buttons: [RatingButton]) -> [RatingButton] {
        let rest = buttons.filter { $0 != button }
        return shown ? rest + [button] : rest
    }
}

/// The text size setting: the system's, or one of its sizes for this app.
enum TextSize {
    /// Stored names, stable across releases.
    static let names: [(DynamicTypeSize, String)] = [
        (.xSmall, "xSmall"), (.small, "small"), (.medium, "medium"), (.large, "large"), (.xLarge, "xLarge"),
        (.xxLarge, "xxLarge"), (.xxxLarge, "xxxLarge"), (.accessibility1, "accessibility1"),
        (.accessibility2, "accessibility2"), (.accessibility3, "accessibility3"),
        (.accessibility4, "accessibility4"), (.accessibility5, "accessibility5"),
    ]

    static func name(_ size: DynamicTypeSize) -> String { names.first { $0.0 == size }?.1 ?? "large" }
    static func size(named name: String) -> DynamicTypeSize? { names.first { $0.1 == name }?.0 }

    /// What Settings shows.
    static func title(_ size: DynamicTypeSize) -> String {
        switch size {
        case .xSmall: "Extra Small"
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Default"
        case .xLarge: "Large"
        case .xxLarge: "Extra Large"
        case .xxxLarge: "Extra Extra Large"
        case .accessibility1: "Larger Accessibility 1"
        case .accessibility2: "Larger Accessibility 2"
        case .accessibility3: "Larger Accessibility 3"
        case .accessibility4: "Larger Accessibility 4"
        case .accessibility5: "Larger Accessibility 5"
        @unknown default: "\(size)"
        }
    }
}

extension View {
    /// The app's text size setting. On the root, and again on each sheet:
    /// a sheet doesn't take it from the view that presents it.
    func appTextSize() -> some View { modifier(AppTextSize()) }
}

/// `TextSizeSetting` with the size from the app's settings.
struct AppTextSize: ViewModifier {
    @Environment(WindowModel.self) private var app

    func body(content: Content) -> some View {
        content.modifier(TextSizeSetting(size: app.settings.textSize))
    }
}

/// Applies the text size setting ("System": the system's own). One view
/// either way, so changing it never rebuilds the screen under it.
struct TextSizeSetting: ViewModifier {
    var size: DynamicTypeSize?
    @Environment(\.dynamicTypeSize) private var system

    func body(content: Content) -> some View {
        content.dynamicTypeSize(size ?? system)
    }
}

struct SettingsView: View {
    @Environment(WindowModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    private func startDemo(tour: Bool) {
        dismiss()
        let app = app
        Task { await app.openDemo(tour: tour) }
    }

    var body: some View {
        @Bindable var settings = app.settings
        NavigationStack {
            Form {
                if app.tourSettings != nil {
                    Section {
                        Label("The tour has its own settings: changes here last until it ends, then yours come back. Grid columns and Labs are shared.",
                              systemImage: "play.circle")
                            .font(.footnote)
                            .accessibilityIdentifier("settings.tourNote")
                    }
                }
                Section("Viewer") {
                    Toggle("Left-handed", isOn: $settings.leftHanded).accessibilityIdentifier("settings.leftHanded")
                    Toggle("Exposure pill", isOn: $settings.showExposurePill)
                    Toggle("AF overlay", isOn: $settings.showAFOverlay).accessibilityIdentifier("settings.afOverlay")
                    Toggle("Switch to RAW above 100%", isOn: $settings.switchToRAWAbove100)
                        .accessibilityIdentifier("settings.autoRAW")
                    Picker("100% is", selection: $settings.hundredPercentPerPoint) {
                        Text("1 photo pixel per screen pixel").tag(false)
                        Text("1 photo pixel per point").tag(true)
                    }
                    .accessibilityIdentifier("settings.hundredPercent")
                }
                if app.app.holiday.inSeason {
                    HolidaySettings(holiday: app.app.holiday)
                }
                Section {
                    Picker("Text size", selection: $settings.textSize) {
                        Text("System").tag(DynamicTypeSize?.none)
                        ForEach(TextSize.names, id: \.1) { size, _ in
                            Text(TextSize.title(size)).tag(Optional(size))
                        }
                    }
                    .accessibilityIdentifier("settings.textSize")
                } footer: {
                    Text("System follows Settings → Display & Brightness → Text Size. Alerts and menus always use the system size.")
                }
                GridSettings()
                Section("Rating") {
                    NavigationLink {
                        RatingButtonsSettings()
                    } label: {
                        LabeledContent("Buttons", value: settings.ratingButtons.isEmpty ? "None"
                                       : settings.ratingButtons.map(\.title).joined(separator: " · "))
                    }
                    .accessibilityIdentifier("settings.ratingButtons")
                    Toggle("Next photo after rating", isOn: $settings.nextPhotoAfterRating)
                    Picker("Star sets", selection: $settings.defaultRating) {
                        ForEach(1 ... 5, id: \.self) { Text(String(repeating: "★", count: $0)).tag(Rating($0)!) }
                    }
                    Picker("Label sets", selection: $settings.defaultLabel) {
                        ForEach(ColorLabel.allCases, id: \.self) { Text(SidecarFields.labelName($0)).tag($0) }
                    }
                }
                // Only where the system shows the iPhone Duo's column.
                if app.barColumn != nil {
                    Section {
                        Picker("Rating buttons on iPhone Duo", selection: $settings.ratingButtonsInColumn) {
                            Text("Beside the column").tag(false)
                            Text("In the column").tag(true)
                        }
                        .accessibilityIdentifier("settings.ratingButtonsInColumn")
                    } footer: {
                        Text("In the column, Label, Star and Reject join the column's other buttons: tap sets as usual; hold for the values and what a tap sets. Left-handed applies to Beside the column.")
                    }
                }
                Section {
                    Picker("G rejects", selection: $settings.gRejectsAll) {
                        Text("Only unrated").tag(false)
                        Text("All other frames").tag(true)
                    }
                    .accessibilityIdentifier("settings.gRejects")
                } header: {
                    Text("Bursts")
                } footer: {
                    Text("G, or holding Reject on a burst frame, keeps the photo on screen and rejects the burst's other shown frames. Stars protect a frame unless All is chosen; a color label alone doesn't.")
                }
                Section {
                    Toggle("Show filmstrip", isOn: $settings.showFilmstrip).accessibilityIdentifier("settings.filmstrip")
                    Group {
                        Toggle("Above the buttons", isOn: $settings.filmstripAbove).accessibilityIdentifier("settings.filmstripAbove")
                        Toggle("Bursts", isOn: $settings.filmstripBursts).accessibilityIdentifier("settings.filmstripBursts")
                        Toggle("Marks", isOn: $settings.filmstripMarks).accessibilityIdentifier("settings.filmstripMarks")
                    }
                    .disabled(!settings.showFilmstrip)
                } header: {
                    Text("Filmstrip")
                } footer: {
                    Text("Thumbnails along the bottom of the viewer: tap one to go there, drag to scrub. Above the buttons gives it its own full-width row. Bursts shows the bar and count as in the grid; Marks shows stars, labels and rejects.")
                }
                Section {
                    Toggle("Play automatically", isOn: $settings.autoplayClips).accessibilityIdentifier("settings.autoplayClips")
                } header: {
                    Text("Videos")
                } footer: {
                    Text("A video starts without sound and loops. iOS’s own Auto-Play setting (Accessibility → Motion) can turn that off too.")
                }
                Section {
                    Button("Start the guided tour", systemImage: "play.circle") { startDemo(tour: true) }
                        .accessibilityIdentifier("settings.demo.tour")
                    Button("Open the demo shoot", systemImage: "photo.on.rectangle") { startDemo(tour: false) }
                        .accessibilityIdentifier("settings.demo.shoot")
                    // Everything that shows once (today the start screen's
                    // card; dismissed tips belong here too when they come).
                    Button(app.app.demoCardDone ? "Show tips again" : "Tips will show again",
                           systemImage: app.app.demoCardDone ? "arrow.counterclockwise" : "checkmark") {
                        app.app.demoCardDone = false
                    }
                    .disabled(!app.app.demoCardDone)
                    .accessibilityIdentifier("settings.demo.resetTips")
                } header: {
                    Text("Demo and tips")
                } footer: {
                    Text("""
                        The demo is a made-up shoot, generated on this device, with a short tour where you do each \
                        step yourself. Ratings work and are thrown away when you close it; Export stops at its \
                        screen. It closes the folder that's open. Show tips again brings back the start screen's \
                        “New to PhotoX?” card.
                        """)
                }
                Section {
                    NavigationLink {
                        LabsView(shootFolder: app.openPhotoFolder)
                    } label: {
                        Label("Labs", systemImage: "flask")
                    }
                    .accessibilityIdentifier("settings.labs")
                } footer: {
                    Text("Benchmarks and checks for cards, drives, shares and this device.")
                }
                Section {
                    Text(BuildInfo.label).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Section {
                    NavigationLink {
                        LicensesView()
                    } label: {
                        Label("Open-Source Licences", systemImage: "doc.text")
                    }
                    .accessibilityIdentifier("settings.licenses")
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { SheetBarButton(title: "Done", systemImage: "checkmark") { dismiss() } } }
        }
    }
}

/// Settings → Holiday, shown only in season (1 December – 7 January).
private struct HolidaySettings: View {
    @Bindable var holiday: HolidayModel

    var body: some View {
        Section {
            Toggle("Snow on the start screen", isOn: $holiday.snow)
                .accessibilityIdentifier("settings.holiday.snow")
            if UIApplication.shared.supportsAlternateIcons {
                Toggle("Holiday icon", isOn: $holiday.icon)
                    .accessibilityIdentifier("settings.holiday.icon")
            }
        } header: {
            Text("Holiday")
        } footer: {
            Text(UIApplication.shared.supportsAlternateIcons
                ? "Until 7 January. Changing the icon shows a message from iOS." : "Until 7 January.")
        }
    }
}

/// Which rating buttons the viewer shows, and their order (top to bottom).

struct RatingButtonsSettings: View {
    @Environment(WindowModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        let shown = settings.ratingButtons
        let hidden = RatingButton.allCases.filter { !shown.contains($0) }
        List {
            Section {
                ForEach(shown, id: \.self) { button in
                    row(button, shown: true)
                }
                .onMove { settings.ratingButtons.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Shown, top to bottom")
            } footer: {
                Text("Drag to reorder. On a rejected photo Reject is Unreject. With Reject hidden, a Star tap un-rejects and rates; the keyboard's 0–5 keys always work.")
            }
            if !hidden.isEmpty {
                Section("Hidden") {
                    ForEach(hidden, id: \.self) { button in
                        row(button, shown: false)
                    }
                }
            }
            Section {
                Button("Reset to Label · Star · Reject") { settings.ratingButtons = RatingButton.standard }
                    .disabled(shown == RatingButton.standard)
                    .accessibilityIdentifier("settings.ratingButtons.reset")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Rating Buttons")
    }

    private func row(_ button: RatingButton, shown: Bool) -> some View {
        Toggle(button.title, isOn: Binding(
            get: { shown },
            set: { app.settings.ratingButtons = RatingButton.setting(button, shown: $0, in: app.settings.ratingButtons) }))
            .accessibilityIdentifier("settings.ratingButtons.\(button.rawValue)")
    }
}

/// The grid's columns where it shows now (each screen and orientation
/// keeps its own), with the default and a reset.
struct GridSettings: View {
    @Environment(WindowModel.self) private var app

    var body: some View {
        Section {
            if let place = app.gridPlace {
                let count = app.gridColumns(for: place)
                Stepper(value: Binding(get: { count }, set: { app.setGridColumns($0, for: place) }),
                        in: GridColumns.range) {
                    LabeledContent("Columns", value: "\(count)")
                }
                .accessibilityIdentifier("settings.gridColumns")
                .accessibilityValue("\(count)")
                LabeledContent("Default here", value: "\(place.defaultCount)")
                    .accessibilityIdentifier("settings.gridDefault")
                Button("Reset to Default") { app.setGridColumns(place.defaultCount, for: place) }
                    .disabled(count == place.defaultCount)
                    .accessibilityIdentifier("settings.gridReset")
            }
            if !app.columnCounts.isEmpty {
                Button("Reset All Screens", role: .destructive) { app.resetAllGridColumns() }
                    .accessibilityIdentifier("settings.gridResetAll")
            }
        } header: {
            Text("Grid")
        } footer: {
            Text(app.gridPlace.map { "For this \($0.title). Pinch the grid to change it; each screen and orientation keeps its own." }
                 ?? "Pinch the grid to change its columns; each screen and orientation keeps its own.")
        }
    }
}

/// Sony AF values PhotoX names, in camera-menu words; only values seen on
/// real files. Anything else reads "Unknown (n)".
enum SonyAFNames {
    static func focusMode(_ v: Int) -> String { [3: "AF-C"][v] ?? "Unknown (\(v))" }
    static func area(_ v: Int) -> String { [0: "Wide", 3: "Flexible Spot"][v] ?? "Unknown (\(v))" }
    static func areaUsed(_ v: Int) -> String {
        [0: "Wide", 3: "Flexible Spot", 20: "Animal eye", 21: "Human eye"][v] ?? "Unknown (\(v))"
    }
    static func tracking(_ v: Int) -> String { [0: "Off", 1: "Face"][v] ?? "Unknown (\(v))" }
}

/// The details panel's RAW button: what it switches between, and why the
/// RAW couldn't be shown.
struct RawToggle {
    /// RAW asked for (shown, or decoding).
    var showsRAW: Bool
    var problem: String?
    /// "HIF", "JPG" or "embedded JPG"; a video clip's "proxy".
    var standardName: String
    /// What it switches to: a clip's is its full video.
    var fullName = "RAW"
    var toggle: () -> Void
}

/// The details panel, docked as in Photos: under the photo (which shrinks
/// to fit above it), or on the side of a phone held sideways. Its top row
/// holds the viewer's quick toggles (RAW first) and Settings, so they stay
/// off the photo. Stays open across photos until closed with ⓘ or a swipe
/// down.
struct DetailsPanel: View {
    @Environment(WindowModel.self) private var app
    var photo: IndexedPhoto
    var image: CGImage?
    /// "Burst: frame 3 of 5" (all its frames), nil for a single shot.
    var burst: String? = nil
    /// The screen edge it's docked to.
    var edge: Edge
    /// Under the photo it scrolls past this height.
    var maxHeight: CGFloat
    /// The RAW ↔ HIF/JPG button; nil without an ARW.
    var raw: RawToggle?
    var openSettings: () -> Void
    /// A pull down past the panel's top: close it.
    var onClose: () -> Void = {}
    /// Reports the panel's height, so the photo can fit above it.
    var onHeight: (CGFloat) -> Void = { _ in }
    @State private var histogram = RGBHistogram.empty
    @State private var contentHeight: CGFloat = 0
    /// Set once a pull has closed it, so one pull closes once.
    @State private var closing = false

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        // Pulled down past its top, it closes, as in Photos. It bounces even
        // when everything fits, so there's always something to pull. (A
        // drag gesture here never sees the scroll view's drags.)
        .scrollBounceBehavior(.always, axes: .vertical)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
            #if DEBUG
            Self.lowestOffset = min(Self.lowestOffset ?? 0, offset)
            #endif
            if Self.closes(offset: offset), !closing {
                closing = true
                onClose()
            }
        }
        // Under the photo: as tall as its content, scrolling past maxHeight.
        .frame(height: edge == .bottom ? min(contentHeight, maxHeight) : nil)
        .frame(maxHeight: edge == .bottom ? nil : .infinity)
        .background {
            Color.clear
                .glassEffect(.regular, in: shape)
                .ignoresSafeArea(edges: edge == .bottom ? [.bottom, .horizontal]
                                 : [.vertical, edge == .leading ? .leading : .trailing])
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("details.panel")
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        // Per image shown: a new photo, its full size or its RAW each get
        // their own histogram.
        .task(id: HistogramKey(photo: photo.id, image: image.map(ObjectIdentifier.init))) { await computeHistogram() }
    }

    #if DEBUG
    /// How far past its top the panel was pulled, at most (test snapshot).
    static var lowestOffset: CGFloat?
    #endif

    /// Pulled this far past its top (points, negative), the panel closes.
    nonisolated static let closingPull: CGFloat = 40

    nonisolated static func closes(offset: CGFloat) -> Bool { offset <= -closingPull }

    /// Rounded on the side facing the photo.
    private var shape: UnevenRoundedRectangle {
        let r: CGFloat = 24
        switch edge {
        case .leading: return UnevenRoundedRectangle(bottomTrailingRadius: r, topTrailingRadius: r)
        case .trailing: return UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r)
        default: return UnevenRoundedRectangle(topLeadingRadius: r, topTrailingRadius: r)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let problem = raw?.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("details.rawProblem")
            }
            camera
            // 2 columns on an iPhone, more on an iPad.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16, alignment: .topLeading)],
                      alignment: .leading, spacing: 12) { columns }
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The name and time, with the quick toggles beside them; under them
    /// when there isn't room (large text, a narrow side panel).
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                title
                Spacer(minLength: 0)
                toggles
            }
            VStack(alignment: .leading, spacing: 10) {
                title
                HStack(spacing: 10) { toggles }
            }
            // A phone on its side: closer together, else on two rows.
            VStack(alignment: .leading, spacing: 10) {
                title
                HStack(spacing: 4) { toggles }
            }
            VStack(alignment: .leading, spacing: 10) {
                title
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 10, alignment: .leading)], alignment: .leading, spacing: 10) { toggles }
            }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(app.shownName(photo.photo) + " · " + ViewerView.typeName((photo.photo.compressed ?? photo.photo.clip?.main)?.name ?? "x.RAW"))
                .font(.headline)
            if let t = photo.metadata?.captureTime {
                Text(String(format: "%04d-%02d-%02d  %02d:%02d:%02d", t.year, t.month, t.day, t.hour, t.minute, t.second)
                     + (t.subsecondDigits.map { ".\($0)" } ?? ""))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    /// RAW first, then the overlays and Zen, then Settings. Icons stop growing at
    /// xxLarge, like the rating buttons.
    @ViewBuilder private var toggles: some View {
        @Bindable var settings = app.settings
        Group {
            if let raw { rawButton(raw) }
            quickToggle("AF overlay", "viewfinder", isOn: $settings.showAFOverlay, id: "details.afToggle")
                .tourTarget(.afToggle)
                .disabled(app.zen)   // Zen hides both whatever they say
            quickToggle("Exposure pill", "camera.aperture", isOn: $settings.showExposurePill, id: "details.exposureToggle")
                .disabled(app.zen)
            quickToggle("Filmstrip", "rectangle.split.3x1", isOn: $settings.showFilmstrip, id: "details.filmstripToggle")
            quickToggle("Zen", "eye", isOn: Binding(get: { app.zen }, set: { _ in
                withAnimation(.easeInOut(duration: 0.2)) { app.toggleZen() }
            }), id: "details.zenToggle")
                .disabled(!app.canToggleZen)
            Button("Settings", systemImage: "gearshape") { openSettings() }
                .labelStyle(.iconButton)
                .buttonStyle(.glass)
                .accessibilityIdentifier("viewer.settings")
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// An R in a square, lit like the other toggles while the RAW shows;
    /// its label says what a tap switches to.
    private func rawButton(_ raw: RawToggle) -> some View {
        Button(raw.showsRAW ? "Show \(raw.standardName)" : "Show \(raw.fullName)",
               systemImage: raw.showsRAW ? "r.square.fill" : "r.square") { raw.toggle() }
            .labelStyle(.iconButton)
            .foregroundStyle(raw.showsRAW ? Color.yellow : Color.secondary)
            .buttonStyle(.glass)
            .accessibilityIdentifier("details.rawToggle")
            .accessibilityValue(raw.showsRAW ? "raw" : "standard")
    }

    private func quickToggle(_ title: String, _ symbol: String, isOn: Binding<Bool>, id: String) -> some View {
        Button(title, systemImage: symbol) { isOn.wrappedValue.toggle() }
            .labelStyle(.iconButton)
            .foregroundStyle(isOn.wrappedValue ? Color.yellow : Color.secondary)
            .buttonStyle(.glass)
            .accessibilityIdentifier(id)
            .accessibilityValue(isOn.wrappedValue ? "on" : "off")
    }

    /// Body and lens, then shutter, aperture, ISO and focal length as chips.
    @ViewBuilder private var camera: some View {
        let m = photo.metadata
        let e = m?.exposure ?? Exposure()
        let gear = [m?.model, m?.lensModel].compactMap { $0 }.joined(separator: " · ")
        let chips = Self.exposureChips(e)
        if !gear.isEmpty || !chips.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if !gear.isEmpty { Text(gear).font(.subheadline) }
                if !chips.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(chips, id: \.self) { chip in
                            Text(chip)
                                .font(.caption.monospacedDigit())
                                .lineLimit(1)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(.white.opacity(0.12), in: .capsule)
                        }
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("details.camera")
        }
    }

    /// e.g. ["1/400", "f/5.6", "ISO 100", "54 mm"]; the full-frame focal
    /// length follows when it differs.
    static func exposureChips(_ e: Exposure) -> [String] {
        var chips = ViewerView.exposureText(e)?.components(separatedBy: " · ") ?? []
        if let f = e.focalLength {
            var mm = "\(f.formatted(.number.precision(.fractionLength(0)))) mm"
            if let ff = e.focalLength35mm, ff != Int(f.rounded()) { mm += " (\(ff) mm FF)" }
            chips.append(mm)
        }
        return chips
    }

    @ViewBuilder private var columns: some View {
        let m = photo.metadata
        if let clip = photo.clip { videoColumn(clip) }
        column("Focus") {
            if let s = m?.sony {
                if let v = s.focusMode { Text(SonyAFNames.focusMode(v)) }
                if let v = s.afAreaModeSetting {
                    Text(SonyAFNames.area(v) + (s.afAreaMode.map { " / " + SonyAFNames.areaUsed($0) } ?? ""))
                }
                if let v = s.afTracking { Text("Tracking: " + SonyAFNames.tracking(v)) }
                if let af = s.focalPlaneAF { Text("\(af.points.count) AF point\(af.points.count == 1 ? "" : "s")") }
            } else if let distance = photo.clip?.focusDistance {
                Text("Focused at \(ClipText.distance(distance))").accessibilityIdentifier("details.focusDistance")
            } else {
                Text("No focus data").foregroundStyle(.secondary)
            }
        }
        column("Files") {
            if let burst { Text(burst).accessibilityIdentifier("details.burst") }
            let files = [photo.photo.compressed, photo.photo.raw] + (photo.photo.clip?.files ?? []) + [photo.photo.sidecar, photo.photo.voiceMemo]
            ForEach(files.compactMap { $0 }, id: \.name) { f in
                Text("\(f.name) · \(ByteCountFormatter.string(fromByteCount: f.fingerprint.size, countStyle: .file))")
            }
        }
        column("Histogram") {
            Histogram(histogram: histogram).frame(width: 150, height: 52)
        }
    }

    /// A video clip's length and format.
    private func videoColumn(_ clip: ClipInfo) -> some View {
        column("Video") {
            Text(ClipText.length(clip.duration) + (ClipText.slow(clip).map { " · " + $0 } ?? ""))
            Text(ClipText.format(clip)).accessibilityIdentifier("details.videoFormat")
            if let codec = ClipText.codec(clip) { Text(codec) }
            if let gamma = ClipText.gamma(clip) { Text(gamma) }
            Text(ClipText.sound(clip))
            Text(photo.photo.clip?.proxy == nil ? "No proxy" : "Has a proxy").foregroundStyle(.secondary)
        }
    }

    private func column(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private struct HistogramKey: Equatable {
        var photo: String
        var image: ObjectIdentifier?
    }

    private func computeHistogram() async {
        let id = photo.id
        guard let image else {
            // Nothing decoded yet: no histogram rather than the last photo's.
            histogram = .empty
            return
        }
        let computed = await Task.detached(priority: .utility) { RGBHistogram(image) }.value
        // A newer photo or image replaced this task meanwhile: drop it.
        guard !Task.isCancelled, id == photo.id else { return }
        histogram = computed
    }
}

/// Red, green and blue drawn over each other, as in the Mac app's sidebar.
struct Histogram: View {
    var histogram: RGBHistogram

    var body: some View {
        Canvas { ctx, size in
            guard histogram.pixels > 0 else { return }
            let top = CGFloat(histogram.scaleMax)
            for (bins, color) in [(histogram.red, Color.red), (histogram.green, .green), (histogram.blue, .blue)] {
                var path = Path()
                let step = size.width / CGFloat(bins.count)
                path.move(to: CGPoint(x: 0, y: size.height))
                for (i, count) in bins.enumerated() {
                    path.addLine(to: CGPoint(x: CGFloat(i) * step, y: size.height * (1 - min(CGFloat(count) / top, 1))))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                ctx.fill(path, with: .color(color.opacity(0.55)))
            }
        }
        .background(.black.opacity(0.35), in: .rect(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.1), lineWidth: 1))
        .accessibilityElement()
        .accessibilityLabel("Histogram")
        .accessibilityIdentifier("details.histogram")
    }
}
