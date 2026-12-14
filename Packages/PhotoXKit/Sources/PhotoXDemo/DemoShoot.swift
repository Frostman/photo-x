import Foundation
import PhotoXModel
import PhotoXSidecar

/// One photo of the demo shoot.
struct DemoFrame: Sendable, Equatable {
    var stem: String
    var scene: DemoScene
    /// EXIF capture time, `yyyy:MM:dd HH:mm:ss`, and its hundredths.
    var dateTime: String
    var hundredths: Int
    /// The frame's place in its burst (0 first); nil for a single shot.
    var burstIndex: Int?
    /// Whether the photo has a RAW (`<stem>.DNG`) besides its JPG.
    var hasRAW: Bool
    /// Its score when the demo starts (a `<stem>.xmp`); nil: unrated, no sidecar.
    var score: Score? = nil

    var focus: DemoScene.Focus { scene.focus }
}

/// PhotoX's demo shoot: made-up photos generated on the device, so the app
/// ships no real photos and nobody's camera data. Each is a JPG with the
/// EXIF and Sony maker note an A1 II writes (capture time, bursts, focus
/// point, AF points); some also have a RAW, as a DNG, so the RAW switch
/// works. Written only into a fresh folder in the app's own storage, never
/// next to the user's photos.
public enum DemoShoot {
    public struct Failure: Error, CustomStringConvertible, Equatable, Sendable {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// Changes whenever the photos come out different, so an app that keeps
    /// a generated shoot makes it again.
    public static let version = 3

    /// Pixel size of every photo (3:2, like the camera): larger than any
    /// screen, so a photo fits below 100% and zooming to 100% enlarges it.
    static let width = 3600, height = 2400

    static let frames: [DemoFrame] = plan()

    /// How many photos `write` makes.
    public static var photoCount: Int { frames.count }

    /// How many files `write` makes: JPGs, DNGs and starting sidecars.
    public static var fileCount: Int { frames.count + frames.count(where: \.hasRAW) + frames.count { $0.score != nil } }

    /// Writes the shoot into `folder`, which must not exist yet and must be
    /// inside the app's own temporary, caches or Application Support
    /// directory. `progress` gets (photos done, total) after each photo.
    /// Open it with `dngIsRAW` so its DNGs pair with their JPGs.
    public static func write(into folder: URL, progress: ((Int, Int) -> Void)? = nil) throws(Failure) {
        try write(into: folder, width: width, height: height, progress: progress)
    }

    /// `write` at another size (tests use a small one).
    static func write(into folder: URL, width: Int, height: Int, progress: ((Int, Int) -> Void)? = nil) throws(Failure) {
        guard isInAppStorage(folder) else { throw Failure("the demo shoot goes only in the app's own storage") }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: folder.path) else { throw Failure("the demo folder already exists") }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw Failure("couldn't create the demo folder")
        }
        for (i, frame) in frames.enumerated() {
            // One photo at a time, each one's memory returned before the next.
            let written: Result<Void, Failure> = autoreleasepool {
                Result { () throws(Failure) in try writePhoto(frame, into: folder, width: width, height: height) }
            }
            try written.get()
            progress?(i + 1, frames.count)
        }
    }

    /// The JPG, then (its bitmap released) the DNG.
    private static func writePhoto(_ frame: DemoFrame, into folder: URL, width: Int, height: Int) throws(Failure) {
        do {
            let photo = try DemoJPEG.render(frame.scene, width: width, height: height)
            let exif = DemoExif.tiff(frame, width: width, height: height, thumbnail: try DemoJPEG.thumbnail(photo))
            try save(try DemoJPEG.encode(photo, exif: exif), folder.appending(path: frame.stem + ".JPG"))
        }
        if let score = frame.score { try save(try sidecar(score), folder.appending(path: frame.stem + ".xmp")) }
        if frame.hasRAW {
            try save(try DemoDNG.encode(frame.scene, width: width, height: height), folder.appending(path: frame.stem + ".DNG"))
        }
    }

    /// Whether `url` is inside the app's own temporary, caches or
    /// Application Support directory (never Documents, which the Files app
    /// shows, and never a folder the user picked).
    static func isInAppStorage(_ url: URL) -> Bool {
        let path = canonicalPath(url)
        let roots = [FileManager.default.temporaryDirectory, URL.cachesDirectory, URL.applicationSupportDirectory]
        return roots.contains { root in
            let r = canonicalPath(root)
            return path.hasPrefix(r.hasSuffix("/") ? r : r + "/")
        }
    }

    /// One spelling of a file path for comparing places: `..` and symlinks
    /// resolved, then without a leading `/private`. On a device the app's
    /// folders live in `/private/var`, reached through the `/var` link, and
    /// Foundation drops `/private` only from paths that already exist, so a
    /// folder about to be made and its existing parent would otherwise
    /// disagree.
    public static func canonicalPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        for prefix in ["/private/var/", "/private/tmp/"] where path.hasPrefix(prefix) {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// A new sidecar holding `score`, exactly as the app writes one, dated
    /// the evening of the shoot.
    static func sidecar(_ score: Score) throws(Failure) -> Data {
        let evening = Date(timeIntervalSince1970: 1_796_493_600)   // 2026-12-05 18:00 UTC
        guard case .write(let data)? = try? SidecarEditor.plan(onDisk: nil, expected: .empty, intent: .score(score), now: evening) else {
            throw Failure("couldn't make a demo sidecar")
        }
        return data
    }

    private static func save(_ data: Data, _ url: URL) throws(Failure) {
        do {
            try data.write(to: url, options: .withoutOverwriting)
        } catch {
            throw Failure("couldn't write \(url.lastPathComponent)")
        }
    }

    // MARK: The plan

    /// A day out, 42 photos: a lake at dawn, a heron, sheep, flowers, a
    /// bird taking off (the burst of four the tour uses), a fox running in
    /// the snow, boats at sunset (the RAW that keeps the sun). Bursts: the
    /// sheep (3), the bird (4), the fox (6), the boat (5). Ten photos have a
    /// RAW, the bird's burst among them.
    static func plan() -> [DemoFrame] {
        var frames: [DemoFrame] = []
        var clock = 6 * 3600.0 + 52 * 60 + 10   // 06:52:10
        func add(_ scene: DemoScene, raw: Bool = false, after gap: Double = 23, burstIndex: Int? = nil, _ score: Score? = nil) {
            clock += gap
            let whole = Int(clock), hundredths = min(99, Int(((clock - Double(whole)) * 100).rounded()))
            let time = String(format: "2026:12:05 %02d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            frames.append(DemoFrame(stem: String(format: "DSC%05d", 101 + frames.count), scene: scene, dateTime: time,
                                    hundredths: hundredths, burstIndex: burstIndex, hasRAW: raw, score: score))
        }
        func burst(_ scenes: [DemoScene], raw: Bool = false, after gap: Double, interval: Double = 0.1, scores: [Int: Score] = [:]) {
            for (k, scene) in scenes.enumerated() { add(scene, raw: raw, after: k == 0 ? gap : interval, burstIndex: k, scores[k]) }
        }
        func stars(_ n: Int, _ label: ColorLabel? = nil) -> Score { Score(rating: Rating(n) ?? .unrated, label: label) }
        let reject = Score(isRejected: true)
        // The morning is half culled already (picks, rejects, two labels);
        // from the bird's burst on, it's the viewer's to do.
        add(.lake(variant: 1), after: 0, stars(3))
        add(.lake(variant: 0), after: 64, reject)
        add(.heron(variant: 1), raw: true, after: 310, stars(5, .green))
        add(.heron(variant: 0), after: 41, stars(2))
        add(.meadow(x: 60), after: 1260, reject)
        burst([.meadow(x: 118), .meadow(x: 128), .meadow(x: 139)], after: 37, interval: 0.25,
              scores: [0: reject, 1: stars(4), 2: reject])
        add(.flower(variant: 0), after: 420, stars(4, .red))
        add(.flower(variant: 1), raw: true, after: 18, stars(5))
        add(.flower(variant: 2), after: 26, reject)
        add(.bird(phase: 0), raw: true, after: 900, stars(3))
        burst([.bird(phase: 0.15), .bird(phase: 0.45), .bird(phase: 0.75), .bird(phase: 1)], raw: true, after: 12)
        add(.heron(variant: 4), after: 140)
        add(.fox(x: 70, phase: 0), after: 2700)
        burst([0, 1, 2, 3, 4, 5].map { .fox(x: 96 + Double($0) * 14, phase: Double($0) / 3) }, after: 9, interval: 0.1)
        add(.fox(x: 190, phase: 0.25), raw: true, after: 6)
        add(.lake(variant: 2), after: 3300)
        add(.meadow(x: 210), after: 95)
        add(.heron(variant: 2), after: 500)
        add(.flower(variant: 3), after: 210)
        add(.boat(x: 60), after: 4600)
        burst([70.0, 86, 102, 118, 134].map { .boat(x: $0) }, after: 30, interval: 0.2)
        add(.boat(x: 124), raw: true, after: 240)
        add(.boat(x: 160), raw: true, after: 37)
        add(.lake(variant: 3), after: 600)
        add(.heron(variant: 3), after: 120)
        add(.lake(variant: 4), after: 300)
        add(.flower(variant: 4), after: 60)
        add(.meadow(x: 250), after: 75)
        return frames
    }
}
