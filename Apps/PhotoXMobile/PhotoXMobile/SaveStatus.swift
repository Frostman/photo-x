import Foundation
import PhotoXFiles
import PhotoXSidecar

/// Whether a shoot's scores are on disk (save status, SS1–SS3), best to
/// worst. The open shoot shows its worst.
enum SaveState: Int, Comparable, Sendable {
    /// Nothing left to save.
    case saved
    /// A change has been on its way to disk for over a second.
    case saving
    /// PhotoX tries again by itself: a write isn't answering (and every
    /// write waits behind it), or a saved server is unreachable with its
    /// next try scheduled.
    case waiting
    /// Only the user can settle it: a failed save, a conflict, an
    /// interrupted save, earlier changes that can't be matched, or saving
    /// stopped on this device.
    case needsYou

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// One photo's state from its write status. `stalled`: a write
    /// somewhere isn't answering, so every other write waits behind it.
    /// `reconnecting`: the photo's storage stopped answering and PhotoX is
    /// looking at it again by itself (`Reconnector`): its scores wait,
    /// whether queued between tries or failed for want of a connection. A
    /// failure PhotoX doesn't provably try again by itself needs the user.
    static func of(_ status: SidecarWriteQueue.Status, stalled: Bool, reconnecting: Bool) -> SaveState {
        switch status {
        case .written: .saved
        case .pending: stalled || reconnecting ? .waiting : .saving
        // Running too long, or waiting to try again after that.
        case .slow: .waiting
        case .failed(let error, _): reconnecting && error.isConnectionTrouble ? .waiting : .needsYou
        case .changedElsewhere, .leftover: .needsYou
        }
    }
}

/// The one rule every surface reads write statuses by (the banner, tiles,
/// the list of unsaved scores, the start screen, the close count): a
/// snapshot of what PhotoX is waiting on, taken once per pass.
@MainActor struct SaveClassifier {
    /// A write somewhere isn't answering: every other write waits behind it.
    var stalled: Bool
    /// The photo's storage is being reconnected by itself.
    var reconnecting: @MainActor (SidecarLocation?) -> Bool
    /// Its storage's trouble is in its quiet first 30 s.
    var quiet: @MainActor (SidecarLocation?) -> Bool = { _ in false }
    /// The write every other one waits behind is in its quiet first 30 s.
    var stallQuiet = false

    /// Connection trouble shows only as saving for its first 30 s (owner,
    /// 2026-12-26: reconnect quietly, then tell the user), then as waiting.
    func state(_ status: SidecarWriteQueue.Status, at location: SidecarLocation?) -> SaveState {
        let reconnecting = reconnecting(location)
        let state = SaveState.of(status, stalled: stalled, reconnecting: reconnecting)
        guard state == .waiting else { return state }
        return (reconnecting ? quiet(location) : stalled && stallQuiet) ? .saving : .waiting
    }
}

/// The open shoot's save status: its worst state, and how many photos are
/// in it ("3 waiting"). Saving may show with no count while it holds its
/// last second.
struct SaveSummary: Equatable, Sendable {
    var state: SaveState
    var count: Int

    static let saved = SaveSummary(state: .saved, count: 0)

    /// `states`: each photo's with a change not on disk. `earlier`: earlier
    /// sessions' changes left for the user (never written by themselves).
    /// `stopped`: nothing can be saved on this device (the journal).
    /// `savingShown`/`saving`: whether "Saving" shows now, and how many
    /// photos have been saving for over a second.
    static func of(states: some Sequence<SaveState>, earlier: Int, stopped: Bool, savingShown: Bool, saving: Int) -> SaveSummary {
        var needs = earlier, waiting = 0
        for s in states {
            switch s {
            case .needsYou: needs += 1
            case .waiting: waiting += 1
            case .saving, .saved: break
            }
        }
        if needs > 0 || stopped { return SaveSummary(state: .needsYou, count: needs) }
        if waiting > 0 { return SaveSummary(state: .waiting, count: waiting) }
        if savingShown { return SaveSummary(state: .saving, count: saving) }
        return .saved
    }
}

/// "Saving" without flicker (owner, 2026-12-26): it shows only once the
/// oldest change on its way has taken over a second (on a card each save
/// lands in milliseconds, so fast culling never shows it), then stays
/// while anything is saving and for at least a second in all.
struct SavingIndicator: Equatable, Sendable {
    static let after: Duration = .seconds(1)
    static let atLeast: Duration = .seconds(1)
    private(set) var shownAt: ContinuousClock.Instant?

    /// Whether "Saving" shows at `now`, given when the oldest change still
    /// on its way started (nil: none), and when to look again (nil: at the
    /// next change).
    mutating func update(oldest: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> (shows: Bool, next: ContinuousClock.Instant?) {
        if let oldest {
            if shownAt != nil || now - oldest >= Self.after {
                if shownAt == nil { shownAt = now }
                return (true, nil)
            }
            return (false, oldest + Self.after)
        }
        if let shownAt, now - shownAt < Self.atLeast { return (true, shownAt + Self.atLeast) }
        shownAt = nil
        return (false, nil)
    }

    /// Photos saving for over a second at `now` (their tiles show it), and
    /// when the next one will have been (nil: none).
    static func photos(since: [String: ContinuousClock.Instant], now: ContinuousClock.Instant) -> (ids: Set<String>, next: ContinuousClock.Instant?) {
        var ids: Set<String> = [], next: ContinuousClock.Instant?
        for (id, start) in since {
            let due = start + after
            if now >= due { ids.insert(id) } else { next = min(next ?? due, due) }
        }
        return (ids, next)
    }
}
