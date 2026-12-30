import AVFoundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import SwiftUI

/// How a video clip reads on screen.
enum ClipText {
    /// `0:07`, `12:05`, `1:02:03`; a clip under a second still says 0:01.
    static func length(_ seconds: Double) -> String {
        clock(max(1, seconds))
    }

    /// `0:00` too: a place in a clip.
    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, min(seconds.isFinite ? seconds : 0, 1e9)).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// `5× slow`; nil in real time.
    static func slow(_ clip: ClipInfo) -> String? {
        clip.slowdown.map { "\($0.formatted(.number.precision(.fractionLength(0 ... 1))))× slow" }
    }

    /// `59.94p`, `25p`.
    static func rate(_ fps: Double) -> String { "\(fps.formatted(.number.precision(.fractionLength(0 ... 2))))p" }

    /// `4K`, `8K`, `1080p`, else the pixels.
    static func size(_ size: PixelSize) -> String {
        switch (size.width, size.height) {
        case (7680, 4320): "8K"
        case (3840, 2160): "4K"
        case (1920, 1080): "HD"
        default: size.description
        }
    }

    /// `4K · 59.94p`, on the exposure pill's place in the viewer.
    static func format(_ clip: ClipInfo) -> String {
        [clip.pixelSize.map(size), clip.frameRate.map(rate)].compactMap(\.self).joined(separator: " · ")
    }

    /// `HEVC 4:2:2 10-bit`.
    static func codec(_ clip: ClipInfo) -> String? {
        let name: String? = switch clip.codec {
        case "hvc1", "hev1": "HEVC"
        case "avc1": "H.264"
        case let other: other
        }
        let chroma = clip.chroma.map { c in "\(c / 100):\(c / 10 % 10):\(c % 10)" }
        return name.map { ([$0, chroma, clip.bitDepth.map { "\($0)-bit" }] as [String?]).compactMap(\.self).joined(separator: " ") }
    }

    static func sound(_ clip: ClipInfo) -> String {
        switch clip.sound {
        case nil: "No sound"
        case "mp4a"?: "AAC sound"
        case "twos"?, "sowt"?, "lpcm"?, "ipcm"?: "Uncompressed sound"
        case let other?: "Sound: \(other)"
        }
    }

    /// The picture profile, when it isn't the everyday one.
    static func gamma(_ clip: ClipInfo) -> String? {
        guard let gamma = clip.gamma, gamma.lowercased() != "rec709" else { return nil }
        return gamma.lowercased().hasPrefix("s-log3") ? "S-Log3" : gamma
    }

    /// `0.76 m`, `14.8 m`, `∞`.
    static func distance(_ metres: Double) -> String {
        guard metres.isFinite else { return "∞" }
        return "\(metres.formatted(.number.precision(.fractionLength(metres < 10 ? 2 : 1)))) m"
    }

    /// `12 photos`, `7 videos`, `12 photos · 7 videos`.
    static func count(photos: Int, clips: Int) -> String {
        let videos = clips == 1 ? "1 video" : "\(clips.formatted()) videos"
        let stills = photos == 1 ? "1 photo" : "\(photos.formatted()) photos"
        return clips == 0 ? stills : photos == 0 ? videos : stills + " · " + videos
    }

    /// The same while a filter hides some: `5 of 300 photos, 1 of 7 videos`.
    static func count(photos: Int, clips: Int, ofPhotos allPhotos: Int, clips allClips: Int) -> String {
        guard photos != allPhotos || clips != allClips else { return count(photos: allPhotos, clips: allClips) }
        return shown(photos: photos, clips: clips, ofPhotos: allPhotos, clips: allClips)
    }

    /// `5 of 300 photos, 1 of 7 videos`, also when it's all of them.
    static func shown(photos: Int, clips: Int, ofPhotos allPhotos: Int, clips allClips: Int) -> String {
        func part(_ n: Int, _ all: Int, _ one: String) -> String? { all == 0 && (one == "video" || allClips > 0) ? nil : "\(n.formatted()) of \(all.formatted()) \(one)\(all == 1 ? "" : "s")" }
        return [part(photos, allPhotos, "photo"), part(clips, allClips, "video")].compactMap(\.self).joined(separator: ", ")
    }
}

/// A picture for a clip without the camera's thumbnail (its folder was
/// copied or picked alone): one frame from its start, the proxy's when it
/// has one. Reads a few megabytes, never the whole clip.
enum ClipStill {
    /// AVFoundation reads a file on this device, a card, a drive or a Files
    /// share itself; one on a saved server through `VideoStream`.
    static func make(_ clip: Clip, in folder: URL, maxPixelSize: Int, using fs: any FileSystem) async throws -> CGImage {
        let (asset, stream) = VideoStream.asset(clip.proxy ?? clip.main, in: folder, using: fs)
        defer { stream?.close() }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        return try await generator.image(at: .zero).image
    }
}

/// A clip tile's mark, as in Photos: its length, after how much slower
/// than real it plays (`5×`).
struct ClipBadge: View {
    var clip: ClipInfo

    var body: some View {
        HStack(spacing: 4) {
            if let slow = ClipText.slow(clip) { Text(slow.prefix { $0 != " " }) }
            Text(ClipText.length(clip.duration))
        }
        .font(.caption2.monospacedDigit().weight(.semibold))
        .foregroundStyle(.white)
        .shadow(color: .black, radius: 2)
        .padding(4)
        .accessibilityHidden(true)
    }
}
