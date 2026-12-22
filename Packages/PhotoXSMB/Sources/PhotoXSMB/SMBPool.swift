import Foundation

/// How a whole file is read: one request at a time in the server's largest
/// size, or split into pieces read on several connections at once, so the
/// server works on the next piece while this one travels.
public struct SMBReadPlan: Sendable, Hashable, Codable {
    /// Requests in flight at once, each on its own connection.
    public var pieces: Int
    /// Bytes per piece; 0: the server's largest read.
    public var pieceSize: Int

    public init(pieces: Int, pieceSize: Int) {
        self.pieces = max(1, pieces)
        self.pieceSize = max(0, pieceSize)
    }

    /// What it did before: one request at a time, as large as allowed.
    public static let oneAtATime = SMBReadPlan(pieces: 1, pieceSize: 0)

    /// "1 × largest", "4 × 2 MB".
    public var label: String {
        "\(pieces) × " + (pieceSize == 0 ? "largest" : Self.size(pieceSize))
    }

    static func size(_ bytes: Int) -> String {
        bytes >= 1 << 20 && bytes % (1 << 20) == 0 ? "\(bytes >> 20) MB" : "\(bytes >> 10) KB"
    }
}

/// Where a parallel read's pieces land.
struct SMBReadBuffer: @unchecked Sendable {
    let base: UnsafeMutableRawPointer
}

/// A few connections to one share, so several reads run at once (libsmb2
/// runs one request at a time per connection). `use` waits for a free one.
public final class SMBPool: @unchecked Sendable {
    public let connections: [SMBConnection]
    private let lock = NSLock()
    private var free: [Int]
    private let available: DispatchSemaphore

    public init(server: SMBServer, password: String, size: Int = 4, timeout: Int = 15) {
        let size = max(1, size)
        connections = (0 ..< size).map { _ in SMBConnection(server: server, password: password, timeout: timeout) }
        free = Array(0 ..< size)
        available = DispatchSemaphore(value: size)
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
    /// piece or less is read on one. Don't call it from inside `use`: its
    /// workers wait for free connections too.
    public func read(_ path: String, offset: Int64 = 0, length: Int = .max, plan: SMBReadPlan) throws(SMBError) -> Data {
        let single = { () throws(SMBError) -> Data in
            try self.using { connection throws(SMBError) in try connection.read(path, offset: offset, length: length) }
        }
        guard plan.pieces > 1, connections.count > 1, offset >= 0, length > 0 else { return try single() }
        // A read that fits one piece (a header, a sidecar) goes straight to
        // one connection: no size lookup first.
        let known = connections.lazy.compactMap { $0.info?.maxRead }.first ?? 0
        let piece = plan.pieceSize > 0 ? plan.pieceSize : max(64 * 1024, known)
        if known > 0 || plan.pieceSize > 0, length <= piece { return try single() }
        let (size, largest) = try using { connection throws(SMBError) in
            (try connection.stat(path).size, connection.info?.maxRead ?? 0)
        }
        let total = Int(min(Int64(length), max(0, size - offset)))
        let pieceSize = plan.pieceSize > 0 ? plan.pieceSize : max(64 * 1024, largest)
        guard total > pieceSize else {
            return try using { connection throws(SMBError) in try connection.read(path, offset: offset, length: total) }
        }
        let pieces = Pieces(total: total, piece: pieceSize)
        let workers = min(plan.pieces, pieces.count, connections.count)
        var data = Data(count: total)
        data.withUnsafeMutableBytes { raw in
            let buffer = SMBReadBuffer(base: raw.baseAddress!)
            // Workers of their own (a private concurrent queue may add
            // threads while they wait on the network): concurrentPerform
            // would run no more at once than there are cores.
            let group = DispatchGroup()
            for _ in 0 ..< workers {
                Self.workers.async(group: group) {
                    var took = 0
                    do throws(SMBError) {
                        try self.using { connection throws(SMBError) in
                            try connection.readPieces(path, base: offset, into: buffer,
                                                      next: { defer { took += 1 }; return pieces.next() },
                                                      finished: pieces.finished)
                        }
                    } catch {
                        // One that couldn't connect took no piece: the
                        // others read them. A piece that failed fails it all.
                        if took == 0 { pieces.skip(error) } else { pieces.fail(error) }
                    }
                }
            }
            group.wait()
        }
        if let error = pieces.error { throw error }
        return data
    }

    private static let workers = DispatchQueue(label: "PhotoXSMB.read", qos: .userInitiated, attributes: .concurrent)

    /// Makes every connection now (a benchmark's warm-up, so no timed read
    /// pays for one). Errors are left for the next real call.
    public func connectAll() {
        // One after another: a burst of connects can overrun a small
        // server's queue of pending ones.
        for connection in connections { _ = try? connection.connect() }
    }

    /// `use` with the connection's own error type.
    private func using<T>(_ body: (SMBConnection) throws(SMBError) -> T) throws(SMBError) -> T {
        do {
            return try use { connection in try body(connection) }
        } catch {
            throw error as? SMBError ?? SMBError(operation: "smb", name: "", code: EIO, message: "\(error)")
        }
    }

    /// Hands out a parallel read's pieces in order, and stops at the first
    /// failure.
    private final class Pieces: @unchecked Sendable {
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

        func finished() { lock.withLock { done += 1 } }
        func fail(_ error: SMBError) { lock.withLock { if failure == nil { failure = error } } }
        func skip(_ error: SMBError) { lock.withLock { if skipped == nil { skipped = error } } }
        /// The read's error: a failed piece, or, when pieces are left
        /// because no worker could connect, why.
        var error: SMBError? {
            lock.withLock {
                failure ?? (done < count ? skipped ?? SMBError(operation: "read", name: "", code: EIO, message: "pieces left unread") : nil)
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
