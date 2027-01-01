import PhotoXIndexing
import PhotoXModel
import SwiftUI

/// The viewer's filmstrip, as in Photos: every shown photo as a narrow tile
/// cut from its thumbnail, the photo on screen whole, with a gap either
/// side, in the middle. Tap a tile to go to it; drag to scrub (the photo
/// follows tile by tile). Tiles use the grid's thumbnails, so nothing new
/// is read.
///
/// Laid out by hand, not in a scroll view: the strip's place is a
/// fractional position in the list, set by the drag or by the photo on
/// screen, never read back from a scroll offset. So the wide tile of the
/// photo on screen can't make the content jump under the finger, and
/// moving with the arrows can't feed back into the photo shown.
struct Filmstrip: View {
    @Environment(WindowModel.self) private var app
    var model: ViewerModel

    nonisolated static let height: CGFloat = 38
    /// Every tile but the photo on screen's.
    nonisolated static let tileWidth: CGFloat = 26
    nonisolated static let gap: CGFloat = 2
    /// Extra space either side of the photo on screen.
    nonisolated static let currentGap: CGFloat = 4
    nonisolated static let slot = tileWidth + gap
    /// Extra space where the next folder begins, in a shoot with a divider
    /// for each in the grid: more than around the photo on screen.
    nonisolated static let folderGap: CGFloat = 10

    /// A drag under way: the list as it began (kept for the whole drag, so
    /// a photo leaving the filter can't shift the places under the finger),
    /// the place it started from and the place now.
    struct Drag {
        var list: [Int]
        var start: Double
        var place: Double
    }
    @State private var drag: Drag?
    /// True while a finger is on the strip; reset by SwiftUI when the drag
    /// ends or is cancelled (the home gesture, an alert), where `onEnded`
    /// doesn't run.
    @GestureState private var touching = false
    @State private var width: CGFloat = 0

    var body: some View {
        let list = drag?.list ?? Self.list(shown: model.shownPositions, current: model.index)
        let here = WindowModel.Shoot.insertionPoint(of: model.index, in: list)
        let place = drag?.place ?? Double(here)
        let photos = model.photos
        let starts = Self.folderStarts(in: list, folders: app.dividers.map(\.first))
        let layout = Layout(list: list, place: place, folderStarts: starts) { Layout.wide(photos[$0].metadata) }
        let range = layout.visible(width: width)
        let shoot: WindowModel.Shoot? = if case .shoot(let s) = app.screen { s } else { nil }
        ZStack(alignment: .topLeading) {
            // Each tile is its photo, so tiles slide rather than swap images.
            ForEach(range.map { (k: $0, position: list[$0]) }, id: \.position) { item in
                let k = item.k, position = item.position, frame = layout.frame(k)
                let mark = app.settings.filmstripBursts ? shoot?.burstMarks[position] : nil
                tile(position, width: frame.width, mark: mark.map { ($0, layout.gaps(k)) })
                    .position(x: width / 2 + frame.mid, y: Self.height / 2)
                    .onTapGesture { model.go(to: position) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .topLeading)
        .clipped()
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                   .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .contentShape(.rect)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .gesture(scrub(list: list, here: here))
        .onChange(of: touching) { _, now in
            // A cancelled drag: let go where it is (an ended one already did).
            guard !now else { return }
            Task { @MainActor in
                await Task.yield()
                if !touching, drag != nil { withAnimation(.snappy(duration: 0.3)) { drag = nil } }
            }
        }
        // Moved by the arrows, a swipe or a tap: the strip glides there.
        // While dragging it follows the finger instead.
        .animation(drag == nil ? .snappy(duration: 0.25) : nil, value: model.index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Filmstrip")
        .accessibilityValue("photo \(here + 1) of \(list.count)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.go(by: 1)
            case .decrement: model.go(by: -1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("viewer.filmstrip")
        .tourTarget(.filmstrip)
    }

    /// Dragging moves the strip under the finger and the photo with it;
    /// a flick goes on to where it would stop.
    private func scrub(list: [Int], here: Int) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                var d = drag ?? Drag(list: list, start: Double(here), place: Double(here))
                d.place = Self.scrubPlace(start: d.start, translation: value.translation.width, count: d.list.count)
                drag = d
                let target = d.list[Int(d.place.rounded())]
                if target != model.index { model.go(to: target) }
            }
            .onEnded { value in
                guard let d = drag else { return }
                let place = Self.scrubPlace(start: d.start, translation: value.predictedEndTranslation.width, count: d.list.count)
                model.go(to: d.list[Int(place.rounded())])
                withAnimation(.snappy(duration: 0.3)) { drag = nil }
            }
    }

    /// The place a drag of `translation` points from `start` reaches: one
    /// tile per slot, the other way from the finger, kept on the strip.
    nonisolated static func scrubPlace(start: Double, translation: CGFloat, count: Int) -> Double {
        min(max(start - Double(translation / slot), 0), Double(max(count - 1, 0)))
    }

    private func tile(_ position: Int, width: CGFloat,
                      mark: (WindowModel.Shoot.BurstMark, (leading: CGFloat, trailing: CGFloat))?) -> some View {
        let photo = model.photos[position]
        let score = app.score(of: photo)
        let marks = app.settings.filmstripMarks && !app.zen
        return Color(white: 0.15)
            .overlay {
                if let image = app.thumbnails.image(for: photo) {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: width, height: Self.height)
            .clipped()
            .opacity(marks && score.isRejected ? 0.4 : 1)
            .overlay(alignment: .bottomLeading) {
                if marks {
                    Group {
                        if score.isRejected {
                            Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(.red)
                        } else if score.rating.stars > 0 {
                            Text("★").font(.system(size: 8)).foregroundStyle(.yellow)
                        }
                    }
                    .shadow(color: .black, radius: 1.5)
                    .padding(2)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if marks, let label = score.label {
                    Circle().fill(Tile.color(label)).frame(width: 6, height: 6)
                        .overlay(Circle().stroke(.black.opacity(0.5), lineWidth: 0.5))
                        .padding(2)
                }
            }
            .overlay(alignment: .topTrailing) {
                if photo.photo.clip != nil {
                    Image(systemName: "video.fill").font(.system(size: 7)).foregroundStyle(.white).accessibilityHidden(true)
                        .shadow(color: .black, radius: 1.5)
                        .padding(2)
                }
            }
            .clipShape(.rect(cornerRadius: 2))
            .overlay(alignment: .top) {
                if let mark {
                    BurstBar(mark: mark.0, bleed: (mark.1.leading / 2, mark.1.trailing / 2), small: true)
                }
            }
            .contentShape(.rect)
    }

    /// The shown photos' positions, plus the photo on screen where it
    /// would be when a rating has taken it out of the filter (it stays on
    /// screen, so it stays on the strip).
    nonisolated static func list(shown: [Int], current: Int) -> [Int] {
        let i = WindowModel.Shoot.insertionPoint(of: current, in: shown)
        if i < shown.count, shown[i] == current { return shown }
        var list = shown
        list.insert(current, at: i)
        return list
    }

    /// The places in the list where another folder's photos begin, given the
    /// position each folder begins at in the shoot. A folder with nothing on
    /// the strip has none, and neither has the first one there.
    nonisolated static func folderStarts(in list: [Int], folders: [Int]) -> [Int] {
        var starts: [Int] = []
        for first in folders {
            let k = WindowModel.Shoot.insertionPoint(of: first, in: list)
            if k > 0, k < list.count, k != starts.last { starts.append(k) }
        }
        return starts
    }

    /// Where each tile goes for a place in the list (fractional while
    /// dragging). A tile widens to its photo's shape as it nears the middle,
    /// so passing from one photo to the next is smooth.
    struct Layout {
        var list: [Int]
        var place: Double
        /// `Filmstrip.folderStarts`, in order.
        var folderStarts: [Int] = []
        /// A photo's whole width on the strip, by its position in the shoot.
        var wide: (Int) -> CGFloat

        /// The tile's middle from the strip's middle, and its width.
        ///
        /// Only the two photos the place is between are widened (each by
        /// how near it is) and get the extra gap; tiles are laid out edge to
        /// edge from them, so whatever their shapes nothing overlaps, and
        /// the middle glides from one photo's centre to the next. Each
        /// folder that begins on the way adds its gap.
        func frame(_ k: Int) -> (mid: CGFloat, width: CGFloat) {
            let last = list.count - 1
            let b = min(max(Int(place.rounded(.down)), 0), last)
            let f = b < last ? min(max(place - Double(b), 0), 1) : 0
            let tw = Filmstrip.tileWidth, cg = Filmstrip.currentGap, gap = Filmstrip.gap
            func grow(_ j: Int) -> CGFloat { j == b ? CGFloat(1 - f) : j == b + 1 ? CGFloat(f) : 0 }
            func width(_ j: Int) -> CGFloat { tw + (wide(list[j]) - tw) * grow(j) }
            /// The folders' gaps between tiles i and j (i ≤ j).
            func folders(_ i: Int, _ j: Int) -> CGFloat {
                guard !folderStarts.isEmpty else { return 0 }
                func begun(_ k: Int) -> Int { WindowModel.Shoot.insertionPoint(of: k + 1, in: folderStarts) }
                return CGFloat(begun(j) - begun(i)) * Filmstrip.folderGap
            }
            let wb = width(b), mb = cg * grow(b)
            // Centres with photo b's at 0.
            var next: CGFloat = 0
            if b < last {
                let w1 = width(b + 1)
                next = wb / 2 + mb + gap + folders(b, b + 1) + cg * grow(b + 1) + w1 / 2
            }
            let centre: CGFloat
            if k == b {
                centre = 0
            } else if k == b + 1 {
                centre = next
            } else if k > b + 1 {
                let w1 = width(b + 1)
                centre = next + w1 / 2 + cg * grow(b + 1) + gap + tw / 2 + CGFloat(k - b - 2) * Filmstrip.slot + folders(b + 1, k)
            } else {
                centre = -(wb / 2 + mb + gap + tw / 2) - CGFloat(b - 1 - k) * Filmstrip.slot - folders(k, b)
            }
            return (centre - CGFloat(f) * next, width(k))
        }

        /// The space to the neighbouring tiles (a burst's bar spans half of each).
        func gaps(_ k: Int) -> (leading: CGFloat, trailing: CGFloat) {
            let f = frame(k)
            func edge(_ j: Int, leading: Bool) -> CGFloat? {
                guard list.indices.contains(j) else { return nil }
                let g = frame(j)
                return leading ? g.mid + g.width / 2 : g.mid - g.width / 2
            }
            let before = edge(k - 1, leading: true).map { f.mid - f.width / 2 - $0 } ?? Filmstrip.gap
            let after = edge(k + 1, leading: false).map { $0 - (f.mid + f.width / 2) } ?? Filmstrip.gap
            return (max(before, 0), max(after, 0))
        }

        /// The tiles on screen (and one more each side), for a strip this wide.
        func visible(width: CGFloat) -> [Int] {
            guard !list.isEmpty else { return [] }
            let half = Double(width / 2 / Filmstrip.slot)
            let from = max(0, Int((place - half).rounded(.down)) - 2)
            let to = min(list.count - 1, Int((place + half).rounded(.up)) + 2)
            return from <= to ? Array(from ... to) : []
        }

        /// The photo's whole width at the strip's height (its shape, upright).
        static func wide(_ metadata: PhotoMetadata?) -> CGFloat {
            var aspect = 1.5
            if let size = metadata?.pixelSize, size.width > 0, size.height > 0 {
                aspect = Double(size.width) / Double(size.height)
                switch metadata?.displayOrientation ?? .up {
                case .left, .right, .leftMirrored, .rightMirrored: aspect = 1 / aspect
                default: break
                }
            }
            return Filmstrip.height * CGFloat(min(max(aspect, 0.5), 2.5))
        }
    }
}
