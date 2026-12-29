import PhotoXSMB
import SwiftUI

/// Where a folder chosen in the Servers sheet goes.
enum ServersPurpose: Equatable {
    /// Start → Servers: a folder with photos opens as the shoot.
    case open
    /// Labs → Open Videos on a Server: any folder is opened for its clips.
    case openVideos
    /// Export → Saved Server: any folder is the export target.
    case exportTarget
    /// A server's speed test: an empty folder, not a share's top level.
    case speedTestFolder
}

/// Pages pushed inside the Servers sheet (one sheet, its own navigation:
/// SR4).
enum ServersRoute: Hashable {
    case add
    /// Inside a server: its shares as the top folders (SR17).
    case shares(UUID)
    case folder(UUID, SMBPlace)
    case info(UUID)
    case edit(UUID)
    case signIn(UUID)
    /// Speed test (SV12): its page, then its own browsing for an empty
    /// folder, then the run in the folder picked.
    case speedTest(UUID)
    case speedShares(UUID)
    case speedFolder(UUID, SMBPlace)
    case speedRun(UUID, SMBPlace)
}

/// Start → Servers (and Export → Saved Server): the saved servers, Add
/// Server, and inside each server its shares and folders like Files.
struct ServersSheet: View {
    let app: AppModel
    /// The window showing the sheet (Remove says whether a shoot is open
    /// here or in another window).
    let window: WindowModel?
    var purpose: ServersPurpose = .open
    /// A folder was chosen: its URL and name. The sheet closes itself.
    let choose: (URL, String) -> Void
    let close: () -> Void
    @State private var path: [ServersRoute] = []
    /// One browser per server while the sheet is open (made as a page
    /// first needs it; not observed).
    @State private var browsers = BrowserCache()
    /// Bumped when a server's browser is dropped (new password, new
    /// details): every page is made afresh, never left on a closed browser.
    @State private var generation = 0

    var body: some View {
        let generation = generation
        NavigationStack(path: $path) {
            ServersListView(app: app, window: window, purpose: purpose, path: $path, close: close)
                .navigationDestination(for: ServersRoute.self) { route in
                    page(route).id("\(route)-\(generation)")
                }
        }
        .presentationSizing(.form)
        .onDisappear { browsers.closeAll() }
        // A removed server's connections go now, not with the sheet.
        .onChange(of: app.serverStore.servers.map(\.id)) { _, ids in browsers.keepOnly(Set(ids)) }
        // Back from the background: the sockets may be gone.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            browsers.invalidateAll()
        }
    }

    /// A server's browser goes, and the pages are made again.
    private func renew(_ id: UUID) {
        browsers.drop(id)
        generation += 1
    }

    @ViewBuilder private func page(_ route: ServersRoute) -> some View {
        switch route {
        case .add:
            ServerFormView(app: app, editing: nil) { server in
                // Inside the new server, not back on a filled-in form (only
                // if the form is still showing).
                if path.last == .add { path = [.shares(server.id)] }
            }
        case .edit(let id):
            let before = app.serverStore.server(id)
            ServerFormView(app: app, editing: id) { saved in
                // New sign-in details or a new password (it connected: a
                // new last connection): browsed afresh. A new name or speed
                // keeps what's listed.
                if before.map({ !$0.sameSignIn(as: saved) || $0.last?.date != saved.last?.date }) ?? true {
                    renew(id)
                }
                if path.last == .edit(id) { path.removeLast() }
            }
        case .signIn(let id):
            ServerSignInView(app: app, id: id) {
                renew(id)
                if path.last == .signIn(id) {
                    path.removeLast()
                    if path.isEmpty { path = [.shares(id)] }
                }
            }
        case .info(let id):
            ServerInfoView(app: app, window: window, id: id, path: $path)
        case .shares(let id):
            if let browser = browser(id) {
                ServerSharesView(app: app, id: id, browser: browser)
            } else {
                ServerSignInView(app: app, id: id) { renew(id) }
            }
        case .folder(let id, let place):
            if let browser = browser(id) {
                ServerFolderView(app: app, id: id, browser: browser, listing: browser.listing(for: place), purpose: purpose) { url, name in
                    choose(url, name)
                }
            } else {
                ServerSignInView(app: app, id: id) { renew(id) }
            }
        case .speedTest(let id):
            ServerSpeedTestView(app: app, id: id, path: $path)
        case .speedShares(let id):
            if let browser = browser(id) {
                ServerSharesView(app: app, id: id, browser: browser) { .speedFolder(id, $0) }
            } else {
                ServerSignInView(app: app, id: id) { renew(id) }
            }
        case .speedFolder(let id, let place):
            if let browser = browser(id) {
                ServerFolderView(app: app, id: id, browser: browser, listing: browser.listing(for: place), purpose: .speedTestFolder,
                                 folderRoute: { .speedFolder(id, $0) }) { _, _ in
                    path.append(.speedRun(id, place))
                }
            } else {
                ServerSignInView(app: app, id: id) { renew(id) }
            }
        case .speedRun(let id, let place):
            ServerSpeedRunView(app: app, id: id, place: place, path: $path)
        }
    }

    private func browser(_ id: UUID) -> SMBBrowser? { browsers.browser(id, app: app) }
}

/// The Servers sheet's browsers, one per server, kept while it's open.
@MainActor
final class BrowserCache {
    private var browsers: [UUID: SMBBrowser] = [:]

    /// Browsers replaced by one pinned to the server's ID (pinned since
    /// they were made): closed with the sheet, as pages may still show them.
    private var replaced: [SMBBrowser] = []

    func browser(_ id: UUID, app: AppModel) -> SMBBrowser? {
        if let browser = browsers[id], !browser.closed {
            if browser.expectedServerGuid == app.serverStore.server(id)?.serverID { return browser }
            replaced.append(browser)
        }
        guard let browser = app.browser(for: id) else { return nil }
        browsers[id] = browser
        return browser
    }

    /// After a new password or new details: the next page makes a new one.
    func drop(_ id: UUID) {
        browsers.removeValue(forKey: id)?.close()
    }

    /// Closes the browsers of servers no longer saved.
    func keepOnly(_ ids: Set<UUID>) {
        for id in browsers.keys where !ids.contains(id) { drop(id) }
    }

    func closeAll() {
        browsers.values.forEach { $0.close() }
        replaced.forEach { $0.close() }
        browsers = [:]
        replaced = []
    }

    func invalidateAll() {
        browsers.values.forEach { $0.invalidate() }
    }
}

// MARK: The list

private struct ServersListView: View {
    let app: AppModel
    let window: WindowModel?
    let purpose: ServersPurpose
    @Binding var path: [ServersRoute]
    let close: () -> Void
    @State private var removing: SavedServer?
    @State private var waiting: [URL] = []
    @State private var refusal: AppModel.RemoveRefusal?

    var body: some View {
        let servers = app.serverStore.servers
        List {
            if servers.isEmpty {
                ContentUnavailableView {
                    Label("No Servers Yet", systemImage: "server.rack")
                } description: {
                    Text("Connect PhotoX straight to a NAS or a Mac on your network.")
                } actions: {
                    Button("Add Server…") { path.append(.add) }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("servers.addEmpty")
                }
            } else {
                Section {
                    ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                        Button { openServer(server) } label: {
                            ServerRow(server: server, passwordNeeded: app.passwordNeeded.contains(server.id), index: index)
                        }
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("servers.row.\(index)")
                        .swipeActions {
                            Button("Remove") { askRemove(server) }.tint(.red)
                            Button("Edit") { path.append(.edit(server.id)) }
                        }
                        .contextMenu {
                            Button("Edit", systemImage: "pencil") { path.append(.edit(server.id)) }
                            Button("Copy Address", systemImage: "doc.on.doc") { UIPasteboard.general.string = server.address }
                            Button("Remove Server", systemImage: "trash", role: .destructive) { askRemove(server) }
                        }
                    }
                    .onMove { app.serverStore.move(from: $0, to: $1) }
                    Button("Add Server…", systemImage: "plus.circle") { path.append(.add) }
                        .accessibilityIdentifier("servers.add")
                } footer: {
                    Text("The lock is the last connection’s: encrypted, or not. A server can encrypt one share and not another; each share shows its own once open.")
                }
            }
            if app.serverStore.unreadable != nil {
                Section { Text("The saved servers couldn’t be read. New ones are kept until PhotoX quits.").foregroundStyle(.red) }
            }
        }
        .navigationTitle(purpose == .exportTarget ? "Export to a Server" : purpose == .openVideos ? "Videos on a Server" : "Servers")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done", action: close).accessibilityIdentifier("servers.done")
            }
            if !servers.isEmpty {
                ToolbarItem(placement: .primaryAction) { EditButton() }
            }
        }
        .onAppear(perform: notePasswords)
        .confirmationDialog(removeTitle, isPresented: removeShown, titleVisibility: .visible, presenting: removing) { server in
            Button(waiting.isEmpty ? "Remove Server" : "Discard Ratings and Remove", role: .destructive) {
                let confirmed = Set(waiting)
                Task {
                    switch await app.removeServer(server.id, confirmed: confirmed, from: window) {
                    case .removed: break
                    case .refused(let why): refusal = why
                    case .askAgain(let now):
                        // More ratings wait than the user was told: asked again.
                        waiting = now
                        removing = server
                        return
                    }
                    removing = nil
                }
            }
            .accessibilityIdentifier("servers.removeConfirm")
        } message: { _ in
            Text(RemoveServerText.message(waiting))
        }
        .removeRefusalAlert($refusal)
    }

    private var removeTitle: String { "Remove \(removing?.title ?? "Server")?" }
    private var removeShown: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private func askRemove(_ server: SavedServer) {
        if let why = app.removeBlocked(server.id, from: window) {
            refusal = why
            return
        }
        Task {
            waiting = await app.foldersWaiting(on: server.id)
            removing = server
        }
    }

    /// A saved server opens inside, at its shares (SR17), or on Sign In
    /// when PhotoX has no password for it.
    private func openServer(_ server: SavedServer) {
        // No password, or a refused one: never sent again by itself.
        guard !app.needsSignIn(server.id) else {
            path = [.signIn(server.id)]
            return
        }
        path = [.shares(server.id)]
    }

    /// Servers without a password this launch show "Password needed".
    private func notePasswords() {
        for server in app.serverStore.servers where !app.hasPassword(server.id) {
            app.passwordNeeded.insert(server.id)
        }
    }
}

/// A saved server's row: its name, address and user, and its last
/// connection's result with its lock (never a guess: nothing before the
/// first connection).
struct ServerRow: View {
    let server: SavedServer
    var passwordNeeded = false
    var index = 0

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack").foregroundStyle(.tint).frame(minWidth: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.title).font(.body)
                Text("\(server.address) · \(server.user)").font(.caption).foregroundStyle(.secondary)
                // Side by side where they fit, else one under the other.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { status; lock }
                    VStack(alignment: .leading, spacing: 2) { status; lock }
                }
                .font(.caption)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
    }

    private var lock: some View {
        ServerLock(encrypted: server.last?.encrypted).accessibilityIdentifier("servers.lock.\(index)")
    }

    @ViewBuilder private var status: some View {
        if passwordNeeded {
            Label("Password needed", systemImage: "key.fill").foregroundStyle(.orange)
        } else if let last = server.last {
            switch last.outcome {
            case .connected:
                Text("Last connected \(last.date.formatted(date: .abbreviated, time: .omitted))").foregroundStyle(.secondary)
            case .unreachable:
                Text("Couldn’t reach · \(last.date.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
            case .signInRefused:
                Label("Sign-in refused", systemImage: "key.fill").foregroundStyle(.orange)
            case .notTheSameServer:
                Label("Not the same server", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        } else {
            Text("Not connected yet").foregroundStyle(.secondary)
        }
    }
}

/// The lock and its words (owner, 2026-12-23): closed for an encrypted
/// connection, open for one that isn't; nothing when it isn't known.
struct ServerLock: View {
    let encrypted: Bool?
    /// The cipher, after "Encrypted" ("Encrypted · AES-128-CCM").
    var cipher: String? = nil

    var body: some View {
        if let encrypted {
            let words = encrypted ? (cipher.map { "Encrypted · \($0)" } ?? "Encrypted") : "Not encrypted"
            Label(words, systemImage: encrypted ? "lock.fill" : "lock.open")
                .foregroundStyle(encrypted ? Color.secondary : Color.orange)
                .labelStyle(.titleAndIcon)
                // The words, not the icon's own name ("Unlock").
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(words)
        }
    }
}

// MARK: Add and Edit

struct ServerFormView: View {
    let app: AppModel
    /// Nil: Add Server.
    let editing: UUID?
    let done: (SavedServer) -> Void
    @State private var draft = ServerDraft()
    @State private var busy = false
    @State private var failure: String?
    @State private var loaded = false
    /// Port, domain and speed, collapsed (SV11).
    @State private var advanced = false
    /// Connect or Save in progress: cancelled when the page goes (Back
    /// cancels the attempt; nothing is saved then).
    @State private var work: Task<Void, Never>?

    var body: some View {
        ScrollViewReader { proxy in
            form
                // A refusal shows where the form starts: scrolled back to it.
                .onChange(of: failure) { _, now in
                    if now != nil { withAnimation { proxy.scrollTo("failure", anchor: .top) } }
                }
        }
    }

    private var form: some View {
        Form {
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("servers.form.failure")
                }
                .id("failure")
            }
            if busy {
                Section { HStack { ProgressView(); Text("Connecting to \(draft.trimmedHost)…") } }
            }
            Section {
                TextField("nas.local or 192.168.1.20", text: $draft.host)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("servers.form.address")
                TextField("Name (optional)", text: $draft.name)
                    .accessibilityIdentifier("servers.form.name")
            } header: {
                Text("Server")
            } footer: {
                Text("Only PhotoX shows this name.")
            }
            Section {
                TextField("User", text: $draft.user)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("servers.form.user")
                SecureField(editing == nil ? "Password" : "New password (optional)", text: $draft.password)
                    .textContentType(.password)
                    .accessibilityIdentifier("servers.form.password")
                Toggle("Remember Password", isOn: $draft.remembersPassword)
                    .accessibilityIdentifier("servers.form.remember")
            } header: {
                Text("Sign In")
            } footer: {
                Text(draft.remembersPassword
                     ? "Saved in this \(FolderDetailsReader.device)’s Keychain and sent only to this server. Domain accounts: DOMAIN\\name or name@domain."
                     : "Kept until PhotoX quits; then PhotoX asks again, and ratings waiting for this server wait until you sign in.")
            }
            Section {
                DisclosureGroup(isExpanded: $advanced) {
                    LabeledContent("Port") {
                        TextField("445", text: $draft.port)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("servers.form.port")
                    }
                    LabeledContent("Domain") {
                        TextField("Optional", text: $draft.domain)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Picker("Read and write", selection: $draft.plan) {
                        ForEach(SavedServer.plans, id: \.self) { plan in
                            // With the last speed test's read speed, if any.
                            let read = editing.flatMap { app.serverStore.server($0)?.speedTest?.sample(plan)?.read }
                            Text(plan.label + (read.map { " · \(SpeedFormat.mbps($0))" } ?? "")).tag(plan)
                        }
                    }
                    .accessibilityIdentifier("servers.form.plan")
                    VStack(alignment: .leading) {
                        Text("Index photos at a time")
                        Picker("Index photos at a time", selection: $draft.indexInFlight) {
                            ForEach(SavedServer.indexChoices, id: \.self) { Text("\($0)").tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                } label: {
                    Text("Advanced").accessibilityIdentifier("servers.form.advanced")
                }
            } footer: {
                Text("Pieces of each photo read or written at once, each on its own connection. More is faster on most NAS boxes; pick fewer if the server limits connections. PhotoX encrypts the connection when the server asks for it (AES-128-CCM) and signs it otherwise.")
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .navigationTitle(editing == nil ? "Add Server" : "Edit Server")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(editing == nil ? "Connect" : "Save") {
                    busy = true
                    work = Task { await submit() }
                }
                .disabled(!canSubmit || busy)
                .accessibilityIdentifier("servers.form.connect")
            }
        }
        .onDisappear { work?.cancel() }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let editing, let server = app.serverStore.server(editing) { draft = ServerDraft(server) }
        }
    }

    private var canSubmit: Bool { draft.isComplete && (editing != nil || !draft.password.isEmpty) }

    private func submit() async {
        busy = true
        failure = nil
        defer { busy = false }
        guard !Task.isCancelled else { return }
        if let editing {
            if let problem = await app.editServer(editing, draft) {
                failure = problem.message
            } else if let server = app.serverStore.server(editing) {
                done(server)
            }
        } else {
            switch await app.addServer(draft) {
            case .success(let server): done(server)
            case .failure(let problem): if !Task.isCancelled { failure = problem.message }
            }
        }
    }
}

/// Sign In for a saved server without its password (Remember Password
/// off, after a relaunch; or refused).
struct ServerSignInView: View {
    let app: AppModel
    let id: UUID
    let done: () -> Void
    @State private var password = ""
    @State private var remember = true
    @State private var busy = false
    @State private var failure: String?
    @State private var work: Task<Void, Never>?
    @State private var loaded = false

    var body: some View {
        let server = app.serverStore.server(id)
        Form {
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        .accessibilityIdentifier("servers.signIn.failure")
                }
            }
            Section {
                LabeledContent("User", value: server?.user ?? "")
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .accessibilityIdentifier("servers.signIn.password")
                Toggle("Remember Password", isOn: $remember)
            } footer: {
                Text("PhotoX needs the password for \(server?.title ?? "this server") to reach its folders and save ratings waiting for it.")
            }
        }
        .disabled(busy)
        .navigationTitle("Sign In")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() } else {
                    Button("Sign In") {
                        busy = true
                        work = Task { await submit() }
                    }
                    .disabled(password.isEmpty)
                    .accessibilityIdentifier("servers.signIn.submit")
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            remember = server?.remembersPassword ?? true
        }
        .onDisappear { work?.cancel() }
    }

    private func submit() async {
        busy = true
        defer { busy = false }
        guard !Task.isCancelled else { return }
        if let problem = await app.signIn(id, password: password, remember: remember) {
            if !Task.isCancelled { failure = problem.message }
        } else {
            done()
        }
    }
}

// MARK: The server's page

struct ServerInfoView: View {
    let app: AppModel
    let window: WindowModel?
    let id: UUID
    @Binding var path: [ServersRoute]
    @State private var removing = false
    @State private var waiting: [URL] = []
    @State private var refusal: AppModel.RemoveRefusal?

    var body: some View {
        if let server = app.serverStore.server(id) {
            List {
                Section("Server") {
                    LabeledContent("Name", value: server.title)
                    LabeledContent("Address", value: server.address)
                    LabeledContent("User", value: server.user)
                    LabeledContent("Password", value: server.remembersPassword ? "In the Keychain" : "Until PhotoX quits")
                }
                Section {
                    if let last = server.last, last.outcome == .connected || last.dialect != nil {
                        if let dialect = last.dialect {
                            LabeledContent("Protocol", value: "SMB \(dialect)").accessibilityIdentifier("servers.info.protocol")
                        }
                        LabeledContent("Encryption") {
                            ServerLock(encrypted: last.encrypted).accessibilityIdentifier("servers.info.lock")
                        }
                    } else {
                        Text("Not connected yet").foregroundStyle(.secondary)
                    }
                    // The ID the server gave at its first connection: PhotoX
                    // uses only a server answering with it at this address.
                    if let serverID = server.serverID {
                        LabeledContent("Server ID") {
                            VStack(alignment: .trailing) {
                                Text(SMBSupport.groupedServerID(serverID))
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                    .accessibilityIdentifier("servers.info.serverID")
                                // Some servers build it from their name: then
                                // it isn't unique, and changes on a rename.
                                if let text = SMBSupport.serverIDText(serverID) {
                                    Text("Reads as “\(text)”").font(.caption).foregroundStyle(.orange)
                                        .accessibilityIdentifier("servers.info.serverIDText")
                                }
                            }
                        }
                    }
                    if server.last?.outcome == .notTheSameServer {
                        Label("Another server answered at this address: PhotoX won’t use it or save ratings to it.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Button("Try Again") { Task { await app.lookAgain(id) } }
                            .accessibilityIdentifier("servers.info.tryAgain")
                    }
                } header: {
                    Text(server.last.map { "Last connection · \($0.date.formatted(date: .abbreviated, time: .shortened))" } ?? "Connection")
                }
                Section {
                    LabeledContent("Read and write", value: server.plan.label)
                    LabeledContent("Index photos at a time", value: "\(server.indexInFlight)")
                    Button("Test Speed…") { path.append(.speedTest(id)) }
                        .accessibilityIdentifier("servers.info.testSpeed")
                } header: {
                    Text("Speed")
                } footer: {
                    if let test = server.speedTest, let read = test.sample(server.plan)?.read {
                        Text("Last test \(test.date.formatted(date: .abbreviated, time: .omitted)): \(server.plan.label) read \(SpeedFormat.mbps(read)).")
                    }
                }
                Section {
                    Button("Edit Server…") { path.append(.edit(id)) }.accessibilityIdentifier("servers.info.edit")
                    Button("Remove Server…", role: .destructive) {
                        if let why = app.removeBlocked(id, from: window) {
                            refusal = why
                            return
                        }
                        Task {
                            waiting = await app.foldersWaiting(on: id)
                            removing = true
                        }
                    }
                    .accessibilityIdentifier("servers.info.remove")
                }
            }
            .accessibilityIdentifier("servers.info.page")
            .navigationTitle(server.title)
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Remove \(server.title)?", isPresented: $removing, titleVisibility: .visible) {
                Button(waiting.isEmpty ? "Remove Server" : "Discard Ratings and Remove", role: .destructive) {
                    let confirmed = Set(waiting)
                    Task {
                        switch await app.removeServer(id, confirmed: confirmed, from: window) {
                        case .removed: path = []
                        case .refused(let why): refusal = why
                        case .askAgain(let now):
                            waiting = now
                            removing = true
                        }
                    }
                }
                .accessibilityIdentifier("servers.removeConfirm")
            } message: {
                Text(RemoveServerText.message(waiting))
            }
            .removeRefusalAlert($refusal)
        } else {
            ContentUnavailableView("Server Removed", systemImage: "server.rack")
        }
    }
}

/// Remove Server's confirmation text (the list and the server's page).
@MainActor
enum RemoveServerText {
    static func message(_ waiting: [URL]) -> String {
        waiting.isEmpty
            ? "PhotoX removes the server and its password from this \(FolderDetailsReader.device). Nothing on the server changes."
            : "Ratings in \(waiting.count == 1 ? "1 folder" : "\(waiting.count) folders") on this server aren’t saved yet. Removing the server throws them away. Nothing on the server changes."
    }
}

extension View {
    /// Why a server can't be removed now, as an alert; "Show That Window"
    /// when it's in use in another window.
    func removeRefusalAlert(_ refusal: Binding<AppModel.RemoveRefusal?>) -> some View {
        alert(refusal.wrappedValue?.title ?? "", isPresented: Binding(get: { refusal.wrappedValue != nil }, set: { if !$0 { refusal.wrappedValue = nil } }),
              presenting: refusal.wrappedValue) { why in
            if let sceneID = why.sceneID {
                Button("Show That Window") { WindowModel.showWindow(sceneID: sceneID) }
                    .accessibilityIdentifier("servers.remove.showWindow")
            }
            Button("OK", role: .cancel) {}
                .accessibilityIdentifier("servers.remove.ok")
        } message: { why in
            Text(why.message)
        }
    }
}
