import CoreGraphics
import Foundation

/// What one demo photo shows. Drawn in a 300×200 design space (the mockups'
/// scenes), in extended linear light: highlights can be brighter than
/// white, so the JPG clips them and the DNG keeps them.
enum DemoScene: Sendable, Equatable {
    /// A bird on a branch; `phase` 0 sits, 1 has flown up and right.
    case bird(phase: Double)
    /// A sailing boat at sunset, its bow at `x` (design units).
    case boat(x: Double)
    /// A meadow under mountains with a sheep at `x`.
    case meadow(x: Double)
    /// Pines by a mountain lake; `variant` moves the light and the ridge.
    case lake(variant: Int)
    /// A heron standing in the shallows; `variant` moves it and the light.
    case heron(variant: Int)
    /// A fox in the snow at `x`; `phase` (0…1) is its stride.
    case fox(x: Double, phase: Double)
    /// A flower close up; `variant` picks its colour and place.
    case flower(variant: Int)

    struct Exposure: Sendable, Equatable {
        var shutterDenominator: Int
        var aperture: Double
        var iso: Int
        var focalLength: Int
        var lens: String
    }

    /// Made-up but plausible settings; the lens names are generic on purpose.
    var exposure: Exposure {
        switch self {
        case .bird: Exposure(shutterDenominator: 3200, aperture: 6.3, iso: 1600, focalLength: 600, lens: "Demo 200-600mm F5.6-6.3")
        case .boat: Exposure(shutterDenominator: 2000, aperture: 8, iso: 100, focalLength: 85, lens: "Demo 24-105mm F4")
        case .meadow: Exposure(shutterDenominator: 1000, aperture: 5.6, iso: 200, focalLength: 135, lens: "Demo 70-200mm F2.8")
        case .lake: Exposure(shutterDenominator: 250, aperture: 11, iso: 100, focalLength: 35, lens: "Demo 24-105mm F4")
        case .heron: Exposure(shutterDenominator: 1600, aperture: 6.3, iso: 400, focalLength: 400, lens: "Demo 200-600mm F5.6-6.3")
        case .fox: Exposure(shutterDenominator: 2500, aperture: 5.6, iso: 800, focalLength: 300, lens: "Demo 200-600mm F5.6-6.3")
        case .flower: Exposure(shutterDenominator: 500, aperture: 4, iso: 200, focalLength: 90, lens: "Demo 90mm F2.8 Macro")
        }
    }

    struct Focus: Sendable, Equatable {
        /// The focus point, 0…1 across and down the photo.
        var x, y: Double
        /// Focal-plane AF points around it, as offsets in the same units.
        var points: [(dx: Double, dy: Double)]

        static func == (a: Focus, b: Focus) -> Bool {
            a.x == b.x && a.y == b.y && a.points.map(\.dx) == b.points.map(\.dx) && a.points.map(\.dy) == b.points.map(\.dy)
        }
    }

    /// Where the camera focused: on the subject.
    var focus: Focus {
        let cluster: [(dx: Double, dy: Double)] = [(0, 0), (0.012, -0.01), (-0.012, 0.01), (0.014, 0.012), (-0.01, -0.012)]
        switch self {
        case .bird(let p):
            let (bx, by) = Self.birdOffset(p)
            return Focus(x: (177 + bx) / 300, y: (90 + by) / 200, points: cluster)
        case .boat(let x): return Focus(x: (x + 20) / 300, y: 112 / 200, points: Array(cluster.prefix(3)))
        case .meadow(let x): return Focus(x: (x + 4) / 300, y: 150 / 200, points: Array(cluster.prefix(4)))
        case .lake: return Focus(x: 228 / 300, y: 118 / 200, points: [(0, 0)])
        case .heron(let v):
            let x = Self.heronX(v)
            return Focus(x: (x + 15) / 300, y: 82 / 200, points: Array(cluster.prefix(3)))
        case .fox(let x, _): return Focus(x: (x + 24) / 300, y: 128 / 200, points: cluster)
        case .flower(let v):
            let (cx, cy) = Self.flowerCentre(v)
            return Focus(x: cx / 300, y: cy / 200, points: Array(cluster.prefix(4)))
        }
    }

    static func birdOffset(_ p: Double) -> (Double, Double) { (p * p * 40, -p * 46) }

    // MARK: Drawing

    /// Draws into `g`, which maps the 300×200 design space (top-left origin)
    /// onto the photo.
    func draw(in g: CGContext) {
        switch self {
        case .bird(let p): Self.drawBird(g, phase: p)
        case .boat(let x): Self.drawBoat(g, x: x)
        case .meadow(let x): Self.drawMeadow(g, x: x)
        case .lake(let v): Self.drawLake(g, variant: v)
        case .heron(let v): Self.drawHeron(g, variant: v)
        case .fox(let x, let p): Self.drawFox(g, x: x, phase: p)
        case .flower(let v): Self.drawFlower(g, variant: v)
        }
    }

    private static func drawBird(_ g: CGContext, phase p: Double) {
        vertical(g, [(0, c(0x7f9fb8)), (0.65, c(0xd9cdb6)), (1, c(0xc6b79a))], CGRect(x: 0, y: 0, width: 300, height: 200))
        fill(g, c(0x8c8a6d, a: 0.55)) { $0.move(to: P(0, 150)); $0.addCurve(to: P(160, 128), control1: P(60, 120), control2: P(110, 140)); $0.addCurve(to: P(300, 126), control1: P(210, 116), control2: P(260, 112)); $0.addLine(to: P(300, 200)); $0.addLine(to: P(0, 200)) }
        fill(g, c(0x5f6346, a: 0.7)) { $0.move(to: P(0, 172)); $0.addCurve(to: P(220, 160), control1: P(80, 158), control2: P(150, 170)); $0.addCurve(to: P(300, 160), control1: P(260, 156), control2: P(290, 156)); $0.addLine(to: P(300, 200)); $0.addLine(to: P(0, 200)) }
        // the branch and its twig
        stroke(g, c(0x3b2c1f), width: 5) { $0.move(to: P(40, 132)); $0.addCurve(to: P(270, 104), control1: P(110, 122), control2: P(170, 120)) }
        stroke(g, c(0x3b2c1f), width: 3) { $0.move(to: P(150, 121)); $0.addLine(to: P(176, 92 + min(p, 0.2) * 20)) }
        let (bx, by) = birdOffset(p)
        g.saveGState()
        g.translateBy(x: bx, y: by)
        // far wing (behind the body) once the bird lifts off
        let lift = sin(min(p * 2.2, 1) * .pi / 2)
        if p > 0 {
            let tip = P(150 - 18 * lift, 96 - 44 * lift + (p > 0.9 ? 40 : 0))
            fill(g, c(0x4a3a29)) { $0.move(to: P(158, 98)); $0.addQuadCurve(to: tip, control: P(140, 84 - 10 * lift)); $0.addLine(to: P(168, 96)) }
        }
        fill(g, c(0x5d4a35)) { $0.addEllipse(in: CGRect(x: 145, y: 88, width: 34, height: 24)) }
        fill(g, c(0x4a3a29)) { $0.move(to: P(147, 104)); $0.addLine(to: P(120, 116 - 10 * p)); $0.addLine(to: P(148, 110)) }
        fill(g, c(0xc9a77a, a: 0.8)) { $0.addEllipse(in: CGRect(x: 157, y: 98, width: 18, height: 12)) }
        fill(g, c(0x6b5640)) { $0.addEllipse(in: CGRect(x: 168.5, y: 79.5, width: 17, height: 17)) }
        fill(g, c(0x111111)) { $0.addEllipse(in: CGRect(x: 178.3, y: 84.8, width: 3.4, height: 3.4)) }
        fill(g, c(0xd79a2b)) { $0.move(to: P(185, 88)); $0.addLine(to: P(196, 90)); $0.addLine(to: P(185, 92)) }
        // near wing: folded at rest, raised in flight
        let wingTip = p == 0 ? P(140, 104) : P(146 - 22 * lift, 92 - 52 * lift + (p > 0.9 ? 46 : 0))
        fill(g, c(0x6e5a44)) { $0.move(to: P(170, 96)); $0.addQuadCurve(to: wingTip, control: P(150, 84 - 16 * lift)); $0.addLine(to: P(160, 104)) }
        // feet tucked in flight
        if p == 0 { stroke(g, c(0x2a2016), width: 1.2) { $0.move(to: P(160, 111)); $0.addLine(to: P(158, 121)); $0.move(to: P(166, 111)); $0.addLine(to: P(165, 120)) } }
        g.restoreGState()
    }

    private static func drawBoat(_ g: CGContext, x: Double) {
        vertical(g, [(0, c(0x2d4a6b)), (0.55, c(0xe09a62, 1.6)), (1, c(0xf3c98f, 2.2))], CGRect(x: 0, y: 0, width: 300, height: 120))
        // the sun and its glow, far brighter than white
        if let glow = CGGradient(colorsSpace: linear, colors: [c(0xffe6b0, 3), c(0xf3b070, 1.2, a: 0)] as CFArray, locations: [0, 1]) {
            g.drawRadialGradient(glow, startCenter: P(210, 108), startRadius: 0, endCenter: P(210, 108), endRadius: 60, options: [])
        }
        fill(g, c(0xfff2d8, 6)) { $0.addEllipse(in: CGRect(x: 196, y: 94, width: 28, height: 28)) }
        // thin clouds across the sun: they show only where nothing clips
        for (y, x0, w) in [(99.0, 150.0, 120.0), (108.0, 172.0, 96.0), (91.0, 188.0, 62.0)] {
            fill(g, c(0xd98a5a, 2.2)) { $0.addEllipse(in: CGRect(x: x0, y: y, width: w, height: 2.6)) }
        }
        vertical(g, [(0, c(0x305a78)), (1, c(0x16324a))], CGRect(x: 0, y: 120, width: 300, height: 80))
        stroke(g, c(0xf5c88d, 2.5), width: 1.2) { $0.move(to: P(0, 124)); $0.addLine(to: P(300, 124)) }
        // the sun's path on the water
        for (i, w) in [26.0, 18, 30, 14, 22].enumerated() {
            let y = 130.0 + Double(i) * 9
            stroke(g, c(0xf3c98f, 1.4, a: 0.5), width: 1) { $0.move(to: P(210 - w / 2, y)); $0.addLine(to: P(210 + w / 2, y)) }
        }
        fill(g, c(0xf1ece2, 1.3)) { $0.move(to: P(x, 128)); $0.addLine(to: P(x + 14, 46)); $0.addLine(to: P(x + 14, 128)) }
        fill(g, c(0xe6dfd2, 1.2)) { $0.move(to: P(x + 18, 128)); $0.addLine(to: P(x + 18, 58)); $0.addLine(to: P(x + 50, 128)) }
        fill(g, c(0x20262e)) { $0.move(to: P(x - 10, 130)); $0.addLine(to: P(x + 58, 130)); $0.addLine(to: P(x + 48, 140)); $0.addLine(to: P(x, 140)) }
        stroke(g, c(0xf3c98f, a: 0.35), width: 1) { $0.move(to: P(60, 148)); $0.addLine(to: P(120, 148)); $0.move(to: P(170, 160)); $0.addLine(to: P(240, 160)); $0.move(to: P(40, 172)); $0.addLine(to: P(90, 172)) }
    }

    private static func drawMeadow(_ g: CGContext, x: Double) {
        vertical(g, [(0, c(0x9cc3dd)), (1, c(0xe8f0f1))], CGRect(x: 0, y: 0, width: 300, height: 140))
        fill(g, c(0x7a8796, a: 0.75)) { $0.move(to: P(0, 120)); $0.addLine(to: P(60, 70)); $0.addLine(to: P(110, 110)); $0.addLine(to: P(170, 52)); $0.addLine(to: P(240, 108)); $0.addLine(to: P(300, 80)); $0.addLine(to: P(300, 140)); $0.addLine(to: P(0, 140)) }
        fill(g, c(0xf4f6f8, 1.1)) { $0.move(to: P(170, 52)); $0.addLine(to: P(184, 64)); $0.addLine(to: P(176, 62)); $0.addLine(to: P(168, 68)); $0.addLine(to: P(160, 62)) }
        vertical(g, [(0, c(0x6f8a3e)), (1, c(0x3f5422))], CGRect(x: 0, y: 132, width: 300, height: 68))
        // a sheep: body, head, legs
        fill(g, c(0x2b2b2b)) { for dx in [-6.0, -1, 8, 13] { $0.addRect(CGRect(x: x + dx, y: 156, width: 2.2, height: 9)) } }
        fill(g, c(0xe9e4d8)) { $0.addEllipse(in: CGRect(x: x - 10, y: 142, width: 28, height: 17)) }
        fill(g, c(0x2b2b2b)) { $0.addEllipse(in: CGRect(x: x + 14, y: 141, width: 9, height: 11)) }
        // a lone pine
        fill(g, c(0x2e3b1b)) { $0.move(to: P(200, 140)); $0.addLine(to: P(206, 120)); $0.addLine(to: P(212, 140)) }
        fill(g, c(0x56702f, a: 0.6)) { for i in 0 ..< 14 { let t = Double(i); $0.addEllipse(in: CGRect(x: (t * 47).truncatingRemainder(dividingBy: 300), y: 170 + (t * 13).truncatingRemainder(dividingBy: 26), width: 3, height: 1.4)) } }
    }

    private static func drawLake(_ g: CGContext, variant v: Int) {
        let warm = v % 2 == 1
        vertical(g, [(0, c(warm ? 0x8fb0d0 : 0x9cc3dd)), (1, c(warm ? 0xf0e0c8 : 0xe8f0f1))], CGRect(x: 0, y: 0, width: 300, height: 120))
        let shift = Double(v % 3) * 18
        let ridge: [CGPoint] = [P(0, 104), P(50 + shift, 60), P(96, 96), P(150 - shift / 2, 48), P(212, 92), P(258 + shift / 3, 66), P(300, 90)]
        fill(g, c(0x6d7b8c, a: 0.85)) { $0.move(to: P(0, 120)); for p in ridge { $0.addLine(to: p) }; $0.addLine(to: P(300, 120)) }
        // the lake mirrors the ridge, darker
        vertical(g, [(0, c(0x4f6f8c)), (1, c(0x24384c))], CGRect(x: 0, y: 120, width: 300, height: 80))
        fill(g, c(0x56667a, a: 0.55)) { $0.move(to: P(0, 120)); for p in ridge { $0.addLine(to: P(p.x, 240 - p.y)) }; $0.addLine(to: P(300, 120)) }
        // pines on the near shore
        for (px, h) in [(214.0, 34.0), (228, 44), (240, 30), (26, 26)] {
            fill(g, c(0x1f2b1a)) { $0.move(to: P(px - h * 0.22, 124)); $0.addLine(to: P(px, 124 - h)); $0.addLine(to: P(px + h * 0.22, 124)) }
        }
        stroke(g, c(0xffffff, a: 0.25), width: 0.8) { $0.move(to: P(40, 150)); $0.addLine(to: P(110, 150)); $0.move(to: P(150, 166)); $0.addLine(to: P(230, 166)) }
    }

    // MARK: Helpers

    static var linear: CGColorSpace { CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB() }

    /// An sRGB hex colour in linear light, times `gain` (above 1: brighter than white).
    static func c(_ hex: UInt32, _ gain: Double = 1, a: Double = 1) -> CGColor {
        func l(_ v: UInt32) -> Double {
            let x = Double(v) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return CGColor(colorSpace: linear, components: [l(hex >> 16 & 255) * gain, l(hex >> 8 & 255) * gain, l(hex & 255) * gain, a]) ?? CGColor(gray: 0, alpha: 1)
    }

    static func P(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    static func fill(_ g: CGContext, _ color: CGColor, _ path: (CGMutablePath) -> Void) {
        let p = CGMutablePath()
        path(p)
        g.addPath(p)
        g.setFillColor(color)
        g.fillPath()
    }

    static func stroke(_ g: CGContext, _ color: CGColor, width: Double, _ path: (CGMutablePath) -> Void) {
        let p = CGMutablePath()
        path(p)
        g.addPath(p)
        g.setStrokeColor(color)
        g.setLineWidth(width)
        g.setLineCap(.round)
        g.strokePath()
    }

    static func vertical(_ g: CGContext, _ stops: [(Double, CGColor)], _ r: CGRect) {
        guard let gradient = CGGradient(colorsSpace: linear, colors: stops.map(\.1) as CFArray, locations: stops.map { CGFloat($0.0) }) else { return }
        g.saveGState()
        g.clip(to: r)
        g.drawLinearGradient(gradient, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
    }
}
