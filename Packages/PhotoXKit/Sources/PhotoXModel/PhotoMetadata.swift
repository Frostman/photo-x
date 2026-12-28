import Foundation

/// What PhotoX reads from a photo's EXIF and Sony maker note. Raw values
/// only: the app turns them into display strings.
public struct PhotoMetadata: Sendable, Hashable, Codable {
    public var make: String?
    public var model: String?
    public var lensModel: String?
    public var captureTime: CaptureTime?
    public var exposure = Exposure()
    /// Full image size as the camera records it (ExifImageWidth/Height).
    public var pixelSize: PixelSize?
    /// IFD0 orientation. Present in ARW and JPG; absent in Sony HIFs.
    public var orientation: Orientation?
    /// HEIF `irot` of the primary image: quarter turns anticlockwise.
    public var heifRotation: Int?
    public var sony: SonyMakerNote?

    public init() {}

    /// How to turn the stored pixels upright: IFD0 first, then the HEIF
    /// rotation (what ImageIO shows a HEIF by, so the grid and the AF
    /// overlay turn as the viewer does), then the Sony maker note's copy.
    public var displayOrientation: Orientation {
        if let orientation { return orientation }
        switch heifRotation {
        case 1?: return .left
        case 2?: return .down
        case 3?: return .right
        case 0?: return .up
        default: return sony?.cameraOrientation ?? .up
        }
    }
}

/// EXIF orientation 1–8 (TIFF tag 0x0112), named as in ImageIO.
public enum Orientation: Int, Sendable, Hashable, Codable, CaseIterable {
    case up = 1, upMirrored, down, downMirrored, leftMirrored, right, rightMirrored, left
}

public struct Exposure: Sendable, Hashable, Codable {
    /// Seconds, as the recorded fraction (1/250 stays 1/250).
    public var exposureTime: Fraction?
    public var fNumber: Double?
    public var iso: Int?
    /// Millimetres.
    public var focalLength: Double?
    public var focalLength35mm: Int?

    public init(exposureTime: Fraction? = nil, fNumber: Double? = nil, iso: Int? = nil,
                focalLength: Double? = nil, focalLength35mm: Int? = nil) {
        self.exposureTime = exposureTime
        self.fNumber = fNumber
        self.iso = iso
        self.focalLength = focalLength
        self.focalLength35mm = focalLength35mm
    }
}

/// An unsigned EXIF rational.
public struct Fraction: Sendable, Hashable, Codable, CustomStringConvertible {
    public var numerator: UInt32
    public var denominator: UInt32

    public init(_ numerator: UInt32, _ denominator: UInt32) {
        self.numerator = numerator
        self.denominator = denominator
    }

    /// nil when the denominator is 0.
    public var value: Double? {
        denominator == 0 ? nil : Double(numerator) / Double(denominator)
    }

    public var description: String { "\(numerator)/\(denominator)" }
}

/// Capture time as the camera's clock recorded it, to the recorded
/// sub-second digits, with the UTC offset when the camera wrote one.
public struct CaptureTime: Sendable, Hashable, Codable {
    public var year: Int
    public var month: Int
    public var day: Int
    public var hour: Int
    public var minute: Int
    public var second: Int
    /// Sub-second digits as recorded ("699" means .699 s).
    public var subsecondDigits: String?
    /// Minutes east of UTC ("-08:00" is -480).
    public var utcOffsetMinutes: Int?

    public init(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int,
                subsecondDigits: String? = nil, utcOffsetMinutes: Int? = nil) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
        self.subsecondDigits = subsecondDigits
        self.utcOffsetMinutes = utcOffsetMinutes
    }

    /// The same date and time to the second on the camera's clock, however
    /// finely each was recorded.
    public func isSameSecond(as other: CaptureTime) -> Bool {
        (year, month, day) == (other.year, other.month, other.day) && (hour, minute, second) == (other.hour, other.minute, other.second)
    }

    /// The sub-second part in seconds (0 when absent).
    public var fraction: Double {
        guard let digits = subsecondDigits, !digits.isEmpty, let n = Double("0." + digits) else { return 0 }
        return n
    }

    /// Seconds on the camera's own clock, ignoring the UTC offset: for
    /// ordering and gaps between frames from one camera.
    public var cameraClockSeconds: Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let components = DateComponents(year: year, month: month, day: day,
                                        hour: hour, minute: minute, second: second)
        guard let date = calendar.date(from: components) else { return 0 }
        return date.timeIntervalSinceReferenceDate + fraction
    }

    /// The instant, when the camera recorded its UTC offset.
    public var date: Date? {
        guard let utcOffsetMinutes else { return nil }
        return Date(timeIntervalSinceReferenceDate: cameraClockSeconds - Double(utcOffsetMinutes * 60))
    }
}

public struct PixelSize: Sendable, Hashable, Codable, CustomStringConvertible {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var description: String { "\(width)×\(height)" }
}

public struct PixelPoint: Sendable, Hashable, Codable, CustomStringConvertible {
    public var x: Int
    public var y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }

    public var description: String { "(\(x), \(y))" }
}

/// The Sony maker-note values PhotoX uses, raw. Every field is optional:
/// bodies differ, and a block whose layout PhotoX hasn't measured is
/// skipped rather than guessed at.
public struct SonyMakerNote: Sendable, Hashable, Codable {
    /// Counts up within a burst; 0 for a single shot (0xb04a).
    public var sequenceNumber: Int?
    /// Drive mode (0xb049).
    public var releaseMode: Int?
    /// Focus point centre and the image size its coordinates refer to (0x2027).
    public var focusLocation: FocusLocation?
    /// Size of the focus frame (0x2037); not written by every body.
    public var focusFrameSize: FocusFrameSize?
    /// Focal-plane AF points used, up to 15 (0x202a).
    public var focalPlaneAF: FocalPlaneAF?
    /// AF-S, AF-C, … (0x201b), raw.
    public var focusMode: Int?
    /// The AF area chosen in the menu (0x201c), raw.
    public var afAreaModeSetting: Int?
    /// AF tracking (0x2021), raw.
    public var afTracking: Int?
    /// The AF area actually used (block 0x9402), raw.
    public var afAreaMode: Int?
    /// Lens focus position byte (block 0x9402), raw; no distance formula.
    public var focusPosition: Int?
    /// The camera's orientation (block 0x9400). The only orientation in a
    /// Sony HIF's EXIF.
    public var cameraOrientation: Orientation?
    /// 0-based index of the frame within its sequence (block 0x9400).
    public var sequenceImageIndex: Int?
    /// 0-based file index within the sequence (block 0x9400).
    public var sequenceFileIndex: Int?
    /// Block 0x9400, raw.
    public var sequenceLength: Int?

    public init() {}

    public struct FocusLocation: Sendable, Hashable, Codable {
        public var imageSize: PixelSize
        public var point: PixelPoint
        public init(imageSize: PixelSize, point: PixelPoint) {
            self.imageSize = imageSize
            self.point = point
        }
        /// The camera writes all zeros when it recorded no AF position.
        public var isEmpty: Bool { imageSize.width == 0 && imageSize.height == 0 && point.x == 0 && point.y == 0 }
    }

    public struct FocusFrameSize: Sendable, Hashable, Codable {
        public var size: PixelSize
        /// Third stored value; 0 when the size isn't valid.
        public var flag: Int
        public init(size: PixelSize, flag: Int) {
            self.size = size
            self.flag = flag
        }
        public var isValid: Bool { flag != 0 }
    }

    public struct FocalPlaneAF: Sendable, Hashable, Codable {
        /// The grid the point coordinates refer to.
        public var grid: PixelSize
        public var points: [PixelPoint]
        public init(grid: PixelSize, points: [PixelPoint]) {
            self.grid = grid
            self.points = points
        }
    }
}
