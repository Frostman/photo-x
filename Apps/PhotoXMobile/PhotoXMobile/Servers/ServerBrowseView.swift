import PhotoXSMB
import SwiftUI

/// Inside a saved server: its shares are the top folders (SR17). Hidden
/// shares aren't listed; typing a share name always works. ⓘ opens the
/// server's page.
struct ServerSharesView: View {
    let app: AppModel
    let id: UUID
    let browser: SMBBrowser
    /// Where a share leads (the speed test browses with routes of its own).
    var folderRoute: ((SMBPlace) -> ServersRoute)? = nil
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
                        NavigationLink(value: route(SMBPlace(share: share.name, path: ""))) {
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
                NavigationLink("Open Share", value: route(SMBPlace(share: name, path: "")))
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
        // (By browser: a new one, pinned since the last, lists afresh.)
        .task(id: browser.id) { if case .loading = browser.shares { await load() } }
    }

    private func route(_ place: SMBPlace) -> ServersRoute { folderRoute?(place) ?? .folder(id, place) }

    private func load() async {
        // Only what happened just now is reported.
        switch await browser.loadShares() {
        case .failed(let error): app.browsingFailed(id, error)
        case .listed(let info): app.browsingConnected(id, info)
        case .unchanged: break
        }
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
/// target, **Export Here** in any folder). **New Folder** makes an empty
/// folder here, named by the user (never replacing one).
struct ServerFolderView: View {
    let app: AppModel
    let id: UUID
    let browser: SMBBrowser
    let listing: SMBFolderListing
    let purpose: ServersPurpose
    /// Where a subfolder leads (the speed test browses with routes of its own).
    var folderRoute: ((SMBPlace) -> ServersRoute)? = nil
    let choose: (URL, String) -> Void
    @State private var attempt = 0
    /// Try Again was tapped (attempt) since the last listing.
    @State private var listedFor = -1
    @State private var naming = false
    @State private var newName = ""
    @State private var making = false
    /// Why New Folder didn't make it.
    @State private var failure: String?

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
                        Label(SMBFolderSummary(photos: listing.here.photos).text, systemImage: "photo.on.rectangle")
                            .accessibilityIdentifier("servers.browse.photos")
                    } else if listing.isCard {
                        Label("Camera card", systemImage: "sdcard").accessibilityIdentifier("servers.browse.card")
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
                    // The share's protection, once (with the cipher when encrypted).
                    if let info = listing.info {
                        ServerLock(encrypted: info.encrypted, cipher: info.cipher).accessibilityIdentifier("servers.browse.lock")
                    }
                }
                .textCase(nil)
            }
            if !listing.folders.isEmpty {
                Section {
                    ForEach(Array(listing.folders.enumerated()), id: \.element.id) { index, folder in
                        NavigationLink(value: folderRoute?(place.child(folder.name)) ?? .folder(id, place.child(folder.name))) {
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
            if listing.state == .loaded, usable {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        newName = ""
                        naming = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    // Not while the server waits for a sign-in: a refused
                    // password is never sent again without the user.
                    .disabled(making || app.servers.needsSignIn(id))
                    .accessibilityLabel("New Folder")
                    .accessibilityIdentifier("servers.newFolder")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: ServersRoute.info(id)) { Image(systemName: "info.circle") }
                    .accessibilityLabel("Server Info")
            }
        }
        .alert("New Folder", isPresented: $naming) {
            TextField("Name", text: $newName)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            // A name already listed here can't be created (so no second
            // alert while this one goes). An alert's message is fixed once
            // shown, so it says so up front.
            Button("Create") { makeFolder() }
                .disabled(SMBBrowser.newFolderName(newName).map(listing.lists) ?? true)
        } message: {
            Text("An empty folder in “\(place.name)”, with a name not already used there.")
        }
        .alert("Couldn’t Make the Folder", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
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

    private func makeFolder() {
        guard let name = SMBBrowser.newFolderName(newName) else { return }
        making = true
        Task {
            let outcome = await browser.makeFolder(named: name, in: listing)
            making = false
            guard case .failure(let error) = outcome else { return }
            app.browsingFailed(id, error)
            failure = Self.newFolderWords(error, name: name) ?? words(error) ?? SMBBrowser.explain(error)
        }
    }

    /// New Folder's own refusals, before the general ones.
    static func newFolderWords(_ error: SMBError, name: String) -> String? {
        if error.code == EEXIST || error.status == SMBStatus.objectNameCollision {
            return "Something named “\(name)” is already there."
        }
        switch error.status {
        case SMBStatus.accessDenied: return "The server doesn’t let this user make folders here."
        case SMBStatus.diskFull: return "The server is full."
        case 0xC000_0033: return "The server doesn’t accept that name."  // OBJECT_NAME_INVALID
        default: return nil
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
            // A folder of folders too (never a whole share by one tap).
            case .open where listing.here.photos > 0 || listing.isCard || !place.path.isEmpty && listing.folders.contains(where: \.openable):
                Button { choose(url, place.name) } label: {
                    Text("Open “\(place.name)”").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("servers.open")
                .padding()
                .background(.bar)
            case .openVideos where listing.entries > 0:
                Button { choose(url, place.name) } label: {
                    Text("Open Videos in “\(place.name)”").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("servers.openVideos")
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
            case .speedTestFolder:
                // Only an empty folder, never a share's top level (CLAUDE.md
                // invariant 5): the test writes only inside a folder of its
                // own there.
                let fits = !place.path.isEmpty && listing.entries == 0
                VStack(spacing: 6) {
                    if !fits {
                        Text(place.path.isEmpty ? "Pick a folder inside the shared folder." : "Pick an empty folder; New Folder makes one.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("servers.speed.notEmpty")
                    }
                    Button { choose(url, place.name) } label: {
                        Text("Test in “\(place.name)”").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!fits)
                    .accessibilityIdentifier("servers.speed.here")
                }
                .padding()
                .background(.bar)
            default:
                EmptyView()
            }
        }
    }
}
