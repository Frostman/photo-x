import Dispatch
import Synchronization

/// Runs blocking file work (reads, writes, decodes of what was read) on
/// Dispatch threads instead of Swift's cooperative pool. A read that hangs
/// on a slow card or a dropped share then holds one of these threads, not a
/// pool thread: the pool (actors, the main actor's hops, the sidecar write
/// queue) keeps running however many reads are stuck.
///
/// The sidecar write queue runs its I/O on its own serial queue (`run(on:)`),
/// so writes never wait behind bulk reads either. Callers keep their own
/// limits on how much runs at once (the indexer's `inFlight`, the viewer's
/// `maxLoads`): `bulk` has none, so stuck work from abandoned reads adds
/// up until it's released.
public enum BlockingIO {
    private static let bulk = DispatchQueue(label: "photox.io.bulk", qos: .userInitiated, attributes: .concurrent)

    /// Reads, decodes, copies.
    public static func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await run(on: bulk, body)
    }

    /// On `queue` (e.g. a serial queue of one's own).
    public static func run<T: Sendable>(on queue: DispatchQueue, _ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    /// `body` for each of `count` indexes, `lanes` at a time, on `bulk`'s
    /// threads; returns when all are done. `tick` is called on the caller's
    /// thread, about ten times a second and at the end, with how many are
    /// done; false starts no more of them. Blocks its caller, so it's called
    /// from one of these threads, never from the cooperative pool.
    public static func each(_ count: Int, lanes: Int, tick: (_ done: Int) -> Bool = { _ in true }, _ body: @escaping @Sendable (Int) -> Void) {
        guard count > 0 else { return }
        let state = Mutex((next: 0, done: 0, stopped: false)), group = DispatchGroup()
        for _ in 0 ..< min(max(1, lanes), count) {
            bulk.async(group: group) {
                while let i = state.withLock({ s -> Int? in
                    guard s.next < count, !s.stopped else { return nil }
                    defer { s.next += 1 }
                    return s.next
                }) {
                    body(i)
                    state.withLock { $0.done += 1 }
                }
            }
        }
        repeat {
            if !tick(state.withLock { $0.done }) { state.withLock { $0.stopped = true } }
        } while group.wait(timeout: .now() + .milliseconds(100)) == .timedOut
        _ = tick(state.withLock { $0.done })
    }
}
