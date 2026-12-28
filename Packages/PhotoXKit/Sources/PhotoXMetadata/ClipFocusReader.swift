import Foundation
import PhotoXFiles
import PhotoXModel

/// The camera's focus frame for each picture of a clip, read a second of
/// video at a time from its per-frame data (`FrameData`). The proxy holds
/// the same data as the full video, in fewer bytes.
public struct ClipFocusReader: Sendable {
    /// A focus frame in unit coordinates of the picture as stored (origin
    /// top left).
    public struct Box: Sendable, Equatable {
        public var x, y, width, height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            (self.x, self.y, self.width, self.height) = (x, y, width, height)
        }
    }

    /// Pictures a second, and how many the clip has.
    public let frameRate: Double
    public let count: Int
    private let file: URL
    private let places: MovieFile.SamplePlaces

    /// nil when `file` has no per-frame data. Two small reads.
    public init?(_ file: URL, using fs: some FileSystem) throws(FileSystemError) {
        let size = try fs.fingerprint(of: file).size
        guard let track = try MovieFile.read(file, size: size, using: fs)?.frameData, let places = track.places,
              let rate = track.rate, places.size <= ClipReader.maxRecord else { return nil }
        self.file = file
        self.places = places
        frameRate = rate
        count = track.samples
    }

    /// How long the focus frame's data trails the picture it belongs to:
    /// measured as 8 pictures at 59.94p against the subject's place in the
    /// picture. Taken as a time; other rates aren't measured.
    static let delay = 8 * 1001.0 / 60_000

    /// The record that belongs to picture `n`.
    func record(forPicture n: Int) -> Int { min(n + Int((Self.delay * frameRate).rounded()), count - 1) }

    /// Focus frames of the pictures in `range` (nil: none, or no data), one
    /// read for each run of records that lie together. At most
    /// `maxPictures` of them.
    public func boxes(_ range: Range<Int>, using fs: some FileSystem) throws(FileSystemError) -> [Box?] {
        let range = range.clamped(to: 0 ..< count).prefix(Self.maxPictures)
        guard let first = range.first, let last = range.last else { return [] }
        let from = record(forPicture: first), to = record(forPicture: last)
        var records: [Box?] = []
        var at = from
        while at <= to {
            guard let start = places.offset(of: at) else { break }
            var end = at + 1
            while end <= to, end - at < Self.maxRecords, places.offset(of: end) == start.addingReportingOverflow(Int64((end - at) * places.size)).partialValue { end += 1 }
            let bytes = [UInt8](try fs.read(file, offset: start, length: (end - at) * places.size))
            for i in 0 ..< end - at {
                let slice = bytes.dropFirst(i * places.size).prefix(places.size)
                records.append(slice.count == places.size ? FrameData(Array(slice))?.focusFrame : nil)
            }
            at = end
        }
        return range.map { n in
            let i = record(forPicture: n) - from
            return records.indices.contains(i) ? records[i] : nil
        }
    }

    /// The most records read at once (about 2 MB of the full video's).
    static let maxRecords = 64
    static let maxPictures = 1000
}
