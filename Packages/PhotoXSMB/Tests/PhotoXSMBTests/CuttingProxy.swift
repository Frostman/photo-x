import Darwin
import Foundation
import Synchronization

/// Passes connections on to a server on this machine, and cuts them all at
/// once (`alone`: only the one it happens on) when `cutAfter` bytes have gone
/// to it (once: connections made after that work). Loopback only. Also used by the app's server tests.
final class CuttingProxy: Sendable {
    struct Failed: Error { let what: String }

    private struct State {
        var sockets: [Int32] = []
        var sent = 0
        var cut = false
        var stopped = false
    }

    let port: Int
    private let listener: Int32
    private let target: Int
    private let cutAfter: Int
    private let alone: Bool
    private let state = Mutex(State())

    init(to target: Int, cutAfter: Int, alone: Bool = false) throws {
        self.target = target
        self.cutAfter = cutAfter
        self.alone = alone
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = Self.loopback(0), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 64) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        guard listener >= 0, bound else { throw Failed(what: "listen") }
        self.listener = listener
        port = Int(UInt16(bigEndian: address.sin_port))
        Thread.detachNewThread { [self] in accept() }
    }

    var hasCut: Bool { state.withLock { $0.cut } }

    func stop() {
        state.withLock { s in
            s.stopped = true
            for fd in s.sockets { shutdown(fd, SHUT_RDWR) }
        }
        shutdown(listener, SHUT_RDWR)
        close(listener)
    }

    private static func loopback(_ port: Int) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(port).bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        return a
    }

    private func accept() {
        while true {
            let client = Darwin.accept(listener, nil, nil)
            guard client >= 0 else { return }
            let server = socket(AF_INET, SOCK_STREAM, 0)
            var address = Self.loopback(target), on: Int32 = 1
            for fd in [client, server] { setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) }
            let connected = withUnsafePointer(to: &address) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
            }
            let live = state.withLock { s -> Bool in
                s.sockets += [client, server]
                return connected && !s.stopped
            }
            guard live else {
                shutdown(client, SHUT_RDWR)
                continue
            }
            Thread.detachNewThread { [self] in pump(client, server, counts: true) }
            Thread.detachNewThread { [self] in pump(server, client, counts: false) }
        }
    }

    private func pump(_ from: Int32, _ to: Int32, counts: Bool) {
        var buffer = [UInt8](repeating: 0, count: 32 << 10)
        while true {
            let n = recv(from, &buffer, buffer.count, 0)
            guard n > 0 else { break }
            let cut = state.withLock { s -> Bool in
                guard counts, !s.cut else { return false }
                s.sent += n
                guard s.sent >= cutAfter else { return false }
                s.cut = true
                if alone { return true }
                for fd in s.sockets { shutdown(fd, SHUT_RDWR) }
                s.sockets = []
                return true
            }
            if cut { break }
            var done = 0
            while done < n {
                let put = buffer.withUnsafeBytes { send(to, $0.baseAddress! + done, n - done, 0) }
                guard put > 0 else { break }
                done += put
            }
            if done < n { break }
        }
        shutdown(from, SHUT_RDWR)
        shutdown(to, SHUT_RDWR)
    }
}
