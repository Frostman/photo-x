import Darwin
import Foundation
import Testing
@testable import PhotoXSMB

/// Against a real SMB server, only when one is named: PHOTOX_SMB_TEST is
/// `host:port:share:user:password` of a throwaway test server on this
/// machine (never a NAS with photos on it), PHOTOX_SMB_TEST_ROOT the local
/// folder it serves. The share needs `shoot/` with photos in it and an empty
/// `scratch/`; the test writes only inside `scratch/` and removes what it
/// made.
enum SMBTestServer {
    static var target: (server: SMBServer, password: String, root: URL)? {
        let env = ProcessInfo.processInfo.environment
        guard let spec = env["PHOTOX_SMB_TEST"], let root = env["PHOTOX_SMB_TEST_ROOT"] else { return nil }
        let parts = spec.split(separator: ":", maxSplits: 4).map(String.init)
        guard parts.count == 5, let port = Int(parts[1]) else { return nil }
        let host = parts[0]
        guard host == "127.0.0.1" || host == "localhost" else { return nil }
        return (SMBServer(host: host, port: port, share: parts[2], user: parts[3]), parts[4], URL(filePath: root))
    }
}

/// `just smb-test` starts a test server and says so (PHOTOX_SMB_TEST_REQUIRED):
/// then the server's tests have to run, not skip.
@Test func theTestServerIsNamedWhenRequired() {
    if ProcessInfo.processInfo.environment["PHOTOX_SMB_TEST_REQUIRED"] == "1" {
        #expect(SMBTestServer.target != nil, "PHOTOX_SMB_TEST(_ROOT) missing or not 127.0.0.1")
    }
}

/// One test at a time: they share `scratch/`, and the test server takes
/// only a few connects at once.
@Suite(.serialized, .enabled(if: SMBTestServer.target != nil))
struct SMBServerTests {
    private var t: (server: SMBServer, password: String, root: URL) { SMBTestServer.target! }

    /// A name whose first address never answers still connects through the
    /// next one, as on an IPv6-only mobile network, where iOS makes up a
    /// NAT64 address for an IPv4-only name that only a VPN reaches. The test
    /// resolver (CSMB2TestResolver) gives this name 127.0.0.2 (nobody there:
    /// a connect gets no answer), then 127.0.0.1, where the test server is.
    @Test func aNameWhoseFirstAddressNeverAnswersStillConnects() throws {
        try #require(t.server.host == "127.0.0.1")
        var server = t.server
        server.host = "photox-first-address-never-answers.test"
        let start = ContinuousClock.now
        let info = try SMBConnection(server: server, password: t.password, timeout: 5).connect()
        #expect(info.maxRead > 0)
        // Past the 100 ms delay, nowhere near the 5 s timeout.
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    /// A file kept open: any part of it, up to its end, other calls in
    /// between, and after the connection was made again.
    @Test func aFileKeptOpenReadsAnywhere() throws {
        let connection = SMBConnection(server: t.server, password: t.password, timeout: 5)
        let name = "held-\(UUID().uuidString).MP4", local = t.root.appending(path: "scratch/\(name)")
        let bytes = Data((0 ..< 3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
        try bytes.write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        let reader = SMBFileReader("scratch/\(name)", on: connection)
        #expect(try reader.read(offset: 0, length: 1000) == bytes.prefix(1000))
        #expect(try reader.read(offset: 1_500_000, length: 1_200_000) == bytes[1_500_000 ..< 2_700_000])
        _ = try connection.list("shoot")
        #expect(try reader.read(offset: 2_999_990, length: 100) == bytes.suffix(10))
        #expect(connection.counts.reconnects == 0, "one open file, one connection")
        connection.invalidate()
        #expect(try reader.read(offset: 77, length: 300_000) == bytes[77 ..< 300_077])
        #expect(connection.counts.reconnects == 1)
        reader.close()
        #expect(try reader.read(offset: 5, length: 5) == bytes[5 ..< 10], "opened again")
        // Closed on a connection that may be gone: let go with it.
        connection.invalidate()
        reader.close()
        #expect(try reader.read(offset: 9, length: 5) == bytes[9 ..< 14] && connection.counts.reconnects == 2)
        reader.close()
        #expect(throws: SMBError.self) { try SMBFileReader("scratch/nothing-here.MP4", on: connection).read(offset: 0, length: 5) }
    }

    @Test func listsStatsAndReadsTheSameBytes() throws {
        let connection = SMBConnection(server: t.server, password: t.password, timeout: 5)
        let info = try connection.connect()
        #expect(info.maxRead > 0)
        // The test server (SMB 2.02) has no encryption: signed only.
        #expect(!info.encrypted && info.signing == "HMAC-SHA256" && info.authentication == "NTLM")
        let entries = try connection.list("shoot")
        let local = try FileManager.default.contentsOfDirectory(atPath: t.root.appending(path: "shoot").path)
        #expect(Set(entries.map(\.name)) == Set(local))
        let name = try #require(entries.first { !$0.isDirectory }?.name)
        let bytes = try Data(contentsOf: t.root.appending(path: "shoot/\(name)"))
        #expect(try connection.stat("shoot/\(name)").size == Int64(bytes.count))
        #expect(try connection.read("shoot/\(name)") == bytes)
        #expect(try connection.read("shoot/\(name)", offset: 1000, length: 4096) == bytes[1000 ..< 5096])
        #expect(try connection.read("shoot/\(name)", offset: Int64(bytes.count) - 10, length: 100).count == 10)
        // Up to 1 MB without asking the size first; more, and a sidecar's
        // "up to 16 MB", with it.
        #expect(try connection.read("shoot/\(name)", length: 1 << 20) == bytes.prefix(1 << 20))
        #expect(try connection.read("shoot/\(name)", offset: 1000, length: 300_000) == bytes[1000 ..< 301_000])
        #expect(try connection.read("shoot/\(name)", length: 16 << 20) == bytes)
        do {
            _ = try connection.read("shoot/no-such-file")
            Issue.record("read a missing file")
        } catch {
            #expect(error.code == ENOENT, "\(error) status \(String(error.status, radix: 16)) \(error.message)")
            #expect(!error.disconnected)
        }
        // Still connected after a plain "not found".
        #expect(connection.counts.connects == 1)
    }

    @Test func parallelReadsGiveTheSameBytes() throws {
        let pool = SMBPool(server: t.server, password: t.password, size: 8, timeout: 5)
        defer { pool.disconnect() }
        let local = try FileManager.default.contentsOfDirectory(atPath: t.root.appending(path: "shoot").path)
        // The largest file: several pieces at any of these sizes.
        let name = try #require(local.max { a, b in
            let size = { (n: String) in (try? FileManager.default.attributesOfItem(atPath: t.root.appending(path: "shoot/\(n)").path)[.size] as? Int) ?? 0 }
            return size(a) < size(b)
        })
        let bytes = try Data(contentsOf: t.root.appending(path: "shoot/\(name)"))
        try #require(bytes.count > 1 << 20)
        for plan in [SMBReadPlan.oneAtATime, SMBReadPlan(pieces: 4, pieceSize: 64 * 1024),
                     SMBReadPlan(pieces: 3, pieceSize: 100_000), SMBReadPlan(pieces: 8, pieceSize: 0),
                     SMBReadPlan(pieces: 16, pieceSize: 256 * 1024)] {
            #expect(try pool.read("shoot/\(name)", plan: plan) == bytes, "\(plan.label)")
            #expect(try pool.read("shoot/\(name)", offset: 12_345, length: 700_000, plan: plan) == bytes[12_345 ..< 712_345],
                    "\(plan.label), a range")
            #expect(try pool.read("shoot/\(name)", offset: Int64(bytes.count) - 10, length: 1 << 20, plan: plan).count == 10,
                    "\(plan.label), past the end")
        }
        #expect(throws: SMBError.self) { try pool.read("shoot/no-such-file.ARW", plan: SMBReadPlan(pieces: 4, pieceSize: 0)) }
    }

    /// `connectAll` makes every connection, and eight pieces in flight
    /// keep eight busy (more than a small machine has cores).
    @Test func eightPiecesUseEightConnections() throws {
        let local = try FileManager.default.contentsOfDirectory(atPath: t.root.appending(path: "shoot").path)
        let name = try #require(local.first { $0.hasSuffix(".ARW") })
        let bytes = try Data(contentsOf: t.root.appending(path: "shoot/\(name)"))
        let pool = SMBPool(server: t.server, password: t.password, size: 8, timeout: 5)
        defer { pool.disconnect() }
        pool.connectAll()
        #expect(pool.counts.connects == 8)
        // Every connection busy at once (the test server can't take eight
        // connects at once, so they were made first).
        #expect(try pool.read("shoot/\(name)", plan: SMBReadPlan(pieces: 8, pieceSize: 64 * 1024)) == bytes)
        #expect(pool.counts.connects == 8 && pool.counts.reconnects == 0)
        // A head read under a parallel plan is one plain read.
        let head = try pool.read("shoot/\(name)", length: 4096, plan: SMBReadPlan(pieces: 8, pieceSize: 0))
        #expect(head == bytes.prefix(4096))
    }

    @Test func fittedPiecesAndAKnownSizeReadTheSameBytes() throws {
        let local = try FileManager.default.contentsOfDirectory(atPath: t.root.appending(path: "shoot").path)
        let name = try #require(local.first { $0.hasSuffix(".ARW") })
        let bytes = try Data(contentsOf: t.root.appending(path: "shoot/\(name)"))
        let pool = SMBPool(server: t.server, password: t.password, size: 8, timeout: 5)
        defer { pool.disconnect() }
        pool.connectAll()
        for plan in [SMBReadPlan.fit(8), .fit(3), SMBReadPlan(pieces: 4, pieceSize: 128 * 1024)] {
            #expect(try pool.read("shoot/\(name)", plan: plan) == bytes, "\(plan.label)")
            #expect(try pool.read("shoot/\(name)", plan: plan, size: Int64(bytes.count)) == bytes, "\(plan.label), size known")
        }
        // A size that isn't the file's (it changed since it was listed)
        // fails the read, for the caller to look again; never short bytes.
        #expect(throws: SMBError.self) { try pool.read("shoot/\(name)", plan: .fit(4), size: Int64(bytes.count) + 500_000) }
        do {
            _ = try pool.read("shoot/\(name)", plan: .fit(4), size: 1_000_000)
            Issue.record("read with a stale smaller size")
        } catch {
            #expect(error.message == SMBConnection.sizeChanged)
        }
        #expect(try pool.read("shoot/\(name)", plan: .fit(4), size: Int64(bytes.count)) == bytes)
    }

    @Test func piecesWrittenAtOnceReadBackTheSame() throws {
        let pool = SMBPool(server: t.server, password: t.password, size: 8, timeout: 5)
        defer { pool.disconnect() }
        pool.connectAll()
        let run = "scratch/photox-bench-\(UUID().uuidString.prefix(8).lowercased())"
        try pool.use { try $0.makeFolder(run) }
        let data = Data((0 ..< 2_500_000).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ 7) })
        let plans = [SMBReadPlan(pieces: 8, pieceSize: 64 * 1024), .fit(4), .oneAtATime]
        defer {
            for i in plans.indices { try? pool.use { try $0.removeFile("\(run)/f\(i).bin") } }
            try? pool.use { try $0.removeFolder(run) }
        }
        for (i, plan) in plans.enumerated() {
            try pool.create("\(run)/f\(i).bin", data: data, plan: plan)
            #expect(try pool.read("\(run)/f\(i).bin", plan: .oneAtATime) == data, "\(plan.label)")
            #expect(try pool.use { try $0.stat("\(run)/f\(i).bin") }.size == Int64(data.count))
        }
        // Never over an existing file: it's left as it was.
        let other = Data(repeating: 0xEE, count: data.count)
        #expect(throws: SMBError.self) { try pool.create("\(run)/f0.bin", data: other, plan: .fit(4)) }
        #expect(try pool.read("\(run)/f0.bin", plan: .oneAtATime) == data)
        for i in plans.indices { try pool.use { try $0.removeFile("\(run)/f\(i).bin") } }
        try pool.use { try $0.removeFolder(run) }
        #expect(try pool.use { try $0.list("scratch") }.isEmpty)
    }

    @Test func writesRenamesAndRemovesOnlyInScratch() throws {
        let connection = SMBConnection(server: t.server, password: t.password, timeout: 5)
        let run = "scratch/photox-bench-\(UUID().uuidString.prefix(8).lowercased())"
        try connection.makeFolder(run)
        try connection.makeFolder("\(run)/a")
        let data = Data((0 ..< 1_500_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try connection.create("\(run)/a/.f.tmp", data: data)
        try connection.rename("\(run)/a/.f.tmp", to: "\(run)/a/f.bin")
        #expect(try connection.read("\(run)/a/f.bin") == data)
        do {
            try connection.create("\(run)/a/f.bin", data: data)
            Issue.record("created over an existing file")
        } catch {
            #expect(error.code == EEXIST)
        }
        // Never a folder for a file, never a folder with something in it
        // (this test server would remove it with everything inside).
        #expect(throws: SMBError.self) { try connection.removeFile("\(run)/a") }
        do {
            try connection.removeFolder("\(run)/a")
            Issue.record("removed a folder that isn't empty")
        } catch {
            #expect(error.code == ENOTEMPTY)
            #expect(!error.disconnected)
        }
        #expect(try connection.read("\(run)/a/f.bin") == data)
        #expect(throws: SMBError.self) { try connection.removeFolder("\(run)/a/f.bin") }
        try connection.removeFile("\(run)/a/f.bin")
        try connection.removeFolder("\(run)/a")
        try connection.removeFolder(run)
        #expect(try connection.list("scratch").isEmpty)
    }

    /// A sidecar's save: the temp file renamed over the existing file only
    /// when asked; without, an existing name is EEXIST (not a lost
    /// connection: still the first connect) and nothing changes. A missing
    /// source is refused. (This test server drops the connection when the
    /// first request of a compound fails, where real servers answer "not
    /// found"; either is accepted there.)
    @Test func renameReplacesOnlyWhenAsked() throws {
        let connection = SMBConnection(server: t.server, password: t.password, timeout: 5)
        let run = "scratch/photox-bench-\(UUID().uuidString.prefix(8).lowercased())"
        try connection.makeFolder(run)
        let old = Data("old sidecar".utf8), new = Data("new sidecar, longer than the old one".utf8)
        try connection.create("\(run)/DSC00001.xmp", data: old)
        try connection.create("\(run)/.DSC00001.xmp.photox-next", data: new)
        do {
            try connection.rename("\(run)/.DSC00001.xmp.photox-next", to: "\(run)/DSC00001.xmp")
            Issue.record("renamed over an existing file without replacing")
        } catch {
            #expect(error.code == EEXIST && !error.disconnected, "\(error)")
        }
        #expect(try connection.read("\(run)/DSC00001.xmp") == old)
        #expect(connection.counts.connects == 1)
        try connection.rename("\(run)/.DSC00001.xmp.photox-next", to: "\(run)/DSC00001.xmp", replacing: true)
        #expect(try connection.read("\(run)/DSC00001.xmp") == new)
        #expect(try connection.list(run).map(\.name) == ["DSC00001.xmp"], "the temp file is gone")
        do {
            try connection.rename("\(run)/.missing.xmp.photox-next", to: "\(run)/DSC00001.xmp", replacing: true)
            Issue.record("renamed a missing file")
        } catch {
            #expect(error.code == ENOENT || error.disconnected, "\(error)")
        }
        #expect(try connection.read("\(run)/DSC00001.xmp") == new)
        try connection.removeFile("\(run)/DSC00001.xmp")
        try connection.removeFolder(run)
        #expect(try connection.list("scratch").isEmpty)
    }

    /// Refused; when the server says why (LOGON_FAILURE), not as a lost
    /// connection, since retrying wouldn't help. (The impacket test server
    /// answers a wrong password with a reply libsmb2 can't parse, so there
    /// it's a dropped connection.)
    @Test func aWrongPasswordIsRefused() {
        let connection = SMBConnection(server: t.server, password: "wrong-\(UUID())", timeout: 5)
        do {
            try connection.connect()
            Issue.record("connected with a wrong password")
        } catch {
            if error.status != 0 { #expect(!error.disconnected, "\(error)") }
        }
        #expect(connection.counts.connects == 0)
    }

    @Test func pathsWithAColonOrNULAreRefused() {
        let connection = SMBConnection(server: t.server, password: t.password, timeout: 5)
        #expect(throws: SMBError.self) { try connection.read("shoot/x:stream") }
        #expect(throws: SMBError.self) { try connection.read("shoot/x\0y") }
        #expect(connection.counts.connects == 0)
    }

    /// Listed on a connection of its own to IPC$: the test share is there,
    /// IPC$ itself isn't (not a disk share).
    @Test func listsTheServersShares() throws {
        let (shares, info) = try SMBConnection.shares(of: t.server, password: t.password, timeout: 5)
        #expect(info.authentication == "NTLM")
        let share = try #require(shares.first { $0.name.lowercased() == t.server.share.lowercased() }, "\(shares)")
        #expect(!share.hidden)
        #expect(!shares.contains { $0.name.uppercased() == "IPC$" })
    }

    @Test func invalidateReconnectsAtTheNextCall() throws {
        let connection = SMBConnection(server: t.server, password: t.password, timeout: 5)
        _ = try connection.list("shoot")
        connection.invalidate()
        _ = try connection.list("shoot")
        #expect(connection.counts.connects == 2)
        #expect(connection.counts.reconnects == 1)
    }

    @Test func theServerIDIsTheSameOnEveryConnection() throws {
        let first = try SMBConnection(server: t.server, password: t.password, timeout: 5).connect()
        let again = try SMBConnection(server: t.server, password: t.password, timeout: 5).connect()
        let id = try #require(first.serverGuid)
        #expect(id.count == 32 && id.allSatisfy(\.isHexDigit))
        #expect(again.serverGuid == id)
    }

    /// A file written in order on its own connection, given a modification
    /// time, flushed and closed (export's writer); free space is known.
    @Test func aWriterWritesInOrderAndSetsTheTime() throws {
        let connection = SMBConnection(server: t.server, password: t.password, timeout: 5)
        let path = "scratch/writer-\(UUID().uuidString.prefix(8)).bin"
        defer { try? connection.removeFile(path) }
        let a = Data((0 ..< 300_000).map { UInt8($0 % 251) }), b = Data((0 ..< 70_000).map { UInt8($0 % 13) })
        let writer = try connection.openNew(path)
        try writer.write(a)
        try writer.write(b)
        let when = Date(timeIntervalSince1970: 1_700_000_000.25)
        try writer.finish(modified: when)
        let entry = try connection.stat(path)
        #expect(entry.size == Int64(a.count + b.count))
        #expect(abs(entry.modified.timeIntervalSince(when)) < 1, "\(entry.modified)")
        #expect(try connection.read(path) == a + b)
        #expect(throws: SMBError.self) { _ = try connection.openNew(path) }
        // (Free space isn't asked: the test server drops the connection.)
    }

    /// Export's writer: pieces on several connections while the rest is
    /// still being read, the file's date kept, and the same bytes for every
    /// plan and however the bytes come in.
    @Test(arguments: [SMBReadPlan.oneAtATime, SMBReadPlan(pieces: 16, pieceSize: 512 << 10), SMBReadPlan(pieces: 4, pieceSize: 64 << 10), .fit(4)])
    func aFileIsWrittenInPiecesAsThePlanSays(plan: SMBReadPlan) throws {
        let creator = SMBConnection(server: t.server, password: t.password, timeout: 5)
        let pool = SMBPool(server: t.server, password: t.password, size: plan.pieces, timeout: 5)
        let when = Date(timeIntervalSince1970: 1_700_000_000.25)
        for size in [0, 40, 700_000, 5_000_001] {
            let path = "scratch/pieces-\(UUID().uuidString.prefix(8)).bin"
            defer { try? creator.removeFile(path) }
            let data = Data((0 ..< size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
            let writer = try SMBPiecesWriter(creator: creator, pool: pool, path: path, size: Int64(size), plan: plan)
            var at = 0
            for part in [300_001, 1 << 20, .max] where at < size {
                let end = part == .max ? size : min(size, at + part)
                try writer.write(data[at ..< end])
                at = end
            }
            try writer.finish(modified: when)
            let entry = try creator.stat(path)
            #expect(entry.size == Int64(size) && abs(entry.modified.timeIntervalSince(when)) < 1, "\(plan.label) \(size): \(entry)")
            #expect(try creator.read(path) == data, "\(plan.label) \(size)")
            #expect(throws: SMBError.self) { _ = try SMBPiecesWriter(creator: creator, pool: pool, path: path, size: Int64(size), plan: plan) }
            #expect(try creator.read(path) == data, "never over a file that's there")
        }
    }

    /// Stopped or short: it ends, says so, and never hangs.
    @Test func aPiecesWriterThatCantFinishSaysSo() throws {
        let creator = SMBConnection(server: t.server, password: t.password, timeout: 5)
        let pool = SMBPool(server: t.server, password: t.password, size: 4, timeout: 5)
        let plan = SMBReadPlan(pieces: 4, pieceSize: 64 << 10), run = UUID().uuidString.prefix(8)
        defer { for name in ["a", "b", "c"] { try? creator.removeFile("scratch/\(name)-\(run)") } }
        let stopped = try SMBPiecesWriter(creator: creator, pool: pool, path: "scratch/a-\(run)", size: 1 << 20, plan: plan)
        try stopped.write(Data(count: 300_000))
        stopped.close()
        let short = try SMBPiecesWriter(creator: creator, pool: pool, path: "scratch/b-\(run)", size: 1 << 20, plan: plan)
        try short.write(Data(count: 300_000))
        #expect(throws: SMBError.self) { try short.finish(modified: nil) }
        short.close()
        // No extra connection can be made: the file is written alone, and
        // refused once, they're left alone. Its date is kept as ever.
        let when = Date(timeIntervalSince1970: 1_700_000_000.25)
        let wrong = SMBPool(server: t.server, password: t.password, size: 4, timeout: 5, expectedServerGuid: "another server")
        let data = Data((0 ..< 1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 5) })
        var files = 0
        while files < 3 || wrong.idle > 0, files < 40 {
            files += 1
            let path = "scratch/c-\(run)"
            let alone = try SMBPiecesWriter(creator: creator, pool: wrong, path: path, size: Int64(data.count), plan: plan)
            try alone.write(data)
            try alone.finish(modified: when)
            #expect(try creator.read(path) == data)
            #expect(abs(try creator.stat(path).modified.timeIntervalSince(when)) < 1)
            try creator.removeFile(path)
        }
        #expect(wrong.idle == 0 && wrong.counts.connects == 0, "\(files) \(wrong.idle) \(wrong.counts)")
        // The connection still works afterwards.
        #expect(try creator.list("scratch").contains { $0.name.hasSuffix(run) })
    }

    /// The extra connections get no answer (a server at its limit): no file
    /// waits for them, no worker of a later file is left waiting for one,
    /// and once they've given up the pool goes away without a trace.
    @Test func extraConnectionsWithoutAnAnswerHoldNothingUp() throws {
        // Listens, never accepts: a connect gets through, nothing answers.
        let mute = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(mute) }
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafeMutablePointer(to: &address) { raw in
            raw.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(mute, $0, length) == 0 && listen(mute, 64) == 0 && getsockname(mute, $0, &length) == 0 }
        }
        #expect(bound)
        var server = t.server
        server.port = Int(UInt16(bigEndian: address.sin_port))

        let creator = SMBConnection(server: t.server, password: t.password, timeout: 5)
        let plan = SMBReadPlan(pieces: 4, pieceSize: 64 << 10), run = UUID().uuidString.prefix(8)
        let data = Data((0 ..< 1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 11) })
        var names: [String] = []
        defer { for name in names { try? creator.removeFile(name) } }
        weak var gone: SMBPool?
        do {
            let pool = SMBPool(server: server, password: t.password, size: 4, timeout: 2)
            gone = pool
            let start = ContinuousClock.now
            for i in 0 ..< 6 {
                let name = "scratch/mute-\(i)-\(run)"
                names.append(name)
                let writer = try SMBPiecesWriter(creator: creator, pool: pool, path: name, size: Int64(data.count), plan: plan)
                try writer.write(data)
                try writer.finish(modified: nil)
                #expect(try creator.read(name) == data)
            }
            #expect(ContinuousClock.now - start < .seconds(2), "waited for a connection")
        }
        for _ in 0 ..< 1000 where gone != nil { Thread.sleep(forTimeInterval: 0.01) }
        #expect(gone == nil, "a worker still waits")
    }

    /// The connection is cut at points all through a file, on all of its
    /// connections at once: either the file is whole, or it failed and says
    /// so. Under its temporary name in both cases: the caller renames it only
    /// after `finish`. The next export, on new connections, writes it.
    @Test(.timeLimit(.minutes(2))) func aConnectionCutAnywhereInAFile() throws {
        let direct = SMBConnection(server: t.server, password: t.password, timeout: 5)
        let size = 3_000_001, data = Data((0 ..< size).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ $0 >> 7) })
        let plan = SMBReadPlan(pieces: 4, pieceSize: 128 << 10)
        var whole = 0, failed = 0
        for cut in [500, 4_000, 60_000, 200_000, 700_000, 1_500_000, 2_500_000, 3_000_000, 3_010_000, 9_000_000] {
            let proxy = try CuttingProxy(to: t.server.port, cutAfter: cut)
            defer { proxy.stop() }
            var server = t.server
            server.port = proxy.port
            func connections() -> (SMBConnection, SMBPool) {
                (SMBConnection(server: server, password: t.password, timeout: 3), SMBPool(server: server, password: t.password, size: plan.pieces, timeout: 3))
            }
            let (creator, pool) = connections()
            let path = "scratch/cut-\(UUID().uuidString.prefix(8))"
            defer { try? direct.removeFile(path) }
            do {
                let writer = try SMBPiecesWriter(creator: creator, pool: pool, path: path, size: Int64(size), plan: plan)
                defer { writer.close() }
                var at = 0
                while at < size {
                    try writer.write(data[at ..< min(size, at + 400_000)])
                    at += 400_000
                }
                try writer.finish(modified: nil)
                #expect(try direct.read(path) == data, "finished, so it's whole (cut after \(cut))")
                whole += 1
            } catch {
                failed += 1
                let again = path + "-again", (creator, pool) = connections()
                defer { try? direct.removeFile(again) }
                let writer = try SMBPiecesWriter(creator: creator, pool: pool, path: again, size: Int64(size), plan: plan)
                try writer.write(data)
                try writer.finish(modified: nil)
                #expect(try direct.read(again) == data)
            }
        }
        #expect(failed >= 7 && whole >= 1, "\(failed) failed, \(whole) whole: both ways are tested")
    }

    /// Only one of the extra connections is cut, the file's own never: a
    /// piece it had may be lost, so the file fails, or it's whole.
    @Test(.timeLimit(.minutes(2))) func oneConnectionCutAlone() throws {
        let creator = SMBConnection(server: t.server, password: t.password, timeout: 5)
        let size = 3_000_001, data = Data((0 ..< size).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ $0 >> 8) })
        let plan = SMBReadPlan(pieces: 4, pieceSize: 128 << 10)
        var failed = 0
        for cut in [500, 3_000, 100_000, 800_000, 1_600_000, 2_400_000] {
            let proxy = try CuttingProxy(to: t.server.port, cutAfter: cut, alone: true)
            defer { proxy.stop() }
            var server = t.server
            server.port = proxy.port
            let pool = SMBPool(server: server, password: t.password, size: plan.pieces, timeout: 3)
            var lost = 0
            // Once more on the same connections: the next photo of the export.
            for turn in 0 ..< 2 {
                let path = "scratch/one-\(UUID().uuidString.prefix(8))"
                defer { try? creator.removeFile(path) }
                let writer = try SMBPiecesWriter(creator: creator, pool: pool, path: path, size: Int64(size), plan: plan)
                defer { writer.close() }
                do {
                    var at = 0
                    while at < size {
                        try writer.write(data[at ..< min(size, at + 400_000)])
                        at += 400_000
                    }
                    try writer.finish(modified: nil)
                    #expect(try creator.read(path) == data, "finished, so it's whole (cut after \(cut), \(turn))")
                } catch {
                    lost += 1
                }
            }
            #expect(proxy.hasCut && lost <= 1, "cut after \(cut): \(lost) failed, one at most")
            failed += lost
        }
        #expect(failed >= 1)
    }

    @Test func aServerWithAnotherIDIsRefused() throws {
        let id = try #require(try SMBConnection(server: t.server, password: t.password, timeout: 5).connect().serverGuid)
        let same = SMBConnection(server: t.server, password: t.password, timeout: 5, expectedServerGuid: id)
        #expect(try same.list("shoot").isEmpty == false)
        let another = String(id.reversed())
        let other = SMBConnection(server: t.server, password: t.password, timeout: 5, expectedServerGuid: another)
        do {
            _ = try other.list("shoot")
            Issue.record("listed a server with another ID")
        } catch {
            #expect(error.isNotTheSameServer && !error.disconnected, "\(error)")
        }
        #expect(other.counts.connects == 0)
        // A pool's every connection checks.
        let pool = SMBPool(server: t.server, password: t.password, size: 2, expectedServerGuid: another)
        #expect(throws: SMBError.self) { try pool.read("shoot/DSC00001.HIF", plan: .oneAtATime) }
    }
}
