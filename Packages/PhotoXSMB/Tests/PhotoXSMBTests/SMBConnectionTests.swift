import CSMB2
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

    @Test func securityHasItsNames() {
        #expect(SMBSessionInfo.cipherName(0x0001, dialect: 0x0311) == "AES-128-CCM")
        #expect(SMBSessionInfo.cipherName(0x0002, dialect: 0x0311) == "AES-128-GCM")
        #expect(SMBSessionInfo.cipherName(0x0004, dialect: 0x0311) == "AES-256-GCM")
        // SMB 3.0 and 3.0.2 don't negotiate one: AES-128-CCM is the only one.
        #expect(SMBSessionInfo.cipherName(0, dialect: 0x0302) == "AES-128-CCM")
        #expect(SMBSessionInfo.signingName(dialect: 0x0210) == "HMAC-SHA256")
        #expect(SMBSessionInfo.signingName(dialect: 0x0300) == "AES-128-CMAC")
        #expect(SMBSessionInfo.authenticationName(Int32(SMB2_SEC_NTLMSSP.rawValue)) == "NTLM")
        #expect(SMBSessionInfo.authenticationName(Int32(SMB2_SEC_KRB5.rawValue)) == "Kerberos")
    }

    @Test func readPlansHaveTheirLabels() {
        #expect(SMBReadPlan.oneAtATime.label == "1 × largest")
        #expect(SMBReadPlan(pieces: 4, pieceSize: 2 << 20).label == "4 × 2 MB")
        #expect(SMBReadPlan(pieces: 8, pieceSize: 512 << 10).label == "8 × 512 KB")
        #expect(SMBReadPlan(pieces: 0, pieceSize: -1) == .oneAtATime)
        #expect(SMBReadPlan.fit(8).label == "8 × fit")
        // Fitted: an even share, rounded up to 64 KB, 256 KB at least, the
        // server's largest at most.
        #expect(SMBReadPlan.fit(8).piece(total: 7_300_000, largest: 8 << 20) == 917_504)
        #expect(SMBReadPlan.fit(8).piece(total: 1_000_000, largest: 8 << 20) == 256 * 1024)
        #expect(SMBReadPlan.fit(2).piece(total: 60_000_000, largest: 8 << 20) == 8 << 20)
        #expect(SMBReadPlan(pieces: 4, pieceSize: 2 << 20).piece(total: 60_000_000, largest: 8 << 20) == 2 << 20)
        #expect(SMBReadPlan.oneAtATime.piece(total: 60_000_000, largest: 8 << 20) == 8 << 20)
    }

    @Test func protectionSaysWhatIsOn() {
        var security = photox_smb2_security(encrypted: 1, signing: 0, cipher: 0x0001, auth: Int32(SMB2_SEC_NTLMSSP.rawValue))
        let sealed = SMBSessionInfo(dialect: 0x0311, maxRead: 1 << 20, maxWrite: 1 << 20, security: security)
        #expect(sealed.encrypted && sealed.cipher == "AES-128-CCM" && sealed.signing == nil)
        #expect(sealed.protection == "encrypted (AES-128-CCM)")
        security = photox_smb2_security(encrypted: 0, signing: 1, cipher: 0x0001, auth: Int32(SMB2_SEC_NTLMSSP.rawValue))
        let signed = SMBSessionInfo(dialect: 0x0311, maxRead: 1 << 20, maxWrite: 1 << 20, security: security)
        #expect(!signed.encrypted && signed.cipher == nil && signed.signing == "AES-128-CMAC")
        #expect(signed.protection == "signed (AES-128-CMAC), not encrypted")
        // Only the share requires it: libsmb2 also keeps signing; encrypted wins.
        security = photox_smb2_security(encrypted: 1, signing: 1, cipher: 0, auth: Int32(SMB2_SEC_NTLMSSP.rawValue))
        let share = SMBSessionInfo(dialect: 0x0300, maxRead: 1 << 20, maxWrite: 1 << 20, security: security)
        #expect(share.encrypted && share.cipher == "AES-128-CCM" && share.signing == nil)
        #expect(share.protection == "encrypted (AES-128-CCM)")
    }

    @Test func theServerIDIsHexAndZerosAreNone() throws {
        #expect(SMBSessionInfo.guidText(Array(0 ..< 16)) == "000102030405060708090a0b0c0d0e0f")
        #expect(SMBSessionInfo.guidText([UInt8](repeating: 0, count: 16)) == nil)
        #expect(SMBSessionInfo.guidText([1, 2, 3]) == nil)
        // Saved info from before the ID decodes without one.
        let old = #"{"dialect":"3.1.1","maxRead":1,"maxWrite":1,"encrypted":true,"authentication":"NTLM"}"#
        #expect(try JSONDecoder().decode(SMBSessionInfo.self, from: Data(old.utf8)).serverGuid == nil)
    }

    /// libsmb2 keeps a file's signed seconds in an unsigned field: a date
    /// before 1970 reads as that date, not as one 585 billion years ahead.
    @Test func aFileFromBefore1970KeepsItsDate() {
        var st = smb2_stat_64()
        st.smb2_mtime = UInt64(bitPattern: -11_644_473_600) // FILETIME 0: 1601
        st.smb2_size = .max
        let entry = SMBConnection.entry("old.xmp", st)
        #expect(entry.modified.timeIntervalSince1970 == -11_644_473_600)
        #expect(entry.size == .max)
    }

    /// A numeric address needs no lookup; a name is looked up within the
    /// connection's time limit.
    @Test func namesAreLookedUpWithinTheTimeLimit() {
        #expect(SMBConnection.resolves("127.0.0.1", within: 1))
        #expect(SMBConnection.resolves("[::1]", within: 1))
        #expect(SMBConnection.resolves("localhost", within: 5))
    }

    @Test func statusesMapToErrnos() {
        #expect(SMBConnection.errno(for: SMBStatus.objectNameNotFound) == ENOENT)
        #expect(SMBConnection.errno(for: SMBStatus.noSuchFile) == ENOENT)
        #expect(SMBConnection.errno(for: SMBStatus.objectNameCollision) == EEXIST)
        #expect(SMBConnection.errno(for: SMBStatus.accessDenied) == EACCES)
        #expect(SMBConnection.errno(for: SMBStatus.logonFailure) == EAUTH)
        // Every sign-in refusal: not retried (a server may block the device).
        for status in SMBStatus.signInRefusals { #expect(SMBConnection.errno(for: status) == EAUTH) }
        #expect(SMBStatus.signInRefusals.count == 12)
        #expect(SMBStatus.name(SMBStatus.accountLockedOut) == "account locked")
        #expect(SMBConnection.errno(for: SMBStatus.directoryNotEmpty) == ENOTEMPTY)
        #expect(SMBConnection.errno(for: 0) == ENOTCONN)
        #expect(SMBConnection.errno(for: 0xC000_9999) == EIO)
    }

    /// Disk shares only, in the server's order; "$" names and the hidden
    /// flag mark hidden ones.
    @Test func sharesAreDiskSharesWithHiddenMarked() {
        let rows: [(String, UInt32, String)] = [
            ("Shoots", UInt32(SMB2_SHARE_TYPE_DISKTREE), "Originals"),
            ("IPC$", UInt32(SMB2_SHARE_TYPE_IPC) | UInt32(SMB2_SHARE_TYPE_HIDDEN), "IPC"),
            ("printer", UInt32(SMB2_SHARE_TYPE_PRINTQ), ""),
            ("ipc$", UInt32(SMB2_SHARE_TYPE_DISKTREE), "marked as a disk share"),
            ("C$", UInt32(SMB2_SHARE_TYPE_DISKTREE) | UInt32(SMB2_SHARE_TYPE_HIDDEN), "Default share"),
            ("backup$", UInt32(SMB2_SHARE_TYPE_DISKTREE), ""),
            ("home", UInt32(SMB2_SHARE_TYPE_DISKTREE) | UInt32(SMB2_SHARE_TYPE_TEMPORARY), ""),
        ]
        var strings: [UnsafeMutablePointer<CChar>] = []
        defer { strings.forEach { free($0) } }
        func c(_ text: String) -> UnsafeMutablePointer<CChar> {
            let copy = strdup(text)!
            strings.append(copy)
            return copy
        }
        var infos = rows.map { smb2_share_info_1(netname: c($0.0), type: $0.1, remark: c($0.2)) }
        let shares = infos.withUnsafeMutableBufferPointer { buffer in
            var reply = smb2_share_enum_reply()
            reply.level = UInt32(SMB2_SHARE_INFO_1.rawValue)
            reply.entries_read = UInt32(buffer.count)
            reply.total_entries = UInt32(buffer.count)
            reply.share_info.info_1 = buffer.baseAddress
            return SMBConnection.diskShares(reply)
        }
        #expect(shares == [SMBShare(name: "Shoots", remark: "Originals"), SMBShare(name: "C$", remark: "Default share", hidden: true),
                           SMBShare(name: "backup$", hidden: true), SMBShare(name: "home")])
    }

    @Test func errorsNameOnlyTheLastComponent() {
        #expect(SMBConnection.lastComponent("Shoots/2026/DSC00001.ARW") == "DSC00001.ARW")
        #expect(SMBConnection.lastComponent("") == "")
        let error = SMBError(operation: "read", name: "DSC00001.ARW", code: ENOENT, status: SMBStatus.objectNameNotFound,
                             disconnected: false, message: "")
        #expect(error.description == "read DSC00001.ARW: not found")
        #expect(!error.timedOut)
    }

    /// A connect that reaches nothing says what its name resolves to, in
    /// the system's order; a typed address is left as it is.
    @Test func aFailedConnectSaysWhatTheNameResolvesTo() {
        let named = Self.failure("localhost")
        #expect(named?.addresses == SMBConnection.addresses(of: "localhost"))
        #expect(named?.addresses.isEmpty == false)
        #expect(named?.description.contains("resolves") == false, "kept out of the description")
        let typed = Self.failure("127.0.0.1")
        #expect(typed?.addresses == [])
        #expect(typed?.resolved == nil)
    }

    /// While one address is still being tried, another refusing at once, or
    /// failing to start at all, doesn't end the connect: it waits for the
    /// first until the timeout (the test resolver's names; 127.0.0.2 never
    /// answers).
    @Test(arguments: ["photox-silent-then-refused.test", "photox-silent-then-unroutable.test"])
    func oneAddressFailingLeavesTheOthersTrying(host: String) {
        let start = ContinuousClock.now
        let error = Self.failure(host, port: 4459, timeout: 2)
        #expect(error?.disconnected == true)
        // The first address timed out: the second's failure didn't end it.
        #expect(error?.message.contains("Timeout expired") == true, "\(String(describing: error?.message))")
        #expect(ContinuousClock.now - start > .seconds(1.5), "\(String(describing: error))")
    }

    private static func failure(_ host: String, port: Int = 1, timeout: Int = 2) -> SMBError? {
        let connection = SMBConnection(server: SMBServer(host: host, port: port, share: "none", user: "nobody"),
                                       password: "x", timeout: timeout)
        do {
            try connection.connect()
            return nil
        } catch {
            return error
        }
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
