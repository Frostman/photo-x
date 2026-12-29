import Foundation

/// How a whole file is read: one request at a time in the server's largest
/// size, or split into pieces read on several connections at once, so the
/// server works on the next piece while this one travels.
public struct SMBReadPlan: Sendable, Hashable, Codable {
    /// Requests in flight at once, each on its own connection.
    public var pieces: Int
    /// Bytes per piece; 0: the server's largest read.
    public var pieceSize: Int
    /// Pieces sized to the file instead: split evenly over `pieces`
    /// (256 KB at least, the server's largest at most).
    public var fitsFile: Bool

    public init(pieces: Int, pieceSize: Int, fitsFile: Bool = false) {
        self.pieces = max(1, pieces)
        self.pieceSize = fitsFile ? 0 : max(0, pieceSize)
        self.fitsFile = fitsFile
    }

    /// `pieces` pieces, each a share of the file.
    public static func fit(_ pieces: Int) -> SMBReadPlan { SMBReadPlan(pieces: pieces, pieceSize: 0, fitsFile: true) }

    /// What it did before: one request at a time, as large as allowed.
    public static let oneAtATime = SMBReadPlan(pieces: 1, pieceSize: 0)

    /// "1 × largest", "4 × 2 MB".
    public var label: String {
        "\(pieces) × " + (fitsFile ? "fit" : pieceSize == 0 ? "largest" : Self.size(pieceSize))
    }

    /// The smallest piece a fitted plan makes.
    static let smallestFit = 256 * 1024

    /// Bytes per piece for `total` bytes, the server's largest being
    /// `largest` (0: not known yet).
    func piece(total: Int, largest: Int) -> Int {
        let most = max(64 * 1024, largest > 0 ? largest : 1 << 20)
        guard fitsFile else { return pieceSize > 0 ? pieceSize : most }
        let total = min(total, Int(Int32.max))
        let even = (total + pieces - 1) / pieces
        return min(most, max(Self.smallestFit, (even + 0xFFFF) / 0x10000 * 0x10000))
    }

    static func size(_ bytes: Int) -> String {
        bytes >= 1 << 20 && bytes % (1 << 20) == 0 ? "\(bytes >> 20) MB" : "\(bytes >> 10) KB"
    }
}

/// One worker's view of a parallel read's or write's pieces: the next one,
/// one done, whether it checks the size; and how many it took.
final class SMBPieces: @unchecked Sendable {
    private let pieces: SMBPool.Pieces
    private(set) var took = 0
    init(_ pieces: SMBPool.Pieces) { self.pieces = pieces }
    func next() -> Range<Int>? {
        let range = pieces.next()
        if range != nil { took += 1 }
        return range
    }
    func finished() { pieces.finished() }
    func claimCheck() -> Bool { pieces.claimCheck() }
}

/// Where a parallel read's pieces land, or a parallel write's come from.
struct SMBPieceBuffer: @unchecked Sendable {
    let base: UnsafeMutableRawPointer
}

/// A few connections to one share, so several reads run at once (libsmb2
/// runs one request at a time per connection). `use` waits for a free one.
public final class SMBPool: @unchecked Sendable {
    public let connections: [SMBConnection]
    private let lock = NSLock()
    private var free: [Int]
    /// Connections that couldn't be made once (`usingIdle(retiring:)`).
    private var failedOnce: Set<Int> = []
    private let available: DispatchSemaphore

    /// `expectedServerGuid`: every connection refuses a server with another
    /// ID (`SMBConnection.expectedServerGuid`).
    public init(server: SMBServer, password: String, size: Int = 4, timeout: Int = 15, expectedServerGuid: String? = nil) {
        let size = max(1, size)
        connections = (0 ..< size).map { _ in
            SMBConnection(server: server, password: password, timeout: timeout, expectedServerGuid: expectedServerGuid)
        }
        free = Array(0 ..< size)
        // Counted up from 0: a semaphore that goes away below the value it
        // was made with is a crash, and a retired connection never comes back.
        available = DispatchSemaphore(value: 0)
        for _ in 0 ..< size { available.signal() }
    }

    public var server: SMBServer { connections[0].server }

    /// Runs `body` on a free connection (blocking until one is free).
    public func use<T>(_ body: (SMBConnection) throws -> T) rethrows -> T {
        available.wait()
        let index = lock.withLock { free.removeLast() }
        defer {
            lock.withLock { free.append(index) }
            available.signal()
        }
        return try body(connections[index])
    }

    /// Up to `length` bytes from `offset`, like `SMBConnection.read`, read
    /// as `plan` says. Pieces go to up to `plan.pieces` connections (each
    /// opens the file once and reads the pieces it's handed); a file of one
    /// piece or less is read on one. `size`: the file's size when the
    /// caller knows it (no lookup first). One worker checks it on its open
    /// handle, alongside the others' reads: if it's wrong the read fails
    /// (`SMBError.sizeChanged`), and the caller should look again. Don't
    /// call it from inside `use`: its workers wait for free connections too.
    public func read(_ path: String, offset: Int64 = 0, length: Int = .max, plan: SMBReadPlan,
                     size knownSize: Int64? = nil) throws(SMBError) -> Data {
        let single = { (length: Int) throws(SMBError) -> Data in
            try self.using { connection throws(SMBError) in try connection.read(path, offset: offset, length: length) }
        }
        guard plan.pieces > 1, connections.count > 1, offset >= 0, length > 0 else { return try single(length) }
        // A read that fits one piece (a header, a sidecar) goes straight to
        // one connection: no size lookup first.
        let known = connections.lazy.compactMap { $0.info?.maxRead }.first ?? 0
        let smallest = plan.fitsFile ? SMBReadPlan.smallestFit : plan.piece(total: length, largest: known)
        if known > 0 || plan.pieceSize > 0 || plan.fitsFile, length <= smallest { return try single(length) }
        let size: Int64
        if let knownSize {
            size = knownSize
        } else {
            size = try using { connection throws(SMBError) in try connection.stat(path).size }
        }
        let largest = connections.lazy.compactMap { $0.info?.maxRead }.first ?? 0
        let total = Int(min(Int64(length), max(0, size - offset)))
        let pieceSize = plan.piece(total: total, largest: largest)
        // One piece or less: one plain read, which finds the size itself
        // (a size from the caller might be stale).
        guard total > pieceSize else { return try single(knownSize == nil ? total : length) }
        var data = Data(count: total)
        let error = data.withUnsafeMutableBytes { raw -> SMBError? in
            let buffer = SMBPieceBuffer(base: raw.baseAddress!)
            return run(plan: plan, total: total, piece: pieceSize, limit: connections.count) { connection, pieces throws(SMBError) in
                try connection.readPieces(path, base: offset, into: buffer, check: knownSize, pieces: pieces)
            }
        }
        if let error { throw error }
        return data
    }

    /// Writes a new file (fails if the name exists), as `plan` says: made
    /// at its full size on one connection, then its pieces written on up to
    /// `plan.pieces` at once; the creating connection flushes it once at the
    /// end. One piece or less: a
    /// plain `SMBConnection.create`. On failure the file may be left part
    /// written: the caller removes it. Labs' benchmarks only. The creating
    /// connection is one of the pool's, so at most `connections.count - 1`
    /// write at once.
    /// `sizedFirst` false: the file isn't sized first, the pieces extend it
    /// (compared in Labs: sizing first may make a server write zeros).
    public func create(_ path: String, data: Data, plan: SMBReadPlan, sizedFirst: Bool = true) throws(SMBError) {
        let largest = connections.lazy.compactMap { $0.info?.maxWrite }.first ?? 0
        let pieceSize = plan.piece(total: data.count, largest: largest)
        guard plan.pieces > 1, connections.count > 2, data.count > pieceSize else {
            return try using { connection throws(SMBError) in try connection.create(path, data: data) }
        }
        // The new file stays open on one connection while the others write
        // it, so its name can't be swapped for something else meanwhile.
        try using { creator throws(SMBError) in
            try creator.create(path, size: sizedFirst ? data.count : nil) { () -> SMBError? in
                data.withUnsafeBytes { raw -> SMBError? in
                    let buffer = SMBPieceBuffer(base: UnsafeMutableRawPointer(mutating: raw.baseAddress!))
                    return self.run(plan: plan, total: data.count, piece: pieceSize, limit: self.connections.count - 1) {
                        connection, pieces throws(SMBError) in
                        try connection.writePieces(path, from: buffer, pieces: pieces)
                    }
                }
            }
        }
    }

    /// Hands `total` bytes out in `piece`-sized pieces to up to
    /// `plan.pieces` workers, each running `work` on a connection of its
    /// own; the error, if the pieces weren't all done.
    private func run(plan: SMBReadPlan, total: Int, piece: Int, limit: Int,
                     work: @escaping @Sendable (SMBConnection, SMBPieces) throws(SMBError) -> Void) -> SMBError? {
        let pieces = Pieces(total: total, piece: piece)
        let workers = max(1, min(plan.pieces, pieces.count, limit))
        // Workers of their own (a private concurrent queue may add threads
        // while they wait on the network): concurrentPerform would run no
        // more at once than there are cores.
        let group = DispatchGroup()
        for _ in 0 ..< workers {
            Self.workers.async(group: group) {
                let handle = SMBPieces(pieces)
                do throws(SMBError) {
                    try self.using { connection throws(SMBError) in try work(connection, handle) }
                } catch {
                    let took = handle.took
                    // One that couldn't connect took no piece: the others
                    // do them. A piece that failed fails it all.
                    if took == 0 { pieces.skip(error) } else { pieces.fail(error) }
                }
            }
        }
        group.wait()
        return pieces.error
    }

    static let workers = DispatchQueue(label: "PhotoXSMB.pieces", qos: .userInitiated, attributes: .concurrent)

    /// Makes every connection now (a benchmark's warm-up, so no timed read
    /// pays for one). Errors are left for the next real call.
    public func connectAll() {
        // One after another: a burst of connects can overrun a small
        // server's queue of pending ones.
        for connection in connections { _ = try? connection.connect() }
    }

    /// Connections nobody is using, without the retired ones
    /// (`usingIdle(retiring:)`).
    public var idle: Int { lock.withLock { free.count } }

    /// Runs `body` on an idle connection, or returns nil when there's none:
    /// it never waits for one. A connection that fails while `retiring` says
    /// so (it couldn't be made) isn't used again: at once when the server
    /// refused it (one refused sign-in after another can lock an account),
    /// the second time when it got no answer (each try can take many
    /// seconds, but once may only be a burst of them overrunning the server).
    /// Nothing may `use` the pool then: with all of them retired it would
    /// wait forever.
    func usingIdle<T>(retiring: () -> Bool, _ body: (SMBConnection) throws(SMBError) -> T) throws(SMBError) -> T? {
        guard available.wait(timeout: .now()) == .success else { return nil }
        let index = lock.withLock { free.removeLast() }
        do throws(SMBError) {
            let result = try body(connections[index])
            giveBack(index)
            return result
        } catch {
            let retired = retiring() && (!error.disconnected || !lock.withLock { failedOnce.insert(index).inserted })
            if !retired { giveBack(index) }
            throw error
        }
    }

    private func giveBack(_ index: Int) {
        lock.withLock { free.append(index) }
        available.signal()
    }

    /// `use` with the connection's own error type.
    func using<T>(_ body: (SMBConnection) throws(SMBError) -> T) throws(SMBError) -> T {
        do {
            return try use { connection in try body(connection) }
        } catch {
            throw error as? SMBError ?? SMBError(operation: "smb", name: "", code: EIO, message: "\(error)")
        }
    }

    /// Hands out a parallel read's or write's pieces in order, and stops at
    /// the first failure.
    final class Pieces: @unchecked Sendable {
        let total: Int, piece: Int, count: Int
        private let lock = NSLock()
        private var given = 0, done = 0
        private var failure: SMBError?, skipped: SMBError?

        init(total: Int, piece: Int) {
            self.total = total
            self.piece = piece
            count = (total + piece - 1) / piece
        }

        func next() -> Range<Int>? {
            lock.withLock {
                guard failure == nil, given < count else { return nil }
                defer { given += 1 }
                return given * piece ..< min(total, (given + 1) * piece)
            }
        }

        private var checked = false

        func finished() { lock.withLock { done += 1 } }
        /// True for the first worker that asks: it checks the size.
        func claimCheck() -> Bool { lock.withLock { defer { checked = true }; return !checked } }
        func fail(_ error: SMBError) { lock.withLock { if failure == nil { failure = error } } }
        func skip(_ error: SMBError) { lock.withLock { if skipped == nil { skipped = error } } }
        /// The read's error: a failed piece, or, when pieces are left
        /// because no worker could connect, why.
        var error: SMBError? {
            lock.withLock {
                failure ?? (done < count ? skipped ?? SMBError(operation: "smb", name: "", code: EIO, message: "pieces left undone") : nil)
            }
        }
    }

    /// Every connection is made again at its next call (back from the
    /// background).
    public func invalidate() {
        for connection in connections { connection.invalidate() }
    }

    public func disconnect() {
        for connection in connections { connection.disconnect() }
    }

    /// All connections' counts added up.
    public var counts: SMBConnection.Counts {
        connections.reduce(into: SMBConnection.Counts()) { sum, connection in
            let c = connection.counts
            sum.connects += c.connects
            sum.reconnects += c.reconnects
            sum.failures += c.failures
            sum.timeouts += c.timeouts
        }
    }
}
