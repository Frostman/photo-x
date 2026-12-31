import Foundation
import PhotoXFiles

/// What a card says about itself, read for Labs' card check: read before and
/// after the camera formats it, to see what stays. Only reads; kept in the
/// app's own container, never on the card.
public struct CardReading: Codable, Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var date: Date
    /// What the user calls the card (a sticker's "A"); "" when not said.
    public var label: String
    /// The volume's own name as iOS gives it, and its ID.
    public var volumeName: String?
    public var volumeID: String?
    /// Bytes, exactly as the volume says.
    public var capacity: Int64?
    public var format: String?
    /// When the camera made `DCIM`: about when the card was formatted.
    public var dcimCreated: Date?
    /// From the camera's own list of its clips (`MEDIAPRO.XML`), there once
    /// the card has been used for video: its ID and name for the card, and
    /// when the list was written.
    public var mediaID: String?
    public var mediaName: String?
    public var mediaListDate: String?

    public init(date: Date, label: String, volumeName: String? = nil, volumeID: String? = nil, capacity: Int64? = nil, format: String? = nil,
                dcimCreated: Date? = nil, mediaID: String? = nil, mediaName: String? = nil, mediaListDate: String? = nil) {
        self.date = date
        self.label = label
        self.volumeName = volumeName
        self.volumeID = volumeID
        self.capacity = capacity
        self.format = format
        self.dcimCreated = dcimCreated
        self.mediaID = mediaID
        self.mediaName = mediaName
        self.mediaListDate = mediaListDate
    }

    /// Reads the card `folder` is on (blocks: call off the main actor). The
    /// camera's own files are found when `folder` is the card itself.
    public static func read(_ folder: URL, label: String, date: Date = Date()) -> CardReading {
        let root = URL(fileURLWithPath: folder.path, isDirectory: true)
        let values = try? root.resourceValues(forKeys: [.volumeNameKey, .volumeUUIDStringKey, .volumeTotalCapacityKey, .volumeLocalizedFormatDescriptionKey])
        var reading = CardReading(date: date, label: label.trimmingCharacters(in: .whitespacesAndNewlines), volumeName: values?.volumeName,
                                  volumeID: values?.volumeUUIDString, capacity: values?.volumeTotalCapacity.map(Int64.init),
                                  format: values?.volumeLocalizedFormatDescription)
        reading.dcimCreated = (try? root.appending(path: "DCIM", directoryHint: .isDirectory).resourceValues(forKeys: [.creationDateKey]))?.creationDate
        for path in ["PRIVATE/M4ROOT/MEDIAPRO.XML", "M4ROOT/MEDIAPRO.XML"] {
            guard let file = try? FileHandle(forReadingFrom: root.appending(path: path)) else { continue }
            defer { try? file.close() }
            // The card's part comes before the clips.
            reading.take(mediaList: String(decoding: (try? file.read(upToCount: 4096)) ?? Data(), as: UTF8.self))
            break
        }
        return reading
    }

    mutating func take(mediaList text: String) {
        func attribute(_ name: String, in tag: String) -> String? {
            guard let start = text.range(of: "<\(tag) "), let end = text.range(of: ">", range: start.upperBound ..< text.endIndex),
                  let key = text.range(of: " \(name)=\"", range: text.index(before: start.upperBound) ..< end.lowerBound),
                  let quote = text.range(of: "\"", range: key.upperBound ..< end.lowerBound) else { return nil }
            return String(text[key.upperBound ..< quote.lowerBound])
        }
        mediaID = attribute("mediaId", in: "Attached")
        mediaName = attribute("mediaName", in: "Attached")
        mediaListDate = attribute("createdAt", in: "MediaProfile")
    }

    /// The ID iOS gives every exFAT card without a serial number of its own:
    /// some cameras write none.
    static let noSerial = "C8BF5026-0077-3F03-AA08-019E0A1DC444"

    /// Whether the ID tells this card from others at all.
    public var hasOwnID: Bool { volumeID.map { $0.uppercased() != Self.noSerial } ?? false }

    /// The card in words: `Card A`, or the name the volume has.
    public var title: String { label.isEmpty ? FolderName.shown([volumeName]) : label }

    /// One thing read; no value: the card doesn't say.
    public struct Field: Sendable, Equatable, Identifiable {
        public var name: String
        public var value: String?
        public var id: String { name }

        init(_ name: String, _ value: String?) {
            self.name = name
            self.value = value
        }
    }

    public var fields: [Field] {
        [Field("Name", volumeName.map { $0.isEmpty ? "none" : $0 }),
         Field("ID", volumeID.map { hasOwnID ? $0 : "\($0) (shared by every card without a serial number)" }),
         Field("Size", capacity.map { "\($0.formatted()) bytes" }),
         Field("Format", format),
         Field("DCIM made", dcimCreated.map(LabsReport.localTime)),
         Field("Camera’s ID", mediaID),
         Field("Camera’s name", mediaName.map { $0.isEmpty ? "none" : $0 }),
         Field("Camera’s list", mediaListDate)]
    }

    /// What's the same as in an earlier reading, what changed, and what only
    /// one of them could say. An ID that every card without a serial number
    /// has says nothing when it's the same: it's left out.
    public func compared(with other: CardReading) -> (same: [String], changed: [String], missing: [String]) {
        var same: [String] = [], changed: [String] = [], missing: [String] = []
        for (mine, theirs) in zip(fields, other.fields) {
            switch (mine.value, theirs.value) {
            case (nil, nil): break
            case (nil, _), (_, nil): missing.append(mine.name)
            case (let a, let b) where a != b: changed.append(mine.name)
            default: if mine.name != "ID" || hasOwnID { same.append(mine.name) }
            }
        }
        return (same, changed, missing)
    }

    /// The comparison with the readings before it (newest first): the last
    /// one of a card called the same, and any other card with one of its IDs.
    public func summary(_ earlier: [CardReading]) -> String {
        var lines: [String] = []
        if dcimCreated == nil { lines.append("There’s no DCIM folder here. Choose the card itself, its top folder.") }
        if volumeID != nil, !hasOwnID { lines.append("This card has no serial number, so its ID is the same as every such card’s and can’t tell it from others.") }
        let own = lines.count
        if let mine = earlier.first(where: { !label.isEmpty && $0.label.localizedCaseInsensitiveCompare(label) == .orderedSame }) {
            let c = compared(with: mine)
            let parts = [("Same", c.same), ("Changed", c.changed), ("Read only once", c.missing)].filter { !$0.1.isEmpty }.map { "\($0.0): \($0.1.joined(separator: ", "))" }
            lines += ["Against “\(title)” of \(LabsReport.localTime(mine.date)):"] + (parts.isEmpty ? ["Nothing could be read."] : parts)
        }
        var seen: Set<String> = []
        for other in earlier where other.label.localizedCaseInsensitiveCompare(label) != .orderedSame || label.isEmpty {
            let ids = [hasOwnID && volumeID == other.volumeID ? "ID" : nil, mediaID != nil && mediaID == other.mediaID ? "camera’s ID" : nil].compactMap(\.self)
            if !ids.isEmpty, seen.insert(other.title).inserted { lines.append("Same \(ids.joined(separator: " and ")) as “\(other.title)”, \(LabsReport.localTime(other.date)).") }
        }
        if lines.count == own { lines.append(earlier.isEmpty ? "First card read." : "Not seen before.") }
        return lines.joined(separator: "\n")
    }

    public var text: String {
        ("Card “\(title)” · \(LabsReport.localTime(date))\n" + fields.map { "  \($0.name): \($0.value ?? "–")" }.joined(separator: "\n"))
    }
}
