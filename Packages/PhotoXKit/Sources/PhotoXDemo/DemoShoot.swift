import Foundation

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
        init(_ description: String) { self.description = description }
    }

    /// Pixel size of every photo (3:2, like the camera): larger than any
    /// screen, so a photo fits below 100% and zooming to 100% enlarges it.
    static let width = 3600, height = 2400

    static let frames: [DemoFrame] = plan()

    /// How many photos `write` makes.
    public static var photoCount: Int { frames.count }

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
        if frame.hasRAW {
            try save(try DemoDNG.encode(frame.scene, width: width, height: height), folder.appending(path: frame.stem + ".DNG"))
        }
    }

    /// Whether `url` is inside the app's own temporary, caches or
    /// Application Support directory (never Documents, which the Files app
    /// shows, and never a folder the user picked).
    static func isInAppStorage(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let roots = [FileManager.default.temporaryDirectory, URL.cachesDirectory, URL.applicationSupportDirectory]
        return roots.contains { root in
            let r = root.standardizedFileURL.resolvingSymlinksInPath().path
            return path.hasPrefix(r.hasSuffix("/") ? r : r + "/")
        }
    }

    private static func save(_ data: Data, _ url: URL) throws(Failure) {
        do {
            try data.write(to: url, options: .withoutOverwriting)
        } catch {
            throw Failure("couldn't write \(url.lastPathComponent)")
        }
    }

    // MARK: The plan

    /// A morning by the coast: singles, a bird taking off in a burst of
    /// four (all with RAW), a sunset whose RAW keeps the sun.
    static func plan() -> [DemoFrame] {
        var frames: [DemoFrame] = []
        var clock = 7 * 3600.0 + 42 * 60 + 10   // 07:42:10
        func add(_ scene: DemoScene, raw: Bool = false, after gap: Double = 23, burstIndex: Int? = nil) {
            clock += gap
            let whole = Int(clock), hundredths = min(99, Int(((clock - Double(whole)) * 100).rounded()))
            let time = String(format: "2026:12:05 %02d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            frames.append(DemoFrame(stem: String(format: "DSC%05d", 101 + frames.count), scene: scene, dateTime: time,
                                    hundredths: hundredths, burstIndex: burstIndex, hasRAW: raw))
        }
        add(.lake(variant: 0))
        add(.meadow(x: 80))
        add(.meadow(x: 150), after: 41)
        add(.bird(phase: 0), raw: true, after: 95)
        for (k, phase) in [0.15, 0.45, 0.75, 1.0].enumerated() {
            add(.bird(phase: phase), raw: true, after: k == 0 ? 12 : 0.1, burstIndex: k)
        }
        add(.boat(x: 118), raw: true, after: 610)
        add(.boat(x: 160), after: 37)
        add(.lake(variant: 1), after: 140)
        add(.bird(phase: 0), raw: true, after: 300)
        return frames
    }
}
