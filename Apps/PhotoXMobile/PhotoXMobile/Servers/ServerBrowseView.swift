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
                    Text(words(browser.sharesError) ?? message).foregroundStyle(.red).accessibilityIdentifier("servers.browse.error")
                    if browser.sharesError?.code == EAUTH {
                        NavigationLink("Sign In…", value: ServersRoute.signIn(id)).accessibilityIdentifier("servers.browse.signIn")
                    } else {
                        Button("Try Again") { Task { await load() } }
                    }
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
                    // No lock here: this list comes over a session of its
                    // own; each share shows its own once open.
                    Text("Connected · SMB \(info.dialect)")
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
        // Listed once (Back to this page shows what it has); after a
        // failure only Try Again lists again.
        .task { if case .loading = browser.shares { await load() } }
    }

    private func load() async {
        // Only what happened just now is reported.
        if case .failed(let error) = await browser.loadShares() { app.browsingFailed(id, error) }
    }

    private func words(_ error: SMBError?) -> String? {
        guard let error, let server = app.serverStore.server(id) else { return nil }
        if error.operation == "list shares", !error.disconnected {
            return "\(server.title) doesn’t list its shared folders. Type the share name below."
        }
        return AppModel.explain(error, server: server)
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
    /// Try Again was tapped (attempt) since the last listing.
    @State private var listedFor = -1

    var body: some View {
        let place = listing.place
        List {
            Section {
                switch listing.state {
                case .loading:
                    HStack { ProgressView(); Text("Listing…") }
                case .failed(let message):
                    Text(words(listing.lastError) ?? message).foregroundStyle(.red).accessibilityIdentifier("servers.browse.error")
                    if listing.lastError?.code == EAUTH {
                        NavigationLink("Sign In…", value: ServersRoute.signIn(id)).accessibilityIdentifier("servers.browse.signIn")
                    } else {
                        Button("Try Again") { attempt += 1 }
                    }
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
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(app.serverStore.server(id)?.title ?? browser.base.host) › \(place.trail)")
                    if let info = listing.info {
                        ServerLock(encrypted: info.encrypted).accessibilityIdentifier("servers.browse.headerLock")
                    }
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
            // A failed listing is listed again only by Try Again (a refused
            // password is never sent again by itself).
            let retry = attempt != listedFor
            listedFor = attempt
            // Only what happened just now is reported.
            switch await listing.load(browser.pool(for: place.share), retryFailed: retry) {
            case .listed(let info): app.serverConnected(id, ConnectionReport(info: info))
            case .failed(let error): app.browsingFailed(id, error)
            case .unchanged: break
            }
        }
    }

    private func words(_ error: SMBError?) -> String? {
        guard let error, let server = app.serverStore.server(id) else { return nil }
        return AppModel.explain(error, server: server)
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
