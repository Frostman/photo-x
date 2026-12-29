import CSMB2
import Darwin
import Foundation

/// A share on an SMB server, without the password (that's never stored
/// with it, logged or written anywhere by this package).
public struct SMBServer: Sendable, Hashable, Codable {
    /// Host name or IP address, as typed.
    public var host: String
    public var port: Int
    public var share: String
    public var user: String
    /// Usually empty (the server's own accounts).
    public var domain: String

    public init(host: String, port: Int = 445, share: String, user: String, domain: String = "") {
        self.host = host
        self.port = port
        self.share = share
        self.user = user
        self.domain = domain
    }

    /// `host:port` for libsmb2 (IPv6 addresses in brackets).
    var address: String {
        let host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(host):\(port)"
    }
}

/// What the server agreed to on connect.
public struct SMBSessionInfo: Sendable, Equatable, Codable {
    /// "2.02", "2.1", "3.0", "3.0.2", "3.1.1".
    public var dialect: String
    /// Largest single read and write the server allows, in bytes.
    public var maxRead: Int
    public var maxWrite: Int
    /// Everything after logging in travels encrypted (SMB 3). libsmb2 turns
    /// it on when the server or the share requires it, and only then.
    public var encrypted: Bool
    /// The cipher when encrypted: "AES-128-CCM" (the only one this build of
    /// libsmb2 offers; it has no AES-GCM without OpenSSL).
    public var cipher: String?
    /// How messages are signed: "HMAC-SHA256" (SMB 2), "AES-128-CMAC"
    /// (SMB 3). Nil when encrypted (encryption covers it) or unsigned.
    public var signing: String?
    /// "NTLM" (this build of libsmb2 has no Kerberos).
    public var authentication: String
    /// The server's ID from negotiate (ServerGuid), its raw 16 bytes as 32
    /// lowercase hex digits (wire order, not Windows' GUID text). Nil when
    /// the server sends zeros. Whether it survives a restart or a rename
    /// depends on the server: some build it from their own name (then it's
    /// not unique either). Identifies the server, so it's never logged or
    /// written to a report (the app shows it only on the server's page).
    public var serverGuid: String?

    public init(dialect: String, maxRead: Int, maxWrite: Int, encrypted: Bool = false, cipher: String? = nil,
                signing: String? = nil, authentication: String = "NTLM", serverGuid: String? = nil) {
        self.dialect = dialect
        self.maxRead = maxRead
        self.maxWrite = maxWrite
        self.encrypted = encrypted
        self.cipher = cipher
        self.signing = signing
        self.authentication = authentication
        self.serverGuid = serverGuid
    }

    /// How the session is protected, for a status line: "encrypted
    /// (AES-128-CCM)", "signed (AES-128-CMAC), not encrypted".
    public var protection: String {
        if encrypted { return "encrypted (\(cipher ?? "?"))" }
        if let signing { return "signed (\(signing)), not encrypted" }
        return "not signed, not encrypted"
    }

    /// Reads the security state of a connected context.
    init(dialect value: UInt16, maxRead: Int, maxWrite: Int, security: photox_smb2_security, guid: [UInt8] = []) {
        self.init(dialect: Self.dialectName(value), maxRead: maxRead, maxWrite: maxWrite,
                  encrypted: security.encrypted != 0,
                  cipher: security.encrypted != 0 ? Self.cipherName(security.cipher, dialect: value) : nil,
                  signing: security.encrypted == 0 && security.signing != 0 ? Self.signingName(dialect: value) : nil,
                  authentication: Self.authenticationName(security.auth), serverGuid: Self.guidText(guid))
    }

    /// 16 bytes as 32 lowercase hex digits; nil for anything else or all zeros.
    static func guidText(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 16, bytes.contains(where: { $0 != 0 }) else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// SMB 3.0 and 3.0.2 have one cipher, AES-128-CCM, and don't name it;
    /// 3.1.1 negotiates one.
    static func cipherName(_ value: UInt16, dialect: UInt16) -> String {
        switch value {
        case 0x0001: "AES-128-CCM"
        case 0x0002: "AES-128-GCM"
        case 0x0004: "AES-256-GCM"
        case 0 where dialect < 0x0311: "AES-128-CCM"
        default: String(format: "0x%04x", value)
        }
    }

    /// libsmb2 signs with HMAC-SHA256 up to SMB 2.1 and AES-128-CMAC from 3.0.
    static func signingName(dialect: UInt16) -> String {
        dialect > 0x0210 ? "AES-128-CMAC" : "HMAC-SHA256"
    }

    static func authenticationName(_ value: Int32) -> String {
        switch value {
        case Int32(SMB2_SEC_KRB5.rawValue), Int32(SMB2_SEC_IAKERB.rawValue): "Kerberos"
        default: "NTLM"
        }
    }

    static func dialectName(_ value: UInt16) -> String {
        switch value {
        case 0x0202: "2.02"
        case 0x0210: "2.1"
        case 0x0300: "3.0"
        case 0x0302: "3.0.2"
        case 0x0311: "3.1.1"
        default: String(format: "0x%04x", value)
        }
    }
}

/// An entry in a folder listing, or a `stat`.
public struct SMBEntry: Sendable, Equatable {
    public var name: String
    public var isDirectory: Bool
    public var size: Int64
    public var modified: Date

    public init(name: String, isDirectory: Bool, size: Int64, modified: Date) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
    }
}

/// A shared folder a server offers (its disk shares only: not printers,
/// IPC$ or other devices).
public struct SMBShare: Sendable, Equatable, Hashable {
    public var name: String
    /// The server's description of it ("" when none).
    public var remark: String
    /// Marked hidden, or a name ending in "$" (admin shares such as C$):
    /// Files doesn't list them; they still open by name.
    public var hidden: Bool

    public init(name: String, remark: String = "", hidden: Bool = false) {
        self.name = name
        self.remark = remark
        self.hidden = hidden
    }
}

/// A failed SMB call. `message` is libsmb2's own text and may contain a
/// path: fine on screen, never logged.
public struct SMBError: Error, Sendable, Equatable, CustomStringConvertible {
    public var operation: String
    /// The last path component only.
    public var name: String
    /// POSIX errno, as libsmb2 maps it.
    public var code: Int32
    /// The server's NTSTATUS, when the server answered (0: none).
    public var status: UInt32
    /// The connection was lost (or never made): the next call reconnects.
    public var disconnected: Bool
    public var message: String
    /// A connect that couldn't reach the server: what its host name resolves
    /// to, in the system's order (on screen only: not in `description`).
    public var addresses: [String]

    public init(operation: String, name: String, code: Int32, status: UInt32 = 0, disconnected: Bool = false, message: String = "",
                addresses: [String] = []) {
        self.operation = operation
        self.name = name
        self.code = code
        self.status = status
        self.disconnected = disconnected
        self.message = message
        self.addresses = addresses
    }

    public var description: String {
        var text = "\(operation) \(name): \(SMBStatus.name(status) ?? String(cString: strerror(code)))"
        if disconnected { text += " (connection lost)" }
        return text
    }

    /// "64:ff9b::c0a8:114, 192.168.1.20": what the host name resolves to,
    /// nil when there's nothing to add to the address the user typed.
    public var resolved: String? {
        addresses.isEmpty ? nil : addresses.joined(separator: ", ")
    }

    public var timedOut: Bool { code == ETIMEDOUT || status == SMBStatus.ioTimeout }
    /// The connection was refused because another server answers at the
    /// address (`SMBConnection.expectedServerGuid`).
    public var isNotTheSameServer: Bool { operation == "connect" && code == ENODEV && message == SMBConnection.notTheSameServer }
}

/// The NTSTATUS values PhotoX tells apart.
public enum SMBStatus {
    public static let noSuchFile: UInt32 = 0xC000_000F
    public static let accessDenied: UInt32 = 0xC000_0022
    public static let objectNameNotFound: UInt32 = 0xC000_0034
    public static let objectNameCollision: UInt32 = 0xC000_0035
    public static let objectPathNotFound: UInt32 = 0xC000_003A
    public static let sharingViolation: UInt32 = 0xC000_0043
    public static let logonFailure: UInt32 = 0xC000_006D
    /// What most servers fold into `logonFailure`; some send it as is.
    public static let noSuchUser: UInt32 = 0xC000_0064
    public static let wrongPassword: UInt32 = 0xC000_006A
    /// Other sign-in refusals: trying again won't help (and a server may
    /// block the device after a few), the user has to act.
    public static let accountRestriction: UInt32 = 0xC000_006E
    public static let invalidLogonHours: UInt32 = 0xC000_006F
    public static let invalidWorkstation: UInt32 = 0xC000_0070
    public static let passwordExpired: UInt32 = 0xC000_0071
    public static let accountDisabled: UInt32 = 0xC000_0072
    public static let logonTypeNotGranted: UInt32 = 0xC000_015B
    public static let accountExpired: UInt32 = 0xC000_0193
    public static let passwordMustChange: UInt32 = 0xC000_0224
    public static let accountLockedOut: UInt32 = 0xC000_0234
    public static let signInRefusals: Set<UInt32> = [logonFailure, noSuchUser, wrongPassword, accountRestriction,
                                                     invalidLogonHours, invalidWorkstation, passwordExpired, accountDisabled,
                                                     logonTypeNotGranted, accountExpired, passwordMustChange, accountLockedOut]
    public static let badNetworkName: UInt32 = 0xC000_00CC
    public static let ioTimeout: UInt32 = 0xC000_00B5
    public static let diskFull: UInt32 = 0xC000_007F
    public static let directoryNotEmpty: UInt32 = 0xC000_0101

    public static func name(_ status: UInt32) -> String? {
        switch status {
        case 0: nil
        case accessDenied: "access denied"
        case noSuchFile, objectNameNotFound, objectPathNotFound: "not found"
        case objectNameCollision: "already exists"
        case sharingViolation: "in use"
        case logonFailure, noSuchUser, wrongPassword: "wrong user name or password"
        case accountLockedOut: "account locked"
        case accountDisabled: "account disabled"
        case accountExpired: "account expired"
        case passwordExpired, passwordMustChange: "password expired"
        case accountRestriction, invalidLogonHours, invalidWorkstation, logonTypeNotGranted: "sign-in not allowed"
        case badNetworkName: "no such share"
        case ioTimeout: "timed out"
        case diskFull: "disk full"
        case directoryNotEmpty: "folder not empty"
        default: String(format: "NTSTATUS 0x%08X", status)
        }
    }
}

/// One connection to one share: a libsmb2 context driven by one serial
/// queue, one request at a time, with libsmb2's blocking calls. Call it off
/// the main thread. Several connections run side by side (`SMBPool`).
///
/// It never retries a failed call. When the connection is lost, a call
/// times out, or after `invalidate()` (back from the background, where iOS
/// may have taken the socket), the next call makes a new connection and
/// counts a reconnect. A write that failed that way may or may not have
/// happened on the server (a failed `create` can leave a partial file).
///
/// Bounds: every request waits at most `timeout` seconds; so does looking
/// up the server's name when connecting (asked first, bounded, before
/// libsmb2's own unbounded lookup, which then finds it in the system's cache).
public final class SMBConnection: @unchecked Sendable {
    public let server: SMBServer
    private let password: String
    /// Seconds before a request that gets no reply fails (whole seconds,
    /// at least 1).
    public let timeout: Int
    /// The server ID (`SMBSessionInfo.serverGuid`) this connection must
    /// find; nil: any. A connection, or a reconnect, to a server with
    /// another ID is refused (`notTheSameServer`) before any request.
    public let expectedServerGuid: String?

    private let queue = DispatchQueue(label: "photox.smb.connection")
    /// Only on `queue`.
    private var context: OpaquePointer?
    /// Bumped with every new context (only on `queue`): a file opened on an
    /// older one is gone with it.
    fileprivate var contextNumber = 0
    private var connectedOnce = false

    // Read from any thread (never waiting behind a call in progress).
    private let lock = NSLock()
    private var stale = false
    private var _info: SMBSessionInfo?
    private var _counts = Counts()

    public struct Counts: Sendable, Equatable {
        public var connects = 0
        /// Connections made again after one was lost, timed out or dropped.
        public var reconnects = 0
        public var failures = 0
        public var timeouts = 0
    }

    public init(server: SMBServer, password: String, timeout: Int = 15, expectedServerGuid: String? = nil) {
        self.server = server
        self.password = password
        self.timeout = max(1, timeout)
        self.expectedServerGuid = expectedServerGuid
        _ = Self.ignoreSIGPIPE
    }

    /// The message of a refused connection to another server.
    public static let notTheSameServer = "another server answers at this address (its ID differs)"

    deinit {
        if let context { smb2_destroy_context(context) }
    }

    /// libsmb2 writes to its socket with plain `writev`: a reset connection
    /// would raise SIGPIPE and end the app. Ignored once for the whole
    /// process (the iOS app uses no pipes that rely on it; check this before
    /// a Mac app that spawns processes uses it); each socket also gets
    /// SO_NOSIGPIPE once connected.
    private static let ignoreSIGPIPE: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    public var info: SMBSessionInfo? { lock.withLock { _info } }
    public var counts: Counts { lock.withLock { _counts } }

    /// Drops the connection at the next call (the app came back from the
    /// background: its socket may be gone). Doesn't wait for a call in
    /// progress.
    public func invalidate() {
        lock.withLock { stale = true }
    }

    /// Connects now if not connected, and says what the server agreed to.
    @discardableResult
    public func connect() throws(SMBError) -> SMBSessionInfo {
        try run("connect", "") { _ throws(SMBError) in }
        return info ?? SMBSessionInfo(dialect: "?", maxRead: 0, maxWrite: 0, authentication: "?")
    }

    /// Ends the session (waits for a call in progress).
    public func disconnect() {
        queue.sync {
            if let context {
                smb2_disconnect_share(context)
                smb2_destroy_context(context)
            }
            context = nil
            connectedOnce = false
        }
    }

    // MARK: Shares

    /// The server's shares, asked on a short-lived connection of its own to
    /// the server's IPC$ share (srvsvc NetrShareEnum, level 1), closed again
    /// before this returns. Also says what that connection agreed to. Some
    /// servers refuse to list (access denied): open a share by name then.
    /// That refusal isn't a lost connection (`disconnected` false; its
    /// `message` is libsmb2's reason).
    public static func shares(of server: SMBServer, password: String,
                              timeout: Int = 15) throws(SMBError) -> (shares: [SMBShare], info: SMBSessionInfo) {
        var ipc = server
        ipc.share = "IPC$"
        let connection = SMBConnection(server: ipc, password: password, timeout: timeout)
        defer { connection.disconnect() }
        let info = try connection.connect()
        let shares = try connection.run("shares", "") { context throws(SMBError) -> [SMBShare] in
            guard let reply = smb2_share_enum_sync(context, SMB2_SHARE_INFO_1) else {
                // A lost connection or a timeout, as any call; otherwise the
                // server answered but wouldn't list (libsmb2 keeps its reason
                // as text only, with no status): not a lost connection.
                let status = UInt32(bitPattern: smb2_get_nterror(context))
                if smb2_get_fd(context) < 0 || status == SMBStatus.ioTimeout {
                    throw connection.capture("list shares", "IPC$", context)
                }
                let message = smb2_get_error(context).map { String(cString: $0) } ?? ""
                throw SMBError(operation: "list shares", name: "IPC$", code: status == 0 ? EIO : Self.errno(for: status),
                               status: status, message: message)
            }
            defer { smb2_free_data(context, UnsafeMutableRawPointer(reply)) }
            return Self.diskShares(reply.pointee)
        }
        return (shares, info)
    }

    /// The disk shares in a level-1 reply, in the server's order.
    static func diskShares(_ reply: smb2_share_enum_reply) -> [SMBShare] {
        guard reply.level == UInt32(SMB2_SHARE_INFO_1.rawValue), let infos = reply.share_info.info_1 else { return [] }
        var shares: [SMBShare] = []
        for i in 0 ..< Int(reply.entries_read) {
            let info = infos[i]
            guard info.type & 3 == UInt32(SMB2_SHARE_TYPE_DISKTREE), let netname = info.netname else { continue }
            let name = String(cString: netname)
            // IPC$ by name too: not every server marks its type (the
            // impacket test server sends it as a disk share).
            guard !name.isEmpty, name.uppercased() != "IPC$" else { continue }
            let remark = info.remark.map { String(cString: $0) } ?? ""
            shares.append(SMBShare(name: name, remark: remark,
                                   hidden: info.type & UInt32(SMB2_SHARE_TYPE_HIDDEN) != 0 || name.hasSuffix("$")))
        }
        return shares
    }

    // MARK: Reading

    /// The entries in a folder (path inside the share, "" for its root),
    /// without "." and "..".
    public func list(_ path: String) throws(SMBError) -> [SMBEntry] {
        try run("list", path) { context throws(SMBError) in
            guard let dir = smb2_opendir(context, path) else { throw capture("list", path, context) }
            defer { smb2_closedir(context, dir) }
            var entries: [SMBEntry] = []
            while let entry = smb2_readdir(context, dir) {
                let name = String(cString: entry.pointee.name)
                if name == "." || name == ".." { continue }
                entries.append(Self.entry(name, entry.pointee.st))
            }
            return entries
        }
    }

    /// Whether a file is there, by opening it for reading and closing it
    /// (a folder throws): one request when it isn't there
    /// (where `stat`'s compound is one either way, but some servers drop
    /// the connection when a compound's first request fails). A missing
    /// folder on the way is an error (`objectPathNotFound`), not false.
    public func exists(_ path: String) throws(SMBError) -> Bool {
        try run("stat", path) { context throws(SMBError) in
            guard let file = smb2_open(context, path, O_RDONLY) else {
                let error = capture("stat", path, context)
                if !error.disconnected, error.status == SMBStatus.objectNameNotFound || error.status == SMBStatus.noSuchFile {
                    return false
                }
                throw error
            }
            smb2_close(context, file)
            return true
        }
    }

    public func stat(_ path: String) throws(SMBError) -> SMBEntry {
        try run("stat", path) { context throws(SMBError) in
            try statEntry(path, context)
        }
    }

    /// Up to `length` bytes from `offset`; shorter only at the end of the
    /// file (the default reads it all: the whole file is in memory).
    /// Opens, reads in the server's largest chunks, closes. A short read of
    /// a given length (up to 1 MB: a photo's header) doesn't ask the file's
    /// size first, a round trip saved. It stops at `length`, at a read that
    /// returns nothing (libsmb2's end of file), or at a short read that
    /// isn't whole 64 KB blocks: libsmb2 itself shortens requests in whole
    /// blocks when the server has granted few credits, so that isn't the
    /// end. Anything longer (a sidecar, a whole file) looks the size up and
    /// reads exactly that.
    public func read(_ path: String, offset: Int64 = 0, length: Int = .max) throws(SMBError) -> Data {
        try run("read", path) { context throws(SMBError) in
            guard offset >= 0, length >= 0 else { throw SMBError(operation: "read", name: Self.lastComponent(path), code: EINVAL) }
            guard let file = smb2_open(context, path, O_RDONLY) else { throw capture("read", path, context) }
            var failure: SMBError?
            var data = Data()
            if length <= Self.unsizedReadLimit {
                let chunk = Int(max(64 * 1024, smb2_get_max_read_size(context)))
                // Grown as it fills: a sidecar read asks for up to 16 MB.
                data = Data(count: min(length, 256 * 1024))
                var done = 0
                while done < length {
                    if done == data.count { data.count = min(length, data.count * 2) }
                    let want = UInt32(min(chunk, data.count - done))
                    let got = data.withUnsafeMutableBytes { buffer in
                        smb2_pread(context, file, buffer.baseAddress!.advanced(by: done).assumingMemoryBound(to: UInt8.self),
                                   want, UInt64(offset) + UInt64(done))
                    }
                    if got < 0 { failure = capture("read", path, context, code: Self.code(got)); break }
                    if got == 0 { break }
                    done += Int(got)
                    if UInt32(got) < want, got % 65536 != 0 { break }
                }
                if failure == nil, done < data.count { data.removeSubrange(done...) }
                smb2_close(context, file)
                if let failure { throw failure }
                return data
            }
            readLoop: do {
                var st = smb2_stat_64()
                guard smb2_fstat(context, file, &st) == 0 else { failure = capture("read", path, context); break readLoop }
                let available = max(0, Int64(clamping: st.smb2_size) - offset)
                let total = Int(min(Int64(length), available))
                data = Data(count: total)
                let chunk = Int(max(64 * 1024, smb2_get_max_read_size(context)))
                var done = 0
                while done < total {
                    let want = UInt32(min(chunk, total - done))
                    let got = data.withUnsafeMutableBytes { buffer in
                        smb2_pread(context, file, buffer.baseAddress!.advanced(by: done).assumingMemoryBound(to: UInt8.self),
                                   want, UInt64(offset) + UInt64(done))
                    }
                    if got < 0 { failure = capture("read", path, context, code: Self.code(got)); break readLoop }
                    if got == 0 { break }
                    done += Int(got)
                }
                if done < total { data.removeSubrange(done...) }
            }
            // The error is read before the close, which would replace it.
            smb2_close(context, file)
            if let failure { throw failure }
            return data
        }
    }

    /// `length` bytes at `offset` of a file `reader` keeps open, opened (or
    /// opened again, after the connection was) when it isn't; shorter only
    /// at the file's end. On the queue.
    fileprivate func read(_ reader: SMBFileReader, offset: Int64, length: Int) throws(SMBError) -> Data {
        try run("read", reader.path) { context throws(SMBError) in
            guard offset >= 0, length >= 0 else { throw SMBError(operation: "read", name: Self.lastComponent(reader.path), code: EINVAL) }
            let file: OpaquePointer
            if let open = reader.handle(on: contextNumber) {
                file = open
            } else {
                guard let opened = smb2_open(context, reader.path, O_RDONLY) else { throw capture("read", reader.path, context) }
                reader.keep(opened, on: contextNumber)
                file = opened
            }
            var data = Data(count: length)
            let chunk = Int(max(64 * 1024, smb2_get_max_read_size(context)))
            var done = 0
            while done < length {
                let want = UInt32(min(chunk, length - done))
                let got = data.withUnsafeMutableBytes { buffer in
                    smb2_pread(context, file, buffer.baseAddress!.advanced(by: done).assumingMemoryBound(to: UInt8.self),
                               want, UInt64(offset) + UInt64(done))
                }
                if got < 0 {
                    // The error first: the close would replace it. The next
                    // read opens the file again.
                    let failure = capture("read", reader.path, context, code: Self.code(got))
                    reader.forget()
                    if !failure.disconnected { smb2_close(context, file) }
                    throw failure
                }
                if got == 0 { break }
                done += Int(got)
                // The file's end (as in `read(_:offset:length:)`): some
                // servers drop the connection when asked for more.
                if UInt32(got) < want, got % 65536 != 0 { break }
            }
            if done < length { data.removeSubrange(done...) }
            return data
        }
    }

    /// Closes the file `reader` keeps open. Never connects: one on a
    /// connection that's gone went with it.
    fileprivate func close(_ reader: SMBFileReader) {
        queue.sync {
            let open = reader.handle(on: contextNumber)
            reader.forget()
            guard let context, let open else { return }
            if lock.withLock({ stale }) {
                // Its socket may be dead: a close would wait for an answer.
                // The connection goes instead, and the file with it.
                smb2_destroy_context(context)
                self.context = nil
            } else {
                smb2_close(context, open)
            }
        }
    }

    /// Reads the pieces `next` hands out (byte ranges of `buffer`, whose
    /// byte 0 is the file's byte `base`) on one open handle until `next`
    /// runs out: one worker of `SMBPool.read(_:offset:length:plan:size:)`.
    /// `check`: the size the caller expects, checked by one worker. A piece that comes back short means the
    /// file shrank: an error. Connects (if needed) before taking a piece.
    func readPieces(_ path: String, base: Int64, into buffer: SMBPieceBuffer, check: Int64?,
                    pieces: SMBPieces) throws(SMBError) {
        try run("read", path) { context throws(SMBError) in
            guard base >= 0 else { throw SMBError(operation: "read", name: Self.lastComponent(path), code: EINVAL) }
            // A worker that comes late finds nothing left: no open for it.
            guard let first = pieces.next() else { return }
            guard let file = smb2_open(context, path, O_RDONLY) else { throw capture("read", path, context) }
            var failure: SMBError?
            // A size from the caller: one worker checks it on its handle.
            if let check, pieces.claimCheck() {
                var st = smb2_stat_64()
                if smb2_fstat(context, file, &st) != 0 {
                    failure = capture("read", path, context)
                } else if Int64(clamping: st.smb2_size) != check {
                    failure = SMBError(operation: "read", name: Self.lastComponent(path), code: ESTALE, message: Self.sizeChanged)
                }
            }
            let most = Int(max(64 * 1024, smb2_get_max_read_size(context)))
            var piece: Range<Int>? = failure == nil ? first : nil
            pieces: while let range = piece {
                var done = range.lowerBound
                while done < range.upperBound {
                    let want = UInt32(min(most, range.upperBound - done))
                    let got = smb2_pread(context, file, buffer.base.advanced(by: done).assumingMemoryBound(to: UInt8.self),
                                         want, UInt64(base) + UInt64(done))
                    if got < 0 { failure = capture("read", path, context, code: Self.code(got)); break pieces }
                    if got == 0 {
                        failure = SMBError(operation: "read", name: Self.lastComponent(path), code: EIO, message: Self.shrank)
                        break pieces
                    }
                    done += Int(got)
                }
                pieces.finished()
                piece = pieces.next()
            }
            // The error is read before the close, which would replace it.
            smb2_close(context, file)
            if let failure { throw failure }
        }
    }

    /// The longest read that doesn't look the file's size up first.
    static let unsizedReadLimit = 1 << 20

    /// A parallel read's piece came back short.
    static let shrank = "the file got shorter while it was read"
    /// A parallel read's size from the caller isn't the file's.
    public static let sizeChanged = "the file's size isn't the one expected"

    // MARK: Writing (Labs' benchmarks only)

    /// Makes a new file (fails if the name exists) `size` bytes long, all
    /// zeros, so writes anywhere in it land inside it (some servers drop a
    /// write past the end), and keeps it open while `meanwhile` runs (other
    /// connections writing it); then flushes and closes it. `meanwhile`'s
    /// error, if any.
    /// `size` nil: left empty, the writers extend it (Samba and Windows
    /// take a write past the end; some servers drop it).
    func create(_ path: String, size: Int?, meanwhile: () -> SMBError?) throws(SMBError) {
        try run("create", path) { context throws(SMBError) in
            guard let file = smb2_open(context, path, O_WRONLY | O_CREAT | O_EXCL) else { throw capture("create", path, context) }
            if let size, smb2_ftruncate(context, file, UInt64(size)) != 0 {
                let failure = capture("create", path, context)
                smb2_close(context, file)
                throw failure
            }
            var failure = meanwhile()
            // One flush for the whole file, once every piece is in (the
            // writers don't flush their own handles).
            if failure == nil, smb2_fsync(context, file) != 0 { failure = capture("flush", path, context) }
            let closed = smb2_close(context, file) == 0
            if let failure { throw failure }
            guard closed else { throw capture("close", path, context) }
        }
    }

    /// Writes the pieces `next` hands out (byte ranges of `buffer`, its byte
    /// 0 the file's byte 0) into the existing file `path` on one handle,
    /// then closes it: one worker of `SMBPool.create(_:data:plan:)`, while
    /// the creating connection holds the file open (and flushes it once
    /// they're all done).
    func writePieces(_ path: String, from buffer: SMBPieceBuffer, pieces: SMBPieces) throws(SMBError) {
        try run("write", path) { context throws(SMBError) in
            guard let first = pieces.next() else { return }
            guard let file = smb2_open(context, path, O_WRONLY) else { throw capture("write", path, context) }
            var failure: SMBError?
            let most = Int(max(64 * 1024, smb2_get_max_write_size(context)))
            var piece: Range<Int>? = first
            pieces: while let range = piece {
                var done = range.lowerBound
                while done < range.upperBound {
                    let want = UInt32(min(most, range.upperBound - done))
                    let put = smb2_pwrite(context, file, buffer.base.advanced(by: done).assumingMemoryBound(to: UInt8.self),
                                          want, UInt64(done))
                    if put <= 0 {
                        failure = capture("write", path, context, code: put == 0 ? EIO : Self.code(put))
                        break pieces
                    }
                    done += Int(put)
                }
                pieces.finished()
                piece = pieces.next()
            }
            if let failure {
                smb2_close(context, file)
                throw failure
            }
            guard smb2_close(context, file) == 0 else { throw capture("close", path, context) }
        }
    }

    /// Writes a new file: fails if the name exists. Written in the server's
    /// largest chunks, flushed, closed.
    public func create(_ path: String, data: Data) throws(SMBError) {
        try run("create", path) { context throws(SMBError) in
            guard let file = smb2_open(context, path, O_WRONLY | O_CREAT | O_EXCL) else { throw capture("create", path, context) }
            var failure: SMBError?
            let chunk = Int(max(64 * 1024, smb2_get_max_write_size(context)))
            var done = 0
            while done < data.count {
                let want = UInt32(min(chunk, data.count - done))
                let put = data.withUnsafeBytes { buffer in
                    smb2_pwrite(context, file, buffer.baseAddress!.advanced(by: done).assumingMemoryBound(to: UInt8.self),
                                want, UInt64(done))
                }
                if put <= 0 {
                    failure = capture("write", path, context, code: put == 0 ? EIO : Self.code(put))
                    break
                }
                done += Int(put)
            }
            if failure == nil, smb2_fsync(context, file) != 0 { failure = capture("flush", path, context) }
            if let failure {
                smb2_close(context, file)
                throw failure
            }
            guard smb2_close(context, file) == 0 else { throw capture("close", path, context) }
        }
    }

    /// Writes the pieces `next` hands out into the existing file `path` on
    /// one handle, then closes it: one worker of `SMBPiecesWriter`, while
    /// the creating connection holds the file open (and flushes it at the end).
    /// `begin` is asked once connected, before the file is opened; and it's
    /// opened before a piece is taken, so a connection that turns out dead
    /// loses none.
    func writeQueued(_ path: String, begin: () -> Bool, next: () -> (offset: Int64, data: Data)?) throws(SMBError) {
        try run("write", path) { context throws(SMBError) in
            guard begin() else { return }
            guard let file = smb2_open(context, path, O_WRONLY) else { throw capture("write", path, context) }
            guard var piece = next() else {
                smb2_close(context, file)
                return
            }
            let most = Int(max(64 * 1024, smb2_get_max_write_size(context)))
            while true {
                let failure = piece.data.withUnsafeBytes { bytes -> SMBError? in
                    var done = 0
                    while done < bytes.count {
                        let put = smb2_pwrite(context, file, bytes.baseAddress!.advanced(by: done).assumingMemoryBound(to: UInt8.self),
                                              UInt32(min(most, bytes.count - done)), UInt64(piece.offset) + UInt64(done))
                        if put <= 0 { return capture("write", path, context, code: put == 0 ? EIO : Self.code(put)) }
                        done += Int(put)
                    }
                    return nil
                }
                if let failure {
                    smb2_close(context, file)
                    throw failure
                }
                guard let more = next() else { break }
                piece = more
            }
            guard smb2_close(context, file) == 0 else { throw capture("close", path, context) }
        }
    }

    /// Starts a new file (fails if the name exists), kept open for writing
    /// in order: `SMBFileWriter`. `size`: made that long at once (zeros).
    /// Only one at a time per connection, and nothing else on the connection
    /// meanwhile (export's own connection).
    public func openNew(_ path: String, size: Int64? = nil) throws(SMBError) -> SMBFileWriter {
        try run("create", path) { context throws(SMBError) in
            guard let file = smb2_open(context, path, O_WRONLY | O_CREAT | O_EXCL) else { throw capture("create", path, context) }
            if let size, smb2_ftruncate(context, file, UInt64(size)) != 0 {
                let failure = capture("create", path, context)
                smb2_close(context, file)
                throw failure
            }
            return SMBFileWriter(connection: self, path: path, file: file, number: contextNumber)
        }
    }

    /// Writes `data` at `offset` of an open file, in the server's largest
    /// chunks. On the queue.
    fileprivate func write(_ writer: SMBFileWriter, _ data: Data, at offset: UInt64) throws(SMBError) {
        try run("write", writer.path) { context throws(SMBError) in
            let file = try writer.handle(on: contextNumber)
            let chunk = Int(max(64 * 1024, smb2_get_max_write_size(context)))
            var done = 0
            while done < data.count {
                let want = UInt32(min(chunk, data.count - done))
                let put = data.withUnsafeBytes { buffer in
                    smb2_pwrite(context, file, buffer.baseAddress!.advanced(by: done).assumingMemoryBound(to: UInt8.self),
                                want, offset + UInt64(done))
                }
                if put <= 0 { throw capture("write", writer.path, context, code: put == 0 ? EIO : Self.code(put)) }
                done += Int(put)
            }
        }
    }

    /// Sets the modification time (best effort: a server that refuses it is
    /// left as it is), flushes and closes.
    fileprivate func finish(_ writer: SMBFileWriter, modified: Date?) throws(SMBError) {
        try run("close", writer.path) { context throws(SMBError) in
            let file = try writer.handle(on: contextNumber)
            writer.forget()
            if let modified {
                let t = modified.timeIntervalSince1970
                let seconds = t.rounded(.down)
                var time = smb2_timeval(tv_sec: time_t(seconds), tv_usec: Int(((t - seconds) * 1_000_000).rounded(.down)))
                // The change time gets the same value: servers that keep it
                // (Windows) show it, and some (impacket) apply the times
                // only with both set.
                _ = smb2_fset_times(context, file, &time, &time)
                // Ignored, so its error never stands for a later call's.
                photox_smb2_clear_error(context)
            }
            if smb2_fsync(context, file) != 0 {
                let failure = capture("flush", writer.path, context)
                smb2_close(context, file)
                throw failure
            }
            guard smb2_close(context, file) == 0 else { throw capture("close", writer.path, context) }
        }
    }

    /// Closes an open file without finishing it (the caller removes it).
    /// Never connects: a file on a connection that's gone went with it.
    fileprivate func abandon(_ writer: SMBFileWriter) {
        queue.sync {
            guard let context, let file = try? writer.handle(on: contextNumber) else {
                writer.forget()
                return
            }
            writer.forget()
            smb2_close(context, file)
        }
    }

    /// Free space on the share, in bytes (capped where a server reports
    /// made-up counts).
    public func freeBytes(_ path: String = "") throws(SMBError) -> Int64 {
        try run("statvfs", path) { context throws(SMBError) in
            var vfs = smb2_statvfs()
            guard smb2_statvfs(context, path, &vfs) == 0 else { throw capture("statvfs", path, context) }
            let size = UInt64(vfs.f_frsize != 0 ? vfs.f_frsize : vfs.f_bsize)
            let (bytes, overflow) = vfs.f_bavail.multipliedReportingOverflow(by: size)
            return overflow ? .max : Int64(clamping: bytes)
        }
    }

    /// Renames a file or folder within the share. `replacing`: over an
    /// existing `to` in one step (a sidecar's finished temp file over the
    /// sidecar; libsmb2's smb2_rename_ex, PhotoX's patch); otherwise an
    /// existing `to` fails with EEXIST. A refusal (exists, in use, access
    /// denied) isn't a lost connection.
    public func rename(_ from: String, to: String, replacing: Bool = false) throws(SMBError) {
        try run("rename", from) { context throws(SMBError) in
            try Self.check(to, "rename")
            guard smb2_rename_ex(context, from, to, replacing ? 1 : 0) == 0 else { throw capture("rename", from, context) }
        }
    }

    public func makeFolder(_ path: String) throws(SMBError) {
        try run("mkdir", path) { context throws(SMBError) in
            guard smb2_mkdir(context, path) == 0 else { throw capture("mkdir", path, context) }
        }
    }

    /// Removes one file; refuses a folder (libsmb2's unlink would remove
    /// either).
    public func removeFile(_ path: String) throws(SMBError) {
        try run("remove", path) { context throws(SMBError) in
            guard try !statEntry(path, context).isDirectory else {
                throw SMBError(operation: "remove", name: Self.lastComponent(path), code: EISDIR)
            }
            guard smb2_unlink(context, path) == 0 else { throw capture("remove", path, context) }
        }
    }

    /// Removes one folder, only when it's empty: it checks first, as some
    /// servers would remove a folder with everything in it.
    public func removeFolder(_ path: String) throws(SMBError) {
        try run("rmdir", path) { context throws(SMBError) in
            guard try statEntry(path, context).isDirectory else {
                throw SMBError(operation: "rmdir", name: Self.lastComponent(path), code: ENOTDIR)
            }
            guard let dir = smb2_opendir(context, path) else { throw capture("rmdir", path, context) }
            var empty = true
            while let entry = smb2_readdir(context, dir) {
                let name = String(cString: entry.pointee.name)
                if name != ".", name != ".." { empty = false; break }
            }
            smb2_closedir(context, dir)
            guard empty else { throw SMBError(operation: "rmdir", name: Self.lastComponent(path), code: ENOTEMPTY) }
            guard smb2_rmdir(context, path) == 0 else { throw capture("rmdir", path, context) }
        }
    }

    // MARK: The context

    private func statEntry(_ path: String, _ context: OpaquePointer) throws(SMBError) -> SMBEntry {
        var st = smb2_stat_64()
        guard smb2_stat(context, path, &st) == 0 else { throw capture("stat", path, context) }
        return Self.entry(Self.lastComponent(path), st)
    }

    /// A path PhotoX may pass: no NUL (C would cut it short) and no ":"
    /// (a stream of a file on Windows servers).
    private static func check(_ path: String, _ operation: String) throws(SMBError) {
        if path.contains("\0") || path.contains(":") {
            throw SMBError(operation: operation, name: lastComponent(path), code: EINVAL)
        }
    }

    /// libsmb2's return value as an errno: its calls return -errno, or -1
    /// when the wait itself failed (then the context says what happened).
    private static func code(_ value: Int32) -> Int32 { value < -1 ? -value : 0 }

    private func run<T>(_ operation: String, _ path: String, _ body: (OpaquePointer) throws(SMBError) -> T) throws(SMBError) -> T {
        try Self.check(path, operation)
        let outcome: Result<T, SMBError> = queue.sync {
            let context: OpaquePointer
            do throws(SMBError) { context = try live() } catch { return .failure(error) }
            photox_smb2_clear_error(context)
            let result = Result { () throws(SMBError) -> T in try body(context) }
            // Close and closedir have run (in `body`) before the context goes.
            if case .failure(let error) = result, error.disconnected { drop(context) }
            return result
        }
        return try outcome.get()
    }

    /// The connected context, making it first if needed. On the queue.
    private func live() throws(SMBError) -> OpaquePointer {
        if lock.withLock({ defer { stale = false }; return stale }), let old = context {
            smb2_destroy_context(old)
            context = nil
        }
        if let context { return context }
        guard Self.resolves(server.host, within: timeout) else {
            throw SMBError(operation: "connect", name: server.share, code: ETIMEDOUT, status: 0, disconnected: true,
                           message: "Can not resolve \(server.host) in time")
        }
        guard let made = smb2_init_context() else {
            throw SMBError(operation: "connect", name: server.share, code: ENOMEM, status: 0, disconnected: true, message: "no memory")
        }
        smb2_set_version(made, SMB2_VERSION_ANY)
        // Sign every message and check every reply. Encryption is left to
        // libsmb2's default: offered, and turned on when the server or the
        // share requires it (never forced: a server without it still works).
        smb2_set_security_mode(made, UInt16(SMB2_NEGOTIATE_SIGNING_ENABLED | SMB2_NEGOTIATE_SIGNING_REQUIRED))
        smb2_set_sign(made, 1)
        smb2_set_timeout(made, Int32(timeout))
        smb2_set_user(made, server.user)
        smb2_set_password(made, password)
        if !server.domain.isEmpty { smb2_set_domain(made, server.domain) }
        guard smb2_connect_share(made, server.address, server.share, server.user) == 0 else {
            // A new context: its status is this connect's own.
            var error = capture("connect", server.share, made, fresh: true)
            // A refusal (wrong password, no such share) isn't a lost
            // connection: retrying won't help, and could lock the account.
            error.disconnected = error.status == 0
            // What the name resolves to (iOS may add an IPv6 address of its
            // own on an IPv6-only network): news only when the host isn't
            // already that one address, and nothing when it didn't resolve
            // (libsmb2's own text for that, in smb2_connect_async).
            if error.disconnected, !error.message.contains("Can not resolve") {
                let found = Self.addresses(of: server.host)
                if found != [Self.bare(server.host)] { error.addresses = found }
            }
            smb2_destroy_context(made)
            throw error
        }
        let fd = smb2_get_fd(made)
        if fd >= 0 {
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        var security = photox_smb2_security()
        photox_smb2_get_security(made, &security)
        // Filled in by negotiate (16 bytes in the context, never freed).
        let guid = smb2_get_server_guid(made).map { p in (0 ..< 16).map { UInt8(bitPattern: p[$0]) } } ?? []
        let info = SMBSessionInfo(dialect: smb2_get_dialect(made), maxRead: Int(smb2_get_max_read_size(made)),
                                  maxWrite: Int(smb2_get_max_write_size(made)), security: security, guid: guid)
        if let expectedServerGuid, info.serverGuid != expectedServerGuid {
            // Not the server it should be: nothing is sent to it. Not a lost
            // connection (retrying finds the same server), and not counted.
            smb2_disconnect_share(made)
            smb2_destroy_context(made)
            throw SMBError(operation: "connect", name: server.share, code: ENODEV, message: Self.notTheSameServer)
        }
        lock.withLock {
            _info = info
            _counts.connects += 1
            if connectedOnce { _counts.reconnects += 1 }
        }
        connectedOnce = true
        context = made
        contextNumber += 1
        return made
    }

    /// The error of the call that just failed, read from the context. The
    /// connection counts as lost when libsmb2 closed its socket or the
    /// request timed out (a silent server: the socket stays open). Then the
    /// status is unknown: any NTSTATUS there is an older call's. On the
    /// queue; doesn't touch the context's life.
    private func capture(_ operation: String, _ path: String, _ context: OpaquePointer, code: Int32 = 0,
                         fresh: Bool = false) -> SMBError {
        let message = smb2_get_error(context).map { String(cString: $0) } ?? ""
        var status = UInt32(bitPattern: smb2_get_nterror(context))
        var errno = code
        let socketGone = smb2_get_fd(context) < 0
        if fresh, status != 0 {
            errno = Self.errno(for: status)
        } else if socketGone {
            status = 0
            errno = errno == ETIMEDOUT ? ETIMEDOUT : ENOTCONN
        } else if errno == 0 {
            errno = Self.errno(for: status)
        }
        var error = SMBError(operation: operation, name: Self.lastComponent(path), code: errno, status: status,
                             disconnected: status == 0 || (socketGone && !fresh), message: message)
        if error.timedOut { error.disconnected = true }
        lock.withLock {
            _counts.failures += 1
            if error.timedOut { _counts.timeouts += 1 }
        }
        return error
    }

    /// A host without the brackets of a typed IPv6 address.
    static func bare(_ host: String) -> String {
        host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    }

    /// Whether looking up `host` ends within `seconds` (found or not: a name
    /// that doesn't resolve fails at once in libsmb2's own lookup). A
    /// numeric address needs none. A lookup still running is left to finish
    /// on its own thread.
    static func resolves(_ host: String, within seconds: Int) -> Bool {
        let name = bare(host)
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_pton(AF_INET, name, &v4) == 1 || inet_pton(AF_INET6, name, &v6) == 1 { return true }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            _ = addresses(of: host)
            done.signal()
        }
        return done.wait(timeout: .now() + .seconds(seconds)) == .success
    }

    /// The numeric addresses `host` resolves to, in the order the system
    /// gives them (libsmb2 starts with that order, alternating families).
    static func addresses(of host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(bare(host), nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var out: [String] = []
        var next = list
        while let entry = next {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                let text = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if !out.contains(text) { out.append(text) }
            }
            next = entry.pointee.ai_next
        }
        return out
    }

    /// Drops a context after a lost connection; the next call connects
    /// again. On the queue.
    private func drop(_ context: OpaquePointer) {
        guard self.context == context else { return }
        smb2_destroy_context(context)
        self.context = nil
    }

    static func errno(for status: UInt32) -> Int32 {
        switch status {
        case SMBStatus.noSuchFile, SMBStatus.objectNameNotFound, SMBStatus.objectPathNotFound,
             SMBStatus.badNetworkName: ENOENT
        case SMBStatus.objectNameCollision: EEXIST
        case SMBStatus.accessDenied: EACCES
        case SMBStatus.sharingViolation: ETXTBSY
        case _ where SMBStatus.signInRefusals.contains(status): EAUTH
        case SMBStatus.ioTimeout: ETIMEDOUT
        case SMBStatus.diskFull: ENOSPC
        case SMBStatus.directoryNotEmpty: ENOTEMPTY
        case 0: ENOTCONN
        default: EIO
        }
    }

    static func entry(_ name: String, _ st: smb2_stat_64) -> SMBEntry {
        SMBEntry(name: name, isDirectory: st.smb2_type == UInt32(SMB2_TYPE_DIRECTORY), size: Int64(clamping: st.smb2_size),
                 // libsmb2 keeps the signed seconds in an unsigned field: a date before
                 // 1970 (FILETIME 0 is 1601) is negative there.
                 modified: Date(timeIntervalSince1970: Double(Int64(bitPattern: st.smb2_mtime)) + Double(st.smb2_mtime_nsec) / 1e9))
    }

    static func lastComponent(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }
}

/// A new file open on a connection, written in order (`SMBConnection.openNew`).
/// If the connection is made again meanwhile, the file is gone with the old
/// one: every call then fails as a lost connection.
public final class SMBFileWriter: @unchecked Sendable {
    public let path: String
    private let connection: SMBConnection
    /// Touched only on the connection's queue.
    private var file: OpaquePointer?
    private let number: Int
    private var written: UInt64 = 0

    fileprivate init(connection: SMBConnection, path: String, file: OpaquePointer, number: Int) {
        self.connection = connection
        self.path = path
        self.file = file
        self.number = number
    }

    deinit { if file != nil { connection.abandon(self) } }

    /// The open file, if the connection is still the one it was opened on.
    fileprivate func handle(on current: Int) throws(SMBError) -> OpaquePointer {
        guard let file, current == number else {
            throw SMBError(operation: "write", name: path, code: ENOTCONN,
                           message: "the connection was made again: the file isn't open any more")
        }
        return file
    }

    fileprivate func forget() { file = nil }

    /// Writes `data` at `offset`, wherever that is.
    func write(_ data: Data, at offset: Int64) throws(SMBError) {
        try connection.write(self, data, at: UInt64(offset))
    }

    /// Appends `data`.
    public func write(_ data: Data) throws(SMBError) {
        try connection.write(self, data, at: written)
        written += UInt64(data.count)
    }

    /// Sets the modification time (nil: leaves it), flushes, closes.
    public func finish(modified: Date?) throws(SMBError) {
        try connection.finish(self, modified: modified)
    }

    /// Closes without finishing.
    public func close() { connection.abandon(self) }
}

/// A file kept open for reading anywhere in it (a video that plays): one
/// open for many reads. If the connection is made again meanwhile, the next
/// read opens the file again. Other calls can use the connection in between.
public final class SMBFileReader: @unchecked Sendable {
    public let path: String
    private let connection: SMBConnection
    /// Touched only on the connection's queue.
    private var file: OpaquePointer?
    private var number = 0

    /// Opens nothing yet.
    public init(_ path: String, on connection: SMBConnection) {
        self.path = path
        self.connection = connection
    }

    deinit { if file != nil { connection.close(self) } }

    fileprivate func handle(on current: Int) -> OpaquePointer? { number == current ? file : nil }
    fileprivate func keep(_ file: OpaquePointer, on current: Int) { (self.file, number) = (file, current) }
    fileprivate func forget() { file = nil }

    public func read(offset: Int64, length: Int) throws(SMBError) -> Data {
        try connection.read(self, offset: offset, length: length)
    }

    /// Waits for a call in progress on the connection.
    public func close() { connection.close(self) }
}
