import Foundation

/// Writes a new file as an `SMBReadPlan` says: its pieces travel on several
/// connections at once while more of it is still being read. The file is
/// made, sized, dated, flushed and closed on `creator`, which keeps it open
/// all the while; every piece's write is answered before it's finished.
/// One piece or less, a plan of one, or a big file (`largestSized`): in
/// order, on `creator` alone.
///
/// The extra connections only help. Where one can't be made (a server that
/// allows few), or takes long, nothing waits for it: `creator` writes what
/// nobody else does, as it would alone. One the server
/// refused, or that got no answer twice, isn't tried again for later files.
///
/// The file is only good once `finish` returned: whatever fails, a piece, a
/// connection that had taken one, or the flush, `write` or `finish` throws.
/// The caller writes it under a temporary name and renames it after that.
///
/// Used by one thread: `write` with the file's bytes in order, then
/// `finish` or `close`.
public final class SMBPiecesWriter: @unchecked Sendable {
    typealias Piece = (offset: Int64, data: Data)

    public let path: String
    private let file: any SMBNewFile
    private let size: Int64
    private let pieceSize: Int
    /// nil: written in order.
    private let queue: Queue?
    private var offset: Int64 = 0

    /// Makes `path` (fails if the name exists). `pool`: the connections the
    /// pieces go on, used by nothing else meanwhile.
    public convenience init(creator: SMBConnection, pool: SMBPool, path: String, size: Int64, plan: SMBReadPlan) throws(SMBError) {
        let pieceSize = plan.piece(total: Int(clamping: size), largest: creator.info?.maxWrite ?? 0)
        let workers = Self.workers(size: size, pieceSize: pieceSize, pieces: plan.pieces, idle: pool.idle)
        // Sized first: some servers drop a write past the end.
        let file = try creator.openNew(path, size: workers > 1 ? size : nil)
        self.init(path: path, file: file, size: size, pieceSize: pieceSize, workers: workers) { begin, next throws(SMBError) in
            var connected = false
            _ = try pool.usingIdle(retiring: { !connected }) { connection throws(SMBError) in
                try connection.writeQueued(path, begin: { connected = true; return begin() }, next: next)
            }
        }
    }

    /// The largest file that's given its full size before its pieces go. A
    /// server whose disk is exFAT or FAT writes that many zeros first and
    /// answers only then: for a video of several GB that can take longer
    /// than a reply is waited for.
    static let largestSized: Int64 = 256 << 20

    /// How many connections write a file at once; 1: in order, never sized.
    static func workers(size: Int64, pieceSize: Int, pieces: Int, idle: Int) -> Int {
        guard size <= largestSized else { return 1 }
        return min(pieces, idle, Int(clamping: (size + Int64(pieceSize) - 1) / Int64(max(1, pieceSize))))
    }

    /// `send`: one worker, on a thread of its own. Once connected it calls
    /// `begin` (false: too late, it leaves the file alone), then writes the
    /// pieces `next` hands out until there are none, or throws.
    init(path: String, file: any SMBNewFile, size: Int64, pieceSize: Int, workers: Int,
         send: @escaping @Sendable (_ begin: () -> Bool, _ next: () -> Piece?) throws(SMBError) -> Void) {
        self.path = path
        self.file = file
        self.size = size
        self.pieceSize = max(1, pieceSize)
        guard workers > 1 else {
            queue = nil
            return
        }
        let queue = Queue(room: workers * 2)
        self.queue = queue
        for _ in 0 ..< workers {
            SMBPool.workers.async {
                var began = false, took = false
                var failure: SMBError?
                do throws(SMBError) {
                    try send({
                        began = queue.begin()
                        return began
                    }, {
                        let piece = queue.next()
                        took = took || piece != nil
                        return piece
                    })
                } catch {
                    // Without a piece in hand nothing is lost: the others,
                    // or the creator, write them all.
                    if took { failure = error }
                }
                if began { queue.ended(failure) }
            }
        }
    }

    deinit { close() }

    /// Appends `data`; waits while enough is on its way already.
    public func write(_ data: Data) throws(SMBError) {
        guard offset + Int64(data.count) <= size else { throw wrongLength }
        guard let queue else {
            try file.write(data, at: offset)
            offset += Int64(data.count)
            return
        }
        var start = data.startIndex
        while start < data.endIndex {
            let end = min(data.endIndex, start + pieceSize)
            // No room, and nobody at work: the creator makes some.
            while let piece = try queue.add((offset, data[start ..< end])) { try writeItself(piece, queue) }
            offset += Int64(end - start)
            start = end
        }
    }

    /// Waits for every piece, then sets the modification time (nil: leaves
    /// it), flushes and closes.
    public func finish(modified: Date?) throws(SMBError) {
        if let queue {
            while let piece = try queue.rest() { try writeItself(piece, queue) }
        }
        guard offset == size else { throw wrongLength }
        try file.finish(modified: modified)
    }

    /// Ends it without finishing (the caller removes the file).
    public func close() {
        queue?.cancel()
        file.close()
    }

    private func writeItself(_ piece: Piece, _ queue: Queue) throws(SMBError) {
        do throws(SMBError) {
            try file.write(piece.data, at: piece.offset)
        } catch {
            queue.fail(error)
            throw error
        }
    }

    private var wrongLength: SMBError {
        SMBError(operation: "write", name: SMBConnection.lastComponent(path), code: EIO, message: "the file isn't the size it was said to be")
    }

    /// The pieces waiting to go, at most `room`, and who writes them.
    final class Queue: @unchecked Sendable {
        private let condition = NSCondition()
        private var pieces: [Piece] = []
        private let room: Int
        /// Workers that are connected and may hold the file open.
        private var active = 0
        /// No more pieces are taken, nor the file opened.
        private var over = false
        private var allAdded = false
        private var failure: SMBError?

        init(room: Int) { self.room = room }

        /// A worker is connected: whether it may still open the file.
        func begin() -> Bool {
            condition.withLock {
                guard !over, failure == nil else { return false }
                active += 1
                return true
            }
        }

        /// Adds `piece` and returns nil; or, with no room and no worker at
        /// it, returns one for the caller to write first.
        func add(_ piece: Piece) throws(SMBError) -> Piece? {
            condition.lock()
            defer { condition.unlock() }
            while failure == nil, !over, pieces.count >= room {
                if active == 0 { return pieces.removeFirst() }
                condition.wait()
            }
            if let failure { throw failure }
            guard !over else { throw Self.ended }
            pieces.append(piece)
            condition.broadcast()
            return nil
        }

        /// All were added: the next one no worker is there to write, for the
        /// caller; nil once every piece is written and no worker has the
        /// file open any more (one that hangs is waited for, at most the
        /// connection's timeout).
        func rest() throws(SMBError) -> Piece? {
            condition.lock()
            defer { condition.unlock() }
            if !allAdded {
                allAdded = true
                condition.broadcast()
            }
            while failure == nil {
                if active == 0 {
                    if !pieces.isEmpty { return pieces.removeFirst() }
                    over = true
                    return nil
                }
                condition.wait()
            }
            while active > 0 { condition.wait() }
            throw failure ?? Self.ended
        }

        /// The next piece for a worker; waits for one, nil once there are no more.
        func next() -> Piece? {
            condition.lock()
            defer { condition.unlock() }
            while failure == nil, !over, !allAdded, pieces.isEmpty { condition.wait() }
            guard failure == nil, !over, !pieces.isEmpty else { return nil }
            defer { condition.broadcast() }
            return pieces.removeFirst()
        }

        /// A worker closed the file; `error`: a piece it had taken failed.
        func ended(_ error: SMBError?) {
            condition.withLock {
                active -= 1
                failure = failure ?? error
                condition.broadcast()
            }
        }

        func fail(_ error: SMBError) {
            condition.withLock {
                failure = failure ?? error
                condition.broadcast()
            }
        }

        /// Ends it, and waits until no worker has the file open. One that's
        /// still connecting never opens it.
        func cancel() {
            condition.lock()
            over = true
            pieces = []
            condition.broadcast()
            while active > 0 { condition.wait() }
            condition.unlock()
        }

        private static let ended = SMBError(operation: "write", name: "", code: EIO, message: "the file was closed")
    }
}

/// A new file open for writing, as `SMBPiecesWriter` uses one.
protocol SMBNewFile: Sendable {
    func write(_ data: Data, at offset: Int64) throws(SMBError)
    func finish(modified: Date?) throws(SMBError)
    func close()
}

extension SMBFileWriter: SMBNewFile {}
