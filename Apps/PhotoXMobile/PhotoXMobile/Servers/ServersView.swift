import PhotoXSMB
import SwiftUI

/// Where a folder chosen in the Servers sheet goes.
enum ServersPurpose: Equatable {
    /// Start → Servers: a folder with photos opens as the shoot.
    case open
    /// Export → Saved Server: any folder is the export target.
    case exportTarget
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
}

/// Start → Servers (and Export → Saved Server): the saved servers, Add
/// Server, and inside each server its shares and folders like Files.
struct ServersSheet: View {
    let app: AppModel
    var purpose: ServersPurpose = .open
    /// A folder was chosen: its URL and name. The sheet closes itself.
    let choose: (URL, String) -> Void
    let close: () -> Void
    @State private var path: [ServersRoute] = []
    /// One browser per server while the sheet is open (made as a page
    /// first needs it; not observed).
    @State private var browsers = BrowserCache()

    var body: some View {
        NavigationStack(path: $path) {
            ServersListView(app: app, purpose: purpose, path: $path, close: close)
                .navigationDestination(for: ServersRoute.self) { route in
                    page(route)
                }
        }
        .onDisappear { browsers.closeAll() }
    }

    @ViewBuilder private func page(_ route: ServersRoute) -> some View {
        switch route {
        case .add:
            ServerFormView(app: app, editing: nil) { server in
                // Inside the new server, not back on a filled-in form.
                path = [.shares(server.id)]
            }
        case .edit(let id):
            ServerFormView(app: app, editing: id) { _ in
                browsers.drop(id)
                if !path.isEmpty { path.removeLast() }
            }
        case .signIn(let id):
            ServerSignInView(app: app, id: id) {
                browsers.drop(id)
                path = [.shares(id)]
            }
        case .info(let id):
            ServerInfoView(app: app, id: id, path: $path)
        case .shares(let id):
            if let browser = browser(id) {
                ServerSharesView(app: app, id: id, browser: browser)
            } else {
                ServerSignInView(app: app, id: id) {
                    browsers.drop(id)
                    path = [.shares(id)]
                }
            }
        case .folder(let id, let place):
            if let browser = browser(id) {
                ServerFolderView(app: app, id: id, browser: browser, listing: browser.listing(for: place), purpose: purpose) { url, name in
                    if purpose == .open, let location = SMBLocation(url) { app.rememberFolder(location) }
                    choose(url, name)
                }
            } else {
                ServerSignInView(app: app, id: id) {
                    browsers.drop(id)
                    path = [.shares(id)]
                }
            }
        }
    }

    private func browser(_ id: UUID) -> SMBBrowser? { browsers.browser(id, app: app) }
}

/// The Servers sheet's browsers, one per server, kept while it's open.
@MainActor
final class BrowserCache {
    private var browsers: [UUID: SMBBrowser] = [:]

    func browser(_ id: UUID, app: AppModel) -> SMBBrowser? {
        if let browser = browsers[id], !browser.closed { return browser }
        guard let browser = app.browser(for: id) else { return nil }
        browsers[id] = browser
        return browser
    }

    /// After a new password or new details: the next page makes a new one.
    func drop(_ id: UUID) {
        browsers.removeValue(forKey: id)?.close()
    }

    func closeAll() {
        browsers.values.forEach { $0.close() }
        browsers = [:]
    }
}

// MARK: The list

private struct ServersListView: View {
    let app: AppModel
    let purpose: ServersPurpose
    @Binding var path: [ServersRoute]
    let close: () -> Void
    @State private var forgetting: SavedServer?
    @State private var waiting: [URL] = []
    @State private var problem: String?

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
                            Button("Forget", role: .destructive) { askForget(server) }
                            Button("Edit") { path.append(.edit(server.id)) }
                        }
                        .contextMenu {
                            Button("Edit", systemImage: "pencil") { path.append(.edit(server.id)) }
                            Button("Copy Address", systemImage: "doc.on.doc") { UIPasteboard.general.string = server.address }
                            Button("Forget Server", systemImage: "trash", role: .destructive) { askForget(server) }
                        }
                    }
                    .onMove { app.serverStore.move(from: $0, to: $1) }
                    Button("Add Server…", systemImage: "plus.circle") { path.append(.add) }
                        .accessibilityIdentifier("servers.add")
                } footer: {
                    Text("The lock is the last connection’s: encrypted, or not. A server can encrypt one share and not another; each share shows its own once open.")
                }
            }
            if let problem {
                Section { Text(problem).foregroundStyle(.red).accessibilityIdentifier("servers.problem") }
            }
            if let unreadable = app.serverStore.unreadable {
                Section { Text("The saved servers couldn’t be read (\(unreadable)).").foregroundStyle(.red) }
            }
        }
        .navigationTitle(purpose == .exportTarget ? "Export to a Server" : "Servers")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done", action: close).accessibilityIdentifier("servers.done")
            }
            if !servers.isEmpty {
                ToolbarItem(placement: .primaryAction) { EditButton() }
            }
        }
        .onAppear(perform: notePasswords)
        .confirmationDialog(forgetTitle, isPresented: forgetShown, titleVisibility: .visible, presenting: forgetting) { server in
            Button(waiting.isEmpty ? "Forget Server" : "Discard Ratings and Forget", role: .destructive) {
                Task {
                    if !(await app.forgetServer(server.id)) {
                        problem = "\(server.title) wasn’t forgotten: close its shoot first, then try again."
                    }
                    forgetting = nil
                }
            }
            .accessibilityIdentifier("servers.forgetConfirm")
        } message: { _ in
            Text(waiting.isEmpty
                 ? "PhotoX removes the server and its password from this \(FolderDetailsReader.device). Nothing on the server changes."
                 : "Ratings in \(waiting.count == 1 ? "1 folder" : "\(waiting.count) folders") on this server aren’t saved yet. Forgetting the server throws them away. Nothing on the server changes.")
        }
    }

    private var forgetTitle: String { "Forget \(forgetting?.title ?? "Server")?" }
    private var forgetShown: Binding<Bool> {
        Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })
    }

    private func askForget(_ server: SavedServer) {
        Task {
            waiting = await app.foldersWaiting(on: server.id)
            forgetting = server
        }
    }

    /// A saved server opens inside, at the last folder open there (SR17),
    /// or on Sign In when PhotoX has no password for it.
    private func openServer(_ server: SavedServer) {
        guard app.hasPassword(server.id) else {
            path = [.signIn(server.id)]
            return
        }
        var stack: [ServersRoute] = [.shares(server.id)]
        if let last = server.lastFolder {
            var place = SMBPlace(share: last.share, path: "")
            stack.append(.folder(server.id, place))
            for part in last.path.split(separator: "/") {
                place = place.child(String(part))
                stack.append(.folder(server.id, place))
            }
        }
        path = stack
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
            Image(systemName: "server.rack").foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.title).font(.body)
                Text("\(server.address) · \(server.user)").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    status
                    ServerLock(encrypted: server.last?.encrypted)
                        .accessibilityIdentifier("servers.lock.\(index)")
                }
                .font(.caption)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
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

    var body: some View {
        if let encrypted {
            Label(encrypted ? "Encrypted" : "Not encrypted", systemImage: encrypted ? "lock.fill" : "lock.open")
                .foregroundStyle(encrypted ? Color.secondary : Color.orange)
                .labelStyle(.titleAndIcon)
                // The words, not the icon's own name ("Unlock").
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(encrypted ? "Encrypted" : "Not encrypted")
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
                TextField("Port", text: $draft.port)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("servers.form.port")
                TextField("Domain (optional)", text: $draft.domain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("Read and write", selection: $draft.plan) {
                    ForEach(SavedServer.plans, id: \.self) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("servers.form.plan")
                Picker("Index photos at a time", selection: $draft.indexInFlight) {
                    ForEach(SavedServer.indexChoices, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Advanced")
            } footer: {
                Text("Pieces of each photo read or written at once, each on its own connection. More is faster on most NAS boxes; pick fewer if the server limits connections. PhotoX encrypts the connection when the server asks for it (AES-128-CCM) and signs it otherwise.")
            }
        }
        .disabled(busy)
        .navigationTitle(editing == nil ? "Add Server" : "Edit Server")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(editing == nil ? "Connect" : "Save") { Task { await submit() } }
                    .disabled(!canSubmit || busy)
                    .accessibilityIdentifier("servers.form.connect")
            }
        }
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
        if let editing {
            if let problem = await app.editServer(editing, draft) {
                failure = problem.message
            } else if let server = app.serverStore.server(editing) {
                done(server)
            }
        } else {
            switch await app.addServer(draft) {
            case .success(let server): done(server)
            case .failure(let problem): failure = problem.message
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
                    Button("Sign In") { Task { await submit() } }
                        .disabled(password.isEmpty)
                        .accessibilityIdentifier("servers.signIn.submit")
                }
            }
        }
        .onAppear { remember = server?.remembersPassword ?? true }
    }

    private func submit() async {
        busy = true
        defer { busy = false }
        if let problem = await app.signIn(id, password: password, remember: remember) {
            failure = problem.message
        } else {
            done()
        }
    }
}

// MARK: The server's page

struct ServerInfoView: View {
    let app: AppModel
    let id: UUID
    @Binding var path: [ServersRoute]
    @State private var forgetting = false
    @State private var waiting: [URL] = []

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
                        if let dialect = last.dialect { LabeledContent("Protocol", value: "SMB \(dialect)") }
                        LabeledContent("Encryption") {
                            ServerLock(encrypted: last.encrypted).accessibilityIdentifier("servers.info.lock")
                        }
                    } else {
                        Text("Not connected yet").foregroundStyle(.secondary)
                    }
                    if server.last?.outcome == .notTheSameServer {
                        Label("Another server answered at this address: PhotoX won’t use it or save ratings to it.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Button("Try Again") { app.lookAgain(id) }
                            .accessibilityIdentifier("servers.info.tryAgain")
                    }
                } header: {
                    Text(server.last.map { "Last connection · \($0.date.formatted(date: .abbreviated, time: .shortened))" } ?? "Connection")
                }
                Section("Speed") {
                    LabeledContent("Read and write", value: server.plan.label)
                    LabeledContent("Index photos at a time", value: "\(server.indexInFlight)")
                }
                Section {
                    Button("Edit Server…") { path.append(.edit(id)) }.accessibilityIdentifier("servers.info.edit")
                    Button("Forget Server…", role: .destructive) {
                        Task {
                            waiting = await app.foldersWaiting(on: id)
                            forgetting = true
                        }
                    }
                    .accessibilityIdentifier("servers.info.forget")
                }
            }
            .navigationTitle(server.title)
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Forget \(server.title)?", isPresented: $forgetting, titleVisibility: .visible) {
                Button(waiting.isEmpty ? "Forget Server" : "Discard Ratings and Forget", role: .destructive) {
                    Task {
                        if await app.forgetServer(id) { path = [] }
                    }
                }
            } message: {
                Text(waiting.isEmpty
                     ? "PhotoX removes the server and its password from this \(FolderDetailsReader.device). Nothing on the server changes."
                     : "Ratings in \(waiting.count == 1 ? "1 folder" : "\(waiting.count) folders") on this server aren’t saved yet. Forgetting the server throws them away. Nothing on the server changes.")
            }
        } else {
            ContentUnavailableView("Server Forgotten", systemImage: "server.rack")
        }
    }
}
