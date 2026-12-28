import PhotoXModel

/// What a shoot holds, for the folder info: from the index, nothing is read.
public struct ShootContents: Sendable, Equatable {
    public var photos = 0
    /// RAW + HIF/JPG pairs, RAW alone, HIF/JPG alone.
    public var pairs = 0
    public var rawOnly = 0
    public var compressedOnly = 0
    /// Video clips (counted in `photos` too), and their length in seconds.
    public var clips = 0
    public var clipSeconds = 0.0
    public var sidecars = 0
    /// The photos' files: images, sidecars, voice memos and ignored copies.
    public var bytes: Int64 = 0
    public var first: CaptureTime?
    public var last: CaptureTime?
    public var days = 0
    public var cameras: [String] = []
    public var lenses: [String] = []

    public init(_ index: ShootIndex) {
        var cameras = Set<String>(), lenses = Set<String>(), days = Set<Int>()
        var firstKey: (Int, Int, Int, Int, Int, Int)?, lastKey: (Int, Int, Int, Int, Int, Int)?
        for p in index.photos {
            photos += 1
            let photo = p.photo
            switch (photo.raw != nil, photo.compressed != nil) {
            case (true, true): pairs += 1
            case (true, false): rawOnly += 1
            case (false, true): compressedOnly += 1
            default: break
            }
            if photo.clip != nil {
                clips += 1
                clipSeconds += p.clip?.duration ?? 0
            }
            if photo.sidecar != nil { sidecars += 1 }
            for file in photo.files { bytes += file.fingerprint.size }
            guard let m = p.metadata else { continue }
            if let t = m.captureTime {
                let key = (t.year, t.month, t.day, t.hour, t.minute, t.second)
                if firstKey.map({ key < $0 }) ?? true { firstKey = key; first = t }
                if lastKey.map({ key > $0 }) ?? true { lastKey = key; last = t }
                days.insert(t.year * 10000 + t.month * 100 + t.day)
            }
            if let model = m.model, !model.isEmpty { cameras.insert(model) }
            if let lens = m.lensModel, !lens.isEmpty { lenses.insert(lens) }
        }
        self.days = days.count
        self.cameras = cameras.sorted()
        self.lenses = lenses.sorted()
    }
}
