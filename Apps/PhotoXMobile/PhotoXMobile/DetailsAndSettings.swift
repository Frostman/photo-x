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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        leftHanded = defaults.bool(forKey: "leftHanded")
        showExposurePill = defaults.object(forKey: "showExposurePill") as? Bool ?? true
        showAFOverlay = defaults.object(forKey: "showAFOverlay") as? Bool ?? true
        nextPhotoAfterRating = defaults.object(forKey: "nextPhotoAfterRating") as? Bool ?? true
        defaultRating = Rating(defaults.object(forKey: "defaultRating") as? Int ?? 3) ?? Rating(3)!
        defaultLabel = ColorLabel(rawValue: defaults.string(forKey: "defaultLabel") ?? "") ?? .green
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

/// The strip from the bottom: exposure, focus, files and a histogram.
/// Stays open across photos until closed.
struct DetailsStrip: View {
    var photo: IndexedPhoto
    var image: CGImage?
    var close: () -> Void
    /// Reports the strip's height, so the viewer's controls sit above it.
    var onHeight: (CGFloat) -> Void = { _ in }
    @State private var histogram: [Double] = []
    @State private var histogramFor: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(photo.photo.stem).font(.headline)
                Spacer()
                Button("Close details", systemImage: "xmark") { close() }
                    .labelStyle(.iconOnly).buttonStyle(.glass)
                    .accessibilityIdentifier("details.close")
            }
            // 2 columns on an iPhone, up to 4 on an iPad.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 16, alignment: .topLeading)],
                      alignment: .leading, spacing: 10) { columns }
        }
        .font(.caption)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(in: .rect(cornerRadius: 18))
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("details.strip")
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        .task(id: "\(photo.id)-\(image != nil)") { await computeHistogram() }
    }

    @ViewBuilder private var columns: some View {
        let m = photo.metadata
        column("Exposure") {
            if let t = ViewerView.exposureText(m?.exposure ?? Exposure()) { Text(t) }
            if let f = m?.exposure.focalLength {
                Text("\(f.formatted(.number.precision(.fractionLength(0))))mm"
                     + (m?.exposure.focalLength35mm.map { " (\($0)mm full frame)" } ?? ""))
            }
            if let lens = m?.lensModel { Text(lens) }
            if let body = m?.model { Text(body) }
            if let t = m?.captureTime {
                Text(String(format: "%04d-%02d-%02d %02d:%02d:%02d", t.year, t.month, t.day, t.hour, t.minute, t.second)
                     + (t.subsecondDigits.map { ".\($0)" } ?? ""))
            }
        }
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
            Histogram(values: histogram).frame(width: 160, height: 56)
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
