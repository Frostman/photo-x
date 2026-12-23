import PhotoXSMB
import SwiftUI

/// Labs → Direct SMB → Browse: a sheet with the server's shares, then
/// folder by folder (see `SMBBrowser`). A folder with photos can be used as
/// the photo folder (it fills Share and Photo folder and connects); in
/// TestFlight builds a folder with no photos and no folders in it, inside
/// the photo folder's share and not the photo folder, can be the scratch
/// folder (`DirectSMBModel.canUseAsScratch`).
struct SMBBrowserSheet: View {
    let browser: SMBBrowser
    let model: DirectSMBModel

    var body: some View {
        NavigationStack {
            SMBSharesView(browser: browser, model: model)
                .navigationDestination(for: SMBPlace.self) { place in
                    SMBFolderView(browser: browser, model: model, listing: browser.listing(for: place))
                }
        }
    }
}

private struct SMBSharesView: View {
    let browser: SMBBrowser
    let model: DirectSMBModel
    @State private var typed = ""

    var body: some View {
        List {
            switch browser.shares {
            case .loading:
                Section { HStack { ProgressView(); Text("Listing shared folders…") } }
            case .failed(let message):
                Section {
                    Text(message).foregroundStyle(.red).accessibilityIdentifier("smb.browse.error")
                    Button("Try Again") { Task { await browser.loadShares() } }
                } footer: {
                    Text("Some servers don’t list their shared folders. Type the share name below.")
                }
            case .loaded(let shares, let info, let ms):
                let visible = shares.filter { !$0.hidden }
                Section {
                    ForEach(Array(visible.enumerated()), id: \.element.name) { index, share in
                        NavigationLink(value: SMBPlace(share: share.name, path: "")) {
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
                        .accessibilityIdentifier("smb.browse.share.\(index)")
                    }
                } header: {
                    Text("Connected · SMB \(info.dialect)")
                } footer: {
                    let hidden = shares.count - visible.count
                    Text((visible.isEmpty ? "The server listed no shared folders. " : "")
                         + (hidden > 0 ? "\(hidden) hidden not listed; open them by name. " : "")
                         + "Listed in \(Int(ms)) ms on a connection of its own.")
                }
            }
            Section {
                TextField("Share name", text: $typed)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("smb.browse.typedShare")
                let name = typed.trimmingCharacters(in: .whitespaces)
                NavigationLink("Open Share", value: SMBPlace(share: name, path: ""))
                    .disabled(!SMBBrowser.openable(name))
                    .accessibilityIdentifier("smb.browse.openTyped")
            } header: {
                Text("Type a share name")
            }
        }
        .navigationTitle(browser.base.host)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { model.endBrowsing() }.accessibilityIdentifier("smb.browse.close")
            }
        }
        .task { await browser.loadShares() }
    }
}

private struct SMBFolderView: View {
    let browser: SMBBrowser
    let model: DirectSMBModel
    let listing: SMBFolderListing
    /// Bumped by Try Again: lists (and counts) again.
    @State private var attempt = 0

    var body: some View {
        let place = listing.place
        List {
            Section {
                switch listing.state {
                case .loading:
                    HStack { ProgressView(); Text("Listing…") }
                case .failed(let message):
                    Text(message).foregroundStyle(.red).accessibilityIdentifier("smb.browse.error")
                    Button("Try Again") { attempt += 1 }
                case .loaded:
                    if listing.here.photos > 0 {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(SMBFolderSummary(photos: listing.here.photos).text)
                                    .accessibilityIdentifier("smb.browse.photos")
                                Text(protection).font(.caption).foregroundStyle(.secondary)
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
                Group {
                    if let info = listing.info {
                        Text("\(Image(systemName: info.encrypted ? "lock.fill" : "lock.open")) \(browser.base.host) › \(place.trail)")
                    } else {
                        Text("\(browser.base.host) › \(place.trail)")
                    }
                }
                .textCase(nil)
            }
            if !listing.folders.isEmpty {
                Section {
                    ForEach(Array(listing.folders.enumerated()), id: \.element.id) { index, folder in
                        NavigationLink(value: place.child(folder.name)) {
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
                        .accessibilityIdentifier("smb.browse.folder.\(index)")
                    }
                } footer: {
                    timing
                }
            } else if listing.state == .loaded {
                Section { } footer: { timing }
            }
        }
        .navigationTitle(place.name)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { bottomBar }
        .task(id: attempt) { await listing.load(browser.pool(for: place.share)) }
    }

    private var protection: String {
        guard let info = listing.info else { return "" }
        if info.encrypted { return "Encrypted · \(info.cipher ?? "?")" }
        return info.signing == nil ? "Not signed, not encrypted" : "Signed, not encrypted"
    }

    private var timing: some View {
        Text("Listed \(listing.entries.formatted()) entries in \(Int(listing.listMs)) ms"
             + (listing.countMs.map { "; counted \(listing.folders.count.formatted()) folders in \(Int($0)) ms, \(SMBFolderListing.countsAtOnce) at a time" } ?? "")
             + ".")
            .accessibilityIdentifier("smb.browse.timing")
    }

    @ViewBuilder private var bottomBar: some View {
        let place = listing.place
        if listing.state == .loaded {
            if listing.here.photos > 0 {
                Button { model.choose(place) } label: {
                    Text("Use “\(place.name)”").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(place.path.isEmpty && !SMBBrowser.openable(place.share))
                .accessibilityIdentifier("smb.browse.use")
                .padding()
                .background(.bar)
            } else if model.dangerousAllowed, model.canUseAsScratch(place, holding: listing.here) {
                Button { model.chooseScratch(place, holding: listing.here) } label: {
                    Text("Use “\(place.name)” as Scratch Folder").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("smb.browse.scratch")
                .padding()
                .background(.bar)
            }
        }
    }
}
