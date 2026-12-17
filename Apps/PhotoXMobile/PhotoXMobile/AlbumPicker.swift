import Photos
import SwiftUI

/// Chooses the Photos album an export goes into: search, New Album…,
/// recently used first, then every album photos can be added to. Asks for
/// full Photos access first (iOS has no album picker of its own, so an
/// app must read the albums to list them); without it, says so and offers
/// the library only.
struct AlbumPicker: View {
    let photos: any PhotosAlbums
    let current: String?
    let choose: (PhotosAlbum?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var state = Loading.asking
    @State private var search = ""
    @State private var naming = false
    @State private var newTitle = ""
    @State private var problem: String?

    enum Loading {
        case asking, noAccess, ready([PhotosAlbum])
    }

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .asking:
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .noAccess:
                    noAccess
                case .ready(let albums):
                    list(albums)
                }
            }
            .navigationTitle("Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SheetBarButton(title: "Cancel", systemImage: "xmark") { dismiss() }.accessibilityIdentifier("album.cancel")
                }
            }
        }
        .task { await load() }
        .alert("New Album", isPresented: $naming) {
            TextField("Title", text: $newTitle).accessibilityIdentifier("album.newTitle")
            Button("Create") { Task { await create() } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Couldn’t create the album", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private func load() async {
        guard await photos.requestAccess(full: true) else {
            state = .noAccess
            return
        }
        state = .ready(await photos.albums())
    }

    private func create() async {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        do {
            let album = try await photos.create(title)
            pick(album)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func pick(_ album: PhotosAlbum?) {
        if let album { RecentAlbums.use(album.id) }
        choose(album)
        dismiss()
    }

    private var noAccess: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled").font(.largeTitle).foregroundStyle(.secondary)
            Text("Albums need full access to Photos").font(.headline)
            Text(photos.fullAccess() == .limited
                 ? "With limited access iOS doesn’t let PhotoX see your albums. Allow full access in Settings, or add the photos to the library only."
                 : "Allow PhotoX full access to Photos in Settings, or add the photos to the library only.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.bordered)
            Button("Library only") { pick(nil) }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("album.libraryOnly")
        }
        .padding(24)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("album.noAccess")
    }

    private func list(_ albums: [PhotosAlbum]) -> some View {
        let query = search.trimmingCharacters(in: .whitespaces)
        let shown = query.isEmpty ? albums : albums.filter { $0.path.localizedStandardContains(query) }
        let recentIDs = RecentAlbums.load()
        let recent = query.isEmpty ? recentIDs.compactMap { id in albums.first { $0.id == id } } : []
        return List {
            Section {
                Button {
                    newTitle = ""
                    naming = true
                } label: {
                    Label("New Album…", systemImage: "plus.rectangle.on.rectangle")
                }
                .accessibilityIdentifier("album.new")
            }
            if !recent.isEmpty {
                Section("Recent") {
                    ForEach(recent) { row($0) }
                }
            }
            Section(query.isEmpty ? "All albums" : "Matching") {
                if shown.isEmpty {
                    Text(albums.isEmpty ? "No albums yet." : "No album matches.").foregroundStyle(.secondary)
                }
                ForEach(shown) { row($0) }
            }
        }
        .searchable(text: $search, prompt: "Search albums")
        .accessibilityIdentifier("album.list")
    }

    private func row(_ album: PhotosAlbum) -> some View {
        Button { pick(album) } label: {
            HStack(spacing: 12) {
                AlbumThumbnail(photos: photos, album: album.id)
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.path).foregroundStyle(.primary)
                    if album.count > 0 {
                        Text("\(album.count.formatted()) \(album.count == 1 ? "photo" : "photos")").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if album.id == current { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
        .tint(.primary)
        .accessibilityIdentifier("album.row.\(album.title)")
    }
}

private struct AlbumThumbnail: View {
    let photos: any PhotosAlbums
    let album: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo.on.rectangle").foregroundStyle(.secondary)
            }
        }
        .frame(width: 40, height: 40)
        .background(.fill.tertiary)
        .clipShape(.rect(cornerRadius: 6))
        .task(id: album) { image = await photos.thumbnail(album, side: 80) }
    }
}
