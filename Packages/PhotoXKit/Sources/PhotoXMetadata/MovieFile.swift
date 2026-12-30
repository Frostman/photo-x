import Foundation
import PhotoXFiles
import PhotoXModel

/// The parts of an MP4 PhotoX reads: its index (`moov`) and the camera's
/// description (`meta`). Written from the public ISO base media file format
/// and bytes measured in our own clips. Sony puts both after the picture
/// data, so they take two reads: the first bytes say where the data ends.
/// Other apps may write the index first; that works too.
struct MovieFile: Sendable, Equatable {
    struct Track: Sendable, Equatable {
        /// `vide`, `soun`, or `meta` (the camera's per-frame data).
        var handler: String
        /// The first sample format's code.
        var format: String
        /// Units a second, and the length in them.
        var timescale: Int
        var duration: Int
        var width = 0, height = 0
        var samples = 0
        var bitDepth: Int?
        var chroma: Int?
        /// Where each sample is; only for the per-frame data.
        var places: SamplePlaces?

        var seconds: Double { timescale > 0 ? Double(duration) / Double(timescale) : 0 }
        /// Its samples a second; nil when that can't be true.
        var rate: Double? {
            guard seconds > 0, seconds <= MovieFile.longest, samples > 0 else { return nil }
            let rate = Double(samples) / seconds
            return (0.5 ... 1000).contains(rate) ? rate : nil
        }
    }

    /// Where a track's samples are in the file, all of one size.
    struct SamplePlaces: Sendable, Equatable {
        var size: Int
        var chunks: [Int64]
        /// Runs of chunks: the first (0-based) and its samples per chunk.
        var runs: [(first: Int, perChunk: Int)]
        var count: Int

        static func == (a: SamplePlaces, b: SamplePlaces) -> Bool {
            a.size == b.size && a.chunks == b.chunks && a.count == b.count
                && a.runs.map(\.first) == b.runs.map(\.first) && a.runs.map(\.perChunk) == b.runs.map(\.perChunk)
        }

        /// The file offset of sample `n`; nil when the file's numbers don't
        /// add up (a damaged one can say anything).
        func offset(of n: Int) -> Int64? {
            guard n >= 0, n < count else { return nil }
            var left = n
            for (i, run) in runs.enumerated() {
                let end = i + 1 < runs.count ? runs[i + 1].first : chunks.count
                // Overflowing: more than any sample number.
                let (count, over) = (end - run.first).multipliedReportingOverflow(by: run.perChunk)
                let holds = over ? Int.max : count
                if left < holds {
                    let chunk = run.first + left / run.perChunk
                    guard chunks.indices.contains(chunk) else { return nil }
                    let (inside, tooFar) = Int64(left % run.perChunk).multipliedReportingOverflow(by: Int64(size))
                    let (offset, past) = chunks[chunk].addingReportingOverflow(inside)
                    return tooFar || past || offset < 0 ? nil : offset
                }
                left -= holds
            }
            return nil
        }
    }

    var tracks: [Track] = []
    /// The camera's description, as stored.
    var description: Data?

    var video: Track? { tracks.first { $0.handler == "vide" } }
    var sound: Track? { tracks.first { $0.handler == "soun" } }
    var frameData: Track? { tracks.first { $0.format == "rtmd" } }

    /// The longest clip taken for one, in seconds (two days).
    static let longest = 172_800.0
    /// Bytes read to look at what's next in the file.
    static let headLength = 4096
    /// The most read at once: the index of hours of video.
    static let maxRead = 32 * 1024 * 1024
    /// The most boxes looked at: a camera's file has a handful, and each
    /// can cost a read.
    static let maxBoxes = 64

    /// nil when `file` isn't an MP4 PhotoX understands. The picture data is
    /// never read.
    static func read(_ file: URL, size: Int64, using fs: some FileSystem) throws(FileSystemError) -> MovieFile? {
        var bytes = Bytes([UInt8](try fs.read(file, offset: 0, length: headLength)), littleEndian: false)
        guard bytes.matches(4, "ftyp") else { return nil }
        var movie = MovieFile()
        /// Where `bytes` start in the file, and the box looked at.
        var base: Int64 = 0, at: Int64 = 0
        var pastPictures = false, boxes = 0
        while size - at >= 8, boxes < maxBoxes {
            boxes += 1
            if at + 16 > base + Int64(bytes.count), base + Int64(bytes.count) < size {
                // After the pictures only the index and the description are
                // left: all of it at once.
                let rest = size - at
                let length = pastPictures && rest <= Int64(maxRead) ? Int(rest) : headLength
                bytes = Bytes([UInt8](try fs.read(file, offset: at, length: length)), littleEndian: false)
                base = at
            }
            guard let box = Box(bytes, at: Int(at - base), limit: size - at) else { break }
            if box.type == "moov" || box.type == "meta" {
                if at + box.size > base + Int64(bytes.count) {
                    guard box.size <= Int64(maxRead) else { break }
                    bytes = Bytes([UInt8](try fs.read(file, offset: at, length: Int(box.size))), littleEndian: false)
                    base = at
                }
                // Cut short: the file changed, or a copy isn't complete.
                guard bytes.contains(Int(at - base), length: Int(box.size)) else { break }
                movie.take(box, in: bytes, at: Int(at - base))
            }
            // Written in pieces (some phones, drones, screen recordings):
            // hundreds more follow, and none says more.
            if box.type == "moof" { break }
            if box.type == "mdat" { pastPictures = true }
            at += box.size
        }
        return movie.tracks.isEmpty ? nil : movie
    }

    private struct Box {
        var type: String
        var size: Int64
        var header: Int

        /// nil at the end, or when the box makes no sense. A size of 0 runs
        /// to `limit`.
        init?(_ b: Bytes, at: Int, limit: Int64) {
            guard let short = b.u32(at), let name = b.slice(at + 4, length: 4) else { return nil }
            type = String(decoding: name, as: UTF8.self)
            header = 8
            size = Int64(short)
            if short == 1 {
                guard let long = b.u64(at + 8), long <= UInt64(Int64.max) else { return nil }
                size = Int64(long)
                header = 16
            } else if short == 0 {
                size = limit
            }
            guard size >= Int64(header), size <= limit else { return nil }
        }
    }

    private mutating func take(_ box: Box, in b: Bytes, at: Int) {
        let body = at + box.header, end = at + Int(box.size)
        switch box.type {
        case "moov":
            Self.each(in: b, body, end) { type, from, to in
                if type == "trak", let track = Self.track(b, from, to) { tracks.append(track) }
            }
        case "meta":
            // The XML starts somewhere in the box (after its own small boxes).
            guard let bytes = b.slice(body, length: end - body) else { return }
            let data = Data(bytes)
            guard let start = data.range(of: Data("<?xml".utf8)) else { return }
            let close = data.range(of: Data("</NonRealTimeMeta>".utf8))
            description = data[start.lowerBound ..< (close?.upperBound ?? data.endIndex)]
        default: break
        }
    }

    private static func each(in b: Bytes, _ from: Int, _ to: Int, _ body: (String, Int, Int) -> Void) {
        var at = from
        while at + 8 <= to, let box = Box(b, at: at, limit: Int64(to - at)) {
            body(box.type, at + box.header, at + Int(box.size))
            at += Int(box.size)
        }
    }

    private static func track(_ b: Bytes, _ from: Int, _ to: Int) -> Track? {
        var handler = "", format = "", timescale = 0, duration = 0, width = 0, height = 0
        var samples = 0, sampleSize = 0, chunks: [Int64] = [], runs: [(first: Int, perChunk: Int)] = []
        var bitDepth: Int?, chroma: Int?
        // The boxes that matter are three levels down.
        func walk(_ from: Int, _ to: Int, depth: Int = 0) {
            guard depth < 8 else { return }
            each(in: b, from, to) { type, from, to in
                switch type {
                case "mdia", "minf", "stbl": walk(from, to, depth: depth + 1)
                case "hdlr":
                    if let name = b.slice(from + 8, length: 4), handler.isEmpty { handler = String(decoding: name, as: UTF8.self) }
                case "mdhd":
                    if b.u8(from) == 1 {
                        timescale = Int(b.u32(from + 20) ?? 0)
                        duration = Int(clamping: b.u64(from + 24) ?? 0)
                    } else {
                        timescale = Int(b.u32(from + 12) ?? 0)
                        duration = Int(b.u32(from + 16) ?? 0)
                    }
                case "stsd":
                    guard let name = b.slice(from + 12, length: 4) else { return }
                    format = String(decoding: name, as: UTF8.self)
                    let entry = from + 8
                    if format == "hvc1" || format == "hev1" || format == "avc1" {
                        width = Int(b.u16(entry + 32) ?? 0)
                        height = Int(b.u16(entry + 34) ?? 0)
                        each(in: b, entry + 86, to) { type, from, _ in
                            // The HEVC decoder's settings: chroma format and luma depth.
                            guard type == "hvcC", let c = b.u8(from + 16), let d = b.u8(from + 17) else { return }
                            chroma = [1: 420, 2: 422, 3: 444][Int(c & 3)]
                            bitDepth = Int(d & 7) + 8
                        }
                    }
                case "stsz":
                    sampleSize = Int(b.u32(from + 4) ?? 0)
                    samples = Int(b.u32(from + 8) ?? 0)
                case "stco", "co64":
                    let count = Int(b.u32(from + 4) ?? 0), width = type == "stco" ? 4 : 8
                    guard count > 0, b.contains(from + 8, length: count.multipliedReportingOverflow(by: width).partialValue) else { return }
                    chunks = (0 ..< count).compactMap { b.uintBE(from + 8 + $0 * width, size: width).map { Int64(clamping: $0) } }
                case "stsc":
                    let count = Int(b.u32(from + 4) ?? 0)
                    guard count > 0, count < 1 << 20, b.contains(from + 8, length: count * 12) else { return }
                    runs = (0 ..< count).compactMap { i in
                        guard let first = b.u32(from + 8 + i * 12), let per = b.u32(from + 12 + i * 12), first > 0, per > 0 else { return nil }
                        return (Int(first) - 1, Int(per))
                    }
                default: break
                }
            }
        }
        walk(from, to)
        guard !handler.isEmpty else { return nil }
        var track = Track(handler: handler, format: format, timescale: timescale, duration: duration, width: width, height: height,
                          samples: samples, bitDepth: bitDepth, chroma: chroma)
        let ascending = zip(runs, runs.dropFirst()).allSatisfy { $0.first < $1.first }
        if format == "rtmd", sampleSize > 0, !chunks.isEmpty, runs.first?.first == 0, ascending {
            track.places = SamplePlaces(size: sampleSize, chunks: chunks, runs: runs, count: samples)
        }
        return track
    }
}
