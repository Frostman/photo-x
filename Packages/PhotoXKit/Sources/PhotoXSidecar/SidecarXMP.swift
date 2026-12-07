import Foundation
import ImageIO

/// Parsing and comparing sidecar XMP with ImageIO, the parser the Mac app
/// reads with, so both apps read the same files the same way.
enum SidecarXMP {
    static let xmpNamespace = "http://ns.adobe.com/xap/1.0/"
    static let rdfNamespace = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    /// ImageIO adds its own `iio:hasXMP` when parsing; it isn't in the file.
    private static let imageIONamespace = "{http://ns.apple.com/ImageIO/1.0/}"

    /// Sidecars are usually a few KB; Lightroom's with masks or long edit
    /// histories can be several MB. Anything larger isn't a sidecar.
    static let maxSize = 16 * 1024 * 1024

    static func parse(_ data: Data) -> CGImageMetadata? {
        guard !data.isEmpty, data.count <= maxSize else { return nil }
        return CGImageMetadataCreateFromXMPData(data as CFData)
    }

    static func fields(_ metadata: CGImageMetadata) -> SidecarFields {
        SidecarFields(rating: string(metadata, "xmp:Rating"), label: string(metadata, "xmp:Label"))
    }

    static func has(_ metadata: CGImageMetadata, _ path: String) -> Bool {
        CGImageMetadataCopyTagWithPath(metadata, nil, path as CFString) != nil
    }

    static func string(_ metadata: CGImageMetadata, _ path: String) -> String? {
        guard let tag = CGImageMetadataCopyTagWithPath(metadata, nil, path as CFString),
              let value = CGImageMetadataTagCopyValue(tag) else { return nil }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    /// Every value in the file as `{namespace}name[/field][i]?qualifier → text`.
    static func flatten(_ metadata: CGImageMetadata) -> [String: String] {
        var out: [String: String] = [:]
        for tag in (CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag]) ?? [] {
            walk(tag, key: key(tag), into: &out)
        }
        return out.filter { !$0.key.hasPrefix(imageIONamespace) }
    }

    private static func key(_ tag: CGImageMetadataTag) -> String {
        let ns = CGImageMetadataTagCopyNamespace(tag) as String? ?? "?"
        let name = CGImageMetadataTagCopyName(tag) as String? ?? "?"
        return "{\(ns)}\(name)"
    }

    private static func walk(_ tag: CGImageMetadataTag, key: String, into out: inout [String: String]) {
        let value = CGImageMetadataTagCopyValue(tag)
        if let s = value as? String {
            out[key] = s
        } else if let n = value as? NSNumber {
            out[key] = n.stringValue
        } else if let items = value as? [CGImageMetadataTag] {
            out[key + "#"] = String(items.count)
            for (i, item) in items.enumerated() { walk(item, key: key + "[\(i)]", into: &out) }
        } else if let fields = value as? [String: CGImageMetadataTag] {
            for (name, field) in fields { walk(field, key: key + "/" + name, into: &out) }
        } else {
            out[key] = value.map { String(describing: $0) } ?? ""
        }
        for q in (CGImageMetadataTagCopyQualifiers(tag) as? [CGImageMetadataTag]) ?? [] {
            walk(q, key: key + "?" + Self.key(q), into: &out)
        }
    }
}
