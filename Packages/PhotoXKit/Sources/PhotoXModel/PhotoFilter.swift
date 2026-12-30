/// The day a photo was taken, by the camera's clock (no time-zone shift):
/// the date the camera and Lightroom show. A shoot past midnight spans
/// two days.
public struct ShotDay: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// nil when there's no capture time.
    public init?(_ time: CaptureTime?) {
        guard let time else { return nil }
        self.init(year: time.year, month: time.month, day: time.day)
    }

    public static func < (a: ShotDay, b: ShotDay) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }

    /// `2026-12-05`.
    public var description: String {
        func pad(_ n: Int, _ width: Int) -> String {
            let s = String(n)
            return String(repeating: "0", count: max(0, width - s.count)) + s
        }
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    }
}

/// The kind of score the filter shows or hides: 1–5 stars, rejected or
/// unrated (0 stars, not rejected). The label is a separate part.
public enum ScoreKind: Sendable, Hashable, CustomStringConvertible {
    case stars(Int)
    case rejected
    case unrated

    public init(_ score: Score) {
        if score.isRejected {
            self = .rejected
        } else if score.rating.stars > 0 {
            self = .stars(score.rating.stars)
        } else {
            self = .unrated
        }
    }

    /// In the filter's order: 5★ … 1★, rejected, unrated.
    public static let all: [ScoreKind] = [.stars(5), .stars(4), .stars(3), .stars(2), .stars(1), .rejected, .unrated]

    /// `5`, `rejected`, `unrated` (accessibility ids).
    public var description: String {
        switch self {
        case .stars(let n): "\(n)"
        case .rejected: "rejected"
        case .unrated: "unrated"
        }
    }
}

/// What the grid and the viewer show. Four parts, each a set of what to
/// show; an empty set shows everything (no filter there). Within a part
/// the picks add up (5★ and 4★); between parts they narrow down (5★ and
/// Red). Uses only what's already known about each photo; nothing is read
/// or written.
public struct PhotoFilter: Sendable, Hashable {
    /// Score kinds to show.
    public var kinds: Set<ScoreKind> = []
    /// Labels to show; nil is "no label".
    public var labels: Set<ColorLabel?> = []
    /// Days to show; nil is "no date".
    public var days: Set<ShotDay?> = []
    /// Folders of the shoot to show (`FolderGroup.id`).
    public var folders: Set<String> = []

    public init(kinds: Set<ScoreKind> = [], labels: Set<ColorLabel?> = [], days: Set<ShotDay?> = [], folders: Set<String> = []) {
        self.folders = folders
        self.kinds = kinds
        self.labels = labels
        self.days = days
    }

    public static let none = PhotoFilter()

    /// Any part picks something.
    public var isActive: Bool { !kinds.isEmpty || !labels.isEmpty || !days.isEmpty || !folders.isEmpty }

    public func passesKind(_ score: Score) -> Bool { kinds.isEmpty || kinds.contains(ScoreKind(score)) }
    public func passesLabel(_ score: Score) -> Bool { labels.isEmpty || labels.contains(score.label) }
    public func passesDay(_ day: ShotDay?) -> Bool { days.isEmpty || days.contains(day) }
    public func passesFolder(_ folder: String) -> Bool { folders.isEmpty || folders.contains(folder) }

    public func matches(_ score: Score, day: ShotDay?, folder: String = "") -> Bool {
        passesKind(score) && passesLabel(score) && passesDay(day) && passesFolder(folder)
    }

    public mutating func toggle(_ kind: ScoreKind) {
        if kinds.remove(kind) == nil { kinds.insert(kind) }
    }

    public mutating func toggle(label: ColorLabel?) {
        if labels.remove(label) == nil { labels.insert(label) }
    }

    public mutating func toggle(day: ShotDay?) {
        if days.remove(day) == nil { days.insert(day) }
    }

    public mutating func toggle(folder: String) {
        if folders.remove(folder) == nil { folders.insert(folder) }
    }
}

/// Counts for the filter's choices. Each counts the photos of that kind,
/// label, day or folder that pass the other parts.
public struct FilterCounts: Sendable, Equatable {
    /// By score kind, within the picked days and labels.
    public var kinds: [ScoreKind: Int] = [:]
    /// By label (nil: no label), within the picked days and kinds.
    public var labels: [ColorLabel?: Int] = [:]
    /// By day (nil: no date), of photos that pass the star and label parts.
    public var days: [ShotDay?: Int] = [:]
    /// By folder, of photos that pass the other parts.
    public var folders: [String: Int] = [:]
    /// Photos that pass everything.
    public var shown = 0

    public init() {}

    public init<Photos: Sequence>(_ photos: Photos, filter: PhotoFilter) where Photos.Element == (score: Score, day: ShotDay?, folder: String) {
        for (score, day, folder) in photos {
            let kind = filter.passesKind(score), label = filter.passesLabel(score), inDay = filter.passesDay(day), inFolder = filter.passesFolder(folder)
            let inDays = inDay && inFolder
            if inDays && label { kinds[ScoreKind(score), default: 0] += 1 }
            if inDays && kind { labels[score.label, default: 0] += 1 }
            if kind && label {
                if inFolder { days[day, default: 0] += 1 }
                if inDay { folders[folder, default: 0] += 1 }
                if inDays { shown += 1 }
            }
        }
    }
}
