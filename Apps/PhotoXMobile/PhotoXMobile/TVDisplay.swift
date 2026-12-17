import Observation
import PhotoXIndexing
import SwiftUI
import UIKit

/// Photos on a TV: an AirPlay screen (Screen Mirroring to an Apple TV or an
/// AirPlay TV) or a cable. While a shoot is open the TV shows PhotoX's own
/// picture instead of mirroring the phone, which stays the remote: the grid
/// while the phone shows the grid, the photo while it shows a photo. iOS 27
/// presents it as a scene accessory: the system says when a display is
/// there (`available`), the app says whether to use it (`on`).
///
/// The TV's content runs in a scene of its own: it reads only this model
/// and what the window hands it, never the window's environment.
@MainActor @Observable
final class TVModel {
    /// A TV is connected and the system can show PhotoX's picture on it.
    private(set) var available = false
    /// Show photos on it (off: the TV mirrors the phone).
    var on = true
    /// The TV shows PhotoX's picture now.
    private(set) var presenting = false
    /// The TV picture's size in pixels while it shows.
    var pixels: CGSize = .zero
    /// The photo on the TV: kept until the next one is decoded.
    private(set) var image: CGImage?
    private(set) var photoID: String?
    /// `image` is the photo's RAW (else its HIF/JPG).
    private(set) var imageRAW = false
    /// "DSC01234 · 12 of 340".
    private(set) var caption = ""
    /// Bumped with each new photo: the caption shows again, then fades.
    private(set) var captionToken = 0
    /// The phone grid's top photo: the TV grid keeps it in view.
    var gridTop: String?
    /// What the phone shows of its photo: the TV zooms and pans along.
    private(set) var viewport: Viewport?
    /// The viewer's full-size image of its photo, while the phone shows it
    /// (zoomed in): the TV draws the part it shows from it, sharp. Only
    /// ever the image on the phone's screen, never a copy of its own, and
    /// dropped as soon as the phone shows another image (`dropDetail`).
    private(set) var detail: CGImage?
    private(set) var detailPhotoID: String?
    private(set) var detailRAW = false

    /// The full-size image, if it fits over `image`: the same photo, the
    /// same kind (a RAW and its HIF/JPG may be cropped differently) and shape.
    var matchingDetail: CGImage? {
        guard let detail, let image, detailPhotoID == photoID, detailRAW == imageRAW,
              ZoomableImage.sameAspect(CGSize(width: detail.width, height: detail.height),
                                       CGSize(width: image.width, height: image.height)) else { return nil }
        return detail
    }

    /// The part of photo `photoID` the phone shows, in unit coordinates of
    /// the photo (0…1, top left first); nil `rect`: all of it, at fit.
    /// `animated`: a jump (a double tap to 100%), which the TV eases into;
    /// a pinch or a pan it follows as it comes.
    struct Viewport: Equatable {
        var photoID: String
        var rect: CGRect?
        var animated = false
    }

    /// A decoded image of the viewer's photo `id`. Only the photo on the
    /// phone counts: an image still on its way for the photo before isn't
    /// shown.
    func show(_ image: CGImage, photoID id: String, currentID: String, caption: String, raw: Bool = false) {
        guard id == currentID else { return }
        if id != photoID || caption != self.caption { captionToken += 1 }
        self.image = image
        imageRAW = raw
        photoID = id
        self.caption = caption
    }

    /// The viewer's photo `id` (the one on the phone) couldn't be read: the
    /// TV says so under its caption, rather than keep the photo before as if
    /// it were this one.
    func showProblem(photoID id: String, caption: String) {
        if id != photoID || caption != self.caption { captionToken += 1 }
        image = nil
        imageRAW = false
        photoID = id
        self.caption = caption
    }

    /// `photoID` couldn't be read (see `showProblem`).
    var failed: Bool { photoID != nil && image == nil }

    /// The phone shows `image`, the full size of its photo `id`.
    func showDetail(_ image: CGImage, photoID id: String, currentID: String, raw: Bool = false) {
        guard id == currentID else { return }
        detail = image
        detailPhotoID = id
        detailRAW = raw
    }

    /// The phone no longer shows the full-size image (another photo, its
    /// RAW, the viewer closed): the TV lets go of it too.
    func dropDetail() {
        detail = nil
        detailPhotoID = nil
    }

    /// The phone zoomed or panned (`rect` nil: at fit).
    func follow(_ rect: CGRect?, photoID id: String, animated: Bool) {
        let now = Viewport(photoID: id, rect: rect, animated: animated)
        if now != viewport { viewport = now }
    }

    /// The viewer opens at `id`: another photo's image isn't shown meanwhile.
    func willShow(_ id: String) {
        viewport = nil
        dropDetail()
        // The same photo stays on, unless it couldn't be read (it's read again now).
        guard id != photoID || failed else { return }
        image = nil
        photoID = nil
        caption = ""
    }

    /// The viewer closed: back to the grid, holding none of its images
    /// but the screen-size one.
    func viewerClosed() {
        viewport = nil
        dropDetail()
    }

    /// The shoot closed or another opened: nothing of it stays on the TV.
    func clear() {
        image = nil
        photoID = nil
        caption = ""
        gridTop = nil
        viewerClosed()
    }

    /// The system's word on whether a TV is there.
    func setAvailable(_ now: Bool) {
        available = now
        if !now { ended() }
    }

    /// The TV picture is up (its content appeared).
    func began() {
        presenting = true
        KeepAwake.set(ObjectIdentifier(self), true)
    }

    /// The TV picture is gone: disconnected, turned off, the shoot closed.
    /// Safe to call more than once. (`pixels` stays: the TV's view may come
    /// back without a new size; what reads it checks `presenting`.)
    func ended() {
        presenting = false
        KeepAwake.set(ObjectIdentifier(self), false)
    }

    /// The long side to decode photos at for the TV (0: no TV picture).
    var decodePixels: Int {
        presenting ? Int(max(pixels.width, pixels.height).rounded()) : 0
    }

    /// "1920 × 1080", for the phone's TV menu.
    var sizeText: String? {
        presenting && pixels.width > 0 ? "\(Int(pixels.width.rounded())) × \(Int(pixels.height.rounded()))" : nil
    }

    nonisolated static func caption(name: String, position: Int, count: Int, isShown: Bool) -> String {
        isShown && count > 0 ? "\(name) · \(position + 1) of \(count)" : name
    }

    /// Columns for the TV grid: tiles about 240 points wide.
    nonisolated static func gridColumns(width: CGFloat) -> Int {
        min(max(Int(width / 240), 4), 10)
    }

    /// Where the whole photo goes on a TV `screen` points big, so the TV
    /// shows all of `region` (unit coordinates; nil: the whole photo) as
    /// large as fits, centred on it. Never smaller than fit; at an edge of
    /// the photo the picture stops there rather than show black, as the
    /// phone does.
    nonisolated static func placement(aspect: CGFloat, region: CGRect?, in screen: CGSize) -> CGRect {
        guard aspect > 0, screen.width > 0, screen.height > 0 else { return .zero }
        let fit = aspect > screen.width / screen.height
            ? CGSize(width: screen.width, height: screen.width / aspect)
            : CGSize(width: screen.height * aspect, height: screen.height)
        var zoom: CGFloat = 1
        if let region, region.width > 0, region.height > 0 {
            zoom = max(1, min(screen.width / (region.width * fit.width), screen.height / (region.height * fit.height)))
        }
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        let middle = region.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: 0.5, y: 0.5)
        func start(_ length: CGFloat, _ span: CGFloat, _ mid: CGFloat) -> CGFloat {
            length <= span ? (span - length) / 2 : min(0, max(span - length, span / 2 - mid * length))
        }
        return CGRect(x: start(size.width, screen.width, middle.x), y: start(size.height, screen.height, middle.y),
                      width: size.width, height: size.height)
    }

    /// The part of the photo a TV `screen` big shows with the photo at
    /// `frame` (from `placement`), in unit coordinates.
    nonisolated static func visible(_ frame: CGRect, in screen: CGSize) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return .null }
        return CGRect(x: -frame.minX / frame.width, y: -frame.minY / frame.height,
                      width: screen.width / frame.width, height: screen.height / frame.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// The part `unit` of `image`, at most `pixels` big: what the TV lays
    /// over its screen-size image once zoomed in past it. Returns the image
    /// and the unit rect it covers (whole pixels of `image`).
    nonisolated static func render(_ image: CGImage, unit: CGRect, pixels: CGSize) -> (CGImage, CGRect)? {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let crop = CGRect(x: unit.minX * width, y: unit.minY * height, width: unit.width * width, height: unit.height * height)
            .integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !crop.isNull, crop.width >= 1, crop.height >= 1, pixels.width >= 1, pixels.height >= 1,
              let part = image.cropping(to: crop) else { return nil }
        let scale = min(1, pixels.width / crop.width, pixels.height / crop.height)
        let w = max(1, Int((crop.width * scale).rounded())), h = max(1, Int((crop.height * scale).rounded()))
        // Opaque: photos have no transparency.
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        let context = space.flatMap {
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: $0, bitmapInfo: info)
        } ?? CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)
        // Not wanted any more (the photo moved on): don't start the draw.
        guard let context, !Task.isCancelled else { return nil }
        context.interpolationQuality = .high
        context.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = context.makeImage() else { return nil }
        return (out, CGRect(x: crop.minX / width, y: crop.minY / height, width: crop.width / width, height: crop.height / height))
    }
}

/// What the window shows, for the TV: read while the TV draws, so it
/// follows the phone.
struct TVContent {
    /// The phone shows a photo (else the grid).
    var photoOpen: Bool
    /// The grid's photos, as the phone's grid shows them.
    var photos: [IndexedPhoto]
    /// The photo last opened, outlined.
    var highlight: String?
    var thumbnail: (IndexedPhoto) -> UIImage?
}

/// What the TV shows: the grid, or the photo fitted on black with its
/// name and place for a few seconds after each new photo.
struct TVView: View {
    let tv: TVModel
    let content: () -> TVContent?
    @Environment(\.displayScale) private var displayScale
    @State private var captionShown = true
    @State private var hide: Task<Void, Never>?
    @State private var height: CGFloat = 1080

    var body: some View {
        let now = content()
        ZStack(alignment: .bottomLeading) {
            Color.black
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    height = size.height
                    tv.pixels = CGSize(width: size.width * displayScale, height: size.height * displayScale)
                }
            if let now, !now.photoOpen {
                TVGrid(tv: tv, content: now)
            } else if tv.image != nil || tv.failed {
                if let image = tv.image {
                    // A new photo starts afresh: no easing out of the last one's zoom.
                    TVPhoto(tv: tv, image: image).id(tv.photoID)
                } else {
                    Label("Couldn’t show this photo", systemImage: "exclamationmark.triangle")
                        .font(.system(size: max(20, height * 0.028)))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if !tv.caption.isEmpty {
                    Text(tv.caption)
                        .font(.system(size: max(20, height * 0.028)).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, height * 0.018).padding(.vertical, height * 0.01)
                        .background(.black.opacity(0.55), in: .capsule)
                        .padding(height * 0.04)
                        .opacity(captionShown ? 1 : 0)
                        .animation(.easeInOut(duration: 0.4), value: captionShown)
                }
            }
        }
        .ignoresSafeArea()
        .onChange(of: tv.captionToken, initial: true) {
            captionShown = true
            hide?.cancel()
            hide = Task {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { captionShown = false }
            }
        }
    }
}

/// The photo on the TV, zoomed and panned with the phone's. Its
/// screen-size image follows at once; zoomed in past what that image holds,
/// the part on the TV is drawn again from the phone's full-size image a
/// moment after the phone stops moving, and laid over it.
private struct TVPhoto: View {
    let tv: TVModel
    let image: CGImage
    @Environment(\.displayScale) private var displayScale
    @State private var sharp: Sharp?

    /// A sharp part of the photo, from the full-size image `source` (not
    /// held: only the viewer holds the full size).
    private struct Sharp {
        var image: CGImage
        var rect: CGRect
        var source: ObjectIdentifier
    }

    /// The sharp part wanted now.
    private struct Want: Equatable {
        var source: ObjectIdentifier
        var rect: CGRect
        var pixels: CGSize
    }

    var body: some View {
        GeometryReader { geo in
            let screen = geo.size
            let viewport = tv.viewport.flatMap { $0.photoID == tv.photoID ? $0 : nil }
            let frame = TVModel.placement(aspect: CGFloat(image.width) / CGFloat(max(image.height, 1)),
                                          region: viewport?.rect, in: screen)
            let detail = tv.matchingDetail
            // A jump (a double tap) eases for 0.3 s: the sharp part waits for it.
            let settle = viewport?.animated == true ? 350 : 150
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                if let sharp, let detail, sharp.source == ObjectIdentifier(detail) {
                    Image(decorative: sharp.image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: sharp.rect.width * frame.width, height: sharp.rect.height * frame.height)
                        .offset(x: frame.minX + sharp.rect.minX * frame.width, y: frame.minY + sharp.rect.minY * frame.height)
                }
            }
            .frame(width: screen.width, height: screen.height, alignment: .topLeading)
            .clipped()
            .animation(viewport?.animated == true ? .easeInOut(duration: 0.3) : nil, value: frame)
            // Another full size (or none): its sharp part goes at once.
            .onChange(of: detail.map(ObjectIdentifier.init)) { _, now in
                if sharp?.source != now { sharp = nil }
            }
            .task(id: want(detail: detail, frame: frame, screen: screen)) {
                // Once the phone holds still (and a jump has eased).
                try? await Task.sleep(for: .milliseconds(settle))
                guard !Task.isCancelled else { return }
                guard let want = want(detail: detail, frame: frame, screen: screen), let detail else {
                    sharp = nil
                    return
                }
                let work = Task.detached(priority: .userInitiated) {
                    TVModel.render(detail, unit: want.rect, pixels: want.pixels)
                }
                let made = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, let made else { return }
                sharp = Sharp(image: made.0, rect: made.1, source: ObjectIdentifier(detail))
            }
        }
    }

    /// A sharp part is wanted when the screen-size image has fewer pixels
    /// across the TV than the TV has, and the phone's full-size image is there.
    private func want(detail: CGImage?, frame: CGRect, screen: CGSize) -> Want? {
        guard let detail, frame.width > 0,
              CGFloat(image.width) < frame.width * displayScale * 0.9 else { return nil }
        let rect = TVModel.visible(frame, in: screen)
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }
        func round(_ v: CGFloat) -> CGFloat { (v * 10_000).rounded() / 10_000 }
        return Want(source: ObjectIdentifier(detail),
                    rect: CGRect(x: round(rect.minX), y: round(rect.minY), width: round(rect.width), height: round(rect.height)),
                    pixels: CGSize(width: (rect.width * frame.width * displayScale).rounded(),
                                   height: (rect.height * frame.height * displayScale).rounded()))
    }
}

/// The grid on the TV: the phone grid's photos in wide rows, kept where
/// the phone is scrolled, the photo last opened outlined. Just the photos,
/// for an audience: no stars, labels or burst bars.
private struct TVGrid: View {
    let tv: TVModel
    let content: TVContent

    var body: some View {
        GeometryReader { geo in
            let columns = TVModel.gridColumns(width: geo.size.width)
            let gap = geo.size.width * 0.006
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns), spacing: gap) {
                        ForEach(content.photos) { photo in
                            // Whole photos, as the phone's grid shows them.
                            Color.black
                                .aspectRatio(3 / 2, contentMode: .fit)
                                .overlay {
                                    if let image = content.thumbnail(photo) {
                                        Image(uiImage: image).resizable().scaledToFit()
                                    }
                                }
                                .clipShape(.rect(cornerRadius: gap))
                                .overlay {
                                    if photo.id == content.highlight {
                                        RoundedRectangle(cornerRadius: gap).strokeBorder(.tint, lineWidth: max(3, gap * 0.8))
                                    }
                                }
                                .id(photo.id)
                        }
                    }
                    .padding(geo.size.width * 0.03)
                }
                .scrollDisabled(true)
                .scrollIndicators(.hidden)
                .onAppear {
                    guard let id = tv.gridTop ?? content.highlight else { return }
                    proxy.scrollTo(id, anchor: .top)
                    // Again once the lazy grid has laid out the rows around it.
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) }
                }
                .onChange(of: tv.gridTop) { _, top in
                    guard let top else { return }
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(top, anchor: .top) }
                }
            }
        }
    }
}

extension View {
    /// Offers the TV picture while this view is on screen.
    func tvAccessory(_ tv: TVModel, content: @escaping () -> TVContent?) -> some View {
        @Bindable var tv = tv
        return sceneAccessory {
            ExternalNonInteractiveAccessory(isEnabled: $tv.on) {
                TVView(tv: tv, content: content)
                    .onAppear { tv.began() }
                    .onDisappear { tv.ended() }
            }
            .onAvailabilityChange { tv.setAvailable($0) }
        }
    }
}

/// The TV button, in the grid and the viewer: Apple's AirPlay symbol. With
/// no TV it says how to connect one (iOS lets only Control Center start
/// Screen Mirroring); with one, photos or mirroring, and the TV picture's
/// size.
struct TVButton: View {
    let tv: TVModel
    /// An item in the iPhone Duo's column (the system draws it).
    var inColumn = false
    /// Shows how to connect a TV from outside the button: in the column the
    /// item may be in the overflow menu, where its own popover can't show.
    var showHelp: (() -> Void)? = nil
    @State private var showingHelp = false

    var body: some View {
        @Bindable var tv = tv
        Group {
            if tv.available {
                Menu {
                    Toggle("Show photos on the TV", isOn: $tv.on)
                        .accessibilityIdentifier("tv.on")
                    if let size = tv.sizeText {
                        Text("TV picture: \(size)")
                    }
                    // Menu rows cut text off after a few lines: keep it short.
                    Text("To stop: Control Center → Screen Mirroring")
                } label: { label }
                .menuStyle(.button)
            } else {
                // (`showingHelp` is reset when a TV connects, so the help
                // doesn't come back by itself when it disconnects.)
                Button { if let showHelp { showHelp() } else { showingHelp = true } } label: { label }
                    .popover(isPresented: $showingHelp) {
                        TVHelp().presentationCompactAdaptation(.popover)
                    }
            }
        }
        .modifier(GlassUnlessInColumn(inColumn: inColumn))
        .tint(tv.presenting ? .accentColor : nil)
        .foregroundStyle(tv.presenting ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .accessibilityValue(tv.presenting ? "showing photos" : tv.available ? "mirroring" : "not connected")
        .accessibilityIdentifier("tv.button")
        .onChange(of: tv.available) { showingHelp = false }
    }

    @ViewBuilder private var label: some View {
        if inColumn {
            Label("Show on TV", systemImage: "airplay.video")
        } else {
            Label("Show on TV", systemImage: "airplay.video").labelStyle(.iconButton)
        }
    }
}

/// How to get PhotoX onto a TV.
struct TVHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Show on your TV").font(.headline)
            Label("Open Control Center, tap Screen Mirroring and pick your Apple TV or AirPlay TV.",
                  systemImage: "airplay.video")
            Label("Or connect a USB-C to HDMI adapter.", systemImage: "cable.connector")
            Text("The TV then shows the grid and your photos; this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") stays the remote.")
                .foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .padding()
        .frame(idealWidth: 340)
        .accessibilityIdentifier("tv.help")
    }
}

extension WindowModel {
    /// What the TV shows of this window: nil with no shoot open.
    func tvContent() -> TVContent? {
        guard case .shoot(let shoot) = screen else { return nil }
        // The grid's photos only while the grid shows (the TV redraws with each photo).
        let photos = viewer != nil ? [] : burstsCollapsed
            ? shoot.collapsedPositions(expanded: expandedBursts).map { shoot.index.photos[$0] }
            : shoot.shownPhotos
        let thumbnails = thumbnails
        return TVContent(photoOpen: viewer != nil, photos: photos,
                         highlight: lastViewed.flatMap(gridTile(for:)),
                         thumbnail: { thumbnails.image(for: $0) })
    }
}

/// Keeps the screen on while anything needs it (an export, the TV): one
/// owner of the idle timer, so one ending doesn't let the screen sleep
/// while another still runs.
@MainActor
enum KeepAwake {
    private static var holders: Set<ObjectIdentifier> = []

    static func set(_ holder: ObjectIdentifier, _ on: Bool) {
        if on { holders.insert(holder) } else { holders.remove(holder) }
        UIApplication.shared.isIdleTimerDisabled = !holders.isEmpty
    }
}
