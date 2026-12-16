import CoreGraphics
import CoreImage
import Foundation
import Synchronization

/// Decodes ARW and DNG bytes with Core Image's RAW pipeline (the iOS route; ImageIO
/// on iOS returns only the embedded JPEG), upright, in Display P3, 8 bits.
public enum RawDecoder {
    /// One context for every decode (thread-safe); intermediates aren't
    /// kept, so a decode leaves nothing behind.
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// The photo, upright, no larger than `maxPixelSize` on its long side
    /// (nil: full size). A smaller size is demosaiced small, not scaled
    /// down afterwards. Rendered here, into its own pixels: Core Image's
    /// `createCGImage` defers the work to the first draw, which would run
    /// it on the main thread.
    public static func decode(_ data: Data, kind: Kind = .arw, maxPixelSize: Int? = nil) throws(ImageDecoder.Failure) -> CGImage {
        try decodeSized(data, kind: kind, maxPixelSize: maxPixelSize).image
    }

    /// `decode`, and the size a full-size decode makes, upright: what 100%
    /// is measured by while the RAW shows (its HIF/JPG may be smaller).
    public static func decodeSized(_ data: Data, kind: Kind = .arw,
                                   maxPixelSize: Int? = nil) throws(ImageDecoder.Failure) -> (image: CGImage, fullSize: CGSize) {
        guard let filter = CIRAWFilter(imageData: data, identifierHint: kind.typeIdentifier) else {
            throw ImageDecoder.Failure(reason: "this RAW file can’t be decoded on this device (camera not supported?)")
        }
        let native = filter.nativeSize
        let long = max(native.width, native.height)
        if let maxPixelSize, long > 0, CGFloat(maxPixelSize) < long {
            filter.scaleFactor = Float(CGFloat(maxPixelSize) / long)
        }
        guard let output = filter.outputImage, !output.extent.isEmpty else {
            throw ImageDecoder.Failure(reason: "the RAW decode failed")
        }
        let extent = output.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data else {
            throw ImageDecoder.Failure(reason: "no memory for the RAW decode")
        }
        context.render(output, toBitmap: pixels, rowBytes: width * 4, bounds: extent, format: .RGBA8, colorSpace: space)
        guard let image = bitmap.makeImage() else { throw ImageDecoder.Failure(reason: "the RAW decode failed") }
        // The native size is the sensor's way round: turned as the output is.
        let turned = (extent.width > extent.height) != (native.width > native.height)
        return (image, turned ? CGSize(width: native.height, height: native.width) : native)
    }

    /// The RAW format, which Core Image has to be told: a DNG given the
    /// ARW hint doesn't decode.
    public enum Kind: Sendable, Equatable {
        case arw, dng

        /// From a RAW file's name (any case); ARW for anything but `.dng`.
        public init(fileName: String) {
            self = fileName.lowercased().hasSuffix(".dng") ? .dng : .arw
        }

        var typeIdentifier: String {
            switch self {
            case .arw: "com.sony.arw-raw-image"
            case .dng: "com.adobe.raw-image"
            }
        }
    }

    /// Whether this device's Core Image decodes RAW files from `cameraModel`
    /// (the EXIF model, e.g. "ILCE-1M2"; nil: unknown, so try). A body
    /// newer than the system shows its HIF/JPG only.
    public static func supports(cameraModel: String?) -> Bool {
        guard let model = cameraModel?.trimmingCharacters(in: .whitespaces), !model.isEmpty else { return true }
        return supportedModels.contains { $0 == model || $0.hasSuffix(" " + model) }
    }

    /// Drops what Core Image keeps between decodes (its buffers and
    /// cached state); the next decode rebuilds them.
    public static func clearCaches() { context.clearCaches() }

    /// Core Image's list, e.g. "Sony Alpha ILCE-1M2" (read once).
    private static let supportedModels: [String] = CIRAWFilter.supportedCameraModels

    private static let warmed = Mutex(false)

    /// Whether `warmUp` has run in this session.
    public static var isWarm: Bool { warmed.withLock { $0 } }

    /// Decodes `data` once, tiny, to warm Core Image's RAW pipeline (its
    /// first decode in a session is seconds slower); later calls do nothing.
    public static func warmUp(with data: Data, kind: Kind = .arw) {
        let first = warmed.withLock { done -> Bool in
            defer { done = true }
            return !done
        }
        guard first else { return }
        _ = try? decode(data, kind: kind, maxPixelSize: 64)
    }
}
