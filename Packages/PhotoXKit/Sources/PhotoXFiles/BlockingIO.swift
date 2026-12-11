import Dispatch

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
}
