import Foundation
import PhotoXFiles
import PhotoXMetadata
import PhotoXOverlay

/// The camera's focus frame while a clip plays: read a second ahead, off
/// the main actor, and only while the AF overlay is on. A second not read
/// yet shows no frame rather than an old one.
@MainActor
final class ClipFocus {
    private let file: URL
    private let fs: any FileSystem
    private var reader: ClipFocusReader?
    private var opening = false
    /// The clip has none, or reading it failed `maxFailures` times: not
    /// tried again.
    private var gaveUp = false
    private var failures = 0
    static let maxFailures = 5
    /// Focus frames by second of video.
    private var seconds: [Int: [ClipFocusReader.Box?]] = [:]
    private var loading: Set<Int> = []
    /// Something asked for earlier is there now.
    var onLoad: () -> Void = {}

    static let kept = 12

    init(_ file: URL, using fs: any FileSystem) {
        self.file = file
        self.fs = fs
    }

    /// The frame for the picture at `position` seconds.
    func overlay(at position: Double) -> AFOverlay? {
        guard let reader else {
            open()
            return nil
        }
        // A picture's start can round to the one before.
        let picture = Int((position * reader.frameRate + 0.01).rounded(.down))
        let second = max(1, Int(reader.frameRate.rounded()))
        let now = picture / second
        load(now, second)
        load(now + 1, second)
        guard let boxes = seconds[now], boxes.indices.contains(picture % second), let box = boxes[picture % second] else { return nil }
        return AFOverlay(focusFrame: .init(x: box.x, y: box.y, width: box.width, height: box.height), points: [])
    }

    private func open() {
        guard !opening, !gaveUp else { return }
        opening = true
        let file = file, fs = fs
        Task { [weak self] in
            let reader = await BlockingIO.run { try? ClipFocusReader(file, using: fs) }
            guard let self else { return }
            self.reader = reader
            self.gaveUp = reader == nil
            if reader != nil { self.onLoad() }
        }
    }

    private func load(_ index: Int, _ second: Int) {
        guard let reader, !gaveUp, index >= 0, index * second < reader.count, seconds[index] == nil, loading.insert(index).inserted else { return }
        let fs = fs
        Task { [weak self] in
            let boxes = await BlockingIO.run { try? reader.boxes(index * second ..< (index + 1) * second, using: fs) }
            guard let self else { return }
            self.loading.remove(index)
            // One that failed shows no frame; read again on coming back to it
            // once it has made room for others.
            if boxes == nil {
                self.failures += 1
                self.gaveUp = self.failures >= Self.maxFailures
            }
            if self.seconds.count >= Self.kept, let far = self.seconds.keys.max(by: { abs($0 - index) < abs($1 - index) }) { self.seconds[far] = nil }
            self.seconds[index] = boxes ?? []
            self.onLoad()
        }
    }
}
