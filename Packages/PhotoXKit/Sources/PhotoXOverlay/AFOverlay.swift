import PhotoXModel

/// Where to draw a photo's AF overlay, in upright unit coordinates (0…1
/// across the photo as shown, origin top left), as the Mac app draws it:
/// - the focus frame: centred on the focus location, sized by the focus
///   frame size (120×120 photo pixels when the camera wrote none), absent
///   when the location is all zeros;
/// - the focal-plane AF points (up to 15), placed on a 640×480 grid.
public struct AFOverlay: Sendable, Equatable {
    public struct UnitRect: Sendable, Equatable {
        public var x, y, width, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            (self.x, self.y, self.width, self.height) = (x, y, width, height)
        }
    }

    public struct UnitPoint: Sendable, Equatable {
        public var x, y: Double
        public init(x: Double, y: Double) { (self.x, self.y) = (x, y) }
    }

    public var focusFrame: UnitRect?
    public var points: [UnitPoint]

    public var isEmpty: Bool { focusFrame == nil && points.isEmpty }

    /// The grid the Mac app places focal-plane points on.
    static let pointGrid = (width: 640.0, height: 480.0)
    static let fallbackFrame = 120.0

    public init(focusFrame: UnitRect?, points: [UnitPoint]) {
        self.focusFrame = focusFrame
        self.points = points
    }

    /// nil when the photo has no AF data.
    public init?(metadata: PhotoMetadata) {
        guard let sony = metadata.sony else { return nil }
        var frame: UnitRect?
        if let location = sony.focusLocation, !location.isEmpty,
           location.imageSize.width > 0, location.imageSize.height > 0 {
            let w = Double(location.imageSize.width), h = Double(location.imageSize.height)
            var size = (width: Self.fallbackFrame, height: Self.fallbackFrame)
            if let f = sony.focusFrameSize, f.isValid, f.size.width > 0, f.size.height > 0 {
                size = (Double(f.size.width), Double(f.size.height))
            }
            frame = UnitRect(x: (Double(location.point.x) - size.width / 2) / w,
                             y: (Double(location.point.y) - size.height / 2) / h,
                             width: size.width / w, height: size.height / h)
        }
        let points = (sony.focalPlaneAF?.points ?? []).prefix(15).map {
            UnitPoint(x: Double($0.x) / Self.pointGrid.width, y: Double($0.y) / Self.pointGrid.height)
        }
        let stored = AFOverlay(focusFrame: frame, points: Array(points))
        guard !stored.isEmpty else { return nil }
        self = stored.turned(metadata.displayOrientation)
    }

    /// From stored-pixel unit coordinates to upright ones.
    public func turned(_ orientation: Orientation) -> AFOverlay {
        if orientation == .up { return self }
        return AFOverlay(focusFrame: focusFrame.map { Self.turn($0, orientation) },
                  points: points.map { Self.turn($0, orientation) })
    }

    static func turn(_ p: UnitPoint, _ o: Orientation) -> UnitPoint {
        switch o {
        case .up: p
        case .upMirrored: UnitPoint(x: 1 - p.x, y: p.y)
        case .down: UnitPoint(x: 1 - p.x, y: 1 - p.y)
        case .downMirrored: UnitPoint(x: p.x, y: 1 - p.y)
        case .right: UnitPoint(x: 1 - p.y, y: p.x)          // stored turned 90° clockwise to show
        case .left: UnitPoint(x: p.y, y: 1 - p.x)           // stored turned 90° anticlockwise
        case .leftMirrored: UnitPoint(x: p.y, y: p.x)
        case .rightMirrored: UnitPoint(x: 1 - p.y, y: 1 - p.x)
        }
    }

    static func turn(_ r: UnitRect, _ o: Orientation) -> UnitRect {
        let a = turn(UnitPoint(x: r.x, y: r.y), o)
        let b = turn(UnitPoint(x: r.x + r.width, y: r.y + r.height), o)
        return UnitRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
