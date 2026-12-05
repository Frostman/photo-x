import SwiftUI

/// The folder's photos as a grid of the Mac filmstrip's thumbnails. Tap one
/// to open it full size; the photo shown last is outlined and scrolled to
/// when coming back. Rejected photos are dimmed, rated ones show their stars.
struct PhotoGridView: View {
    let session: ViewerSession
    let culling: DemoCulling
    let closing: Bool
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Done", action: onDone)
                    .buttonStyle(.borderedProminent)
                    .disabled(closing)
                    .accessibilityIdentifier("viewer.done")
                Label(session.title, systemImage: session.symbol)
                    .font(.callout.bold())
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .accessibilityIdentifier("grid.folder")
                Spacer()
                Text(session.entries.isEmpty ? "" : "\(session.entries.count) photos")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.white)
                    .accessibilityIdentifier("grid.count")
            }
            .padding()

            if let text = closing ? "Stopping… releasing the drive. Don't unplug yet." : session.message {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("grid.message")
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 4)], spacing: 4) {
                        ForEach(Array(session.entries.enumerated()), id: \.element.commonPath) { i, entry in
                            Button { session.openPhoto(at: i) } label: {
                                GridCell(entry: entry, thumbnails: session.thumbnails,
                                         rating: culling.rating(of: entry),
                                         isCurrent: i == session.index, hasRaw: entry.rawURL != nil)
                            }
                            .buttonStyle(.plain)
                            .disabled(closing)
                            .accessibilityIdentifier("grid.cell.\(i)")
                        }
                    }
                    .padding(4)
                }
                .onAppear {
                    // The ForEach id, which a lazy grid can resolve before the cell exists.
                    if let entry = session.entry { proxy.scrollTo(entry.commonPath, anchor: .center) }
                }
            }
        }
        .background(.black)
    }
}

private struct GridCell: View {
    let entry: PhotoEntry
    let thumbnails: GridThumbnails
    let rating: Int
    let isCurrent: Bool
    let hasRaw: Bool
    @State private var image: CGImage?

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(3 / 2, contentMode: .fit)
            .overlay {
                if let image {
                    // Fit, not fill: portrait shots stay whole.
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if rating > 0 { Text("★\(rating)").foregroundStyle(.yellow) }
                    if rating < 0 { Text("✕").foregroundStyle(.red) }
                    Spacer()
                    if hasRaw { Text("RAW").foregroundStyle(.white.opacity(0.7)) }
                }
                .font(.caption2.bold())
                .padding(4)
            }
            .opacity(rating < 0 ? 0.4 : 1)
            .overlay {
                if isCurrent { Rectangle().stroke(.white, lineWidth: 2) }
            }
            .clipped()
            .task(id: entry.commonPath) {
                if let hit = thumbnails.cached(entry) { image = hit; return }
                image = await thumbnails.image(for: entry)
            }
    }
}
