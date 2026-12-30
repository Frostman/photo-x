import Foundation
import PhotoXExport
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
import PhotoXSMB
import Testing
@testable import PhotoXMobile

/// Server folders' URLs (no server needed).
struct SMBLocationTests {
    @Test func urlsNameTheSavedServerNeverItsAddress() throws {
        let id = UUID()
        let place = SMBLocation(server: id, share: "Shoots", path: "/2026/12-20 Shoot/")
        #expect(place.path == "2026/12-20 Shoot")
        let url = place.url
        #expect(url.scheme == "photox-smb" && url.host() == id.uuidString.lowercased())
        #expect(SMBLocation(url) == place)
        // One URL per folder, however the share was typed.
        #expect(SMBLocation(server: id, share: "SHOOTS", path: "2026/12-20 Shoot").url == url)
        #expect(SMBLocation(url.appending(path: "DSC00001.ARW"))?.path == "2026/12-20 Shoot/DSC00001.ARW")
        #expect(SMBLocation(SMBLocation(server: id, share: "Shoots").url)?.path == "")
        // SMBFileSystem's own URLs, other schemes and odd paths aren't server folders.
        #expect(SMBLocation(URL(string: "photox-smb://direct/Shoots")!) == nil)
        #expect(SMBLocation(URL(filePath: "/tmp/x")) == nil)
        #expect(SMBLocation(URL(string: "photox-smb://\(id.uuidString)/Shoots/../x")!) == nil)
    }

    @Test func folderKeysTellServersApartAndIgnoreCase() {
        let a = UUID(), b = UUID()
        let one = SMBLocation(server: a, share: "Shoots", path: "2026").url
        #expect(one.folderKey == SMBLocation(server: a, share: "shoots", path: "2026").url.folderKey)
        #expect(one.folderKey != SMBLocation(server: b, share: "Shoots", path: "2026").url.folderKey)
        #expect(URL(filePath: "/tmp/a/../b").folderKey == "/tmp/b")
    }

    @Test func theJournalsIdentityIsTheSavedServerAndShare() {
        let id = UUID()
        let identity = SMBServers.identity(SMBLocation(server: id, share: "Shoots", path: "2026"))
        #expect(identity == SMBServers.identity(SMBLocation(server: id, share: "SHOOTS", path: "other")))
        #expect(identity != SMBServers.identity(SMBLocation(server: UUID(), share: "Shoots")))
        #expect(!identity.value.contains("127.0.0.1"))
    }
}

/// A saved server's folders through the app, against the local test
/// server: in the same serialized suite as the other server tests.
extension SMBServerTests {
    private struct ServerApp {
        let app: AppModel
        let server: SavedServer
        let temp: URL
        let shoot: URL
        let name: String

        func url(_ path: String? = nil) -> URL {
            SMBLocation(server: server.id, share: SMBTestServer.target!.server.share, path: path ?? "scratch/\(name)").url
        }

        func remove() {
            try? FileManager.default.removeItem(at: temp)
            try? FileManager.default.removeItem(at: shoot)
        }
    }

    /// An app model with the test server saved (password in memory only),
    /// and a folder of synthetic photos in the share's `scratch/` (`dated`:
    /// with capture times, so an earlier session's change is matched for
    /// certain).
    @MainActor private func serverApp(photos: Int = 3, remembers: Bool = true, dated: Bool = false,
                                      passwords: ServerPasswords? = nil) throws -> ServerApp {
        let t = SMBTestServer.target!
        let temp = FileManager.default.temporaryDirectory.appending(path: "photox-servers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        // Few connections: the test server takes only a few at once.
        let server = SavedServer(name: "Test server", host: t.server.host, port: t.server.port, user: t.server.user,
                                 plan: .oneAtATime, indexInFlight: 2, remembersPassword: remembers)
        let passwords = passwords ?? ServerPasswords(keychain: MemoryPasswords())
        try passwords.signedIn(server, password: t.password)
        // No quiet seconds: these tests look at what shows after them.
        let app = AppModel(journalURL: temp.appending(path: "journal.log"), labsURL: nil, cardTestURL: nil,
                           serversURL: temp.appending(path: "servers.json"), passwords: passwords, reconnectQuiet: .zero)
        app.serverStore.save(server)
        let name = "shoot-\(UUID().uuidString.prefix(8))"
        let made = try TestLaunch.makeSyntheticFolder(count: photos, folderName: "ServerShoot-\(name)", dated: dated)
        let shoot = t.root.appending(path: "scratch/\(name)")
        try FileManager.default.moveItem(at: made, to: shoot)
        return ServerApp(app: app, server: server, temp: temp, shoot: shoot, name: name)
    }

    @MainActor private func openShoot(_ window: WindowModel, _ url: URL) async -> WindowModel.Shoot? {
        await window.open(url)
        if case .shoot(let shoot) = window.screen { return shoot }
        return nil
    }

    /// Videos from a saved server: `M4ROOT` opens, a clip plays from its
    /// proxy over connections of its own, a rating is saved while it does,
    /// and the full video takes over.
    @Test @MainActor func clipsPlayAndAreRatedOnTheServer() async throws {
        let s = try serverApp(photos: 1)
        defer { s.remove() }
        let made = try await TestClips.makeFolder(count: 4, layout: .m4root, folderName: "ServerClips-\(s.name)")
        try FileManager.default.moveItem(at: made, to: s.shoot.appending(path: "M4ROOT"))
        let window = WindowModel(app: s.app)
        await window.open(s.url("scratch/\(s.name)/M4ROOT"))
        guard case .shoot(let shoot) = window.screen else {
            Issue.record("not open: \(window.screen)")
            return
        }
        #expect(shoot.clips == 4)
        window.openViewer(at: shoot.index.photos[3].id, screenPixels: 800)
        let viewer = try #require(window.viewer)
        func until(_ what: String, _ done: () -> Bool) async throws {
            let start = ContinuousClock.now
            while !done() {
                guard ContinuousClock.now - start < .seconds(20) else {
                    Issue.record("never: \(what); \(viewer.clipPlayer?.problem ?? "no problem said")")
                    throw CancellationError()
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await until("a player") { viewer.clipPlayer != nil }
        let player = try #require(viewer.clipPlayer)
        player.play()
        #expect(player.hasProxy && !player.showsFull)
        try await until("it plays") { player.position > 0.3 }
        #expect(await window.score(.setRating(Rating(5)!), photo: shoot.index.photos[3].id))
        await s.app.queue.idle()
        #expect(s.app.unsettled.isEmpty)
        let xmp = try String(contentsOf: s.shoot.appending(path: "M4ROOT/CLIP/C0004.xmp"), encoding: .utf8)
        #expect(xmp.contains("Rating=\"5\"") || xmp.contains("<xmp:Rating>5<"), "\(xmp)")
        let share = try s.app.servers.share(try #require(SMBLocation(s.url())), .read)
        #expect((1 ... 2).contains(share.streams.counts.connects), "connections of its own")
        player.toggleFull()
        try await until("the full video") { player.showsFull }
        #expect(player.isPlaying && player.problem == nil && player.fullProblem == nil)
        // Back from the background: its connections are made again.
        s.app.servers.invalidateAll()
        viewer.go(by: -2)
        try await until("another player") { viewer.clipPlayer != nil && viewer.clipPlayer !== player }
        let next = try #require(viewer.clipPlayer)
        next.play()
        try await until("the next plays") { next.position > 0.3 }
        #expect(share.streams.counts.reconnects > 0)
        window.closeViewer(at: viewer.current.id)
        window.close()
    }

    /// A photo named with a leading "_" (Sony's Adobe RGB naming, `_DSC…`):
    /// its sidecar's temp name starts "._", which some Samba setups refuse
    /// (AppleDouble). Here (the test server has no such veto) it's saved like
    /// any other, under `_DSC….xmp`, and no temp file is left.
    @Test @MainActor func aPhotoNamedWithAnUnderscoreIsRatedOnTheServer() async throws {
        let s = try serverApp(photos: 2)
        defer { s.remove() }
        let fm = FileManager.default
        let names = try fm.contentsOfDirectory(atPath: s.shoot.path).filter { !$0.hasPrefix(".") }.sorted()
        let stem = try #require(names.first.map { ($0 as NSString).deletingPathExtension })
        for name in names where (name as NSString).deletingPathExtension == stem {
            try fm.moveItem(at: s.shoot.appending(path: name), to: s.shoot.appending(path: "_" + name))
        }
        let window = WindowModel(app: s.app)
        let shoot = try #require(await openShoot(window, s.url()))
        let photo = try #require(shoot.index.photos.first { $0.photo.sidecarName.hasPrefix("_") })
        #expect(photo.photo.sidecarName == "_\(stem).xmp")
        #expect(await window.score(.setRating(Rating(5)!), photo: photo.id))
        await s.app.queue.idle()
        #expect(s.app.unsettled.isEmpty, "saved, not waiting: \(s.app.unsettled)")
        let xmp = try String(contentsOf: s.shoot.appending(path: "_\(stem).xmp"), encoding: .utf8)
        #expect(xmp.contains("Rating=\"5\"") || xmp.contains("<xmp:Rating>5<"), "\(xmp)")
        let after = try fm.contentsOfDirectory(atPath: s.shoot.path)
        #expect(after.filter { $0.hasPrefix(".") }.isEmpty, "no temp file left: \(after)")
        #expect(after.filter { $0.hasSuffix(".xmp") } == ["_\(stem).xmp"])
    }

    @Test @MainActor func aServerFolderOpensAndARatingIsSavedThere() async throws {
        let s = try serverApp()
        defer { s.remove() }
        let window = WindowModel(app: s.app)
        let shoot = try #require(await openShoot(window, s.url()))
        #expect(shoot.index.photos.count == 3 && shoot.volume != nil)
        #expect(shoot.location.kind == .networkShare)
        let photo = try #require(shoot.index.photos.first)
        #expect(await window.score(.setRating(Rating(4)!), photo: photo.id))
        await s.app.queue.idle()
        let xmp = try String(contentsOf: s.shoot.appending(path: photo.photo.sidecarName), encoding: .utf8)
        #expect(xmp.contains("Rating=\"4\"") || xmp.contains("<xmp:Rating>4<"), "\(xmp)")
        // Only the sidecar was added; no temp file left.
        let names = try FileManager.default.contentsOfDirectory(atPath: s.shoot.path)
        #expect(names.filter { $0.hasPrefix(".") }.isEmpty && names.filter { $0.hasSuffix(".xmp") } == [photo.photo.sidecarName])
        #expect(s.app.serverStore.server(s.server.id)?.last?.outcome == .connected)
        #expect(s.app.serverStore.server(s.server.id)?.last?.encrypted == false)
        #expect(s.app.unsettled.isEmpty)
        // Saved with no ID: pinned at its first connection (the test
        // server's is "AAAA…"; the report reaches the list on the main actor).
        for _ in 0 ..< 20 where s.app.serverStore.server(s.server.id)?.serverID == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(s.app.serverStore.server(s.server.id)?.serverID == String(repeating: "41", count: 16))
    }

    /// A card copied to a server: its folder has no photos itself, yet it
    /// can be opened, as one shoot; a rating lands in its camera folder.
    @Test @MainActor func aCardOnTheServerIsOneShoot() async throws {
        let s = try serverApp(photos: 1)
        defer { s.remove() }
        let made = try TestLaunch.makeCard(folderName: "ServerCard-\(s.name)")
        // More than a few other names in DCIM: told apart by one listing.
        for name in ["A", "B", "C", "D"] { try FileManager.default.createDirectory(at: made.appending(path: "DCIM/\(name)"), withIntermediateDirectories: true) }
        try Data("x".utf8).write(to: made.appending(path: "DCIM/notes.txt"))
        try FileManager.default.moveItem(at: made, to: s.shoot.appending(path: "Card"))
        let window = WindowModel(app: s.app)
        let shoot = try #require(await openShoot(window, s.url("scratch/\(s.name)/Card")))
        #expect(shoot.index.photos.count == 5 && shoot.index.card?.folders == ["DCIM/100MSDCF", "DCIM/101MSDCF"])
        #expect(shoot.index.card?.otherFolders == 5)
        #expect(await window.score(.setRating(Rating(4)!), photo: Photo.id(folder: "DCIM/101MSDCF", stem: "DSC00002")))
        await s.app.queue.idle()
        #expect(s.app.unsettled.isEmpty)
        let camera = s.shoot.appending(path: "Card/DCIM")
        #expect(FileManager.default.fileExists(atPath: camera.appending(path: "101MSDCF/DSC00002.xmp").path))
        #expect(!FileManager.default.fileExists(atPath: camera.appending(path: "100MSDCF/DSC00002.xmp").path))
        // Export into any of it is refused.
        for path in ["Card", "Card/DCIM/100MSDCF", "Card/DCIM/Keepers"] {
            window.openExport()
            let page = try #require(window.export)
            page.choose(s.url("scratch/\(s.name)/\(path)"))
            for _ in 0 ..< 500 where page.scanning || page.sidecars == nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(page.sameFolder, "\(path)")
            window.closeExport()
        }
        window.close()
    }

    /// Photos and videos of a card on a server, in the order they were
    /// taken; a video's rating lands beside it.
    @Test @MainActor func aCardWithVideosOnTheServer() async throws {
        let s = try serverApp(photos: 1)
        defer { s.remove() }
        let made = try await TestLaunch.makeMixedCard(folderName: "ServerMixed-\(s.name)")
        try FileManager.default.moveItem(at: made, to: s.shoot.appending(path: "Card"))
        let window = WindowModel(app: s.app)
        let shoot = try #require(await openShoot(window, s.url("scratch/\(s.name)/Card")))
        #expect(shoot.index.photos.map { window.shownName($0.photo) } == ["100/DSC00001", "C0001", "100/DSC00002", "101/DSC00001", "C0004", "101/DSC00002"])
        #expect(await window.score(.setRating(Rating(4)!), photo: Photo.id(folder: "PRIVATE/M4ROOT/CLIP", stem: "C0004")))
        await s.app.queue.idle()
        #expect(s.app.unsettled.isEmpty)
        #expect(FileManager.default.fileExists(atPath: s.shoot.appending(path: "Card/PRIVATE/M4ROOT/CLIP/C0004.xmp").path))
        window.close()
    }

    /// A folder of folders on a server opens with a divider for each; a
    /// rating lands in its own.
    @Test @MainActor func subfoldersOnTheServerAreOneShoot() async throws {
        let s = try serverApp(photos: 1)
        defer { s.remove() }
        let made = try TestLaunch.makeTree(folderName: "ServerTree-\(s.name)")
        try FileManager.default.moveItem(at: made, to: s.shoot.appending(path: "Trip"))
        let window = WindowModel(app: s.app)
        let shoot = try #require(await openShoot(window, s.url("scratch/\(s.name)/Trip")))
        #expect(shoot.index.photos.count == 50 && window.dividers.map(\.id) == ["Day 1", "Day 2/Sunset", "Day 10"])
        #expect(await window.score(.setRating(Rating(4)!), photo: "Day 10/dsc00001"))
        await s.app.queue.idle()
        #expect(s.app.unsettled.isEmpty)
        let trip = s.shoot.appending(path: "Trip")
        #expect(FileManager.default.fileExists(atPath: trip.appending(path: "Day 10/DSC00001.xmp").path))
        #expect(!FileManager.default.fileExists(atPath: trip.appending(path: "Day 1/DSC00001.xmp").path))
        window.close()
    }

    /// Over a server, a save cut short (its temp file left) waits as a
    /// leftover, and Discard removes that temp file and saves the rating; a
    /// sidecar changed elsewhere (here: on the server's own disk) waits too,
    /// and Write Mine writes over it. Nothing else is added or left.
    @Test @MainActor func aLeftoverAndAChangeElsewhereWaitThenSave() async throws {
        let s = try serverApp(photos: 2)
        defer { s.remove() }
        let window = WindowModel(app: s.app)
        let shoot = try #require(await openShoot(window, s.url()))
        let volume = try #require(shoot.volume)
        let first = shoot.index.photos[0], second = shoot.index.photos[1]
        func waiting() async -> [SidecarWriteQueue.Event] { await s.app.queue.snapshot(in: shoot.folder, on: volume) }
        func rating(_ photo: IndexedPhoto) throws -> String {
            try String(contentsOf: s.shoot.appending(path: photo.photo.sidecarName), encoding: .utf8)
        }

        // An earlier save's temp file, as a save cut short leaves it.
        let temp = s.shoot.appending(path: SidecarName.temp(for: first.photo.sidecarName))
        try Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"/>".utf8).write(to: temp)
        #expect(await window.score(.setRating(Rating(3)!), photo: first.id))
        await s.app.queue.idle()
        let leftover = try #require(await waiting().first { if case .leftover = $0.status { true } else { false } })
        #expect(!FileManager.default.fileExists(atPath: s.shoot.appending(path: first.photo.sidecarName).path))
        #expect(await s.app.queue.resolve(leftover.location, .discardLeftover))
        await s.app.queue.idle()
        #expect(!FileManager.default.fileExists(atPath: temp.path))
        let saved = try rating(first)
        #expect(saved.contains("Rating=\"3\"") || saved.contains("<xmp:Rating>3<"), "\(saved)")

        // Saved, then changed on the server behind PhotoX's back.
        #expect(await window.score(.setRating(Rating(2)!), photo: second.id))
        await s.app.queue.idle()
        let sidecar = s.shoot.appending(path: second.photo.sidecarName)
        let mine = try rating(second)
        let elsewhere = mine.replacingOccurrences(of: "Rating=\"2\"", with: "Rating=\"5\"")
            .replacingOccurrences(of: "<xmp:Rating>2<", with: "<xmp:Rating>5<")
        #expect(elsewhere != mine)
        try Data(elsewhere.utf8).write(to: sidecar)
        #expect(await window.score(.setRating(Rating(4)!), photo: second.id))
        await s.app.queue.idle()
        let conflict = try #require(await waiting().first { $0.location.sidecarName == second.photo.sidecarName })
        guard case .changedElsewhere(let onDisk, _) = conflict.status else {
            Issue.record("not noticed: \(conflict.status)")
            return
        }
        #expect(onDisk.rating == "5")
        #expect(try rating(second) == elsewhere, "never written over without asking")
        #expect(await s.app.queue.resolve(conflict.location, .writeMine(onDisk: onDisk)))
        await s.app.queue.idle()
        let now = try rating(second)
        #expect(now.contains("Rating=\"4\"") || now.contains("<xmp:Rating>4<"), "\(now)")
        #expect(await waiting().isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: s.shoot.path)
        #expect(names.filter { $0.hasPrefix(".") }.isEmpty, "\(names)")
        #expect(names.filter { $0.hasSuffix(".xmp") }.sorted() == [first.photo.sidecarName, second.photo.sidecarName].sorted())
    }

    /// Another server answering at the saved address (its ID differs from
    /// the pinned one): nothing is written, and it says why.
    @Test @MainActor func anotherServerAtTheAddressIsNeverWrittenTo() async throws {
        let s = try serverApp()
        defer { s.remove() }
        let window = WindowModel(app: s.app)
        let shoot = try #require(await openShoot(window, s.url()))
        let photo = try #require(shoot.index.photos.first)
        s.app.serverStore.update(s.server.id) { $0.serverID = "00112233445566778899aabbccddeeff" }
        #expect(await window.score(.setRating(Rating(2)!), photo: photo.id))
        await s.app.queue.idle()
        #expect(!FileManager.default.fileExists(atPath: s.shoot.appending(path: photo.photo.sidecarName).path))
        #expect(!s.app.unsettled.isEmpty, "the change waits, visibly")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(s.app.serverStore.server(s.server.id)?.last?.outcome == .notTheSameServer)
    }

    /// The server stops answering (here: its saved port points at nothing):
    /// the rating waits, amber, while PhotoX looks for the server by itself;
    /// once it answers again the rating is saved, with nothing to tap.
    @Test @MainActor func aRatingWaitsForAServerThatStoppedAnsweringThenSavesByItself() async throws {
        let s = try serverApp()
        defer { s.remove() }
        let window = WindowModel(app: s.app)
        let shoot = try #require(await openShoot(window, s.url()))
        let photo = try #require(shoot.index.photos.first)
        let port = s.server.port
        s.app.serverStore.update(s.server.id) { $0.port = 9 }
        #expect(await window.score(.setRating(Rating(4)!), photo: photo.id))
        func until(_ seconds: Int, _ condition: () -> Bool) async {
            for _ in 0 ..< seconds * 20 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        }
        await until(30) { if case .failed? = window.status(photo.id) { true } else { false } }
        #expect(s.app.reconnector.reconnecting(StorageKey(SidecarLocation(folder: shoot.folder, volume: shoot.volume!, sidecarName: photo.photo.sidecarName))))
        #expect(window.unsavedBanner?.state == .waiting, "amber: PhotoX looks for it by itself")
        #expect(window.unsavedBanner?.text.contains("trying again by itself") == true)
        #expect(!FileManager.default.fileExists(atPath: s.shoot.appending(path: photo.photo.sidecarName).path))
        // Back: saved by itself (after the server's pause), nothing tapped.
        s.app.serverStore.update(s.server.id) { $0.port = port }
        await until(40) { s.app.unsettled.isEmpty }
        #expect(s.app.unsettled.isEmpty)
        let xmp = try String(contentsOf: s.shoot.appending(path: photo.photo.sidecarName), encoding: .utf8)
        #expect(xmp.contains("Rating=\"4\"") || xmp.contains("<xmp:Rating>4<"), "\(xmp)")
        #expect(s.app.reconnector.outages.isEmpty)
        #expect(window.unsavedBanner == nil)
    }

    /// A rating that couldn't be saved (another server's ID pinned) waits
    /// in the journal; after a relaunch with the server set right, opening
    /// the folder saves it.
    @Test @MainActor func aWaitingRatingIsSavedAfterARelaunch() async throws {
        let s = try serverApp(dated: true)
        defer { s.remove() }
        let window = WindowModel(app: s.app)
        // Opened with the share typed in capitals; reopened below as listed.
        let typed = SMBLocation(server: s.server.id, share: SMBTestServer.target!.server.share.uppercased(),
                                path: "scratch/\(s.name)").url
        let shoot = try #require(await openShoot(window, typed))
        let photo = try #require(shoot.index.photos.first)
        s.app.serverStore.update(s.server.id) { $0.serverID = "00112233445566778899aabbccddeeff" }
        #expect(await window.score(.setRating(Rating(5)!), photo: photo.id))
        await s.app.queue.idle()
        let sidecar = s.shoot.appending(path: photo.photo.sidecarName)
        #expect(!FileManager.default.fileExists(atPath: sidecar.path))
        // Relaunch: the same journal and list, the pin cleared, the
        // password typed again.
        s.app.serverStore.update(s.server.id) { $0.serverID = nil }
        let passwords = ServerPasswords(keychain: MemoryPasswords())
        try passwords.signedIn(s.server, password: SMBTestServer.target!.password)
        let relaunched = AppModel(journalURL: s.temp.appending(path: "journal.log"), labsURL: nil, cardTestURL: nil,
                                  serversURL: s.temp.appending(path: "servers.json"), passwords: passwords)
        let again = WindowModel(app: relaunched)
        #expect(await openShoot(again, s.url()) != nil)
        await relaunched.queue.idle()
        let xmp = try String(contentsOf: sidecar, encoding: .utf8)
        #expect(xmp.contains("Rating=\"5\"") || xmp.contains("<xmp:Rating>5<"), "\(xmp)")
        #expect(relaunched.unsettled.isEmpty)
    }

    /// Remember Password off, after a relaunch: nothing is sent to the
    /// server; it waits for a sign-in.
    @Test @MainActor func withoutAPasswordTheServerWaitsForASignIn() async throws {
        let s = try serverApp(remembers: false)
        defer { s.remove() }
        // A relaunch: the password typed before is gone.
        let relaunched = AppModel(journalURL: s.temp.appending(path: "journal.log"), labsURL: nil, cardTestURL: nil,
                                  serversURL: s.temp.appending(path: "servers.json"),
                                  passwords: ServerPasswords(keychain: MemoryPasswords()))
        let window = WindowModel(app: relaunched)
        #expect(await openShoot(window, s.url()) == nil)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(relaunched.passwordNeeded.contains(s.server.id))
        #expect(relaunched.servers.needsSignIn(s.server.id))
    }

    /// The same server saved twice is one machine: its folder open through
    /// one entry is refused through the other (two windows would write the
    /// same sidecars); another folder opens. A second window on the same
    /// entry's folder is refused too.
    @Test @MainActor func theSameServerSavedTwiceIsOneFolder() async throws {
        let s = try serverApp(photos: 2)
        defer { s.remove() }
        let t = SMBTestServer.target!
        let other = SavedServer(name: "Same, again", host: t.server.host, port: t.server.port, user: t.server.user,
                                plan: .oneAtATime, indexInFlight: 2)
        try s.app.servers.passwords.signedIn(other, password: t.password)
        s.app.serverStore.save(other)
        let first = WindowModel(app: s.app), second = WindowModel(app: s.app)
        #expect(await openShoot(first, s.url()) != nil)
        let otherURL = SMBLocation(server: other.id, share: t.server.share, path: "scratch/\(s.name)").url
        #expect(await openShoot(second, otherURL) == nil)
        guard case .start(let refused) = second.screen else { Issue.record("not refused"); return }
        #expect(refused?.isEmpty == false)
        // Another folder through the other entry opens.
        let elsewhere = SMBLocation(server: other.id, share: t.server.share, path: "shoot").url
        #expect(await openShoot(second, elsewhere) != nil)
        let third = WindowModel(app: s.app)
        #expect(await openShoot(third, s.url()) == nil)
        guard case .start(let message) = third.screen else { Issue.record("not refused"); return }
        #expect(message?.isEmpty == false)
    }
}

extension SMBServerTests {
    /// A whole export to a saved server in parallel pieces, as its settings
    /// say, with the connection cut partway: every file under a photo's name
    /// is whole, the failure is said, and the next export finishes the rest.
    /// The check afterwards and the next page's reading go through the
    /// server too, with its number of files at a time.
    @Test(.timeLimit(.minutes(2))) @MainActor func anExportInPiecesSurvivesACutConnection() async throws {
        let s = try serverApp(photos: 1)
        defer { s.remove() }
        let t = SMBTestServer.target!, fm = FileManager.default
        let source = fm.temporaryDirectory.appending(path: "ServerPieces-\(s.name)", directoryHint: .isDirectory)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: source) }
        for i in 1 ... 4 {
            for (ext, size) in [("HIF", 700_000 + i), ("ARW", 1_500_000 + i), ("xmp", 60 + i)] {
                try Data((0 ..< size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 8 &+ i) }).write(to: source.appending(path: "DSC0000\(i).\(ext)"))
            }
        }
        let names = try fm.contentsOfDirectory(atPath: source.path).sorted()
        let index = try await Indexer.index(source, using: LocalFileSystem())
        var failures = 0
        for cut in [30_000, 900_000, 2_500_000, 5_000_000, 8_700_000, 50_000_000] {
            let outName = "\(s.name)-cut\(cut)", out = t.root.appending(path: "scratch/\(outName)")
            try fm.createDirectory(at: out, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: out) }
            let proxy = try CuttingProxy(to: t.server.port, cutAfter: cut)
            defer { proxy.stop() }
            let server = SavedServer(name: "Cut", host: "127.0.0.1", port: proxy.port, user: t.server.user,
                                     plan: SMBReadPlan(pieces: 4, pieceSize: 128 << 10), indexInFlight: 3)
            try s.app.servers.passwords.signedIn(server, password: t.password)
            s.app.serverStore.save(server)
            let target = SMBLocation(server: server.id, share: t.server.share, path: "scratch/\(outName)").url
            #expect(s.app.indexInFlight(for: target) == 3 && s.app.exportChunk(for: target) == 4 << 20)
            for attempt in 1 ... 4 {
                let model = ExportModel(folder: source, photos: index.photos, filter: PhotoFilter(), scores: [:], unsaved: [], saving: false,
                                        settings: .init(inFlight: { s.app.indexInFlight(for: $0) }, chunk: { s.app.exportChunk(for: $0) }),
                                        read: s.app.fileSystem, write: s.app.exportFS, photosLibrary: FakePhotos.shared, photosAlbums: FakePhotos.shared,
                                        record: PhotosRecord(url: s.temp.appending(path: "photos.log")))
                model.choose(target)
                let read = ContinuousClock.now
                while model.scanning || model.sidecars == nil || model.isComparing, ContinuousClock.now - read < .seconds(20) { try await Task.sleep(for: .milliseconds(10)) }
                defer { model.close() }
                // The cut can come while the folder is read: said, and tried again.
                guard model.targetProblem == nil else { failures += 1; continue }
                if model.allThere == .yes { break }
                #expect(attempt < 4, "done by the third try (cut after \(cut)): \(model.blocked ?? "")")
                model.askToConfirm()
                model.start(.skip)
                while !model.isDone { try await Task.sleep(for: .milliseconds(10)) }
                guard case .copied(let outcome) = model.run else { Issue.record("not copied"); return }
                #expect(outcome.unconfirmed.isEmpty, "\(outcome.unconfirmed)")
                if outcome.failure != nil { failures += 1 }
                if case .done(let report) = outcome.check { #expect(report.problems.isEmpty && outcome.failure == nil, "\(report)") }
                for name in try fm.contentsOfDirectory(atPath: out.path) where !name.hasPrefix(".") {
                    #expect(try Data(contentsOf: out.appending(path: name)) == Data(contentsOf: source.appending(path: name)), "\(name), cut after \(cut)")
                }
            }
            #expect(try fm.contentsOfDirectory(atPath: out.path).filter { !$0.hasPrefix(".") }.sorted() == names, "cut after \(cut)")
            s.app.serverStore.remove(server.id)
        }
        #expect(failures >= 3, "\(failures): the cuts are felt")
    }

    /// Export into a folder on a saved server (SR18): every file under its
    /// temp name then renamed, the originals' times kept (so the next
    /// export sees the copies as the same), nothing replaced unasked, never
    /// into the photos' own folder.
    @Test @MainActor func exportToAServerFolderFollowsExportsRules() async throws {
        let s = try serverApp(photos: 1)
        defer { s.remove() }
        let source = try TestLaunch.makeSyntheticFolder(count: 2, folderName: "ServerExport-\(s.name)")
        defer { try? FileManager.default.removeItem(at: source) }
        let outName = "\(s.name)-out"
        let out = SMBTestServer.target!.root.appending(path: "scratch/\(outName)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let target = s.url("scratch/\(outName)")
        let local = LocalFileSystem()
        try Data("a sidecar".utf8).write(to: source.appending(path: "DSC00001.xmp"))
        let photos = PhotoGrouping.photos(from: try local.names(in: source).map { try local.fingerprint(of: source.appending(path: $0)) })
        let sidecar = try local.fingerprint(of: source.appending(path: "DSC00001.xmp"))
        let plan = ExportPlan(photos, kind: .both, sidecars: ["dsc00001": sidecar]), files = plan.files
        #expect(files.map(\.name) == ["DSC00001.HIF", "DSC00001.ARW", "DSC00001.xmp", "DSC00002.HIF", "DSC00002.ARW"])
        let read = s.app.fileSystem, write = s.app.exportFS
        /// Reads the target through the server, as the page does, then exports.
        func export(_ choice: ConflictChoice = .skip) async throws -> (TargetCheck, Exporter.Outcome) {
            try await BlockingIO.run {
                Result { () throws(FileSystemError) in
                    let reading = try Exporter.read(target, for: plan.items, using: read)
                    let check = TargetCheck(plan, listing: reading.listing, owners: reading.owners)
                    return (check, Exporter.run(plan, from: source, to: target, check: check, confirmed: check.conflicts, choice: choice,
                                                read: read, write: write))
                }
            }.get()
        }
        let (_, first) = try await export()
        // Checked through the server: all there, and one that isn't is seen.
        #expect(await ExportCheck.run(first.expected, in: target, using: read) == .done({ var r = ExportCheck.Report(); r.checked = 5; return r }()))
        let away = out.appending(path: "DSC00002.ARW"), aside = out.deletingLastPathComponent().appending(path: "away-\(outName)")
        try FileManager.default.moveItem(at: away, to: aside)
        guard case .done(let report) = await ExportCheck.run(first.expected, in: target, using: read) else { Issue.record("not checked"); return }
        #expect(report.missing == ["DSC00002.ARW"] && report.problems.count == 1)
        try FileManager.default.moveItem(at: aside, to: away)
        #expect(first.copied == 5 && first.failure == nil, "\(first)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted() == files.map(\.name).sorted(),
                "the files under their own names, no temp files")
        for file in files {
            #expect(try Data(contentsOf: out.appending(path: file.name)) == Data(contentsOf: source.appending(path: file.name)))
        }
        // Listed through the server: the same files, as the next export sees them.
        let listing = try await BlockingIO.run { Result { () throws(FileSystemError) in try Exporter.read(target, for: [], using: read).listing } }.get()
        for file in files {
            let there = try #require(listing.files.first { $0.name == file.name })
            #expect(TargetCheck.same(there, file.fingerprint), "\(file.name): \(there) vs \(file.fingerprint)")
        }
        // Another sidecar of the same photo: kept unless Replace is chosen.
        let name = "DSC00001.xmp", other = Data("another sidecar".utf8)
        try other.write(to: out.appending(path: name))
        let (_, kept) = try await export()
        #expect(kept.copied == 0 && kept.replaced == 0 && kept.identical == 4 && kept.kept == [name], "\(kept)")
        #expect(try Data(contentsOf: out.appending(path: name)) == other)
        let (_, replaced) = try await export(.replaceChanged)
        #expect(replaced.replaced == 1, "\(replaced)")
        #expect(try Data(contentsOf: out.appending(path: name)) == Data(contentsOf: source.appending(path: name)))
        // Another photo under the name: nothing goes beside it, and Replace
        // All swaps the whole photo, its old sidecar deleted on the server.
        for file in files.prefix(3) { try FileManager.default.removeItem(at: out.appending(path: file.name)) }
        // (Not the fixture's size: without capture times that and the date decide.)
        let another = Data("another photo's image".utf8)
        try another.write(to: out.appending(path: "DSC00001.HIF"))
        try other.write(to: out.appending(path: "DSC00001.ARW.xmp"))
        let (clash, left) = try await export()
        #expect(clash.otherPhotos.map(\.stem) == ["DSC00001"] && left.leftOut == ["DSC00001"] && left.copied == 0 && left.identical == 2, "\(left)")
        #expect(try Data(contentsOf: out.appending(path: "DSC00001.HIF")) == another)
        let (_, swapped) = try await export(.replaceAll)
        #expect(swapped.copied == 3 && swapped.removed == 1 && swapped.failure == nil, "\(swapped)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted() == files.map(\.name).sorted())
        #expect(try Data(contentsOf: out.appending(path: "DSC00001.HIF")) == Data(contentsOf: source.appending(path: "DSC00001.HIF")))
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).allSatisfy { !$0.hasPrefix(".") })
        // Never into the photos' own folder, also through another saved
        // entry for the same server.
        #expect(write.isSameFolder(target, as: target))
        #expect(throws: FileSystemError.self) { try write.withExportFolder(target, from: target) { _ in } }
        // Nor one inside it.
        let inside = target.appending(path: "Selects")
        #expect(write.isFolder(inside, in: target) && write.isFolder(target, in: target) && !write.isSameFolder(inside, as: target))
        #expect(!write.isFolder(target, in: inside) && !write.isFolder(target.deletingLastPathComponent().appending(path: outName + " 2"), in: target))
        #expect(throws: FileSystemError.self) { try write.withExportFolder(inside, from: target) { _ in } }
        let t = SMBTestServer.target!
        let again = SavedServer(name: "Same server", host: t.server.host, port: t.server.port, user: t.server.user)
        s.app.serverStore.save(again)
        let sameViaAgain = SMBLocation(server: again.id, share: t.server.share.uppercased(), path: "scratch/\(outName)").url
        #expect(write.isSameFolder(sameViaAgain, as: target))
        #expect(!write.isSameFolder(SMBLocation(server: again.id, share: t.server.share, path: "scratch").url, as: target))
        // A folder under a photo's name in the target is never replaced.
        let second = "DSC00002.HIF"
        try FileManager.default.removeItem(at: out.appending(path: second))
        try FileManager.default.createDirectory(at: out.appending(path: second), withIntermediateDirectories: false)
        let (_, folderThere) = try await export(.replaceAll)
        #expect(folderThere.copied == 0 && folderThere.replaced == 0 && folderThere.leftOut == ["DSC00002"], "\(folderThere)")
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: out.appending(path: second).path, isDirectory: &isFolder) && isFolder.boolValue)
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).allSatisfy { !$0.hasPrefix(".") }, "no temp left")
    }
}

/// SR10: a share mounted by Files and a saved server's folder.
struct SameFolderBothRoutesTests {
    @Test func filesAndDirectAreTheSameFolderOnlyWhenHostShareAndPathMatch() {
        let place = SMBLocation(server: UUID(), share: "Shoots", path: "2026/12-20 Shoot")
        let mount = "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.smbclientd/abc123"
        func same(_ source: String, _ folder: String, host: String = "nas.local") -> Bool {
            AppFileSystem.sameShare(mountSource: source, mountPoint: mount, folder: folder, host: host, place: place)
        }
        #expect(same("smb://editor@nas.local/Shoots", mount + "/2026/12-20 Shoot"))
        // One inside the other, either way round.
        func inside(_ folder: String, _ which: AppFileSystem.Inside) -> Bool {
            AppFileSystem.sameShare(mountSource: "smb://editor@nas.local/Shoots", mountPoint: mount, folder: folder, host: "nas.local", place: place, orInside: which)
        }
        #expect(inside(mount + "/2026/12-20 Shoot/Selects", .folder) && inside(mount + "/2026/12-20 Shoot", .folder))
        #expect(!inside(mount + "/2026/12-20 Shoot 2", .folder) && !inside(mount + "/2026", .folder) && !inside(mount + "/2026/12-20 Shoot/Selects", .place))
        #expect(inside(mount + "/2026", .place) && inside(mount, .place) && !inside(mount + "/2026/12-20 Shoot/Selects", .neither))
        #expect(same("smb://editor@NAS.local/shoots", mount + "/2026/12-20 shoot/"))
        #expect(!same("smb://editor@nas.local/Shoots", mount + "/2026"))
        #expect(!same("smb://editor@nas.local/Archive", mount + "/2026/12-20 Shoot"))
        #expect(!same("smb://editor@192.168.1.20/Shoots", mount + "/2026/12-20 Shoot"), "another spelling of the host isn't matched")
        #expect(same("smb://editor@192.168.1.20/Shoots", mount + "/2026/12-20 Shoot", host: "192.168.1.20"))
        // Files mounted a folder inside the share.
        #expect(same("smb://editor@nas.local/Shoots/2026", mount + "/12-20 Shoot"))
        #expect(!same("smb://editor@nas.local/Shoots", "/somewhere/else/2026/12-20 Shoot"))
    }
}

extension SMBServerTests {
    /// Remove never throws away a rating the user wasn't asked about: with
    /// ratings waiting it asks (and asks again if more wait by then); it's
    /// refused while a window holds a folder from the server (its shoot, or
    /// Export's target), saying which window; then the server, its password
    /// and its waiting ratings go, and nothing on the server.
    @Test @MainActor func removeAsksBeforeDiscardingWaitingRatings() async throws {
        let s = try serverApp()
        defer { s.remove() }
        let window = WindowModel(app: s.app)
        window.sceneID = "scene-a"
        let other = WindowModel(app: s.app)
        other.sceneID = "scene-b"
        let shoot = try #require(await openShoot(window, s.url()))
        let photo = try #require(shoot.index.photos.first)
        // A rating that can't be saved (another server's ID pinned) waits.
        s.app.serverStore.update(s.server.id) { $0.serverID = "00112233445566778899aabbccddeeff" }
        #expect(await window.score(.setRating(Rating(3)!), photo: photo.id))
        await s.app.queue.idle()
        let waiting = await s.app.foldersWaiting(on: s.server.id)
        #expect(waiting.count == 1)
        // Asked from the shoot's own window: "this window", nothing to show.
        let here = try #require(s.app.removeBlocked(s.server.id, from: window), "a shoot from it is open")
        #expect(here.title == "Can’t Remove “\(s.server.title)”")
        #expect(here.message.contains("“\(s.url().lastPathComponent)”") && here.message.contains("is open in this window"))
        #expect(here.sceneID == nil)
        // The shoot's window exporting to another folder on it: still one
        // use there (the shoot), nothing more counted.
        let elsewhereOnIt = s.url().appending(path: "exports")
        #expect(s.app.claim(elsewhereOnIt, .exportTarget, for: window) == nil)
        #expect(s.app.removeBlocked(s.server.id, from: window) == here)
        // From another window: "another window", and that window to show.
        let elsewhere = try #require(s.app.removeBlocked(s.server.id, from: other))
        #expect(elsewhere.message.contains("is open in another window. Close it there first"))
        #expect(!elsewhere.message.contains("also in use"), "\(elsewhere.message)")
        #expect(elsewhere.sceneID == "scene-a")
        // A third window exporting there: each window counts once.
        let third = WindowModel(app: s.app)
        third.sceneID = "scene-c"
        #expect(s.app.claim(s.url().appending(path: "more"), .exportTarget, for: third) == nil)
        let fromOther = try #require(s.app.removeBlocked(s.server.id, from: other))
        #expect(fromOther.message.hasSuffix("It’s also in use in 1 more window."), "\(fromOther.message)")
        #expect(fromOther.sceneID == "scene-a")
        let fromShoot = try #require(s.app.removeBlocked(s.server.id, from: window))
        #expect(fromShoot.message.contains("is open in this window") && fromShoot.message.hasSuffix("It’s also in use in another window."), "\(fromShoot.message)")
        #expect(fromShoot.sceneID == "scene-c", "Show That Window: the other one")
        s.app.release(.exportTarget, for: third)
        s.app.release(.exportTarget, for: window)
        guard case .refused(let refused) = await s.app.removeServer(s.server.id, confirmed: Set(waiting), from: other) else {
            Issue.record("removed with its shoot open")
            return
        }
        #expect(refused == elsewhere)
        window.close()
        #expect(s.app.removeBlocked(s.server.id, from: other) == nil)
        // A folder on it as another window's export target keeps it too.
        #expect(s.app.claim(s.url(), .exportTarget, for: other) == nil)
        let export = try #require(s.app.removeBlocked(s.server.id, from: window))
        #expect(export.message.contains("Export in another window") && export.sceneID == "scene-b")
        s.app.release(.exportTarget, for: other)
        // Confirmed without that folder: asked again, nothing discarded.
        #expect(await s.app.removeServer(s.server.id, confirmed: [], from: window) == .askAgain(waiting))
        #expect(await s.app.foldersWaiting(on: s.server.id) == waiting)
        #expect(await s.app.removeServer(s.server.id, confirmed: Set(waiting), from: window) == .removed)
        #expect(s.app.serverStore.server(s.server.id) == nil)
        // The discard reaches the app's waiting list through the queue's
        // event stream: soon, not necessarily by now.
        var cleared = false
        for _ in 0 ..< 200 where !cleared {
            cleared = await s.app.foldersWaiting(on: s.server.id).isEmpty
            if !cleared { try await Task.sleep(for: .milliseconds(25)) }
        }
        #expect(cleared, "the discarded ratings no longer wait")
        #expect(try s.app.servers.passwords.password(for: s.server) == nil)
        #expect(!FileManager.default.fileExists(atPath: s.shoot.appending(path: photo.photo.sidecarName).path))
    }
}
