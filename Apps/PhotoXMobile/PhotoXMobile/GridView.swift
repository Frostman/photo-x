import ImageIO
import PhotoXImaging
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
import SwiftUI
import UIKit

/// S3: the shoot's photos with their scores, after indexing.
struct GridView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    var shoot: AppModel.Shoot
    /// Columns while a pinch is under way (saved when it ends), and the
    /// count it started from.
    @State private var pinchColumns: Int?
    @State private var pinchBase: Int?
    /// The photo at the top of the grid, kept in view when columns change;
    /// fixed when a pinch starts (the top moves while tiles resize).
    @State private var topID: String?
    @State private var pinchAnchor: String?
    @State private var thumbnails = ThumbnailCache()
    @State private var showingSettings = false

    var body: some View {
        GeometryReader { geo in
            let place = model.gridPlace
            let columns = pinchColumns ?? place.map(model.gridColumns(for:)) ?? GridColumns.defaultCount(width: geo.size.width)
            VStack(spacing: 0) {
                header(compact: geo.size.width < 700)
                UnsavedBanner().padding(.bottom, 6)
                ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
                        ForEach(shoot.index.photos) { photo in
                            Tile(photo: photo, score: shoot.score(photo.id), image: thumbnails.image(for: photo),
                                 isLastViewed: photo.id == model.lastViewed)
                                .onTapGesture {
                                    let longSide = Int(max(geo.size.width, geo.size.height) * displayScale)
                                    model.openViewer(at: photo.id, screenPixels: longSide)
                                }
                                .accessibilityIdentifier("grid.tile.\(photo.photo.stem)")
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 8)
                    .padding(.bottom, 16)
                }
                .scrollPosition(id: $topID, anchor: .top)
                .onAppear {
                    // Back from the viewer (the grid is built anew): the photo
                    // it showed last is in the middle, outlined.
                    guard topID == nil, let id = model.lastViewed else { return }
                    proxy.scrollTo(id, anchor: .center)
                    // Again once the lazy grid has laid out the rows around it.
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: columns) {
                    // The same photos stay in view as the tiles resize.
                    if let anchor = pinchAnchor ?? topID { proxy.scrollTo(anchor, anchor: .top) }
                }
                .scrollIndicators(.visible)
                .modifier(ScoringErrorAlert())
                .sheet(isPresented: $showingSettings) { SettingsView().appTextSize() }
                .accessibilityIdentifier("grid.scroll")
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { value in
                        let base = pinchBase ?? columns
                        if pinchBase == nil { pinchAnchor = rowStart(of: topID, columns: base) }
                        pinchBase = base
                        let next = GridColumns.pinched(from: base, scale: value.magnification)
                        if next != columns { withAnimation(.snappy(duration: 0.25)) { pinchColumns = next } }
                    }
                    .onEnded { _ in
                        if let pinchColumns, let place { model.setGridColumns(pinchColumns, for: place) }
                        pinchColumns = nil
                        pinchBase = nil
                        if let anchor = pinchAnchor {
                            // Again once the tiles have settled at their new size:
                            // mid-animation the grid's row positions are estimates.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                proxy.scrollTo(anchor, anchor: .top)
                            }
                        }
                        pinchAnchor = nil
                    })
                }
            }
            .background { ScreenSizeReader { screen, window in model.gridPlace = GridColumns.place(screen: screen, window: window) } }
        }
    }

    /// The first photo in the row of `id` (the grid's top can report any
    /// photo of its top row; with fewer columns the row's start is what
    /// keeps all of it in view).
    private func rowStart(of id: String?, columns: Int) -> String? {
        guard let id, columns > 0, let i = shoot.index.photos.firstIndex(where: { $0.id == id }) else { return id }
        return shoot.index.photos[i - i % columns].id
    }

    @ViewBuilder private func header(compact: Bool) -> some View {
        let chip = LocationChip(folderName: shoot.folderName, location: shoot.location)
        let close = HStack(spacing: 8) {
            Button("Settings", systemImage: "gearshape") { showingSettings = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .accessibilityIdentifier("grid.settings")
            Button("Close shoot", systemImage: "xmark") { model.close() }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .accessibilityIdentifier("shoot.close")
        }
        VStack(alignment: .leading, spacing: 8) {
            if compact {
                HStack { chip; Spacer(); close }
                ShootStats(shoot: shoot)
            } else {
                HStack(spacing: 16) { chip; ShootStats(shoot: shoot); Spacer(); close }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// The same counts as the Mac's status bar.
struct ShootStats: View {
    var shoot: AppModel.Shoot

    var body: some View {
        HStack(spacing: 14) {
            Text("\(shoot.index.photos.count.formatted()) photos").fontWeight(.semibold)
            Label("\(shoot.rated.formatted()) rated", systemImage: "star.fill").labelStyle(StatLabel(tint: .yellow))
            Label("\(shoot.rejected.formatted()) rejected", systemImage: "xmark").labelStyle(StatLabel(tint: .red))
            Text("\(shoot.unrated.formatted()) unrated").foregroundStyle(.secondary)
        }
        .font(.footnote.monospacedDigit())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shoot.stats")
    }

    struct StatLabel: LabelStyle {
        var tint: Color
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 3) { configuration.icon.foregroundStyle(tint).imageScale(.small); configuration.title }
        }
    }
}

/// One photo: its thumbnail and score badges.
struct Tile: View {
    var photo: IndexedPhoto
    var score: Score
    var image: UIImage?
    var isLastViewed: Bool

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(3 / 2, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(.tertiary)
                }
            }
            .opacity(score.isRejected ? 0.4 : 1)
            .overlay(alignment: .bottomLeading) {
                if score.rating.stars > 0 {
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
            .overlay {
                if score.isRejected {
                    Image(systemName: "xmark").font(.title2.bold()).foregroundStyle(.red)
                }
            }
            .overlay(alignment: .topLeading) {
                if photo.photo.compressed == nil {
                    Text("RAW").font(.system(size: 9, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1)
                        .background(.black.opacity(0.6), in: .rect(cornerRadius: 3)).foregroundStyle(.white).padding(4)
                }
            }
            .clipShape(.rect(cornerRadius: 4))
            .overlay {
                if isLastViewed { RoundedRectangle(cornerRadius: 4).stroke(.tint, lineWidth: 3) }
            }
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessibilityText(photo, score: score))
            .accessibilityValue(isLastViewed ? "last viewed" : "")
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

    static func accessibilityText(_ photo: IndexedPhoto, score s: Score) -> String {
        var parts = [photo.photo.stem]
        if s.isRejected { parts.append("rejected") } else if s.rating.stars > 0 { parts.append("\(s.rating.stars) stars") }
        if let label = s.label { parts.append(label.rawValue) }
        return parts.joined(separator: ", ")
    }
}

/// Decoded embedded thumbnails, without the camera's black bands
/// (`ThumbnailBands`), kept while the shoot is open.
@MainActor
final class ThumbnailCache {
    private let cache = NSCache<NSString, UIImage>()

    func image(for photo: IndexedPhoto) -> UIImage? {
        let key = photo.id as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let data = photo.thumbnail, let decoded = ThumbnailBands.decode(data) else { return nil }
        let cg = ThumbnailBands.cropped(decoded, photoSize: photo.metadata?.pixelSize)
        let image = UIImage(cgImage: cg, scale: 1, orientation: Self.orientation(photo.metadata?.displayOrientation ?? .up))
        cache.setObject(image, forKey: key)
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

    /// iPad Pro 11″: 8 landscape, 6 portrait; iPad mini and Duo unfolded: 7
    /// and 5; Duo folded: 4 portrait; iPhone 17 Pro Max: 3 portrait, 6 landscape.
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
