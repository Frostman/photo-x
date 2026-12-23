import PhotoXSMB
import SwiftUI

/// Inside a saved server: its shares are the top folders (SR17). Hidden
/// shares aren't listed; typing a share name always works. ⓘ opens the
/// server's page.
struct ServerSharesView: View {
    let app: AppModel
    let id: UUID
    let browser: SMBBrowser
    @State private var typed = ""

    var body: some View {
        List {
            switch browser.shares {
            case .loading:
                Section { HStack { ProgressView(); Text("Listing shared folders…") } }
            case .failed(let message):
                Section {
                    Text(message).foregroundStyle(.red).accessibilityIdentifier("servers.browse.error")
                    Button("Try Again") { Task { await browser.loadShares() } }
                }
            case .loaded(let shares, let info, _):
                let visible = shares.filter { !$0.hidden }
                Section {
                    ForEach(Array(visible.enumerated()), id: \.element.name) { index, share in
                        NavigationLink(value: ServersRoute.folder(id, SMBPlace(share: share.name, path: ""))) {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(share.name, systemImage: "folder")
                                if !SMBBrowser.openable(share.name) {
                                    Text("Name PhotoX can’t open").font(.caption).foregroundStyle(.secondary)
                                } else if !share.remark.isEmpty {
                                    Text(share.remark).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(!SMBBrowser.openable(share.name))
                        .accessibilityIdentifier("servers.share.\(index)")
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text("Connected · SMB \(info.dialect)")
                    }
                } footer: {
                    let hidden = shares.count - visible.count
                    Text((visible.isEmpty ? "The server listed no shared folders. " : "")
                         + (hidden > 0 ? "\(hidden) hidden not listed; open them by name." : ""))
                }
            }
            Section {
                TextField("Share name", text: $typed)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("servers.browse.typedShare")
                let name = typed.trimmingCharacters(in: .whitespaces)
                NavigationLink("Open Share", value: ServersRoute.folder(id, SMBPlace(share: name, path: "")))
                    .disabled(!SMBBrowser.openable(name))
                    .accessibilityIdentifier("servers.browse.openTyped")
            } header: {
                Text("Type a share name")
            }
        }
        .navigationTitle(app.serverStore.server(id)?.title ?? browser.base.host)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: ServersRoute.info(id)) { Image(systemName: "info.circle") }
                    .accessibilityLabel("Server Info")
                    .accessibilityIdentifier("servers.info")
            }
        }
        .task {
            await browser.loadShares()
            if case .loaded(_, let info, _) = browser.shares {
                app.serverConnected(id, ConnectionReport(info: info))
            }
        }
    }
}

/// A folder on a saved server, like Files: its subfolders with what's in
/// them, and when it holds photos, **Open “…”** (or, choosing an export
/// target, **Export Here** in any folder).
struct ServerFolderView: View {
    let app: AppModel
    let id: UUID
    let browser: SMBBrowser
    let listing: SMBFolderListing
    let purpose: ServersPurpose
    let choose: (URL, String) -> Void
    @State private var attempt = 0

    var body: some View {
        let place = listing.place
        List {
            Section {
                switch listing.state {
                case .loading:
                    HStack { ProgressView(); Text("Listing…") }
                case .failed(let message):
                    Text(message).foregroundStyle(.red).accessibilityIdentifier("servers.browse.error")
                    Button("Try Again") { attempt += 1 }
                case .loaded:
                    if listing.here.photos > 0 {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(SMBFolderSummary(photos: listing.here.photos).text)
                                    .accessibilityIdentifier("servers.browse.photos")
                                protection
                            }
                        } icon: {
                            Image(systemName: "photo.on.rectangle")
                        }
                    } else if listing.folders.isEmpty {
                        ContentUnavailableView("Empty Folder", systemImage: "folder",
                                               description: Text(listing.here.otherFiles > 0
                                                   ? "No photos and no folders here, only \(listing.here.text.lowercased())."
                                                   : "No photos and no folders here."))
                    }
                }
            } header: {
                HStack(spacing: 6) {
                    if let info = listing.info {
                        Image(systemName: info.encrypted ? "lock.fill" : "lock.open")
                            .accessibilityLabel(info.encrypted ? "Encrypted" : "Not encrypted")
                    }
                    Text("\(app.serverStore.server(id)?.title ?? browser.base.host) › \(place.trail)")
                }
                .textCase(nil)
            }
            if !listing.folders.isEmpty {
                Section {
                    ForEach(Array(listing.folders.enumerated()), id: \.element.id) { index, folder in
                        NavigationLink(value: ServersRoute.folder(id, place.child(folder.name))) {
                            LabeledContent {
                                if !folder.openable {
                                    Text("Name PhotoX can’t open")
                                } else if folder.failed {
                                    Text("Can’t list")
                                } else if let summary = folder.summary {
                                    Text(summary.text)
                                } else {
                                    ProgressView()
                                }
                            } label: {
                                Label(folder.name, systemImage: "folder")
                            }
                        }
                        .disabled(!folder.openable)
                        .accessibilityIdentifier("servers.folder.\(index)")
                    }
                }
            }
        }
        .navigationTitle(place.name)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { bottomBar }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: ServersRoute.info(id)) { Image(systemName: "info.circle") }
                    .accessibilityLabel("Server Info")
            }
        }
        .task(id: attempt) {
            await listing.load(browser.pool(for: place.share))
            if let info = listing.info { app.serverConnected(id, ConnectionReport(info: info)) }
        }
    }

    @ViewBuilder private var protection: some View {
        if let info = listing.info {
            ServerLock(encrypted: info.encrypted)
                .font(.caption)
                .accessibilityIdentifier("servers.browse.lock")
            if info.encrypted { Text(info.cipher ?? "").font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private var url: URL {
        SMBLocation(server: id, share: listing.place.share, path: listing.place.path).url
    }

    private var usable: Bool {
        !(listing.place.path.isEmpty && !SMBBrowser.openable(listing.place.share))
    }

    @ViewBuilder private var bottomBar: some View {
        let place = listing.place
        if listing.state == .loaded, usable {
            switch purpose {
            case .open where listing.here.photos > 0:
                Button { choose(url, place.name) } label: {
                    Text("Open “\(place.name)”").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("servers.open")
                .padding()
                .background(.bar)
            case .exportTarget:
                Button { choose(url, place.name) } label: {
                    Text("Export to “\(place.name)”").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("servers.exportHere")
                .padding()
                .background(.bar)
            default:
                EmptyView()
            }
        }
    }
}
