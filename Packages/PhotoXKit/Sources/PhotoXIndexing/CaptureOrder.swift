import PhotoXModel

/// Photos and video clips in one line of time. Used only where there are
/// both: clips count from C0001 on their own, so their names can't place
/// them among photos. Everything it needs was read while indexing.
enum CaptureOrder {
    /// `photos`, in file order, by capture time. A burst stays together, at
    /// its first frame's time. One without a time stays with the one before
    /// it by name. Unchanged unless there are photos and clips that say when
    /// they were taken.
    static func sorted(_ photos: [IndexedPhoto]) -> [IndexedPhoto] {
        func has(clip: Bool) -> Bool { photos.contains { ($0.photo.clip != nil) == clip && $0.metadata?.captureTime != nil } }
        guard has(clip: true), has(clip: false) else { return photos }
        let times = photos.map(\.metadata?.captureTime)
        // Every one says its time zone: the real time. Else the camera's
        // clock as it was set, for all of them.
        let zoned = times.allSatisfy { $0 == nil || $0?.utcOffsetMinutes != nil }
        func seconds(_ time: CaptureTime) -> Double { time.cameraClockSeconds - (zoned ? Double(time.utcOffsetMinutes ?? 0) * 60 : 0) }

        let bursts = Bursts(photos)
        var units: [(time: Double?, photos: Range<Int>)] = []
        var i = 0
        while i < photos.count {
            let range = bursts.range(at: i) ?? i ..< i + 1
            units.append((times[range].lazy.compactMap { $0.map(seconds) }.first, range))
            i = range.upperBound
        }
        var last = units.lazy.compactMap(\.time).first ?? 0
        let placed = units.enumerated().map { n, unit -> (time: Double, n: Int, photos: Range<Int>) in
            if let time = unit.time { last = time }
            return (last, n, unit.photos)
        }
        return placed.sorted { ($0.time, $0.n) < ($1.time, $1.n) }.flatMap { photos[$0.photos] }
    }
}

extension ShootIndex {
    /// The same shoot in its folders' order (a card with dividers), its
    /// videos last, or by capture time where it has photos and videos. Only
    /// a card's order can change.
    public func ordered(byFolder: Bool) -> ShootIndex {
        guard let card, card.videos != nil else { return self }
        let rank = Dictionary((card.folders + [card.videos].compactMap(\.self)).enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var index = self
        let files = photos.sorted { a, b in
            let (x, y) = (rank[a.photo.folder] ?? 0, rank[b.photo.folder] ?? 0)
            if x != y { return x < y }
            let (p, q) = (a.photo.stem.lowercased(), b.photo.stem.lowercased())
            return p == q ? a.id < b.id : p < q
        }
        index.photos = byFolder ? files : CaptureOrder.sorted(files)
        return index
    }
}
