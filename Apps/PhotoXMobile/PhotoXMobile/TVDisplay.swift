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
    /// "DSC01234 · 12 of 340".
    private(set) var caption = ""
    /// Bumped with each new photo: the caption shows again, then fades.
    private(set) var captionToken = 0
    /// The phone grid's top photo: the TV grid keeps it in view.
    var gridTop: String?

    /// A decoded image of the viewer's photo `id`. Only the photo on the
    /// phone counts: an image still on its way for the photo before isn't
    /// shown.
    func show(_ image: CGImage, photoID id: String, currentID: String, caption: String) {
        guard id == currentID else { return }
        if id != photoID || caption != self.caption { captionToken += 1 }
        self.image = image
        photoID = id
        self.caption = caption
    }

    /// The viewer opens at `id`: another photo's image isn't shown meanwhile.
    func willShow(_ id: String) {
        guard id != photoID else { return }
        image = nil
        photoID = nil
        caption = ""
    }

    /// The shoot closed or another opened: nothing of it stays on the TV.
    func clear() {
        image = nil
        photoID = nil
        caption = ""
        gridTop = nil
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
            } else if let image = tv.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                Button { showingHelp = true } label: { label }
                    .popover(isPresented: $showingHelp) {
                        TVHelp().presentationCompactAdaptation(.popover)
                    }
            }
        }
        .buttonStyle(.glass)
        .tint(tv.presenting ? .accentColor : nil)
        .foregroundStyle(tv.presenting ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .accessibilityValue(tv.presenting ? "showing photos" : tv.available ? "mirroring" : "not connected")
        .accessibilityIdentifier("tv.button")
        .onChange(of: tv.available) { showingHelp = false }
    }

    private var label: some View {
        Label("Show on TV", systemImage: "airplay.video").labelStyle(.iconButton)
    }
}

/// How to get PhotoX onto a TV.
private struct TVHelp: View {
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
