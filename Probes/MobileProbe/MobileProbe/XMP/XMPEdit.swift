import Foundation
import ImageIO

/// Builds the new bytes of a `<stem>.xmp` for a rating change. Writes
/// nothing: `XMPFileWrite` puts the result on disk.
///
/// Two ways, compared by the XMP test:
/// - `patched` (used by the viewer): the smallest text edit. Changes only
///   `xmp:Rating` and `xmp:MetadataDate`; every other byte stays as the
///   Mac app, Lightroom or the camera wrote it. Refuses anything it can't
///   edit unambiguously.
/// - `rewritten`: parse with ImageIO and serialize again. Keeps the tags
///   ImageIO understands, but rewrites the whole file.
///
/// Whichever is used, `problem(original:updated:rating:)` must return nil
/// before the bytes are written: the new file has to parse, read back the
/// intended rating, and leave every other value unchanged.
///
/// Ratings follow the Mac app: -1 rejected, 1…5 stars, nil = no rating tag.
enum XMPEdit {
    struct Refused: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static let xmpNS = "http://ns.adobe.com/xap/1.0/"
    static let rdfNS = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    /// ImageIO adds its own `iio:hasXMP` when parsing; not in the file.
    static let imageIONS = "{http://ns.apple.com/ImageIO/1.0/}"

    // MARK: - Smallest text edit

    /// The patched file, or nil when nothing would change (no file and no
    /// rating to set, or the file already has this rating).
    static func patched(_ original: Data?, rating: Int?, now: Date = .now) throws -> Data? {
        guard let original else {
            guard let rating else { return nil }
            return Data(template(rating: rating, date: stamp(now)).utf8)
        }
        guard let metadata = CGImageMetadataCreateFromXMPData(original as CFData) else {
            throw Refused("the existing XMP doesn't parse; left as it is")
        }
        if readRating(metadata) == rating { return nil }
        // A leading byte-order mark is kept as it is.
        let bom = original.starts(with: [0xEF, 0xBB, 0xBF])
        guard var text = String(data: bom ? original.dropFirst(3) : original, encoding: .utf8) else {
            throw Refused("the existing XMP isn't UTF-8")
        }
        text = try setProperty("Rating", to: rating.map(String.init), in: text,
                               parsedHas: has(metadata, "xmp:Rating"))
        text = try setProperty("MetadataDate", to: stamp(now), in: text,
                               parsedHas: has(metadata, "xmp:MetadataDate"))
        return (bom ? Data([0xEF, 0xBB, 0xBF]) : Data()) + Data(text.utf8)
    }

    static func has(_ metadata: CGImageMetadata, _ path: String) -> Bool {
        CGImageMetadataCopyTagWithPath(metadata, nil, path as CFString) != nil
    }

    /// Sets (or with nil, removes) one `xmp:` property, in whichever form the
    /// file already uses: an attribute on `rdf:Description` (Lightroom) or an
    /// element (the Mac app). A missing property becomes an attribute on the
    /// first `rdf:Description`. `parsedHas`: the XMP parser found the
    /// property; if the text search then finds no editable copy (e.g. a
    /// default-namespace `<Rating>`), the file is refused rather than given
    /// a second one.
    static func setProperty(_ name: String, to value: String?, in text: String, parsedHas: Bool = false) throws -> String {
        if let value, value.contains(where: { "\"'<>&".contains($0) }) { throw Refused("unexpected characters in \(name)") }
        let prefixes = Self.prefixes(boundTo: xmpNS, in: text)
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)

        struct Hit { var whole: NSRange; var value: NSRange }
        var hits: [Hit] = []
        var expectedMentions = 0
        var mentions = 0
        let comments = regex(#"<!--.*?-->"#).matches(in: text, range: all).map(\.range)
        func inComment(_ r: NSRange) -> Bool { comments.contains { NSIntersectionRange($0, r).length > 0 } }
        for p in prefixes {
            let q = NSRegularExpression.escapedPattern(for: "\(p):\(name)")
            // Attribute: ` xmp:Rating="3"` (leading whitespace removed with it).
            for m in regex(#"\s+\#(q)\s*=\s*(["'])([^"']*)\1"#).matches(in: text, range: all) {
                hits.append(Hit(whole: m.range, value: m.range(at: 2)))
                expectedMentions += 1
            }
            // Element: `<xmp:Rating>3</xmp:Rating>` (plain text value only).
            for m in regex(#"\s*<\#(q)>([^<]*)</\#(q)>"#).matches(in: text, range: all) {
                hits.append(Hit(whole: m.range, value: m.range(at: 1)))
                expectedMentions += 2
            }
            for m in regex(#"\b\#(q)(?![\w.-])"#).matches(in: text, range: all) {
                if inComment(m.range) { throw Refused("\(name) appears inside an XML comment") }
                mentions += 1
            }
        }
        // Any other form (nested, empty element, comment, other text) is
        // left to a person rather than guessed at.
        guard mentions == expectedMentions else { throw Refused("\(name) is written in a form this edit doesn't handle") }
        guard hits.count <= 1 else { throw Refused("\(name) appears \(hits.count) times") }

        if let hit = hits.first {
            guard let value else { return ns.replacingCharacters(in: hit.whole, with: "") }
            return ns.replacingCharacters(in: hit.value, with: value)
        }
        guard !parsedHas else { throw Refused("\(name) is written in a form this edit doesn't handle") }
        guard let value else { return text }

        // Insert as an attribute on the first rdf:Description.
        let rdf = Self.prefixes(boundTo: rdfNS, in: text)
        var start: NSRange?
        for r in rdf {
            let q = NSRegularExpression.escapedPattern(for: "\(r):Description")
            if let m = regex(#"<\#(q)(?=[\s/>])"#).firstMatch(in: text, range: all),
               start == nil || m.range.location < start!.location { start = m.range }
        }
        guard let start else { throw Refused("no rdf:Description to add \(name) to") }
        let insertAt = start.location + start.length
        // Everything before the end of this start tag: only its ancestors'
        // start tags (it's the first rdf:Description), so a namespace
        // declared there is in scope here.
        let tagEnd = ns.range(of: ">", range: NSRange(location: insertAt, length: ns.length - insertAt))
        guard tagEnd.location != NSNotFound else { throw Refused("rdf:Description isn't closed") }
        let head = ns.substring(to: tagEnd.location)
        let inScope = Self.prefixes(boundTo: xmpNS, in: head)
        let attribute: String
        if let p = inScope.first {
            attribute = " \(p):\(name)=\"\(value)\""
        } else {
            guard !head.contains("xmlns:xmp=") else { throw Refused("the xmp prefix is used for another namespace") }
            attribute = " xmlns:xmp=\"\(xmpNS)\" xmp:\(name)=\"\(value)\""
        }
        return ns.replacingCharacters(in: NSRange(location: insertAt, length: 0), with: attribute)
    }

    /// Prefixes declared for `namespace` anywhere in `text` (usually one).
    static func prefixes(boundTo namespace: String, in text: String) -> [String] {
        let q = NSRegularExpression.escapedPattern(for: namespace)
        let found = regex(#"xmlns:([A-Za-z_][\w.-]*)\s*=\s*["']\#(q)["']"#)
            .matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            .map { (text as NSString).substring(with: $0.range(at: 1)) }
        return Array(Set(found)).sorted()
    }

    static func template(rating: Int, date: String) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="PhotoX Probe">
         <rdf:RDF xmlns:rdf="\(rdfNS)">
          <rdf:Description rdf:about=""
            xmlns:xmp="\(xmpNS)"
           xmp:Rating="\(rating)"
           xmp:MetadataDate="\(date)"/>
         </rdf:RDF>
        </x:xmpmeta>

        """
    }

    /// A sidecar with no rating, only the date (restoring one the XMP test created).
    static func emptyTemplate(date: String) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="PhotoX Probe">
         <rdf:RDF xmlns:rdf="\(rdfNS)">
          <rdf:Description rdf:about=""
            xmlns:xmp="\(xmpNS)"
           xmp:MetadataDate="\(date)"/>
         </rdf:RDF>
        </x:xmpmeta>

        """
    }

    static func parses(_ data: Data) -> Bool {
        CGImageMetadataCreateFromXMPData(data as CFData) != nil
    }

    /// Local time with offset, the form Lightroom writes.
    static func stamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    // MARK: - ImageIO rewrite (compared by the XMP test)

    static func rewritten(_ original: Data?, rating: Int?, now: Date = .now) throws -> Data? {
        let m: CGMutableImageMetadata
        if let original {
            guard let source = CGImageMetadataCreateFromXMPData(original as CFData),
                  let copy = CGImageMetadataCreateMutableCopy(source) else {
                throw Refused("the existing XMP doesn't parse; left as it is")
            }
            if readRating(source) == rating { return nil }
            m = copy
        } else {
            guard let rating else { return nil }
            _ = rating
            m = CGImageMetadataCreateMutable()
        }
        if let rating {
            guard CGImageMetadataSetValueWithPath(m, nil, "xmp:Rating" as CFString, String(rating) as CFString) else {
                throw Refused("ImageIO didn't set the rating")
            }
        } else {
            CGImageMetadataRemoveTagWithPath(m, nil, "xmp:Rating" as CFString)
        }
        guard CGImageMetadataSetValueWithPath(m, nil, "xmp:MetadataDate" as CFString, stamp(now) as CFString),
              let data = CGImageMetadataCreateXMPData(m, nil) else {
            throw Refused("ImageIO didn't serialize the XMP")
        }
        return data as Data
    }

    // MARK: - Check before writing (and after reading back)

    /// nil when `updated` is safe to write: it parses, reads back `rating`,
    /// and every other value is exactly as in `original`. Otherwise the
    /// reason (tag names only, never values).
    static func problem(original: Data?, updated: Data, rating: Int?) -> String? {
        guard let new = CGImageMetadataCreateFromXMPData(updated as CFData) else { return "the new XMP doesn't parse" }
        let got = readRating(new)
        guard got == rating else {
            return "the rating reads back as \(got.map(String.init) ?? "none"), expected \(rating.map(String.init) ?? "none")"
        }
        var before: [String: String] = [:]
        if let original {
            guard let old = CGImageMetadataCreateFromXMPData(original as CFData) else { return "the existing XMP doesn't parse" }
            before = flatten(old)
        }
        let after = flatten(new)
        let ignored: Set<String> = ["{\(xmpNS)}Rating", "{\(xmpNS)}MetadataDate"]
        let changed = Set(before.keys).union(after.keys).subtracting(ignored)
            .filter { !$0.hasPrefix(imageIONS) && before[$0] != after[$0] }.sorted()
        guard changed.isEmpty else {
            return "\(changed.count) other value\(changed.count == 1 ? "" : "s") would change (\(changed.prefix(3).joined(separator: ", ")))"
        }
        return nil
    }

    /// `xmp:Rating` as the Mac app reads it; nil when absent or not a number.
    static func readRating(_ metadata: CGImageMetadata) -> Int? {
        guard let tag = CGImageMetadataCopyTagWithPath(metadata, nil, "xmp:Rating" as CFString),
              let value = CGImageMetadataTagCopyValue(tag) else { return nil }
        if let s = value as? String { return Int(s) }
        if let n = value as? NSNumber { return n.intValue }
        return nil
    }

    static func readRating(_ data: Data) -> Int? {
        CGImageMetadataCreateFromXMPData(data as CFData).flatMap { readRating($0) }
    }

    /// Every value in the file as `{namespace}name[/field][i]?qualifier → text`.
    static func flatten(_ metadata: CGImageMetadata) -> [String: String] {
        var out: [String: String] = [:]
        for tag in (CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag]) ?? [] {
            walk(tag, key: key(tag), into: &out)
        }
        return out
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

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Patterns are built from escaped names; a failure is a programming error.
        try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
    }
}
