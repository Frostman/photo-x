import PhotoXModel
import Testing
@testable import PhotoXOverlay

struct AFOverlayTests {
    static func metadata(location: (Int, Int) = (4320, 2880), frame: (Int, Int, Int)? = (200, 100, 1),
                         points: [(Int, Int)] = [(320, 240), (0, 0)], orientation: Orientation? = .up) -> PhotoMetadata {
        var m = PhotoMetadata()
        m.orientation = orientation
        var s = SonyMakerNote()
        s.focusLocation = .init(imageSize: PixelSize(width: 8000, height: 4000), point: PixelPoint(x: location.0, y: location.1))
        if let frame { s.focusFrameSize = .init(size: PixelSize(width: frame.0, height: frame.1), flag: frame.2) }
        s.focalPlaneAF = .init(grid: PixelSize(width: 640, height: 428), points: points.map { PixelPoint(x: $0.0, y: $0.1) })
        m.sony = s
        return m
    }

    @Test func frameAndPointsUpright() throws {
        let o = try #require(AFOverlay(metadata: Self.metadata(location: (4000, 2000))))
        let x: Double = 3900.0 / 8000.0, y: Double = 1950.0 / 4000.0
        let w: Double = 200.0 / 8000.0, h: Double = 100.0 / 4000.0
        #expect(o.focusFrame == AFOverlay.UnitRect(x: x, y: y, width: w, height: h))
        #expect(o.points == [.init(x: 0.5, y: 0.5), .init(x: 0, y: 0)], "on the 640×480 grid, as the Mac")
    }

    @Test func fallbackFrameAndNoFrameForZeros() throws {
        let fallback = try #require(AFOverlay(metadata: Self.metadata(location: (4000, 2000), frame: (10, 10, 0))))
        #expect(fallback.focusFrame?.width == 120 / 8000.0, "invalid size: 120×120")
        // An all-zero location (image size included) means no AF info.
        var m = Self.metadata(points: [])
        m.sony?.focusLocation = .init(imageSize: PixelSize(width: 0, height: 0), point: PixelPoint(x: 0, y: 0))
        #expect(AFOverlay(metadata: m) == nil)
        #expect(AFOverlay(metadata: PhotoMetadata()) == nil)
    }

    @Test func turnsWithThePhoto() throws {
        // A point at the stored top-left corner region.
        let p = AFOverlay.UnitPoint(x: 0.25, y: 0.1)
        #expect(AFOverlay.turn(p, .right) == .init(x: 0.9, y: 0.25), "stored top edge becomes the right edge")
        #expect(AFOverlay.turn(p, .left) == .init(x: 0.1, y: 0.75))
        #expect(AFOverlay.turn(p, .down) == .init(x: 0.75, y: 0.9))
        let r = AFOverlay.UnitRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)
        let turned = AFOverlay.turn(r, .left)
        #expect(abs(turned.width - 0.1) < 1e-9 && abs(turned.height - 0.3) < 1e-9)
        // Points come out upright through displayOrientation.
        let upright = try #require(AFOverlay(metadata: Self.metadata(points: [(320, 48)], orientation: .left)))
        #expect(upright.points == [.init(x: 0.1, y: 0.5)])
    }

    @Test func atMostFifteenPoints() throws {
        let many = (0 ..< 20).map { ($0 * 10, $0 * 10) }
        #expect(try #require(AFOverlay(metadata: Self.metadata(points: many))).points.count == 15)
    }
}
