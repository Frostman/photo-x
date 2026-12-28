#if DEBUG
import AVFoundation
import CoreGraphics

/// Small playable clips laid out as Sony's camera does, made on the device:
/// a moving bar and no camera data but made-up values.
enum TestClips {
    enum Layout: String {
        /// `CLIP`, `SUB`, `THMBNL`, as on a card.
        case m4root
        /// Every file side by side.
        case merged
        /// Only the MP4s.
        case bare
    }

    /// `count` clips in a fresh folder `folderName` in the app's temp
    /// folder; the even ones have a proxy.
    static func makeFolder(count: Int, layout: Layout, folderName: String = "PhotoXFixture-videos") async throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: folderName, directoryHint: .isDirectory)
        try? fm.removeItem(at: root)
        func folder(_ name: String) throws -> URL {
            let url = layout == .m4root ? root.appending(path: name, directoryHint: .isDirectory) : root
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let clips = try folder("CLIP"), proxies = try folder("SUB"), thumbnails = try folder("THMBNL")
        for n in 1 ... max(count, 1) {
            let name = String(format: "C%04d", n), xml = description(n)
            // One second longer each, so their lengths tell them apart.
            let main = clips.appending(path: "\(name).MP4")
            try await write(to: main, seconds: Double(n), size: CGSize(width: 640, height: 360), xml: xml)
            guard layout != .bare else { continue }
            try xml.write(to: clips.appending(path: "\(name)M01.XML"))
            try thumbnail(n).write(to: thumbnails.appending(path: "\(name)T01.JPG"))
            if n.isMultiple(of: 2) {
                try await write(to: proxies.appending(path: "\(name)S03.MP4"), seconds: Double(n), size: CGSize(width: 320, height: 180), xml: xml)
            }
        }
        return root
    }

    private static func time(_ n: Int) -> String { String(format: "2026-12-05T10:%02d:%02d", n / 60, n % 60) }

    private static func description(_ n: Int) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <NonRealTimeMeta><TargetMaterial umidRef="\(String(format: "%064X", n))"/><Duration value="\(n * 30)"/><CreationDate value="\(time(n))-08:00"/>\
        <VideoFormat><VideoFrame videoCodec="TEST" captureFps="30.00p" formatFps="30.00p"/></VideoFormat>\
        <Device manufacturer="Sony" modelName="ILCE-1M2"/><Lens modelName="Test 50mm F2"/></NonRealTimeMeta>
        """.utf8)
    }

    /// The camera's thumbnail: a real JPEG with its EXIF time.
    private static func thumbnail(_ n: Int) throws -> Data {
        let out = NSMutableData()
        guard let image = frame(CGSize(width: 320, height: 180), at: 0),
              let destination = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        let stamp = time(n).replacing("-", with: ":").replacing("T", with: " ")
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: stamp, kCGImagePropertyExifOffsetTimeOriginal: "-08:00"],
            kCGImageDestinationEmbedThumbnail: true,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return out as Data
    }

    /// A bar that crosses the picture from left (`at` 0) to right (1).
    private static func frame(_ size: CGSize, at: Double) -> CGImage? {
        guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { return nil }
        draw(c, size, at: at)
        return c.makeImage()
    }

    private static func draw(_ c: CGContext, _ size: CGSize, at: Double) {
        c.setFillColor(red: 0.1, green: 0.3, blue: 0.4, alpha: 1)
        c.fill(CGRect(origin: .zero, size: size))
        c.setFillColor(red: 0.95, green: 0.8, blue: 0.3, alpha: 1)
        c.fill(CGRect(x: (size.width - size.width / 10) * at, y: 0, width: size.width / 10, height: size.height))
    }

    private static func pixels(_ size: CGSize, at: Double) throws -> CVReadOnlyPixelBuffer {
        var made: CVPixelBuffer?
        // Backed by an IOSurface, which the encoder needs.
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes, &made) == kCVReturnSuccess,
              let buffer = made else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let c = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                             bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            draw(c, size, at: at)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        nonisolated(unsafe) let handedOver = buffer
        return CVReadOnlyPixelBuffer(unsafeBuffer: handedOver)
    }

    static let framesPerSecond: Int32 = 30

    /// An H.264 MP4, then the camera's description after its index, as Sony
    /// writes it.
    private static func write(to url: URL, seconds: Double, size: CGSize, xml: Data) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        let frames = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let count = Int(seconds * Double(framesPerSecond))
        for i in 0 ..< count {
            let picture = try pixels(size, at: Double(i) / Double(max(count - 1, 1)))
            try await frames.append(picture, with: CMTime(value: CMTimeValue(i), timescale: framesPerSecond))
        }
        frames.finish()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        let length = UInt32(xml.count + 8).bigEndian
        try handle.write(contentsOf: withUnsafeBytes(of: length) { Data($0) } + Data("meta".utf8) + xml)
        try handle.close()
    }
}
#endif
