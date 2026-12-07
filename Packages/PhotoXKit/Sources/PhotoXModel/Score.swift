/// What the user decided about a photo: rating, colour label, reject.
/// Stored only in the photo's sidecar (`xmp:Rating`, `xmp:Label`).
///
/// Rating and reject don't combine: rejecting clears the stars and rating
/// un-rejects, so a rejected score always has rating 0.
public struct Score: Sendable, Hashable, Codable {
    public private(set) var rating: Rating
    public var label: ColorLabel?
    public private(set) var isRejected: Bool

    public init(rating: Rating = .unrated, label: ColorLabel? = nil, isRejected: Bool = false) {
        self.rating = isRejected ? .unrated : rating
        self.label = label
        self.isRejected = isRejected
    }

    /// Unrated, unlabelled, not rejected.
    public static let none = Score()

    /// Sets the stars and ends a reject.
    public mutating func rate(_ rating: Rating) {
        self.rating = rating
        isRejected = false
    }

    /// Rejects and clears the stars.
    public mutating func reject() {
        rating = .unrated
        isRejected = true
    }

    /// Unrated and not rejected (the label stays).
    public mutating func clearRating() {
        rating = .unrated
        isRejected = false
    }

    /// Rating 0 and not rejected. UI counts say "unrated", never "unscored".
    public var isUnrated: Bool { rating == .unrated && !isRejected }
}

/// 0–5 stars; 0 is unrated.
public struct Rating: Sendable, Hashable, Codable, Comparable, CustomStringConvertible {
    public let stars: Int

    /// nil outside 0…5.
    public init?(_ stars: Int) {
        guard (0...5).contains(stars) else { return nil }
        self.stars = stars
    }

    private init(unchecked stars: Int) { self.stars = stars }

    public static let unrated = Rating(unchecked: 0)

    public static func < (a: Rating, b: Rating) -> Bool { a.stars < b.stars }
    public var description: String { "\(stars)★" }

    public init(from decoder: any Decoder) throws {
        let stars = try decoder.singleValueContainer().decode(Int.self)
        guard let rating = Rating(stars) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "rating \(stars) outside 0…5"))
        }
        self = rating
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(stars)
    }
}

/// Colour label. "No label" is `nil` (`ColorLabel?`).
public enum ColorLabel: String, Sendable, Hashable, Codable, CaseIterable {
    case red, yellow, green, blue, purple
}
