import Darwin
import Foundation
import Testing
@testable import PhotoXSMB

/// The parts that need no server. Nothing here reaches the network except
/// one connect to a closed port on this machine.
struct SMBConnectionTests {
    @Test func addressesCarryThePortAndBracketIPv6() {
        #expect(SMBServer(host: "nas.local", share: "photos", user: "u").address == "nas.local:445")
        #expect(SMBServer(host: "192.168.1.20", port: 4450, share: "photos", user: "u").address == "192.168.1.20:4450")
        #expect(SMBServer(host: "fd00::20", share: "photos", user: "u").address == "[fd00::20]:445")
        #expect(SMBServer(host: "[fd00::20]", share: "photos", user: "u").address == "[fd00::20]:445")
    }

    @Test func dialectsHaveTheirNames() {
        #expect(SMBSessionInfo.dialectName(0x0311) == "3.1.1")
        #expect(SMBSessionInfo.dialectName(0x0210) == "2.1")
        #expect(SMBSessionInfo.dialectName(0x0999) == "0x0999")
    }

    @Test func statusesMapToErrnos() {
        #expect(SMBConnection.errno(for: SMBStatus.objectNameNotFound) == ENOENT)
        #expect(SMBConnection.errno(for: SMBStatus.noSuchFile) == ENOENT)
        #expect(SMBConnection.errno(for: SMBStatus.objectNameCollision) == EEXIST)
        #expect(SMBConnection.errno(for: SMBStatus.accessDenied) == EACCES)
        #expect(SMBConnection.errno(for: SMBStatus.logonFailure) == EAUTH)
        #expect(SMBConnection.errno(for: SMBStatus.directoryNotEmpty) == ENOTEMPTY)
        #expect(SMBConnection.errno(for: 0) == ENOTCONN)
        #expect(SMBConnection.errno(for: 0xC000_9999) == EIO)
    }

    @Test func errorsNameOnlyTheLastComponent() {
        #expect(SMBConnection.lastComponent("Shoots/2026/DSC00001.ARW") == "DSC00001.ARW")
        #expect(SMBConnection.lastComponent("") == "")
        let error = SMBError(operation: "read", name: "DSC00001.ARW", code: ENOENT, status: SMBStatus.objectNameNotFound,
                             disconnected: false, message: "")
        #expect(error.description == "read DSC00001.ARW: not found")
        #expect(!error.timedOut)
    }

    /// Nothing listens on port 1 here: the connect fails at once, as a lost
    /// connection, and is counted.
    @Test func aRefusedConnectFailsAsDisconnected() {
        let connection = SMBConnection(server: SMBServer(host: "127.0.0.1", port: 1, share: "none", user: "nobody"),
                                       password: "x", timeout: 2)
        do {
            try connection.connect()
            Issue.record("connected to a closed port")
        } catch {
            #expect(error.disconnected)
            #expect(error.operation == "connect")
        }
        #expect(connection.counts.failures == 1)
        #expect(connection.counts.connects == 0)
        #expect(connection.info == nil)
    }

    @Test func aPoolLendsEachConnectionToOneCallerAtATime() async {
        let pool = SMBPool(server: SMBServer(host: "127.0.0.1", port: 1, share: "none", user: "nobody"), password: "x", size: 3)
        let inUse = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 12 {
                group.addTask {
                    pool.use { _ in
                        inUse.change(+1)
                        usleep(2000)
                        inUse.change(-1)
                    }
                }
            }
        }
        #expect(inUse.peak <= 3)
        #expect(inUse.peak >= 1)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var now = 0
    private(set) var peak = 0
    func change(_ by: Int) {
        lock.withLock {
            now += by
            peak = max(peak, now)
        }
    }
}
