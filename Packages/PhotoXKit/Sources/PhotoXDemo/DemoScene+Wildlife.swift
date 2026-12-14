import CoreGraphics
import Foundation

/// The heron, the fox and the flower: more subjects, so the demo's grid
/// isn't four pictures over and over.
extension DemoScene {
    static func heronX(_ v: Int) -> Double { 120 + Double(v % 3) * 34 }

    static func flowerCentre(_ v: Int) -> (Double, Double) { (130 + Double(v % 3) * 22, 92 + Double(v % 2) * 14) }

    static func drawHeron(_ g: CGContext, variant v: Int) {
        let dawn = v % 2 == 1
        vertical(g, [(0, c(dawn ? 0xb9a6b8 : 0xa9c4d6)), (1, c(dawn ? 0xf1d9c0 : 0xe6eef0))], CGRect(x: 0, y: 0, width: 300, height: 110))
        // far shore, then the water
        fill(g, c(0x6f7c74, a: 0.8)) { $0.move(to: P(0, 110)); $0.addCurve(to: P(300, 104), control1: P(90, 96), control2: P(200, 112)); $0.addLine(to: P(300, 116)); $0.addLine(to: P(0, 116)) }
        vertical(g, [(0, c(dawn ? 0x9c8fa2 : 0x8fb0c4)), (1, c(0x3f5a6c))], CGRect(x: 0, y: 114, width: 300, height: 86))
        // reeds
        for i in 0 ..< 18 {
            let rx = Double(i) * 17 + Double(v * 5 % 11)
            stroke(g, c(0x4d5a2e), width: 1.2) { $0.move(to: P(rx, 200)); $0.addQuadCurve(to: P(rx + 4, 160 + Double(i * 7 % 18)), control: P(rx - 3, 180)) }
        }
        let x = heronX(v)
        // its reflection, then the bird: legs, body, S-shaped neck, head, beak
        fill(g, c(0x8a8f98, a: 0.25)) { $0.addEllipse(in: CGRect(x: x - 16, y: 148, width: 32, height: 10)) }
        stroke(g, c(0x5b5f66), width: 1.3) { $0.move(to: P(x - 2, 124)); $0.addLine(to: P(x - 4, 150)); $0.move(to: P(x + 3, 124)); $0.addLine(to: P(x + 5, 150)) }
        fill(g, c(0x8a8f98)) { $0.addEllipse(in: CGRect(x: x - 16, y: 104, width: 32, height: 20)) }
        fill(g, c(0x5d626b)) { $0.move(to: P(x - 16, 114)); $0.addLine(to: P(x - 30, 122)); $0.addLine(to: P(x - 12, 120)) }
        stroke(g, c(0xb8bcc2), width: 5) { $0.move(to: P(x + 8, 108)); $0.addCurve(to: P(x + 12, 84), control1: P(x + 22, 100), control2: P(x + 2, 94)) }
        fill(g, c(0xd9dcdf)) { $0.addEllipse(in: CGRect(x: x + 7, y: 77, width: 13, height: 10)) }
        fill(g, c(0x2b2f36)) { $0.move(to: P(x + 8, 80)); $0.addLine(to: P(x + 4, 76)); $0.addLine(to: P(x + 14, 78)) }
        fill(g, c(0x111111)) { $0.addEllipse(in: CGRect(x: x + 14, y: 80, width: 2, height: 2)) }
        fill(g, c(0xd8a43a)) { $0.move(to: P(x + 19, 81)); $0.addLine(to: P(x + 36, 84)); $0.addLine(to: P(x + 19, 85)) }
    }

    static func drawFox(_ g: CGContext, x: Double, phase p: Double) {
        vertical(g, [(0, c(0xb7c8d8)), (1, c(0xeef2f5))], CGRect(x: 0, y: 0, width: 300, height: 120))
        // a dark line of pines, then snow lit a little brighter than white
        for i in 0 ..< 16 {
            let px = Double(i) * 20 - 6, h = 22 + Double(i * 11 % 17)
            fill(g, c(0x2f4537)) { $0.move(to: P(px - 9, 120)); $0.addLine(to: P(px, 120 - h)); $0.addLine(to: P(px + 9, 120)) }
        }
        vertical(g, [(0, c(0xdfe7ef, 1.1)), (1, c(0xf7f9fb, 1.25))], CGRect(x: 0, y: 118, width: 300, height: 82))
        // tracks behind it
        for t in stride(from: 10.0, to: x - 6, by: 13) {
            fill(g, c(0xb5c3d1)) { $0.addEllipse(in: CGRect(x: t, y: 150 + (t.truncatingRemainder(dividingBy: 26) < 13 ? 0 : 3), width: 4, height: 2)) }
        }
        let swing = sin(p * 2 * .pi) * 6
        // legs (two pairs, swinging), body, tail with a white tip, head, ears
        stroke(g, c(0x3a2414), width: 2) {
            $0.move(to: P(x - 6, 140)); $0.addLine(to: P(x - 10 - swing, 151))
            $0.move(to: P(x - 2, 140)); $0.addLine(to: P(x + 2 + swing, 151))
            $0.move(to: P(x + 12, 140)); $0.addLine(to: P(x + 8 + swing, 151))
            $0.move(to: P(x + 16, 140)); $0.addLine(to: P(x + 20 - swing, 151))
        }
        fill(g, c(0xc8621f)) { $0.addEllipse(in: CGRect(x: x - 12, y: 128, width: 34, height: 15)) }
        fill(g, c(0xc8621f)) { $0.move(to: P(x - 10, 134)); $0.addQuadCurve(to: P(x - 34, 126 + swing / 2), control: P(x - 24, 124)); $0.addQuadCurve(to: P(x - 10, 140), control: P(x - 24, 140)) }
        fill(g, c(0xf4f1ea)) { $0.addEllipse(in: CGRect(x: x - 37, y: 123 + swing / 2, width: 8, height: 6)) }
        fill(g, c(0xd06a24)) { $0.move(to: P(x + 18, 124)); $0.addLine(to: P(x + 36, 131)); $0.addLine(to: P(x + 20, 137)) }
        fill(g, c(0xf4f1ea)) { $0.move(to: P(x + 24, 133)); $0.addLine(to: P(x + 36, 131)); $0.addLine(to: P(x + 22, 137)) }
        fill(g, c(0x7a3a14)) { $0.move(to: P(x + 19, 125)); $0.addLine(to: P(x + 21, 116)); $0.addLine(to: P(x + 25, 126)); $0.move(to: P(x + 24, 126)); $0.addLine(to: P(x + 27, 117)); $0.addLine(to: P(x + 29, 127)) }
        fill(g, c(0x111111)) { $0.addEllipse(in: CGRect(x: x + 26, y: 127, width: 2, height: 2)); $0.addEllipse(in: CGRect(x: x + 35, y: 130, width: 2.4, height: 2)) }
    }

    static func drawFlower(_ g: CGContext, variant v: Int) {
        let petals: [UInt32] = [0xe86f9a, 0xf2c230, 0x9a6fd0, 0xf08a3c]
        // soft green background with out-of-focus light
        vertical(g, [(0, c(0x4f6f3a)), (1, c(0x24361c))], CGRect(x: 0, y: 0, width: 300, height: 200))
        for i in 0 ..< 9 {
            let bx = Double((i * 67 + v * 29) % 300), by = Double((i * 41 + v * 13) % 200), r = 14 + Double(i % 4) * 7
            if let bokeh = CGGradient(colorsSpace: linear, colors: [c(0xc8e0a0, 0.9, a: 0.45), c(0xc8e0a0, 0.6, a: 0)] as CFArray, locations: [0, 1]) {
                g.drawRadialGradient(bokeh, startCenter: P(bx, by), startRadius: 0, endCenter: P(bx, by), endRadius: r, options: [])
            }
        }
        let (cx, cy) = flowerCentre(v)
        stroke(g, c(0x3e6b2a), width: 3) { $0.move(to: P(cx, cy)); $0.addQuadCurve(to: P(cx - 18, 200), control: P(cx + 6, 160)) }
        let colour = petals[v % petals.count]
        for k in 0 ..< 8 {
            let a = Double(k) / 8 * 2 * .pi + Double(v) * 0.3
            g.saveGState()
            g.translateBy(x: cx, y: cy)
            g.rotate(by: a)
            fill(g, c(colour)) { $0.addEllipse(in: CGRect(x: 4, y: -7, width: 30, height: 14)) }
            fill(g, c(0xffffff, a: 0.18)) { $0.addEllipse(in: CGRect(x: 8, y: -4, width: 18, height: 5)) }
            g.restoreGState()
        }
        fill(g, c(0x6b4a1c)) { $0.addEllipse(in: CGRect(x: cx - 9, y: cy - 9, width: 18, height: 18)) }
        fill(g, c(0xe0b040)) { for k in 0 ..< 10 { let a = Double(k) / 10 * 2 * .pi; $0.addEllipse(in: CGRect(x: cx + cos(a) * 5 - 1.2, y: cy + sin(a) * 5 - 1.2, width: 2.4, height: 2.4)) } }
    }
}
