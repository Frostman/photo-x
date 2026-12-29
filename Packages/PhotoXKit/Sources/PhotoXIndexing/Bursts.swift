import PhotoXModel

/// A shoot's bursts: runs of frames from one press of the shutter, found
/// from the camera's own counters (no time gap alone can tell two bursts
/// apart: frames 0.2 s apart, bursts as close as 0.38 s).
///
/// Worked out in the shoot's photo order (by name), so a burst is always a
/// contiguous run there: what the grid and the viewer show. A folder holds
/// one camera's numbering, so its frames are in shooting order; a burst
/// never runs from one folder into the next.
public struct Bursts: Sendable, Equatable {
    /// Each burst's positions in the photo list, in order; two frames or more.
    public let ranges: [Range<Int>]
    /// The burst (index into `ranges`) at each position, nil for a single shot.
    private let byPosition: [Int?]

    public init(_ photos: [IndexedPhoto]) {
        self.init(frames: photos.map { BurstDetector.Frame($0.metadata, folder: $0.photo.folder) })
    }

    public init(frames: [BurstDetector.Frame]) {
        ranges = BurstDetector.bursts(frames)
        var byPosition = [Int?](repeating: nil, count: frames.count)
        for (b, range) in ranges.enumerated() {
            for position in range { byPosition[position] = b }
        }
        self.byPosition = byPosition
    }

    /// The burst `position` is in, as an index into `ranges`.
    public func burst(at position: Int) -> Int? {
        byPosition.indices.contains(position) ? byPosition[position] : nil
    }

    /// The burst's positions, when `position` is in one.
    public func range(at position: Int) -> Range<Int>? { burst(at: position).map { ranges[$0] } }

    public var isEmpty: Bool { ranges.isEmpty }
}

/// Which consecutive frames belong to one burst.
public enum BurstDetector {
    /// What the detector reads of a photo.
    public struct Frame: Sendable, Equatable {
        /// Seconds on the camera's clock.
        public var time: Double?
        /// The frame's place in its burst, 0-based (Sony block 0x9400):
        /// 0 starts a burst, and every single shot is 0 too.
        public var fileIndex: Int?
        /// Counts up by one inside a burst (Sony 0xb04a); 0 on single shots.
        public var sequenceNumber: Int?
        /// Drive mode (Sony 0xb049): 2 continuous, 0 single; brackets and
        /// other modes are other values.
        public var releaseMode: Int?
        /// The subfolder its photo is in.
        public var folder = ""

        public init(time: Double?, fileIndex: Int?, sequenceNumber: Int?, releaseMode: Int?, folder: String = "") {
            self.time = time
            self.fileIndex = fileIndex
            self.sequenceNumber = sequenceNumber
            self.releaseMode = releaseMode
            self.folder = folder
        }

        public init(_ metadata: PhotoMetadata?, folder: String = "") {
            self.init(time: metadata?.captureTime?.cameraClockSeconds, fileIndex: metadata?.sony?.sequenceFileIndex,
                      sequenceNumber: metadata?.sony?.sequenceNumber, releaseMode: metadata?.sony?.releaseMode, folder: folder)
        }

        /// Shot in continuous drive. Only that groups for now: brackets,
        /// focus bracketing, pixel shift and intervals stay single photos
        /// until real A1 II files show how they're tagged. Without a drive
        /// mode, a running sequence number counts.
        var isContinuous: Bool {
            if let releaseMode { return releaseMode == 2 }
            return (sequenceNumber ?? 0) > 0
        }
    }

    /// The longest gap between two frames of one burst, in seconds (the
    /// slowest drive, Lo mechanical, is about 0.33 s a frame).
    public static let maxGap = 1.0

    /// The bursts among `frames`, as ranges of positions, in order.
    public static func bursts(_ frames: [Frame]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        for i in frames.indices.dropFirst() where !joins(frames[i - 1], frames[i]) {
            if i - start >= 2 { result.append(start ..< i) }
            start = i
        }
        if frames.count - start >= 2 { result.append(start ..< frames.count) }
        return result
    }

    /// Whether `frame` carries on the burst `previous` is in.
    static func joins(_ previous: Frame, _ frame: Frame) -> Bool {
        guard previous.folder == frame.folder, previous.isContinuous, frame.isContinuous,
              let t0 = previous.time, let t1 = frame.time, t1 >= t0, t1 - t0 <= maxGap else { return false }
        if let a = previous.fileIndex, let b = frame.fileIndex {
            // "Greater", not "one more": a frame deleted in the camera
            // doesn't split its burst. 0 always starts a new one.
            return b > a
        }
        // Without the frame index (other bodies, edited files): the Mac's
        // rule, the sequence number one more than the previous frame's.
        guard let a = previous.sequenceNumber, let b = frame.sequenceNumber else { return false }
        return b == a + 1
    }
}
