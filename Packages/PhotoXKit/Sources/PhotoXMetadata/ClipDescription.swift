import Foundation
import PhotoXModel

/// The camera's description of a clip (`<clip>M01.XML`, and the same bytes
/// inside its MP4). Fields measured in our own clips. It also holds the
/// clip's unique ID with the camera's in it, and can hold a serial number
/// and a location: neither the text nor the ID is ever logged or stored.
struct ClipDescription: Sendable, Equatable {
    var captureTime: CaptureTime?
    /// Frames, at the rate it was recorded for playing.
    var frames: Int?
    var formatRate: Double?
    var captureRate: Double?
    var model: String?
    var make: String?
    var lens: String?
    var gamma: String?
    var primaries: String?
    /// The part of the unique ID a clip and its proxy share.
    var clipID: String?

    init?(_ data: Data) {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.isClip else { return nil }
        self = reader.found
    }

    private init() {}

    private final class Reader: NSObject, XMLParserDelegate {
        var found = ClipDescription()
        var isClip = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes a: [String: String]) {
            switch name {
            case "NonRealTimeMeta": isClip = true
            case "TargetMaterial":
                // 64 hex digits; the second half names the material, the
                // same for the clip and its proxy.
                if let id = a["umidRef"], id.count == 64 { found.clipID = id.suffix(32).uppercased() }
            case "Duration": found.frames = a["value"].flatMap { Int($0) }
            case "CreationDate": found.captureTime = a["value"].flatMap(ClipDescription.time)
            case "VideoFrame":
                found.captureRate = a["captureFps"].flatMap(ClipDescription.rate)
                found.formatRate = a["formatFps"].flatMap(ClipDescription.rate)
            case "Device":
                found.make = a["manufacturer"].flatMap { $0.isEmpty ? nil : $0 }
                found.model = a["modelName"].flatMap { $0.isEmpty ? nil : $0 }
            case "Lens": found.lens = a["modelName"].flatMap { $0.isEmpty ? nil : $0 }
            case "Item":
                if a["name"] == "CaptureGammaEquation" { found.gamma = a["value"] }
                if a["name"] == "CaptureColorPrimaries" { found.primaries = a["value"] }
            default: break
            }
        }
    }

    /// `59.94p` as pictures a second. The camera rounds; 59.94 is 60000/1001.
    static func rate(_ text: String) -> Double? {
        guard let value = Double(text.prefix { $0.isNumber || $0 == "." }), value > 0, value < 10_000 else { return nil }
        let whole = value.rounded(.up)
        let exact = whole * 1000 / 1001
        return value != whole && abs(exact - value) < 0.01 ? exact : value
    }

    /// `2026-01-02T03:04:05-08:00` (whole seconds; the offset can be missing).
    static func time(_ text: String) -> CaptureTime? {
        let c = Array(text.utf8)
        func number(_ from: Int, _ count: Int) -> Int? {
            guard c.count >= from + count else { return nil }
            var n = 0
            for d in c[from ..< from + count] {
                guard (48 ... 57).contains(d) else { return nil }
                n = n * 10 + Int(d - 48)
            }
            return n
        }
        guard c.count >= 19, c[4] == UInt8(ascii: "-"), c[7] == UInt8(ascii: "-"), c[10] == UInt8(ascii: "T"),
              c[13] == UInt8(ascii: ":"), c[16] == UInt8(ascii: ":"),
              let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2),
              (1 ... 12).contains(month), (1 ... 31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }
        var offset: Int?
        if c.count == 20, c[19] == UInt8(ascii: "Z") {
            offset = 0
        } else if c.count == 25, c[22] == UInt8(ascii: ":"), let h = number(20, 2), let m = number(23, 2), h < 15, m < 60 {
            switch c[19] {
            case UInt8(ascii: "+"): offset = h * 60 + m
            case UInt8(ascii: "-"): offset = -(h * 60 + m)
            default: return nil
            }
        } else if c.count != 19 {
            return nil
        }
        return CaptureTime(year: year, month: month, day: day, hour: hour, minute: minute, second: second, utcOffsetMinutes: offset)
    }
}
