import Foundation
import Observation

/// Demo ratings and pick/reject for the viewer: in memory only, never
/// written anywhere (the probe is read-only). Setting a rating or a flag
/// flashes it on the photo, then moves to the next photo.
@MainActor
@Observable
final class DemoCulling {
    enum Flag { case pick, reject }

    /// What the flash overlay shows; nil when nothing is flashing.
    private(set) var flash: String?

    private var ratings: [String: Int] = [:]
    private var flags: [String: Flag] = [:]
    private var advance: Task<Void, Never>?
    private var flashGeneration = 0

    /// How long the choice shows before the next photo comes up.
    static let flashBeforeNext: Duration = .milliseconds(250)

    func rating(for session: ViewerSession) -> Int {
        session.entry.map { ratings[$0.commonPath] ?? 0 } ?? 0
    }

    func flag(for session: ViewerSession) -> Flag? {
        session.entry.flatMap { flags[$0.commonPath] }
    }

    /// 1–5 sets the rating and moves on; 0 clears it and stays.
    func rate(_ stars: Int, in session: ViewerSession) {
        guard let entry = session.entry else { return }
        let stars = min(max(stars, 0), 5)
        ratings[entry.commonPath] = stars == 0 ? nil : stars
        show(stars == 0 ? "Rating cleared" : Self.stars(stars), then: stars == 0 ? nil : session)
    }

    /// Sets the flag and moves on; tapping the flag that's already set clears it and stays.
    func toggle(_ flag: Flag, in session: ViewerSession) {
        guard let entry = session.entry else { return }
        if flags[entry.commonPath] == flag {
            flags[entry.commonPath] = nil
            show(flag == .pick ? "Pick cleared" : "Reject cleared", then: nil)
        } else {
            flags[entry.commonPath] = flag
            show(flag == .pick ? "✓ Pick" : "✕ Reject", then: session)
        }
    }

    static func stars(_ n: Int) -> String {
        String(repeating: "★", count: n) + String(repeating: "☆", count: 5 - n)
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
