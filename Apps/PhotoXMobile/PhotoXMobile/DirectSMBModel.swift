import Foundation
import Observation
import PhotoXFiles
import PhotoXLabs
import PhotoXModel
import PhotoXSMB
import UIKit

/// Labs → Direct SMB (a prototype): connects straight to a share with
/// PhotoX's own SMB client and compares it with the Files app's on the same
/// folder. The password lives only in memory while the app runs; the other
/// fields are remembered on this device. Reads only, except the transfer
/// benchmark's export and the write comparison (Dangerous builds), which
/// write only inside their own folder in a scratch folder the user names,
/// never a card and never the photo folder (CLAUDE.md, the Labs transfer
/// benchmark exception).
@MainActor @Observable
final class DirectSMBModel {
    // The form (remembered, except the password).
    var host = "" { didSet { save() } }
    var port = "445" { didSet { save() } }
    var share = "" { didSet { save() } }
    var user = "" { didSet { save() } }
    var domain = "" { didSet { save() } }
    /// The photo folder, a path inside the share ("" for its root).
    var folder = "" { didSet { save() } }
    /// The scratch folder for the export, a path inside the share.
    var scratch = "" { didSet { save() } }
    var password = ""

    /// The same folders picked in Files.
    var nativeFolder: URL?
    var nativeScratch: URL? {
        didSet {
            // Asked once per pick, off the main thread (a sleeping share can
            // take a while to answer); checked again when a run starts.
            nativeScratchIsShare = false
            guard let url = nativeScratch else { return }
            let check = isNetworkShare
            Task {
                let share = await Task.detached { check(url) }.value
                if nativeScratch == url { nativeScratchIsShare = share }
            }
        }
    }
    /// The Files scratch folder is on a network share (false until known).
    private(set) var nativeScratchIsShare = false

    enum Status: Equatable {
        case idle, connecting
        case connected(SMBSessionInfo, photos: Int, ms: Double)
        case failed(String)
    }
    private(set) var status: Status = .idle
    private(set) var pool: SMBPool?
    /// Bumped by every connect and disconnect: a connect that finishes
    /// after a newer one started is dropped.
    private var connectGeneration = 0
    /// The read-settings comparison's own pool, while it runs.
    private var sweepPool: SMBPool?
    /// The password `pool` connected with (the field may change after).
    private var connectedPassword = ""

    private(set) var running: String?
    private(set) var phase = ""
    private(set) var results: [TransferResult] = []
    private(set) var lastFullRun: BenchmarkResult?
    private(set) var lastReadSweep: ReadSweep?
    private(set) var lastWriteSweep: WriteSweep.Result?
    private(set) var lastSidecarTest: SidecarSaveTest.Result?
    /// Why the write comparison didn't run (shown under its button).
    private(set) var writeProblem: String?
    /// How whole files are read over direct SMB (the benchmarks and the
    /// whole-app run use it); remembered on this device.
    var readPlan: SMBReadPlan = DirectSMBModel.defaultReadPlan {
        didSet {
            guard !loading else { return }
            defaults.set("\(readPlan.pieces):\(readPlan.pieceSize):\(readPlan.fitsFile ? 1 : 0)", forKey: Self.readPlanKey)
        }
    }

    /// Measured on a NAS over Wi-Fi (v0.700.0, encrypted): 16 × 512 KB read
    /// RAW about 3.5× and HIF/JPG about 4× as fast as one request at a
    /// time, and 18% / 28% faster than Files; the 16 connections cost no
    /// memory that shows. A server that takes fewer connections still
    /// works (the extra workers are skipped), only slower. For the full
    /// feature this becomes a setting, with this as its default.
    nonisolated static let defaultReadPlan = SMBReadPlan(pieces: 16, pieceSize: 512 << 10)
    /// Connections in the pool, and so the most pieces in flight.
    nonisolated static let poolSize = 16
    /// Photos the whole-app run over direct SMB indexes at a time (the
    /// app's setting is 4): measured 118 photos/s at 8 and 181 at 16
    /// (v0.701.0, on a NAS).
    nonisolated static let directIndexInFlight = 16
    /// The plans the Whole-file reads setting offers: those the pool can run.
    nonisolated static var choosablePlans: [SMBReadPlan] { ReadSweep.plans.filter { $0.pieces <= poolSize } }
    private(set) var leftover: TransferRecord?
    private(set) var cleanupReport: String?

    // The reliability soak.
    struct Soak: Equatable {
        var started = Date()
        var rounds = 0, ok = 0, errors = 0, timeouts = 0, reconnects = 0
        var lastError: String?
        var bytes: Int64 = 0
        var slowestMs = 0.0
    }
    private(set) var soak: Soak?
    private var task: Task<Void, Never>?

    private let defaults: UserDefaults
    private let resultsURL: URL?
    let store: TransferRecordStore
    private var loading = true

    private let isNetworkShare: @Sendable (URL) -> Bool

    init(defaults: UserDefaults = .standard,
         resultsURL: URL? = URL.applicationSupportDirectory.appending(path: "PhotoX/smb-transfer.json"),
         recordURL: URL? = URL.applicationSupportDirectory.appending(path: "PhotoX/smb-transfer-record.json"),
         isNetworkShare: @escaping @Sendable (URL) -> Bool = DirectSMBModel.isNetworkShare) {
        self.defaults = defaults
        self.isNetworkShare = isNetworkShare
        self.resultsURL = resultsURL
        store = TransferRecordStore(url: recordURL)
        let saved = defaults.dictionary(forKey: Self.formKey) as? [String: String] ?? [:]
        host = saved["host"] ?? ""
        port = saved["port"] ?? "445"
        share = saved["share"] ?? ""
        user = saved["user"] ?? ""
        domain = saved["domain"] ?? ""
        folder = saved["folder"] ?? ""
        scratch = saved["scratch"] ?? ""
        if let saved = defaults.string(forKey: Self.readPlanKey)?.split(separator: ":").compactMap({ Int($0) }),
           saved.count >= 2 {
            let plan = SMBReadPlan(pieces: saved[0], pieceSize: saved[1], fitsFile: saved.count > 2 && saved[2] == 1)
            if Self.choosablePlans.contains(plan) { readPlan = plan }
        }
        loading = false
        if let resultsURL, let data = try? Data(contentsOf: resultsURL) {
            results = (try? JSONDecoder().decode([TransferResult].self, from: data)) ?? []
        }
        leftover = store.load()
    }

    static let formKey = "labs.directSMB"
    static let readPlanKey = "labs.directSMB.readPlan"

    /// `SMBPool.use` rethrows untyped: its errors are the connection's.
    nonisolated static func smb(_ error: any Error) -> SMBError {
        error as? SMBError ?? SMBError(operation: "smb", name: "", code: EIO, message: "\(error)")
    }

    /// A RAW or HIF/JPG file (not hidden).
    nonisolated static func isPhoto(_ name: String) -> Bool {
        guard !name.hasPrefix("."), let role = PhotoFile.Role(fileName: name) else { return false }
        return role == .raw || role == .compressed
    }

    private func save() {
        guard !loading else { return }
        defaults.set(["host": host, "port": port, "share": share, "user": user, "domain": domain,
                      "folder": folder, "scratch": scratch], forKey: Self.formKey)
    }

    var server: SMBServer? {
        let host = host.trimmingCharacters(in: .whitespaces), share = share.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !share.isEmpty, let port = Int(port), (1 ... 65535).contains(port) else { return nil }
        return SMBServer(host: host, port: port, share: share, user: user.trimmingCharacters(in: .whitespaces),
                         domain: domain.trimmingCharacters(in: .whitespaces))
    }

    var canConnect: Bool { server != nil && running == nil && status != .connecting }
    var connected: Bool { if case .connected = status { true } else { false } }

    // MARK: Connect

    /// Connects (a pool of `poolSize` connections, each made when first needed:
    /// reads run at once, and a parallel read takes several) and lists the
    /// photo folder.
    func connect() {
        guard let server else { return }
        if let old = pool { Task.detached { old.disconnect() } }
        pool = nil
        status = .connecting
        connectGeneration += 1
        let generation = connectGeneration
        let password = password, folder = folder
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<(SMBPool, SMBSessionInfo, Int, Double), SMBError> in
                let pool = SMBPool(server: server, password: password, size: Self.poolSize)
                let start = ProcessInfo.processInfo.systemUptime
                do {
                    let info = try pool.use { try $0.connect() }
                    let names = try pool.use { try $0.list(folder) }
                    let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    let photos = names.count { !$0.isDirectory && Self.isPhoto($0.name) }
                    return .success((pool, info, photos, ms))
                } catch {
                    pool.disconnect()
                    return .failure(Self.smb(error))
                }
            }.value
            guard generation == connectGeneration else {
                if case .success(let (stale, _, _, _)) = outcome { Task.detached { stale.disconnect() } }
                return
            }
            switch outcome {
            case .success(let (pool, info, photos, ms)):
                self.pool = pool
                connectedPassword = password
                status = .connected(info, photos: photos, ms: ms)
            case .failure(let error):
                status = .failed(Self.explain(error))
            }
        }
    }

    func disconnect() {
        stop()
        let old = pool
        pool = nil
        connectGeneration += 1
        connectedPassword = ""
        status = .idle
        // Off the main thread: it may wait for a call in progress.
        if let old { Task.detached { old.disconnect() } }
    }

    // MARK: Browse

    /// The server being browsed (the Browse sheet), if any.
    private(set) var browser: SMBBrowser?

    /// Host, port, user and domain from the form, without a share: enough
    /// to list the server's shares.
    var browseServer: SMBServer? {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, let port = Int(port), (1 ... 65535).contains(port) else { return nil }
        return SMBServer(host: host, port: port, share: "", user: user.trimmingCharacters(in: .whitespaces),
                         domain: domain.trimmingCharacters(in: .whitespaces))
    }

    var canBrowse: Bool { browseServer != nil && running == nil && browser == nil && status != .connecting }

    func startBrowsing() {
        guard canBrowse, let base = browseServer else { return }
        browser = SMBBrowser(base: base, password: password)
    }

    func endBrowsing() {
        browser?.close()
        browser = nil
    }

    /// A folder picked while browsing becomes the photo folder (its share
    /// and path), and PhotoX connects to it.
    func choose(_ place: SMBPlace) {
        guard running == nil else { return }
        // The scratch path means a folder on the photo folder's share: on
        // another share it would name some other folder.
        let newShare = place.share.lowercased()
        if newShare != share.trimmingCharacters(in: .whitespaces).lowercased() || newShare != scratchShare { scratch = "" }
        share = place.share
        folder = place.path
        endBrowsing()
        connect()
    }

    /// The share the scratch path is on: the connection's when connected
    /// (the benchmarks write through it), else the form's.
    private var scratchShare: String {
        (pool?.server.share ?? share).trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// The scratch folder is a path in the photo folder's share: only a
    /// folder on that share, inside it (not its top level), with no photos
    /// and no folders in it, and not the photo folder or inside it. The
    /// export's own checks (`exportProblem`) still apply when it runs.
    func canUseAsScratch(_ place: SMBPlace, holding summary: SMBFolderSummary) -> Bool {
        guard !place.path.isEmpty, summary.photos == 0, summary.folders == 0,
              place.share.lowercased() == scratchShare else { return false }
        let path = place.path.lowercased()
        guard let photo = Self.cleanPath(folder)?.lowercased() else { return false }
        return photo.isEmpty || !(path == photo || path.hasPrefix(photo + "/"))
    }

    func chooseScratch(_ place: SMBPlace, holding summary: SMBFolderSummary) {
        guard running == nil, canUseAsScratch(place, holding: summary) else { return }
        scratch = place.path
        endBrowsing()
    }

    /// Forgets an unfinished benchmark's record without removing anything:
    /// what it left stays on the share.
    func forgetLeftover() {
        guard running == nil else { return }
        TransferBenchmark.forget(store)
        leftover = nil
        cleanupReport = nil
    }

    /// Back from the background: iOS may have taken the sockets.
    func becameActive() {
        pool?.invalidate()
        sweepPool?.invalidate()
        browser?.invalidate()
    }

    static func explain(_ error: SMBError) -> String {
        // libsmb2's own refusals over encryption carry no server status.
        let message = error.message.lowercased()
        if message.contains("encryption") || message.contains("cipher") {
            return "The server requires encryption PhotoX can’t do (\(error.message)). PhotoX encrypts with AES-128-CCM over SMB 3."
        }
        switch error.status {
        case SMBStatus.logonFailure: return "The server refused the user name or password."
        case SMBStatus.badNetworkName: return "The server has no share by that name."
        case SMBStatus.accessDenied:
            return "Access denied. The user may not have access to this share, or the server requires an encryption cipher PhotoX doesn’t have (it has AES-128-CCM only)."
        default: break
        }
        if error.disconnected {
            return "Couldn’t reach the server (\(error.description)). Check the address and port, and that Local Network is on for PhotoX in Settings → Apps → PhotoX."
        }
        return error.description
    }

    // MARK: The transfer benchmark

    /// Why the export can't run with these folders (nil: it can).
    /// Labs' Dangerous section is allowed here (TestFlight and Debug
    /// builds): the export, and cleaning up after one.
    var dangerousAllowed = false
    func checkAllowed() async {
        if !dangerousAllowed { dangerousAllowed = await LabsGate.dangerousAllowed() }
    }

    /// Why the export can't run with these folders (nil: it can). Checked
    /// again when it starts, not only by the screen.
    var exportProblem: String? {
        guard dangerousAllowed else { return "Export runs in TestFlight builds only (Dangerous)." }
        if leftover != nil { return "Clean up the unfinished benchmark first." }
        guard let nativeScratch, let nativeFolder else { return "Pick the scratch folder in Files too." }
        guard let photoPath = Self.cleanPath(folder), let scratchPath = Self.cleanPath(scratch) else {
            return "A folder path has a part PhotoX doesn’t accept (“.”, “..”, “\\” or “:”)."
        }
        if let server = pool?.server {
            guard let form = self.server, server.share.lowercased() == form.share.lowercased(),
                  server.host.lowercased() == form.host.lowercased(), server.port == form.port else {
                return "The form names another server or share than the connection: connect again."
            }
        }
        if photoPath.isEmpty { return "Pick a photo folder inside the share, not its top level." }
        if scratchPath.isEmpty { return "Name a scratch folder inside the share, not its top level." }
        // Shares often ignore case: compare without it.
        let photo = photoPath.lowercased(), scratchL = scratchPath.lowercased()
        if scratchL == photo || scratchL.hasPrefix(photo + "/") {
            return "The scratch folder can’t be the photo folder or inside it."
        }
        let a = nativeScratch.standardizedFileURL.path.lowercased(), b = nativeFolder.standardizedFileURL.path.lowercased()
        if a == b || a.hasPrefix(b + "/") { return "The scratch folder in Files can’t be the photo folder or inside it." }
        // Only a network share, as far as the system can tell: never a card,
        // and not when it can't tell.
        if !nativeScratchIsShare { return "The scratch folder in Files has to be on a network share (never a card)." }
        return nil
    }

    /// A path inside the share without empty parts, "/"-joined ("" for its
    /// top level); nil if a part is ".", "..", or has "\\", ":" or NUL.
    nonisolated static func cleanPath(_ path: String) -> String? {
        let parts = path.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains(":") && !$0.contains("\0") })
        else { return nil }
        return parts.joined(separator: "/")
    }

    /// Whether a folder picked in Files is on a network share: only when
    /// the system says so (with the folder's access held while it asks).
    nonisolated static func isNetworkShare(_ url: URL) -> Bool {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey])
        return values?.volumeIsLocal == false
    }

    /// Where each route's scratch folder is, as recorded with a run (for
    /// cleaning up later): the share and path, and the Files folder's name.
    /// The direct one is the server the connection is to, not the form.
    private var places: [String: String] {
        let server = pool?.server
        return ["files": nativeScratch?.lastPathComponent ?? "",
                "direct": "\((server?.host ?? "").lowercased())/\((server?.share ?? "").lowercased())/"
                    + (Self.cleanPath(scratch) ?? scratch).lowercased()]
    }

    /// Reads (and exports, when `export`) through Files and direct SMB, on
    /// the same folder.
    func runTransfer(export: Bool, plan: TransferPlan = TransferPlan()) {
        guard running == nil, let pool, let nativeFolder else { return }
        if export, exportProblem != nil { return }
        let nativeScratch = export ? nativeScratch : nil
        running = "transfer"
        phase = "Starting…"
        let photoPath = Self.cleanPath(folder) ?? folder
        let direct = SMBTransferRoute(pool: pool, photoPath: photoPath, scratch: export ? scratch : nil, plan: readPlan)
        let files = LocalTransferRoute(photoFolder: nativeFolder, scratch: nativeScratch)
        let scratchPath = Self.cleanPath(scratch) ?? ""
        let check = isNetworkShare
        let store = store
        var notes = ["Device": DeviceModel.identifier, "System": UIDevice.current.systemVersion]
        if case .connected(let info, _, _) = status {
            notes["SMB"] = "\(info.dialect), \(info.protection), \(info.authentication), reads up to \(info.maxRead / 1024) KB, writes up to \(info.maxWrite / 1024) KB"
        }
        notes["Direct whole-file reads and writes"] = readPlan.label
        let scratchNames = places
        task = Task {
            let access = [nativeFolder, nativeScratch].compactMap { $0 }.map { ($0, $0.startAccessingSecurityScopedResource()) }
            let work = Task.detached(priority: .userInitiated) { () -> TransferResult in
                // A scratch folder with photos in it is somebody's shoot:
                // refused, whichever way it's seen.
                if export, let nativeScratch {
                    var refused = TransferResult(date: Date(), plan: plan, routes: [])
                    guard check(nativeScratch) else {
                        refused.error = "the scratch folder in Files isn’t on a network share"
                        return refused
                    }
                    let local = try? LocalFileSystem().names(in: nativeScratch)
                    let remote = try? pool.use { try $0.list(scratchPath) }.map(\.name)
                    guard let local, let remote else {
                        refused.error = "couldn’t list the scratch folder both ways"
                        return refused
                    }
                    if (local + remote).contains(where: Self.isPhoto) {
                        refused.error = "the scratch folder has photos in it: pick an empty one"
                        return refused
                    }
                }
                return await TransferBenchmark.run([files, direct], plan: plan, export: export, warmRoute: direct, store: store,
                                                   scratchNames: scratchNames,
                                                   progress: { phase in Task { @MainActor in self.show(phase) } })
            }
            var result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            for (url, started) in access where started { url.stopAccessingSecurityScopedResource() }
            result.notes.merge(notes) { a, _ in a }
            let counts = pool.counts
            result.notes["Direct connections"] = "\(counts.connects) made, \(counts.reconnects) again, \(counts.timeouts) timeouts"
            results.insert(result, at: 0)
            saveResults()
            leftover = store.load()
            running = nil
            phase = ""
        }
    }

    private func show(_ phase: TransferBenchmark.Phase) {
        guard running != nil else { return }
        self.phase = switch phase {
        case .checking: "Checking the folder both ways…"
        case .warming(let done, let total): "Warming the server: \(done + 1) / \(total)"
        case .round(let round, let of, let route, let step): "Round \(round) of \(of) · \(route) · \(step)"
        case .cleaning: "Cleaning up…"
        }
    }

    /// The app's whole Labs benchmark (indexer, viewer loads, whole files,
    /// parallel passes) through direct SMB, to set beside a run on the same
    /// folder through Files (Labs → Run benchmark).
    func runFullBenchmark(screenPixels: Int) {
        guard running == nil, let pool else { return }
        running = "full"
        phase = "Indexing…"
        let url = SMBFileSystem.url(folder)
        var connection: String?
        if case .connected(let info, _, _) = status {
            connection = "SMB \(info.dialect), \(info.protection), whole-file reads \(readPlan.label), "
                + "indexing \(Self.directIndexInFlight) at a time"
        }
        let plan = readPlan
        let context = LabsContext(device: DeviceModel.identifier, system: UIDevice.current.systemVersion, location: "directSMB",
                                  folderName: (folder as NSString).lastPathComponent, volumeName: nil, connection: connection)
        task = Task {
            let work = Task.detached(priority: .userInitiated) {
                await Benchmark.run(url, using: SMBFileSystem(pool: pool, plan: plan), context: context, repeatRun: false,
                                    screenPixels: screenPixels, inFlight: Self.directIndexInFlight,
                                    progress: { phase in Task { @MainActor in self.showFull(phase) } })
            }
            lastFullRun = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            running = nil
            phase = ""
        }
    }

    private func showFull(_ phase: Benchmark.Phase) {
        guard running != nil else { return }
        self.phase = switch phase {
        case .indexing(let done, let total): total > 0 ? "Indexing \(done) / \(total)" : "Listing…"
        case .loading(let done, let total): "Loading photos \(done + 1) / \(total)"
        case .decodingRAW(let done, let total): "Decoding RAW \(done + 1) / \(total)"
        case .reading(let done, let total): "Reading files \(done + 1) / \(total)"
        case .comparing(let inFlight, let done, let total): "\(inFlight) at a time: \(done) / \(total)"
        }
    }

    // MARK: Read settings

    /// Times whole-file reads with each read plan, and through Files when
    /// the same photo folder is picked there.
    func runReadSweep() {
        guard running == nil, let server = pool?.server, nativeFolder != nil else { return }
        running = "reads"
        phase = "Starting…"
        // A pool of its own, as wide as the widest plan compared (the app's
        // stays at `poolSize`), gone when it's done.
        let pool = SMBPool(server: server, password: connectedPassword, size: ReadSweep.plans.map(\.pieces).max() ?? Self.poolSize)
        sweepPool = pool
        let folder = Self.cleanPath(folder) ?? folder
        let filesFolder = nativeFolder
        let check = isNetworkShare
        let stop = Stop()
        task = Task {
            let started = filesFolder?.startAccessingSecurityScopedResource() ?? false
            // Minutes of blocking reads: on threads of their own, not Swift's
            // shared pool (the sidecar write queue runs there).
            lastReadSweep = await withTaskCancellationHandler {
                await BlockingIO.run {
                    ReadSweep.run(pool: pool, folder: folder, filesFolder: filesFolder, isNetworkShare: check,
                                  cancelled: { stop.requested },
                                  progress: { phase in Task { @MainActor in self.showSweep(phase) } })
                }
            } onCancel: { stop.request() }
            if started { filesFolder?.stopAccessingSecurityScopedResource() }
            sweepPool = nil
            Task.detached { pool.disconnect() }
            running = nil
            phase = ""
        }
    }

    // MARK: Write settings

    /// The direct ways the write comparison tries: one request at a time,
    /// then pieces at once, each sized first and grown.
    nonisolated static let writePlans: [SMBReadPlan] = [
        SMBReadPlan(pieces: 4, pieceSize: 2 << 20),
        SMBReadPlan(pieces: 8, pieceSize: 1 << 20),
        SMBReadPlan(pieces: 16, pieceSize: 512 << 10),
        SMBReadPlan(pieces: 16, pieceSize: 1 << 20),
        SMBReadPlan(pieces: 16, pieceSize: 256 << 10),
    ]

    /// Writes synthetic files of your photos' sizes through Files and with
    /// each direct setting, side by side, into the scratch folder (both
    /// ways), as the export benchmark does: Dangerous, same checks.
    func runWriteSweep() {
        guard running == nil, let server = pool?.server, exportProblem == nil, let nativeScratch, let nativeFolder,
              let scratchPath = Self.cleanPath(scratch), !scratchPath.isEmpty else { return }
        running = "writes"
        phase = "Starting…"
        writeProblem = nil
        let photoPath = Self.cleanPath(folder) ?? folder
        // A pool of its own: the connection that holds a new file open is
        // one of the pool's, so 16 writers need 17.
        let pool = SMBPool(server: server, password: connectedPassword,
                           size: (Self.writePlans.map(\.pieces).max() ?? Self.poolSize) + 1)
        sweepPool = pool
        let files = LocalTransferRoute(photoFolder: nativeFolder, scratch: nativeScratch)
        var ways = [WriteSweep.Way(label: "Files", route: files),
                    WriteSweep.Way(label: "Direct 1 × largest",
                                   route: SMBTransferRoute(pool: pool, photoPath: photoPath, scratch: scratchPath, plan: .oneAtATime))]
        for plan in Self.writePlans {
            for sized in [true, false] {
                let label = "Direct \(plan.label), " + (sized ? "sized first" : "grown")
                ways.append(WriteSweep.Way(label: label, route: SMBTransferRoute(pool: pool, photoPath: photoPath, scratch: scratchPath,
                                                                                plan: plan, sizedFirst: sized, label: label)))
            }
        }
        let check = isNetworkShare
        let store = store
        let scratchNames = places
        let stop = Stop()
        let allWays = ways
        task = Task {
            let access = [nativeFolder, nativeScratch].map { ($0, $0.startAccessingSecurityScopedResource()) }
            let outcome = await withTaskCancellationHandler {
                await BlockingIO.run { () -> Result<WriteSweep.Result, WriteRefusal> in
                    // The same refusals as the export.
                    guard check(nativeScratch) else { return .failure(.init("the scratch folder in Files isn’t on a network share")) }
                    guard let local = try? LocalFileSystem().names(in: nativeScratch),
                          let remote = try? pool.use({ try $0.list(scratchPath) }).map(\.name) else {
                        return .failure(.init("couldn’t list the scratch folder both ways"))
                    }
                    if (local + remote).contains(where: Self.isPhoto) {
                        return .failure(.init("the scratch folder has photos in it: pick an empty one"))
                    }
                    // Your photos' sizes: a typical HIF/JPG and RAW of the folder.
                    let listed = (try? pool.use { try $0.list(photoPath) }) ?? []
                    func middle(_ role: PhotoFile.Role, _ fallback: Int) -> Int {
                        let sizes = listed.filter { !$0.isDirectory && Self.isPhoto($0.name) && PhotoFile.Role(fileName: $0.name) == role }
                            .map { min(Int($0.size), 200_000_000) }.sorted()
                        return sizes.isEmpty ? fallback : sizes[sizes.count / 2]
                    }
                    pool.connectAll()
                    return .success(WriteSweep.run(allWays, fileSizes: [middle(.compressed, 10_000_000), middle(.raw, 35_000_000)],
                                                   rounds: 3, store: store, scratchNames: scratchNames, cancelled: { stop.requested },
                                                   progress: { phase in Task { @MainActor in self.showWrites(phase) } }))
                }
            } onCancel: { stop.request() }
            for (url, started) in access where started { url.stopAccessingSecurityScopedResource() }
            switch outcome {
            case .success(let result):
                lastWriteSweep = result
                writeProblem = result.refused
            case .failure(let refusal):
                writeProblem = refusal.reason
            }
            sweepPool = nil
            Task.detached { pool.disconnect() }
            leftover = store.load()
            running = nil
            phase = ""
        }
    }

    // MARK: Sidecar saves

    /// Saves ratings into synthetic sidecars the way the app saves them
    /// (its real write queue and writer) through Files and direct SMB, side
    /// by side, in the scratch folder both ways (Dangerous, the same checks
    /// as the export). `minutes`: keep saving that long instead (lock the
    /// phone, switch apps, leave Wi-Fi meanwhile).
    func runSidecarTest(minutes: Double? = nil) {
        guard running == nil, let server = pool?.server, exportProblem == nil, let nativeScratch,
              let scratchPath = Self.cleanPath(scratch), !scratchPath.isEmpty else { return }
        // A pool of its own (made again after the background, as the main one).
        let pool = SMBPool(server: server, password: connectedPassword, size: 2)
        guard let direct = SMBSidecarFileSystem(pool: pool, scratch: scratchPath) else { return }
        running = "saves"
        phase = "Starting…"
        writeProblem = nil
        sweepPool = pool
        let photoPath = Self.cleanPath(folder) ?? folder
        let host = AppQueueHost()
        let ways = [
            SidecarSaveTest.Way(label: "Files", route: LocalTransferRoute(photoFolder: nativeScratch, scratch: nativeScratch),
                                fs: LocalFileSystem(), url: { nativeScratch.appending(path: $0) }, host: host),
            SidecarSaveTest.Way(label: "Direct", route: SMBTransferRoute(pool: pool, photoPath: photoPath, scratch: scratchPath),
                                fs: direct, url: { SMBFileSystem.url(scratchPath + "/" + $0) }, host: host),
        ]
        let check = isNetworkShare
        let store = store
        let scratchNames = places
        let stop = Stop()
        task = Task {
            let started = nativeScratch.startAccessingSecurityScopedResource()
            // The same refusals as the export.
            let refusal = await BlockingIO.run { () -> String? in
                guard check(nativeScratch) else { return "the scratch folder in Files isn’t on a network share" }
                guard let local = try? LocalFileSystem().names(in: nativeScratch),
                      let remote = try? pool.use({ try $0.list(scratchPath) }).map(\.name) else {
                    return "couldn’t list the scratch folder both ways"
                }
                if (local + remote).contains(where: Self.isPhoto) { return "the scratch folder has photos in it: pick an empty one" }
                return nil
            }
            if let refusal {
                writeProblem = refusal
            } else {
                let result = await withTaskCancellationHandler {
                    await SidecarSaveTest.run(ways, minutes: minutes, store: store, scratchNames: scratchNames,
                                              cancelled: { stop.requested },
                                              progress: { phase in Task { @MainActor in self.showSaves(phase) } })
                } onCancel: { stop.request() }
                lastSidecarTest = result
                writeProblem = result.refused
            }
            if started { nativeScratch.stopAccessingSecurityScopedResource() }
            sweepPool = nil
            Task.detached { pool.disconnect() }
            leftover = store.load()
            running = nil
            phase = ""
        }
    }

    private func showSaves(_ phase: SidecarSaveTest.Phase) {
        guard running == "saves" else { return }
        self.phase = switch phase {
        case .preparing: "Making its folder and photos…"
        case .saving(let n, let of, let way): "Save \(n) of \(of) · \(way)"
        case .checking: "Checking…"
        case .cleaning: "Cleaning up…"
        }
    }

    struct WriteRefusal: Error, Sendable {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    private func showWrites(_ phase: WriteSweep.Phase) {
        guard running == "writes" else { return }
        self.phase = switch phase {
        case .preparing: "Making its folders…"
        case .round(let round, let of, let file, let files, let way): "Round \(round) of \(of) · file \(file) of \(files) · \(way)"
        case .cleaning: "Cleaning up…"
        }
    }

    private func showSweep(_ phase: ReadSweep.Phase) {
        guard running == "reads" else { return }
        self.phase = switch phase {
        case .warming(let done, let total): "Warming the server: \(done + 1) / \(total)"
        case .round(let round, let of, let way): "Round \(round) of \(of) · \(way)"
        }
    }

    /// Asked to stop, from any thread.
    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var requested: Bool { lock.withLock { stopped } }
        func request() { lock.withLock { stopped = true } }
    }

    /// The header lines of a read-settings result: device and connection.
    var sweepHeader: [(String, String)] {
        var lines = [("Device", DeviceModel.identifier), ("System", UIDevice.current.systemVersion)]
        if case .connected(let info, _, _) = status {
            lines.append(("SMB", "\(info.dialect), \(info.protection), reads up to \(info.maxRead / 1024) KB"))
        }
        return lines
    }

    // MARK: Reliability

    /// Every 2 seconds for `minutes`: lists the folder, reads four photos'
    /// first 256 KB at once and one whole photo, counting failures,
    /// timeouts and reconnects. Keep the app open, lock the phone, walk
    /// away from the Wi-Fi: it carries on and counts.
    func startSoak(minutes: Int) {
        guard running == nil, let pool else { return }
        running = "soak"
        soak = Soak()
        let folder = folder
        let start = pool.counts
        task = Task {
            let end = Date().addingTimeInterval(Double(minutes) * 60)
            var names: [String] = []
            var index = 0
            while !Task.isCancelled, Date() < end {
                let previous = names, at = index
                let round = await Task.detached(priority: .userInitiated) {
                    Self.soakRound(pool, folder: folder, names: previous, index: at)
                }.value
                names = round.names
                index += 5
                let counts = pool.counts
                soak?.rounds += 1
                soak?.ok += round.ok
                soak?.errors += round.errors.count
                soak?.timeouts = counts.timeouts - start.timeouts
                soak?.reconnects = counts.reconnects - start.reconnects
                soak?.bytes += round.bytes
                soak?.slowestMs = max(soak?.slowestMs ?? 0, round.ms)
                if let error = round.errors.last { soak?.lastError = error.description }
                try? await Task.sleep(for: .seconds(2))
            }
            running = nil
        }
    }

    struct SoakRound: Sendable {
        var ok = 0, errors: [SMBError] = [], bytes: Int64 = 0, ms = 0.0, names: [String] = []
    }

    /// One round of the soak: the listing, four heads at once, one whole
    /// photo. `names`: the last listing, used if this one fails.
    nonisolated static func soakRound(_ pool: SMBPool, folder: String, names: [String], index: Int) -> SoakRound {
        let tally = Tally()
        let t = ProcessInfo.processInfo.systemUptime
        var list = names
        do {
            list = try pool.use { try $0.list(folder) }.filter { !$0.isDirectory && isPhoto($0.name) }.map(\.name)
            tally.add(ok: 1)
        } catch { tally.add(error: smb(error)) }
        let prefix = folder.isEmpty ? "" : folder + "/"
        if !list.isEmpty {
            let heads = (0 ..< 4).map { list[(index + $0) % list.count] }
            DispatchQueue.concurrentPerform(iterations: heads.count) { i in
                do {
                    let data = try pool.use { try $0.read(prefix + heads[i], length: 256 * 1024) }
                    tally.add(ok: 1, bytes: Int64(data.count))
                } catch { tally.add(error: smb(error)) }
            }
            do {
                let data = try pool.use { try $0.read(prefix + list[(index + 4) % list.count]) }
                tally.add(ok: 1, bytes: Int64(data.count))
            } catch { tally.add(error: smb(error)) }
        }
        var round = tally.value
        round.ms = (ProcessInfo.processInfo.systemUptime - t) * 1000
        round.names = list
        return round
    }

    private final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var round = SoakRound()
        var value: SoakRound { lock.withLock { round } }
        func add(ok: Int = 0, bytes: Int64 = 0, error: SMBError? = nil) {
            lock.withLock {
                round.ok += ok
                round.bytes += bytes
                if let error { round.errors.append(error) }
            }
        }
    }

    func stop() { task?.cancel() }

    // MARK: Results and leftovers

    private func saveResults() {
        guard let resultsURL else { return }
        try? FileManager.default.createDirectory(at: resultsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Array(results.prefix(50))).write(to: resultsURL, options: .atomic)
    }

    func clearResults() {
        results = []
        saveResults()
    }

    /// Removes what a cut-short run left, from its record, through `key`'s
    /// route ("direct" or "files"): only the names it recorded.
    /// Only where the run was: the same server, share and scratch path, or
    /// a Files folder of the same name on a network share (and the run's
    /// own folder has to be in it).
    func cleanUpLeftover(_ key: String) {
        guard running == nil, dangerousAllowed, let record = leftover else { return }
        cleanupReport = nil
        guard record.scratchNames[key] == places[key] else {
            cleanupReport = key == "direct"
                ? "Connect to the server, share and scratch folder that benchmark used."
                : "Pick the scratch folder that benchmark used (“\(record.scratchNames["files"] ?? "")”)."
            return
        }
        let route: any TransferRoute
        let access: URL?
        switch key {
        case "direct":
            guard let pool, let scratchPath = Self.cleanPath(scratch), !scratchPath.isEmpty else { return }
            route = SMBTransferRoute(pool: pool, photoPath: Self.cleanPath(folder) ?? "", scratch: scratchPath)
            access = nil
        default:
            guard let nativeScratch, nativeScratchIsShare else {
                cleanupReport = "The scratch folder in Files has to be on a network share."
                return
            }
            route = LocalTransferRoute(photoFolder: nativeScratch, scratch: nativeScratch)
            access = nativeScratch
        }
        running = "cleanup"
        let store = store
        Task {
            let started = access?.startAccessingSecurityScopedResource() ?? false
            let out = await Task.detached { TransferBenchmark.cleanUp(record, route: route, store: store) }.value
            if started { access?.stopAccessingSecurityScopedResource() }
            leftover = store.load()
            cleanupReport = out.errors.isEmpty && out.foreign.isEmpty
                ? "Cleaned up."
                : ([out.foreign.isEmpty ? nil : "Left \(out.foreign.count) item(s) it didn’t make."] + out.errors.prefix(3).map { Optional($0) })
                    .compactMap { $0 }.joined(separator: " ")
            running = nil
        }
    }
}
