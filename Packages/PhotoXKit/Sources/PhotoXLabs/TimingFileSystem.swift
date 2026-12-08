import Foundation
import PhotoXFiles
import PhotoXModel

/// Median, 95th percentile and max of a set of samples (milliseconds or MB/s).
public struct Stats: Codable, Sendable, Equatable {
    public var n: Int
    public var min: Double
    public var p50: Double
    public var p95: Double
    public var max: Double

    public init(_ samples: [Double]) {
        let s = samples.sorted()
        n = s.count
        min = Self.round(s.first ?? 0)
        func at(_ p: Double) -> Double {
            guard !s.isEmpty else { return 0 }
            return s[Swift.min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
        }
        p50 = Self.round(at(0.5))
        p95 = Self.round(at(0.95))
        max = Self.round(s.last ?? 0)
    }

    static func round(_ v: Double) -> Double { (v * 100).rounded() / 100 }
}

/// Wraps a file system and times every call, so a benchmark can run the
/// real indexer and image loader and still see each kind of file access.
/// Reads of `.xmp` files count as sidecar reads, every other read as a
/// photo read. Adds nothing of its own: every call goes to `base`.
public final class TimingFileSystem: FileSystem, @unchecked Sendable {
    public struct Sample: Sendable, Equatable {
        public var ms: Double
        public var bytes: Int
    }

    public enum Kind: Sendable, Hashable {
        case list, fingerprint, photoRead, sidecarRead
    }

    private let base: any FileSystem
    private let clock: @Sendable () -> Double
    private let lock = NSLock()
    private var samples: [Kind: [Sample]] = [:]

    /// `clock` returns seconds (tests pass a fake one).
    public init(_ base: any FileSystem,
                clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.base = base
        self.clock = clock
    }

    public func samples(_ kind: Kind) -> [Sample] { lock.withLock { samples[kind] ?? [] } }

    public func reset() { lock.withLock { samples.removeAll() } }

    private func timed<T>(_ kind: Kind, _ body: () throws(FileSystemError) -> T,
                          bytes: (T) -> Int = { _ in 0 }) throws(FileSystemError) -> T {
        let start = clock()
        let value = try body()
        let sample = Sample(ms: (clock() - start) * 1000, bytes: bytes(value))
        lock.withLock { samples[kind, default: []].append(sample) }
        return value
    }

    public func names(in folder: URL) throws(FileSystemError) -> [String] {
        try timed(.list) { () throws(FileSystemError) in try base.names(in: folder) }
    }

    public func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        try timed(.fingerprint) { () throws(FileSystemError) in try base.fingerprint(of: file) }
    }

    public func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        let kind: Kind = file.pathExtension.lowercased() == "xmp" ? .sidecarRead : .photoRead
        return try timed(kind, { () throws(FileSystemError) in try base.read(file, offset: offset, length: length) },
                         bytes: { $0.count })
    }
}
