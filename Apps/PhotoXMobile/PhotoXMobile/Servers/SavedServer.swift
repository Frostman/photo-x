import Foundation
import PhotoXSMB

/// A server added under Servers: how to reach it and sign in (the password
/// is in `ServerPasswords`, never here), its speed settings, where it was
/// last browsed, and what its last connection found. Kept on this device
/// only (no sync, SR7).
struct SavedServer: Codable, Identifiable, Hashable, Sendable {
    /// PhotoX's own ID for it: the host of its folders' URLs
    /// (`SMBLocation`), so a URL never names the server, user or password.
    var id: UUID
    /// Shown instead of the address; empty: the address shows.
    var name: String
    /// Host name or IP address, as typed.
    var host: String
    var port: Int
    var user: String
    /// Usually empty (the server's own accounts).
    var domain: String
    /// How whole photos are read and written: pieces at once on that many
    /// connections (SR15; 16 × 512 KB measured best on a NAS).
    var plan: SMBReadPlan
    /// Photos indexing reads at a time.
    var indexInFlight: Int
    /// Keep the password in the Keychain (SR13, on by default). Off: it's
    /// kept in memory until PhotoX quits.
    var remembersPassword: Bool
    /// The folder last open in it (a saved server reopens there, SR17).
    var lastFolder: ServerPlace?
    /// The last connection's outcome (SR12: shown as is, never probed).
    var last: LastConnection?
    /// The server's own ID (SMB ServerGuid, 32 hex digits) from the first
    /// connection that had one: a later connection with another ID isn't
    /// the same server, and nothing is saved to it (SR11). Shown only on the
    /// server's own page; never logged.
    var serverID: String?
    /// The last speed test's numbers (Advanced shows each setting's read
    /// speed from it).
    var speedTest: SpeedTestResult?

    init(id: UUID = UUID(), name: String = "", host: String, port: Int = 445, user: String, domain: String = "",
         plan: SMBReadPlan = SavedServer.defaultPlan, indexInFlight: Int = SavedServer.defaultIndexInFlight,
         remembersPassword: Bool = true) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.user = user
        self.domain = domain
        self.plan = plan
        self.indexInFlight = indexInFlight
        self.remembersPassword = remembersPassword
    }

    /// 16 pieces of 512 KB, each on its own connection (SR15).
    static let defaultPlan = SMBReadPlan(pieces: 16, pieceSize: 512 << 10)
    static let defaultIndexInFlight = 16
    /// The plans Advanced offers, fastest first as measured.
    static let plans: [SMBReadPlan] = [
        defaultPlan, SMBReadPlan(pieces: 16, pieceSize: 1 << 20), SMBReadPlan(pieces: 16, pieceSize: 256 << 10),
        SMBReadPlan(pieces: 12, pieceSize: 512 << 10), SMBReadPlan(pieces: 8, pieceSize: 1 << 20),
        SMBReadPlan(pieces: 8, pieceSize: 512 << 10), SMBReadPlan(pieces: 4, pieceSize: 2 << 20), .oneAtATime,
    ]
    static let indexChoices = [4, 8, 16]

    private enum CodingKeys: String, CodingKey {
        case id, name, host, port, user, domain, plan, indexInFlight, remembersPassword, lastFolder, last, serverID, speedTest
    }

    /// Fields a later version adds have defaults, so an older list still
    /// reads (and a newer one's extra fields are ignored).
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        host = try c.decode(String.self, forKey: .host)
        user = try c.decode(String.self, forKey: .user)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 445
        domain = try c.decodeIfPresent(String.self, forKey: .domain) ?? ""
        plan = try c.decodeIfPresent(SMBReadPlan.self, forKey: .plan) ?? Self.defaultPlan
        indexInFlight = try c.decodeIfPresent(Int.self, forKey: .indexInFlight) ?? Self.defaultIndexInFlight
        remembersPassword = try c.decodeIfPresent(Bool.self, forKey: .remembersPassword) ?? true
        lastFolder = try c.decodeIfPresent(ServerPlace.self, forKey: .lastFolder)
        last = try? c.decodeIfPresent(LastConnection.self, forKey: .last)
        serverID = try c.decodeIfPresent(String.self, forKey: .serverID)
        speedTest = try? c.decodeIfPresent(SpeedTestResult.self, forKey: .speedTest)
    }

    /// What the list shows: the name, else the address.
    var title: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? host : name }

    /// `host` or `host:port` when the port isn't 445.
    var address: String { port == 445 ? host : "\(host):\(port)" }

    /// A share on it, for the SMB client.
    func server(share: String) -> SMBServer {
        SMBServer(host: host, port: port, share: share, user: user, domain: domain)
    }

    /// Connections each share's read pool keeps: enough for the plan's
    /// pieces and indexing (saves have a connection of their own).
    var poolSize: Int { max(plan.pieces, indexInFlight, 1) }

    /// Whether `other` signs in the same way (changing any of these needs a
    /// new sign-in: Edit Server connects before saving them).
    func sameSignIn(as other: SavedServer) -> Bool {
        host == other.host && port == other.port && user == other.user && domain == other.domain
    }
}

/// A folder on a server: the share, and the path inside it ("" for the
/// share's top level).
struct ServerPlace: Codable, Hashable, Sendable {
    var share: String
    var path: String
}

/// What the last connection to a server found.
struct LastConnection: Codable, Hashable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case connected
        /// No answer, or the connection failed.
        case unreachable
        /// The user name or password was refused.
        case signInRefused
        /// Another server answers at its address (its ID differs, SR11).
        case notTheSameServer
    }

    var date: Date
    var outcome: Outcome
    /// SMB dialect ("3.1.1") of the last connection that worked.
    var dialect: String?
    /// Whether that connection was encrypted (nil: never connected). The
    /// list's lock shows this; each share shows its own once open.
    var encrypted: Bool?
}
