import Foundation
import Synchronization
import Testing
@testable import PhotoXSMB

/// The parallel writer without a network: whatever happens to a piece, the
/// file is either finished and exactly right, or not finished and said so.
/// It never hangs (the time limits).
@Suite(.timeLimit(.minutes(1)))
struct PiecesWriterTests {
    /// The server's side: what was written where, and what goes wrong.
    final class Disk: Sendable {
        struct State {
            var bytes: [UInt8]
            /// How often each byte was written.
            var times: [Int]
            var pieces = 0
            /// Of those, written by the file's own connection.
            var byCreator = 0
            var finished = 0, closed = 0, workers = 0
            /// Workers with the file open.
            var open = 0
            var openAtTheEnd = false, openedAfterTheEnd = false
        }

        let state: Mutex<State>
        /// The piece (in the order they arrive) that fails, and how.
        let failing: (piece: Int, error: SMBError)?
        /// Workers that can't connect, and those whose open is refused.
        let unreachable: Int, refused: Int
        /// Closing fails for the workers, all their pieces having gone well.
        let closeFails: Bool
        /// Workers that connect only once this lets them.
        let connecting: DispatchSemaphore?
        let slow: Bool

        init(size: Int, failing: (piece: Int, error: SMBError)? = nil, unreachable: Int = 0, refused: Int = 0,
             closeFails: Bool = false, connecting: DispatchSemaphore? = nil, slow: Bool = false) {
            state = Mutex(State(bytes: Array(repeating: 0xEE, count: size), times: Array(repeating: 0, count: size)))
            self.failing = failing
            self.unreachable = unreachable
            self.refused = refused
            self.closeFails = closeFails
            self.connecting = connecting
            self.slow = slow
        }

        func put(_ data: Data, at offset: Int) throws(SMBError) {
            let n = state.withLock { s -> Int in s.pieces += 1; return s.pieces - 1 }
            if slow { Thread.sleep(forTimeInterval: Double.random(in: 0 ... 0.002)) }
            if let failing, failing.piece == n { throw failing.error }
            state.withLock { s in
                for (i, byte) in data.enumerated() {
                    s.bytes[offset + i] = byte
                    s.times[offset + i] += 1
                }
            }
        }

        func send(_ begin: () -> Bool, _ next: () -> SMBPiecesWriter.Piece?) throws(SMBError) {
            let mine = state.withLock { s -> Int in s.workers += 1; return s.workers }
            if mine <= unreachable { throw SMBError(operation: "connect", name: "", code: ECONNREFUSED) }
            connecting?.wait()
            guard begin() else { return }
            if mine <= unreachable + refused { throw SMBError(operation: "write", name: "f", code: EMFILE) }
            state.withLock { s in
                s.open += 1
                if s.finished + s.closed > 0 { s.openedAfterTheEnd = true }
            }
            defer { state.withLock { $0.open -= 1 } }
            var wrote = false
            while let piece = next() {
                try put(piece.data, at: Int(piece.offset))
                wrote = true
            }
            if closeFails, wrote { throw SMBError(operation: "close", name: "f", code: EIO) }
        }

        func end(_ change: (inout State) -> Void) {
            state.withLock { s in
                if s.open > 0 { s.openAtTheEnd = true }
                change(&s)
            }
        }
    }

    struct File: SMBNewFile {
        let disk: Disk
        var finishFails = false
        func write(_ data: Data, at offset: Int64) throws(SMBError) {
            disk.state.withLock { $0.byCreator += 1 }
            try disk.put(data, at: Int(offset))
        }
        func finish(modified: Date?) throws(SMBError) {
            if finishFails { throw SMBError(operation: "flush", name: "f", code: ENOSPC) }
            disk.end { $0.finished += 1 }
        }
        func close() { disk.end { $0.closed += 1 } }
    }

    static func bytes(_ n: Int) -> Data { Data((0 ..< n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8 &+ 1) }) }

    func writer(_ disk: Disk, size: Int, piece: Int, workers: Int, finishFails: Bool = false) -> SMBPiecesWriter {
        SMBPiecesWriter(path: "scratch/f", file: File(disk: disk, finishFails: finishFails), size: Int64(size), pieceSize: piece, workers: workers) {
            begin, next throws(SMBError) in try disk.send(begin, next)
        }
    }

    /// Hands `data` over in parts of `part` bytes, then finishes.
    func write(_ data: Data, with writer: SMBPiecesWriter, part: Int) throws(SMBError) {
        var at = 0
        while at < data.count {
            try writer.write(data[at ..< min(data.count, at + part)])
            at += part
        }
        try writer.finish(modified: nil)
    }

    /// A big file goes in order, so it's never given its size first.
    @Test func bigFilesGoInOrder() {
        let mb: Int64 = 1 << 20
        #expect(SMBPiecesWriter.workers(size: 100 * mb, pieceSize: Int(mb), pieces: 8, idle: 6) == 6)
        #expect(SMBPiecesWriter.workers(size: 3 * mb, pieceSize: Int(mb), pieces: 8, idle: 6) == 3)
        #expect(SMBPiecesWriter.workers(size: SMBPiecesWriter.largestSized, pieceSize: Int(mb), pieces: 8, idle: 6) == 6)
        #expect(SMBPiecesWriter.workers(size: SMBPiecesWriter.largestSized + 1, pieceSize: Int(mb), pieces: 8, idle: 6) == 1)
    }

    /// Every number of pieces at once, sizes around the edges of a piece
    /// and of a round of them, and parts that don't line up with pieces:
    /// each byte is written once, where it belongs, before the finish.
    @Test(arguments: [1, 2, 4, 8, 16])
    func everySizeAndPlanGivesTheSameFile(workers: Int) throws {
        for piece in [1, 7, 64] {
            let round = piece * workers
            for size in Set([0, 1, piece - 1, piece, piece + 1, round - 1, round, round + 1, 3 * round + piece / 2]) where size >= 0 {
                for part in Set([1, 3, piece, 2 * piece + 1, max(1, size)]) {
                    let disk = Disk(size: size, slow: size < 40), data = Self.bytes(size)
                    try write(data, with: writer(disk, size: size, piece: piece, workers: workers), part: part)
                    disk.state.withLock { s in
                        #expect(Data(s.bytes) == data && s.times.allSatisfy { $0 == 1 }, "\(workers) × \(piece), \(size) in parts of \(part)")
                        #expect(s.finished == 1 && !s.openAtTheEnd && !s.openedAfterTheEnd, "no worker has it open at the finish")
                    }
                }
            }
        }
    }

    /// Any one piece fails (a full disk, a lost connection, a refused
    /// write): the error comes out, and the file is never finished.
    @Test(arguments: [ENOSPC, ENOTCONN, EACCES, EIO])
    func aFailureAtAnyPieceIsTheFilesFailure(code: Int32) throws {
        let piece = 8, size = 20 * piece + 3, data = Self.bytes(size)
        for workers in [2, 4, 16] {
            for failing in 0 ... 20 {
                for part in [piece, 5 * piece + 1, size] {
                    let disk = Disk(size: size, failing: (failing, SMBError(operation: "write", name: "f", code: code)), slow: failing % 5 == 0)
                    let writer = writer(disk, size: size, piece: piece, workers: workers)
                    do {
                        try write(data, with: writer, part: part)
                        Issue.record("finished although piece \(failing) failed")
                    } catch {
                        #expect(error.code == code)
                    }
                    // Nothing more goes, and it closes cleanly.
                    #expect(throws: SMBError.self) { try writer.finish(modified: nil) }
                    writer.close()
                    disk.state.withLock { #expect($0.finished == 0 && $0.closed >= 1 && !$0.openAtTheEnd && !$0.openedAfterTheEnd) }
                }
            }
        }
    }

    /// Some of the extra connections can't be made, or may not open the
    /// file (a server that allows few), or none: the file is written all
    /// the same, by the others and by its own connection.
    @Test func theExtraConnectionsOnlyHelp() throws {
        let size = 500, data = Self.bytes(size)
        for unreachable in 0 ... 4 {
            for refused in 0 ... (4 - unreachable) {
                for part in [7, size] {
                    let disk = Disk(size: size, unreachable: unreachable, refused: refused)
                    try write(data, with: writer(disk, size: size, piece: 8, workers: 4), part: part)
                    disk.state.withLock { s in
                        #expect(Data(s.bytes) == data && s.times.allSatisfy { $0 == 1 } && s.finished == 1)
                        if unreachable + refused == 4 { #expect(s.byCreator == s.pieces) }
                    }
                }
            }
        }
        // Its own connection failing then is the file's failure.
        let disk = Disk(size: size, failing: (3, SMBError(operation: "write", name: "f", code: ENOSPC)), unreachable: 4)
        let writer = writer(disk, size: size, piece: 8, workers: 4)
        #expect(throws: SMBError.self) { try write(data, with: writer, part: 50) }
        writer.close()
        disk.state.withLock { #expect($0.finished == 0) }
    }

    /// Extra connections that take forever to be made: nothing waits for
    /// them, not the file, not Stop; and one that makes it afterwards never
    /// opens the file, which has its real name by then.
    @Test func nothingWaitsForASlowConnection() throws {
        let size = 500, data = Self.bytes(size)
        for stops in [false, true] {
            let gate = DispatchSemaphore(value: 0), disk = Disk(size: size, connecting: gate)
            let writer = writer(disk, size: size, piece: 8, workers: 4), start = ContinuousClock.now
            if stops {
                try writer.write(data.prefix(200))
                writer.close()
            } else {
                try write(data, with: writer, part: 100)
            }
            #expect(ContinuousClock.now - start < .seconds(2))
            for _ in 0 ..< 4 { gate.signal() }
            Thread.sleep(forTimeInterval: 0.1)
            disk.state.withLock { s in
                #expect(s.open == 0 && !s.openedAfterTheEnd && s.finished == (stops ? 0 : 1) && s.workers == 4)
                if !stops { #expect(Data(s.bytes) == data) }
            }
        }
    }

    /// Every piece was answered, but a worker's close fails (a server may
    /// say only then that the disk is full): that's the file's failure too.
    @Test func aFailedCloseIsAFailure() throws {
        let disk = Disk(size: 500, closeFails: true), writer = writer(disk, size: 500, piece: 8, workers: 4)
        // With a worker there, the rest is the workers' to write.
        try writer.write(Self.bytes(500).prefix(300))
        for _ in 0 ..< 500 where disk.state.withLock({ $0.open }) == 0 { Thread.sleep(forTimeInterval: 0.01) }
        #expect(throws: SMBError.self) {
            try writer.write(Self.bytes(500).suffix(200))
            try writer.finish(modified: nil)
        }
        writer.close()
        disk.state.withLock { #expect($0.finished == 0) }
    }

    /// The flush or the date fails at the very end: that's the file's failure.
    @Test func aFailedFinishIsAFailure() throws {
        for workers in [1, 4] {
            let disk = Disk(size: 100), writer = writer(disk, size: 100, piece: 8, workers: workers, finishFails: true)
            #expect(throws: SMBError.self) { try write(Self.bytes(100), with: writer, part: 30) }
            writer.close()
            disk.state.withLock { #expect($0.finished == 0 && !$0.openAtTheEnd) }
        }
    }

    /// Stop after any part: it ends at once, nothing is finished, and no
    /// piece lands after it returned.
    @Test func stopAtAnyPoint() throws {
        let piece = 8, parts = 24, data = Self.bytes(piece * parts)
        for workers in [1, 4, 16] {
            for stop in 0 ... parts {
                let disk = Disk(size: data.count, slow: true), writer = writer(disk, size: data.count, piece: piece, workers: workers)
                for i in 0 ..< stop { try writer.write(data[i * piece ..< (i + 1) * piece]) }
                writer.close()
                disk.state.withLock { #expect($0.open == 0) }
                let after = disk.state.withLock { $0.pieces }
                Thread.sleep(forTimeInterval: 0.003)
                disk.state.withLock { #expect($0.pieces == after && $0.finished == 0 && $0.closed >= 1) }
            }
        }
        // Dropped without a word: the same.
        let disk = Disk(size: data.count)
        do { let dropped = writer(disk, size: data.count, piece: piece, workers: 4); try dropped.write(data.prefix(40)) }
        disk.state.withLock { #expect($0.finished == 0 && $0.closed >= 1) }
    }

    /// Fewer or more bytes than the file was said to have (the original
    /// changed while it was read): never finished.
    @Test(arguments: [1, 4])
    func theWrongNumberOfBytesIsNeverAFile(workers: Int) throws {
        for (size, sent) in [(100, 99), (100, 0), (100, 101), (0, 1)] {
            let disk = Disk(size: size + 8), writer = writer(disk, size: size, piece: 8, workers: workers)
            #expect(throws: SMBError.self) { try write(Self.bytes(sent), with: writer, part: 16) }
            writer.close()
            disk.state.withLock { #expect($0.finished == 0) }
        }
    }

    /// A slow server: reading ahead of it stops at a few pieces per
    /// connection, however big the file (a 4K clip mustn't fill the memory).
    @Test func onlyAFewPiecesWaitInMemory() throws {
        let gate = DispatchSemaphore(value: 0), sent = Mutex(0), workers = 4, piece = 10
        let disk = Disk(size: 0)
        let writer = SMBPiecesWriter(path: "f", file: File(disk: disk), size: 10_000, pieceSize: piece, workers: workers) { begin, next throws(SMBError) in
            guard begin() else { return }
            while next() != nil { gate.wait() }
        }
        DispatchQueue.global().async {
            for _ in 0 ..< 1000 {
                do { try writer.write(Data(count: piece)) } catch { return }
                sent.withLock { $0 += 1 }
            }
        }
        Thread.sleep(forTimeInterval: 0.3)
        #expect(sent.withLock { $0 } <= workers * 3, "waits for the server")
        for _ in 0 ..< 2000 { gate.signal() }
        while sent.withLock({ $0 }) < 1000 { Thread.sleep(forTimeInterval: 0.01) }
        writer.close()
    }
}
