import Foundation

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
