import Foundation
import Observation

/// Culling in the viewer. One value per photo, the Mac app's `xmp:Rating`
/// model: -1 = rejected, 0 = none, 1–5 = stars. Setting it flashes the
/// choice on the photo, then moves to the next photo.
///
/// In memory only, unless the folder's "Write XMP" switch is on: then the
/// ratings already in the sidecars are shown, and every change goes to
/// `<stem>.xmp` through `XMPWriteQueue`.
@MainActor
@Observable
final class DemoCulling {
    /// What the flash overlay shows; nil when nothing is flashing.
    private(set) var flash: String?

    private var ratings: [String: Int] = [:]
    private var loaded = false
    private var advance: Task<Void, Never>?
    private var flashGeneration = 0

    /// How long the choice shows before the next photo comes up.
    static let flashBeforeNext: Duration = .milliseconds(250)

    /// With XMP writes on: takes the ratings already in the sidecars, once,
    /// after the session has read them (culling is blocked until then).
    func load(_ session: ViewerSession) {
        guard !loaded, session.xmpLoaded else { return }
        loaded = true
        ratings = session.xmpRatings
    }

    /// Rating is allowed: sidecars are read, and this photo's XMP could be
    /// (otherwise its real rating is unknown and a change could lower it).
    private func allowed(_ entry: PhotoEntry, _ session: ViewerSession) -> Bool {
        guard session.xmpLoaded else { return false }
        load(session)
        if session.xmpUnreadable.contains(entry.commonPath) {
            show("This photo's XMP can't be read: not rated", then: nil)
            return false
        }
        return true
    }

    private func persist(_ entry: PhotoEntry, _ session: ViewerSession) {
        session.noteXMPRating(ratings[entry.commonPath], for: entry.commonPath)
        session.xmpWriter?.set(ratings[entry.commonPath], for: entry)
    }

    /// -1 rejected, 0 none, 1–5 stars, for any photo (the grid's badges).
    func rating(of entry: PhotoEntry) -> Int { ratings[entry.commonPath] ?? 0 }

    /// -1 rejected, 0 none, 1–5 stars.
    func rating(for session: ViewerSession) -> Int {
        session.entry.map { ratings[$0.commonPath] ?? 0 } ?? 0
    }

    /// Slider: 1–5 sets the stars (un-rejecting) and moves on; 0 clears
    /// everything, reject included, and stays.
    func rate(_ stars: Int, in session: ViewerSession) {
        guard let entry = session.entry, allowed(entry, session) else { return }
        let stars = min(max(stars, 0), 5)
        ratings[entry.commonPath] = stars == 0 ? nil : stars
        persist(entry, session)
        show(stars == 0 ? "Cleared" : Self.stars(stars), then: stars == 0 ? nil : session)
    }

    /// ✓ Keep: 1 star if the photo has none (or was rejected); a photo that
    /// already has stars keeps them. Either way, moves on.
    func keep(in session: ViewerSession) {
        guard let entry = session.entry, allowed(entry, session) else { return }
        let current = ratings[entry.commonPath] ?? 0
        let kept = min(max(current, 1), 5)
        ratings[entry.commonPath] = kept
        persist(entry, session)
        show("✓ Keep  " + Self.stars(kept), then: session)
    }

    /// ✕ Reject (replaces any stars) and moves on; on a rejected photo it
    /// clears the reject and stays.
    func toggleReject(in session: ViewerSession) {
        guard let entry = session.entry, allowed(entry, session) else { return }
        if ratings[entry.commonPath] == -1 {
            ratings[entry.commonPath] = nil
            persist(entry, session)
            show("Reject cleared", then: nil)
        } else {
            ratings[entry.commonPath] = -1
            persist(entry, session)
            show("✕ Reject", then: session)
        }
    }

    static func stars(_ n: Int) -> String {
        let n = min(max(n, 0), 5)
        return String(repeating: "★", count: n) + String(repeating: "☆", count: 5 - n)
    }

    private func show(_ text: String, then session: ViewerSession?) {
        advance?.cancel()
        flashGeneration += 1
        let generation = flashGeneration
        flash = text
        let from = session?.index
        advance = Task { [weak self] in
            try? await Task.sleep(for: Self.flashBeforeNext)
            guard !Task.isCancelled else { return }
            // Only if the user hasn't moved on by themselves meanwhile.
            if let session, let from, session.index == from { session.step(1) }
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled, self.flashGeneration == generation else { return }
            self.flash = nil
        }
    }

    func cancel() {
        advance?.cancel()
        flash = nil
    }
}
