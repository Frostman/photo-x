/// What a button, value list or key asks for. Taps never clear or
/// un-reject (except a Star tap on a rejected photo, which sets the stars);
/// clearing and un-rejecting are always explicit.
public enum ScoreAction: Sendable, Equatable {
    /// Star button: the default rating.
    case starTap(default: Rating)
    /// Reject button or R.
    case rejectTap
    /// Unreject, in the Reject button's place on a rejected photo: back to
    /// unrated, the label kept.
    case unreject
    /// Value list k★ or key 1–5.
    case setRating(Rating)
    /// Value list Clear or key 0: unrated and not rejected.
    case clearRating
    /// Label button: the default colour.
    case labelTap(default: ColorLabel)
    /// Value list colour or None, or ⇧1–5 / ⇧0.
    case setLabel(ColorLabel?)

    /// Star and Reject taps (and their keys) move on when "Next photo
    /// after rating" is on; Unreject (fixing this photo) and label changes
    /// never do.
    public var movesToNextPhoto: Bool {
        switch self {
        case .starTap, .rejectTap, .setRating, .clearRating: true
        case .unreject, .labelTap, .setLabel: false
        }
    }
}

extension Score {
    /// The score after `action`.
    public func applying(_ action: ScoreAction) -> Score {
        var s = self
        switch action {
        case .starTap(let d): s.rate(d == .unrated ? Rating(1)! : d)
        case .rejectTap: if !s.isRejected { s.reject() }
        case .unreject: if s.isRejected { s.clearRating() }
        case .setRating(let r): r == .unrated ? s.clearRating() : s.rate(r)
        case .clearRating: s.clearRating()
        case .labelTap(let c): s.label = c
        case .setLabel(let c): s.label = c
        }
        return s
    }
}
