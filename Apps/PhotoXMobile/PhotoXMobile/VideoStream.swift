import AVFoundation
import PhotoXFiles
import PhotoXModel
import UniformTypeIdentifiers

/// A video's bytes, read from any thread; each read blocks.
protocol VideoBytes: AnyObject, Sendable {
    /// Shorter only at the file's end.
    func read(offset: Int64, length: Int) throws(FileSystemError) -> Data
    /// Nothing is read any more. Doesn't wait.
    func close()
}

/// Through a `FileSystem`, a read at a time (tests, and wrapped ones).
final class FileSystemVideoBytes: VideoBytes {
    private let file: URL
    private let fs: any FileSystem

    init(_ file: URL, using fs: any FileSystem) {
        self.file = file
        self.fs = fs
    }

    func read(offset: Int64, length: Int) throws(FileSystemError) -> Data { try fs.read(file, offset: offset, length: length) }
    func close() {}
}

/// Feeds AVFoundation a video it can't read by itself (on a saved server):
/// answers its requests from blocks read two at a time, a few ahead, kept in
/// a small cache. A read that fails in passing is tried again for a while;
/// the player waits meanwhile and goes on by itself. It's given no more than
/// a few seconds beyond the playhead, or it would ask for the whole file.
/// Where in the file the playhead is, is a guess from the time; a player
/// that waits at the end of what it was given gets more until it plays.
final class VideoStream: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// What AVFoundation plays `file` from; for a file it reads itself, no
    /// stream. The stream lives until it's closed.
    static func asset(_ file: PhotoFile, in folder: URL, using fs: any FileSystem, tuning: Tuning? = nil) -> (AVURLAsset, VideoStream?) {
        let url = file.url(in: folder)
        if url.isFileURL { return (AVURLAsset(url: url), nil) }
        let bytes = (try? (fs as? AppFileSystem)?.videoBytes(url)) ?? FileSystemVideoBytes(url, using: fs)
        let stream = VideoStream(bytes, size: file.fingerprint.size, tuning: tuning ?? Tuning(block: file.role == .proxy ? 256 << 10 : 1 << 20))
        // No server, folder or file name in it.
        let asset = AVURLAsset(url: URL(string: "photox-video://clip/\(UUID().uuidString).mp4")!)
        asset.resourceLoader.setDelegate(stream, queue: stream.queue)
        return (asset, stream)
    }

    struct Tuning: Sendable {
        /// Bytes read at once.
        var block: Int
        /// Seconds given beyond the playhead, and at least and most so many bytes.
        var seconds = 5.0
        var least: Int64 = 8 << 20
        var most: Int64 = 128 << 20
        /// Waits between tries of a read that failed in passing.
        var retries: [Double] = [0.5, 1, 2, 4, 8]
    }

    private let bytes: any VideoBytes
    private let size: Int64
    private let tuning: Tuning
    private var block: Int { tuning.block }
    /// Blocks kept, and read ahead of what's asked for.
    private let kept: Int
    static let ahead = 8
    static let lanes = 2
    private var retries: [Double] { tuning.retries }

    /// Everything below only on it.
    let queue = DispatchQueue(label: "photox.video.stream", qos: .userInitiated)
    private static let reading = DispatchQueue(label: "photox.video.read", qos: .userInitiated, attributes: .concurrent)
    private var requests: [Request] = []
    private var blocks: [Int64: Data] = [:]
    /// Blocks by last use, the oldest first.
    private var used: [Int64] = []
    private var underWay: Set<Int64> = []
    private var tries: [Int64: Int] = [:]
    private var closed = false
    /// The playhead's byte, about.
    private var head: Int64 = 0
    /// How far past the playhead, or its own start, a request is served.
    private var window: Int64
    /// More than that: what a player that waited needed so far.
    private var extra: Int64 = 0
    private var waiting = false
    /// `giveMore` looks again in a moment.
    private var growing = false
    /// How often in a row `giveMore` found nothing asked for.
    private var silent = 0
    /// Why nothing could be read any more, in words; and told once each
    /// time (on `queue`): a player in the middle of a video whose requests
    /// fail only waits.
    private let said = NSLock()
    private var words: String?
    private var tell: (@Sendable (String) -> Void)?
    private var starved: (@Sendable () -> Void)?
    var problem: String? { said.withLock { words } }
    var onProblem: (@Sendable (String) -> Void)? {
        get { said.withLock { tell } }
        set { said.withLock { tell = newValue } }
    }
    /// The player needs data (`needed`) and asks for none, for a second:
    /// AVFoundation now and then cancels its last request and waits without
    /// making another. Told after one second, then two, four and so on (it
    /// may only be slow to decode what it has), on `queue`; not once there's
    /// a `problem`.
    var onStarved: (@Sendable () -> Void)? {
        get { said.withLock { starved } }
        set { said.withLock { starved = newValue } }
    }

    private final class Request {
        let loading: AVAssetResourceLoadingRequest
        let start: Int64
        let end: Int64
        init(_ loading: AVAssetResourceLoadingRequest, start: Int64, end: Int64) {
            self.loading = loading
            self.start = start
            self.end = end
        }
    }

    init(_ bytes: any VideoBytes, size: Int64, tuning: Tuning, cache: Int = 32 << 20) {
        self.bytes = bytes
        self.size = size
        self.tuning = tuning
        kept = max(cache / tuning.block, Self.ahead * 2)
        window = tuning.least
    }

    /// Where playback is: `seconds` of `duration`.
    func playhead(_ seconds: Double, of duration: Double) {
        guard duration > 0, seconds.isFinite else { return }
        queue.async { [self] in
            let rate = Double(size) / duration, at = Int64(min(max(seconds / duration, 0), 1) * Double(size))
            let window = min(max(Int64(rate * tuning.seconds), tuning.least), tuning.most)
            guard abs(at - head) > Int64(block) || window != self.window else { return }
            head = at
            self.window = window
            serve()
        }
    }

    /// The player waits for data (to play on, or for a jump), or doesn't
    /// any more.
    func needed(_ now: Bool) {
        queue.async { [self] in
            if now != waiting { silent = 0 }
            waiting = now
            if now, !growing { giveMore() }
        }
    }

    /// While the player waits and has been given all it may have: more,
    /// every half second. Not while anything is still to come from the
    /// server: that's what it waits for then.
    private func giveMore() {
        growing = true
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.growing = false
            guard self.waiting, !self.closed else { return }
            if self.requests.isEmpty, self.underWay.isEmpty {
                self.silent += 1
                // Half seconds: 2, 6, 14, 30, …
                let n = self.silent + 2
                if n >= 4, n & (n - 1) == 0, self.problem == nil { self.onStarved?() }
            } else {
                self.silent = 0
            }
            if self.underWay.isEmpty, !self.requests.isEmpty,
               self.requests.allSatisfy({ ($0.loading.dataRequest?.currentOffset ?? 0) >= self.limit($0) }) {
                self.extra = min(self.extra + self.window, self.size)
                self.serve()
            }
            self.giveMore()
        }
    }

    /// Ends it: the file is let go, and AVFoundation gets no more.
    func close() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            for request in requests { finish(request, FileSystemError(.read, name: "", code: ECANCELED)) }
            requests = []
            blocks = [:]
            used = []
            bytes.close()
        }
    }

    // MARK: AVFoundation's side (on `queue`)

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loading: AVAssetResourceLoadingRequest) -> Bool {
        guard !closed else { return false }
        if let info = loading.contentInformationRequest {
            info.contentType = UTType.mpeg4Movie.identifier
            info.contentLength = size
            info.isByteRangeAccessSupported = true
        }
        guard let data = loading.dataRequest else {
            loading.finishLoading()
            return true
        }
        let start = data.requestedOffset
        let end = data.requestsAllDataToEndOfResource ? size : min(size, start.addingReportingOverflow(Int64(data.requestedLength)).partialValue)
        requests.append(Request(loading, start: start, end: max(start, end)))
        serve()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel loading: AVAssetResourceLoadingRequest) {
        requests.removeAll { $0.loading === loading }
        serve()
    }

    // MARK: Serving (on `queue`)

    /// Gives every request what's there, then reads what's next.
    private func serve() {
        guard !closed else { return }
        for request in requests {
            guard let data = request.loading.dataRequest else { continue }
            while !request.loading.isCancelled, data.currentOffset < limit(request) {
                let at = data.currentOffset, index = at / Int64(block)
                guard let block = blocks[index] else { break }
                touch(index)
                let from = Int(at - index * Int64(self.block)), to = Int(min(Int64(block.count), request.end - index * Int64(self.block)))
                // The file is shorter than it was.
                guard from < to else { return fail(FileSystemError(.read, name: "", code: ESTALE)) }
                data.respond(with: block.subdata(in: from ..< to))
            }
            if data.currentOffset >= request.end { finish(request, nil) }
        }
        requests.removeAll { $0.loading.isFinished || $0.loading.isCancelled }
        read()
    }

    private func finish(_ request: Request, _ error: FileSystemError?) {
        guard !request.loading.isFinished, !request.loading.isCancelled else { return }
        if let error { request.loading.finishLoading(with: error as NSError) } else { request.loading.finishLoading() }
    }

    /// How far `request` is served for now.
    private func limit(_ request: Request) -> Int64 { min(request.end, max(request.start, head) + window + extra) }

    /// Starts reading the next blocks, the newest request's first.
    private func read() {
        while underWay.count < Self.lanes, let next = nextBlock() {
            underWay.insert(next)
            let offset = next * Int64(block), length = Int(min(Int64(block), size - offset)), bytes = bytes
            let wait = tries[next].map { retries[min($0, retries.count) - 1] } ?? 0
            Self.reading.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard self != nil else { return }
                let result: Result<Data, FileSystemError>
                do throws(FileSystemError) { result = .success(try bytes.read(offset: offset, length: length)) } catch { result = .failure(error) }
                self?.queue.async { [weak self] in self?.got(next, result) }
            }
        }
    }

    private func nextBlock() -> Int64? {
        for request in requests.reversed() {
            guard let at = request.loading.dataRequest?.currentOffset, at < limit(request) else { continue }
            let first = at / Int64(block), last = min((limit(request) - 1) / Int64(block), first + Int64(Self.ahead) - 1)
            guard first <= last else { continue }
            if let next = (first ... last).first(where: { blocks[$0] == nil && !underWay.contains($0) }) { return next }
        }
        return nil
    }

    private func got(_ index: Int64, _ result: Result<Data, FileSystemError>) {
        underWay.remove(index)
        guard !closed else { return }
        switch result {
        case .success(let data):
            tries[index] = nil
            blocks[index] = data
            touch(index)
            while used.count > kept { blocks[used.removeFirst()] = nil }
        case .failure(let error):
            let tried = tries[index, default: 0] + 1
            if error.isPassing, tried <= retries.count {
                tries[index] = tried
            } else {
                return fail(error)
            }
        }
        serve()
    }

    /// It's the file, the sign-in or the server, not one block: said, and
    /// every request fails. Nothing is read until there's a new one.
    private func fail(_ error: FileSystemError) {
        said.withLock { words = error.videoWords }
        tries = [:]
        let failed = requests
        requests = []
        for request in failed { finish(request, error) }
        onProblem?(error.videoWords)
    }

    private func touch(_ index: Int64) {
        if used.last == index { return }
        used.removeAll { $0 == index }
        used.append(index)
    }
}

extension FileSystemError {
    /// Why a video can't be read, after "Couldn’t play this video:".
    fileprivate var videoWords: String {
        switch code {
        case EAUTH, ENEEDAUTH: "the server needs you to sign in again"
        case ENODEV: "it isn’t the saved server any more"
        case ESTALE: "the file has changed on the server"
        case ENOENT: "the file isn’t there any more"
        case ETIMEDOUT, ENOTCONN, EHOSTDOWN, EHOSTUNREACH: "the server isn’t answering"
        default: String(cString: strerror(code))
        }
    }

    /// The connection's trouble, not the file's or the sign-in's: it can
    /// work a moment later.
    fileprivate var isPassing: Bool { ![ENOENT, EACCES, EPERM, EAUTH, ENEEDAUTH, ENODEV, ECANCELED, ESTALE, EINVAL].contains(code) }
}
