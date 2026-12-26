import Foundation
import PhotoXModel

/// The two sidecar properties PhotoX reads and writes, exactly as stored:
/// `xmp:Rating` and `xmp:Label`. nil means the property is absent.
///
/// Encoding, as the Mac app: rating `-1` is a reject, `1`…`5` stars, and
/// clearing removes the property; labels are the English names "Red",
/// "Yellow", "Green", "Blue", "Purple". Other stored values (another app's
/// custom label, a rating outside −1…5) are kept as text, shown as none,
/// and left untouched unless the user changes that field.
public struct SidecarFields: Sendable, Hashable, Codable, CustomStringConvertible {
    public var rating: String?
    public var label: String?

    public init(rating: String? = nil, label: String? = nil) {
        self.rating = rating
        self.label = label
    }

    /// No rating, no label.
    public static let empty = SidecarFields()

    /// The fields that store `score`.
    public init(_ score: Score) {
        rating = Self.ratingText(score)
        label = score.label.map(Self.labelName)
    }

    /// The score these fields mean. Unknown values read as none.
    public var score: Score {
        let label = label.flatMap(Self.colorLabel(named:))
        // As the Mac app reads it: the text must be a whole number as is.
        let value: Int? = rating.flatMap { Int($0) }
        if value == -1 { return Score(label: label, isRejected: true) }
        if let value, let stars = Rating(value), stars != .unrated { return Score(rating: stars, label: label) }
        return Score(label: label)
    }

    static func ratingText(_ score: Score) -> String? {
        if score.isRejected { return "-1" }
        return score.rating == .unrated ? nil : String(score.rating.stars)
    }

    public static func labelName(_ label: ColorLabel) -> String {
        switch label {
        case .red: "Red"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        }
    }

    /// Exact English name, as the Mac app matches it.
    public static func colorLabel(named name: String) -> ColorLabel? {
        ColorLabel.allCases.first { labelName($0) == name }
    }

    public var description: String {
        "rating \(rating.map { "\"\($0)\"" } ?? "none"), label \(label.map { "\"\($0)\"" } ?? "none")"
    }
}

/// What a write should change. `nil` leaves a field alone; `.some(nil)`
/// removes it; `.some(value)` sets it.
public struct SidecarIntent: Sendable, Hashable {
    public var rating: String??
    public var label: String??

    public init(rating: String?? = nil, label: String?? = nil) {
        self.rating = rating
        self.label = label
    }

    /// Changes the rating part of a score (rating and reject share `xmp:Rating`).
    public static func rating(of score: Score) -> SidecarIntent {
        SidecarIntent(rating: .some(SidecarFields.ratingText(score)))
    }

    public static func label(_ label: ColorLabel?) -> SidecarIntent {
        SidecarIntent(label: .some(label.map(SidecarFields.labelName)))
    }

    /// Both fields of `score`.
    public static func score(_ score: Score) -> SidecarIntent {
        let f = SidecarFields(score)
        return SidecarIntent(rating: .some(f.rating), label: .some(f.label))
    }

    public var isEmpty: Bool { rating == nil && label == nil }

    /// `fields` with this intent applied.
    public func applied(to fields: SidecarFields) -> SidecarFields {
        var out = fields
        if let rating { out.rating = rating }
        if let label { out.label = label }
        return out
    }

    /// Later intents win field by field (rapid presses collapse to one write).
    public func merged(with later: SidecarIntent) -> SidecarIntent {
        SidecarIntent(rating: later.rating ?? rating, label: later.label ?? label)
    }

    /// The fields `onDisk` doesn't hold yet. A field already holding the
    /// value it's set to needs no write, whatever started it: the journal's
    /// confirm and the write queue both settle a verified write by this.
    public func notYet(on onDisk: SidecarFields) -> SidecarIntent {
        var out = self
        if let r = rating, r == onDisk.rating { out.rating = nil }
        if let l = label, l == onDisk.label { out.label = nil }
        return out
    }
}
