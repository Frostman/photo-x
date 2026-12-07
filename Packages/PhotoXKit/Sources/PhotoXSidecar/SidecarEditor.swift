import Foundation

/// Decides what a sidecar write should put on disk. Writes nothing itself.
///
/// - **Fresh read:** the caller passes the sidecar's bytes as just read from
///   disk and the fields the app last showed. If they differ (edited on
///   another device or in another app), the result is `.changedElsewhere`
///   and nothing is written.
/// - **Smallest edit:** only `xmp:Rating`, `xmp:Label` and
///   `xmp:MetadataDate` change, in whichever form the file uses (attribute
///   or element, any prefix bound to the xmp namespace). Every other byte
///   stays as it was, byte-order mark and line endings included. A file the
///   edit can't change unambiguously is refused, never rewritten.
/// - **New sidecar:** the same fields and values as the Mac app writes.
/// - **Validation:** the new bytes must parse, read back the intended
///   fields, and keep every other value exactly; otherwise refused.
public enum SidecarEditor {
    public enum Outcome: Sendable, Equatable {
        /// Validated bytes to write.
        case write(Data)
        /// The sidecar already holds the intended values.
        case unchanged
        /// The sidecar no longer holds what the app showed.
        case changedElsewhere(onDisk: SidecarFields)
    }

    /// Why a sidecar can't be edited. Names fields, never values.
    public struct Refusal: Error, Sendable, Equatable, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// The fields in a sidecar's bytes.
    public static func read(_ data: Data) throws(Refusal) -> SidecarFields {
        guard let metadata = SidecarXMP.parse(data) else { throw Refusal("the sidecar doesn't parse") }
        return SidecarXMP.fields(metadata)
    }

    /// - Parameters:
    ///   - onDisk: the sidecar's bytes, read just now (nil: no sidecar).
    ///   - expected: the fields the app showed for this photo.
    ///   - intent: what to change.
    public static func plan(onDisk: Data?, expected: SidecarFields, intent: SidecarIntent,
                            now: Date = .now) throws(Refusal) -> Outcome {
        let current = try onDisk.map { data throws(Refusal) in try read(data) } ?? .empty
        // Already there (e.g. an earlier attempt renamed but then failed):
        // nothing to write, whatever the app expected.
        if intent.applied(to: current) == current { return .unchanged }
        guard current == expected else { return .changedElsewhere(onDisk: current) }
        let target = intent.applied(to: current)
        let written = [target.rating != current.rating ? target.rating : nil,
                       target.label != current.label ? target.label : nil].compactMap { $0 }
        for value in written where !isPlain(value) {
            throw Refusal("a value has characters a sidecar edit doesn't write")
        }

        let stamp = timestamp(now)
        let updated: Data
        if let onDisk {
            updated = try edited(onDisk, from: current, to: target, stamp: stamp)
        } else {
            updated = Data(template(target, stamp: stamp).utf8)
        }
        if let problem = problem(original: onDisk, updated: updated, intended: target, stamp: stamp) {
            throw Refusal(problem)
        }
        return .write(updated)
    }

    // MARK: Template

    /// A new sidecar, as the Mac app writes one.
    static func template(_ fields: SidecarFields, stamp: String) -> String {
        var lines = ["<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>",
                     "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\" x:xmptk=\"PhotoX\">",
                     "    <rdf:RDF xmlns:rdf=\"\(SidecarXMP.rdfNamespace)\">",
                     "        <rdf:Description xmlns:xmp=\"\(SidecarXMP.xmpNamespace)\" rdf:about=\"\">"]
        if let r = fields.rating { lines.append("            <xmp:Rating>\(r)</xmp:Rating>") }
        if let l = fields.label { lines.append("            <xmp:Label>\(l)</xmp:Label>") }
        lines += ["            <xmp:ModifyDate>\(stamp)</xmp:ModifyDate>",
                  "            <xmp:MetadataDate>\(stamp)</xmp:MetadataDate>",
                  "            <xmp:CreatorTool>PhotoX</xmp:CreatorTool>",
                  "        </rdf:Description>",
                  "    </rdf:RDF>",
                  "</x:xmpmeta>"]
        return lines.joined(separator: "\n")
    }

    /// UTC with milliseconds, as the Mac app writes (`2025-01-02T03:04:05.678Z`).
    static func timestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    /// Letters, digits, spaces and `-+.:` only: nothing that needs escaping.
    static func isPlain(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || " -+.:".unicodeScalars.contains($0)
        }
    }

    // MARK: Smallest edit

    private static func edited(_ original: Data, from current: SidecarFields, to target: SidecarFields,
                               stamp: String) throws(Refusal) -> Data {
        guard let metadata = SidecarXMP.parse(original) else { throw Refusal("the sidecar doesn't parse") }
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let hasBOM = original.starts(with: bom)
        guard var text = String(data: hasBOM ? original.dropFirst(3) : original, encoding: .utf8) else {
            throw Refusal("the sidecar isn't UTF-8")
        }
        if target.rating != current.rating {
            text = try setProperty("Rating", to: target.rating, in: text,
                                   parsedHas: SidecarXMP.has(metadata, "xmp:Rating"))
        }
        if target.label != current.label {
            text = try setProperty("Label", to: target.label, in: text,
                                   parsedHas: SidecarXMP.has(metadata, "xmp:Label"))
        }
        text = try setProperty("MetadataDate", to: stamp, in: text,
                               parsedHas: SidecarXMP.has(metadata, "xmp:MetadataDate"))
        return (hasBOM ? Data(bom) : Data()) + Data(text.utf8)
    }

    /// Sets (or with nil, removes) one `xmp:` property in the form the file
    /// already uses: an attribute on `rdf:Description` or a plain element. A
    /// missing property becomes an attribute on the first `rdf:Description`.
    /// Any other form (inside a comment, nested, with attributes, twice, in a
    /// default namespace the text search can't see) is refused.
    static func setProperty(_ name: String, to value: String?, in text: String,
                            parsedHas: Bool) throws(Refusal) -> String {
        let prefixes = Self.prefixes(boundTo: SidecarXMP.xmpNamespace, in: text)
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)

        struct Hit { var whole: NSRange; var value: NSRange }
        var hits: [Hit] = []
        var expectedMentions = 0
        var mentions = 0
        let comments = regex(#"<!--.*?-->"#).matches(in: text, range: all).map(\.range)
        for p in prefixes {
            let q = NSRegularExpression.escapedPattern(for: "\(p):\(name)")
            // Attribute: ` xmp:Rating="3"` (removed with its leading whitespace).
            for m in regex(#"\s+\#(q)\s*=\s*(["'])([^"'<>&]*)\1"#).matches(in: text, range: all) {
                hits.append(Hit(whole: m.range, value: m.range(at: 2)))
                expectedMentions += 1
            }
            // Element: `<xmp:Rating>3</xmp:Rating>`, plain text only.
            for m in regex(#"\s*<\#(q)>([^<&]*)</\#(q)>"#).matches(in: text, range: all) {
                hits.append(Hit(whole: m.range, value: m.range(at: 1)))
                expectedMentions += 2
            }
            for m in regex(#"(?<![\w.:-])\#(q)(?![\w.-])"#).matches(in: text, range: all) {
                if comments.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) {
                    throw Refusal("\(name) appears inside an XML comment")
                }
                mentions += 1
            }
        }
        guard mentions == expectedMentions else { throw Refusal("\(name) is written in a form this edit doesn't handle") }
        guard hits.count <= 1 else { throw Refusal("\(name) appears \(hits.count) times") }

        if let hit = hits.first {
            guard let value else { return ns.replacingCharacters(in: hit.whole, with: "") }
            return ns.replacingCharacters(in: hit.value, with: value)
        }
        guard !parsedHas else { throw Refusal("\(name) is written in a form this edit doesn't handle") }
        guard let value else { return text }

        // Add as an attribute on the first rdf:Description.
        var start: NSRange?
        for r in Self.prefixes(boundTo: SidecarXMP.rdfNamespace, in: text) {
            let q = NSRegularExpression.escapedPattern(for: "\(r):Description")
            if let m = regex(#"<\#(q)(?=[\s/>])"#).firstMatch(in: text, range: all),
               start == nil || m.range.location < start!.location { start = m.range }
        }
        guard let start else { throw Refusal("no rdf:Description to add \(name) to") }
        let insertAt = start.location + start.length
        let tagEnd = ns.range(of: ">", range: NSRange(location: insertAt, length: ns.length - insertAt))
        guard tagEnd.location != NSNotFound else { throw Refusal("rdf:Description isn't closed") }
        // Everything up to the end of this start tag holds only its ancestors'
        // start tags (it is the first rdf:Description), so a namespace
        // declared there is in scope.
        let head = ns.substring(to: tagEnd.location)
        var prefix = Self.prefixes(boundTo: SidecarXMP.xmpNamespace, in: head).first
        var declaration = ""
        if prefix == nil {
            guard !head.contains("xmlns:xmp") else { throw Refusal("the xmp prefix is bound to another namespace") }
            prefix = "xmp"
            declaration = " xmlns:xmp=\"\(SidecarXMP.xmpNamespace)\""
        }
        let selfClosing = tagEnd.location > 0 && ns.substring(with: NSRange(location: tagEnd.location - 1, length: 1)) == "/"
        if selfClosing {
            // `<rdf:Description … />`: attribute form.
            return ns.replacingCharacters(in: NSRange(location: insertAt, length: 0),
                                          with: "\(declaration) \(prefix!):\(name)=\"\(value)\"")
        }
        // A Description with content (the Mac app's element layout, or
        // Lightroom's with nested properties): a child element, indented like
        // the next line, so a writer that edits elements (the Mac app) finds it.
        let afterTag = tagEnd.location + 1
        let rest = ns.substring(from: afterTag)
        let scalars = rest.unicodeScalars.prefix { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
        let whitespace = String(String.UnicodeScalarView(scalars))
        let indent = scalars.contains { $0 == "\n" || $0 == "\r" } ? whitespace : ""
        let element = "\(indent)<\(prefix!):\(name)>\(value)</\(prefix!):\(name)>"
        var out = ns.replacingCharacters(in: NSRange(location: afterTag, length: 0), with: element)
        if !declaration.isEmpty {
            out = (out as NSString).replacingCharacters(in: NSRange(location: tagEnd.location, length: 0), with: declaration)
        }
        return out
    }

    /// Prefixes declared for `namespace` anywhere in `text` (usually one).
    static func prefixes(boundTo namespace: String, in text: String) -> [String] {
        let q = NSRegularExpression.escapedPattern(for: namespace)
        let ns = text as NSString
        let found = regex(#"xmlns:([A-Za-z_][\w.-]*)\s*=\s*["']\#(q)["']"#)
            .matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)) }
        return Array(Set(found)).sorted()
    }

    // MARK: Validation

    /// nil when `updated` is safe to write: it parses, reads back
    /// `intended`, and every other value equals `original`'s. Otherwise the
    /// reason (field names only).
    static func problem(original: Data?, updated: Data, intended: SidecarFields, stamp: String? = nil) -> String? {
        guard let new = SidecarXMP.parse(updated) else { return "the new sidecar doesn't parse" }
        let got = SidecarXMP.fields(new)
        if got.rating != intended.rating { return "the rating doesn't read back as intended" }
        if got.label != intended.label { return "the label doesn't read back as intended" }
        if let stamp, SidecarXMP.string(new, "xmp:MetadataDate") != stamp {
            return "the metadata date doesn't read back as written"
        }
        var before: [String: String] = [:]
        if let original {
            guard let old = SidecarXMP.parse(original) else { return "the sidecar doesn't parse" }
            before = SidecarXMP.flatten(old)
        }
        let after = SidecarXMP.flatten(new)
        let ns = "{\(SidecarXMP.xmpNamespace)}"
        var allowed: Set<String> = [ns + "Rating", ns + "Label", ns + "MetadataDate"]
        if original == nil { allowed.formUnion([ns + "ModifyDate", ns + "CreatorTool"]) }
        let changed = Set(before.keys).union(after.keys).subtracting(allowed)
            .filter { before[$0] != after[$0] }.sorted()
        guard changed.isEmpty else {
            return "\(changed.count) other value\(changed.count == 1 ? "" : "s") would change (\(changed.prefix(3).joined(separator: ", ")))"
        }
        return nil
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Patterns are built from escaped names; a failure is a programming error.
        try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
    }
}
