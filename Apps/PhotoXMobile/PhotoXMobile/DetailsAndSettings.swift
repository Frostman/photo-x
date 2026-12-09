import ImageIO
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
import SwiftUI

/// Settings kept on this device.
@MainActor @Observable
final class AppSettings {
    private let defaults: UserDefaults

    var leftHanded: Bool { didSet { defaults.set(leftHanded, forKey: "leftHanded") } }
    var showExposurePill: Bool { didSet { defaults.set(showExposurePill, forKey: "showExposurePill") } }
    var showAFOverlay: Bool { didSet { defaults.set(showAFOverlay, forKey: "showAFOverlay") } }
    var nextPhotoAfterRating: Bool { didSet { defaults.set(nextPhotoAfterRating, forKey: "nextPhotoAfterRating") } }
    var defaultRating: Rating { didSet { defaults.set(defaultRating.stars, forKey: "defaultRating") } }
    var defaultLabel: ColorLabel { didSet { defaults.set(defaultLabel.rawValue, forKey: "defaultLabel") } }
    /// nil: the system's text size.
    var textSize: DynamicTypeSize? {
        didSet {
            // Optionals start as nil, so loading it in init lands here too:
            // save only a real change (a test's launch-only value never).
            let name = textSize.map(TextSize.name)
            if defaults.string(forKey: "textSize") != name { defaults.set(name, forKey: "textSize") }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        leftHanded = defaults.bool(forKey: "leftHanded")
        showExposurePill = defaults.object(forKey: "showExposurePill") as? Bool ?? true
        showAFOverlay = defaults.object(forKey: "showAFOverlay") as? Bool ?? true
        nextPhotoAfterRating = defaults.object(forKey: "nextPhotoAfterRating") as? Bool ?? true
        defaultRating = Rating(defaults.object(forKey: "defaultRating") as? Int ?? 3) ?? Rating(3)!
        defaultLabel = ColorLabel(rawValue: defaults.string(forKey: "defaultLabel") ?? "") ?? .green
        textSize = defaults.string(forKey: "textSize").flatMap(TextSize.size(named:))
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
    @Environment(AppModel.self) private var app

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
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = app.settings
        NavigationStack {
            Form {
                Section("Viewer") {
                    Toggle("Left-handed", isOn: $settings.leftHanded).accessibilityIdentifier("settings.leftHanded")
                    Toggle("Exposure pill", isOn: $settings.showExposurePill)
                    Toggle("AF overlay", isOn: $settings.showAFOverlay).accessibilityIdentifier("settings.afOverlay")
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
                Section("Rating") {
                    Toggle("Next photo after rating", isOn: $settings.nextPhotoAfterRating)
                    Picker("Star sets", selection: $settings.defaultRating) {
                        ForEach(1 ... 5, id: \.self) { Text(String(repeating: "★", count: $0)).tag(Rating($0)!) }
                    }
                    Picker("Label sets", selection: $settings.defaultLabel) {
                        ForEach(ColorLabel.allCases, id: \.self) { Text(SidecarFields.labelName($0)).tag($0) }
                    }
                }
                Section {
                    NavigationLink {
                        LabsView(shootFolder: app.openFolder)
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
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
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

/// The details panel, docked as in Photos: under the photo (which shrinks
/// to fit above it), or on the side of a phone held sideways. Its top row
/// holds the viewer's quick toggles and Settings, so they stay off the
/// photo. Stays open across photos until closed with ⓘ or a swipe down.
struct DetailsPanel: View {
    @Environment(AppModel.self) private var app
    var photo: IndexedPhoto
    var image: CGImage?
    /// The screen edge it's docked to.
    var edge: Edge
    /// Under the photo it scrolls past this height.
    var maxHeight: CGFloat
    var openSettings: () -> Void
    /// Reports the panel's height, so the photo can fit above it.
    var onHeight: (CGFloat) -> Void = { _ in }
    @State private var histogram: [Double] = []
    @State private var histogramFor: String?
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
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
        .task(id: "\(photo.id)-\(image != nil)") { await computeHistogram() }
    }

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

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(photo.photo.stem + (photo.photo.compressed.map { " · " + ViewerView.typeName($0.name) } ?? " · RAW"))
                    .font(.headline)
                if let t = photo.metadata?.captureTime {
                    Text(String(format: "%04d-%02d-%02d  %02d:%02d:%02d", t.year, t.month, t.day, t.hour, t.minute, t.second)
                         + (t.subsecondDigits.map { ".\($0)" } ?? ""))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            @Bindable var settings = app.settings
            quickToggle("AF overlay", "viewfinder", isOn: $settings.showAFOverlay, id: "details.afToggle")
            quickToggle("Exposure pill", "camera.aperture", isOn: $settings.showExposurePill, id: "details.exposureToggle")
            Button("Settings", systemImage: "gearshape") { openSettings() }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .accessibilityIdentifier("viewer.settings")
        }
    }

    private func quickToggle(_ title: String, _ symbol: String, isOn: Binding<Bool>, id: String) -> some View {
        Button(title, systemImage: symbol) { isOn.wrappedValue.toggle() }
            .labelStyle(.iconOnly)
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
        column("Focus") {
            if let s = m?.sony {
                if let v = s.focusMode { Text(SonyAFNames.focusMode(v)) }
                if let v = s.afAreaModeSetting {
                    Text(SonyAFNames.area(v) + (s.afAreaMode.map { " / " + SonyAFNames.areaUsed($0) } ?? ""))
                }
                if let v = s.afTracking { Text("Tracking: " + SonyAFNames.tracking(v)) }
                if let af = s.focalPlaneAF { Text("\(af.points.count) AF point\(af.points.count == 1 ? "" : "s")") }
            } else {
                Text("No focus data").foregroundStyle(.secondary)
            }
        }
        column("Files") {
            ForEach([photo.photo.compressed, photo.photo.raw, photo.photo.sidecar, photo.photo.voiceMemo].compactMap { $0 }, id: \.name) { f in
                Text("\(f.name) · \(ByteCountFormatter.string(fromByteCount: f.fingerprint.size, countStyle: .file))")
            }
        }
        column("Histogram") {
            Histogram(values: histogram).frame(width: 150, height: 52)
        }
    }

    private func column(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func computeHistogram() async {
        guard let image, histogramFor != photo.id else { return }
        histogramFor = photo.id
        histogram = await Task.detached(priority: .utility) { Self.luminance(image) }.value
    }

    /// 64-bin luminance histogram, normalised to the tallest bin, from a
    /// small copy of the image.
    nonisolated static func luminance(_ image: CGImage) -> [Double] {
        let w = 256, h = max(1, 256 * image.height / max(image.width, 1))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var bins = [Double](repeating: 0, count: 64)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let y = 0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])
            bins[min(63, Int(y / 4))] += 1
        }
        let top = bins.max() ?? 1
        return bins.map { $0 / max(top, 1) }
    }
}

struct Histogram: View {
    var values: [Double]

    var body: some View {
        Canvas { ctx, size in
            guard !values.isEmpty else { return }
            let w = size.width / CGFloat(values.count)
            var path = Path()
            for (i, v) in values.enumerated() {
                path.addRect(CGRect(x: CGFloat(i) * w, y: size.height * (1 - v), width: w, height: size.height * v))
            }
            ctx.fill(path, with: .color(.white.opacity(0.75)))
        }
        .background(.black.opacity(0.25), in: .rect(cornerRadius: 4))
        .accessibilityElement()
        .accessibilityLabel("Histogram")
        .accessibilityIdentifier("details.histogram")
    }
}
