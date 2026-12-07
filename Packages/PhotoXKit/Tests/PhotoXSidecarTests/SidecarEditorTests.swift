import Foundation
import PhotoXModel
import Testing
@testable import PhotoXSidecar

struct SidecarFieldsTests {
    @Test func scoresMapLikeTheMacApp() {
        #expect(SidecarFields(rating: "-1").score == Score(isRejected: true))
        #expect(SidecarFields(rating: "0").score == .none)
        #expect(SidecarFields(rating: "5", label: "Green").score == Score(rating: Rating(5)!, label: .green))
        #expect(SidecarFields(rating: "7", label: "To Print").score == .none)
        #expect(SidecarFields(label: "purple").score.label == nil, "exact names, as the Mac app")
        #expect(SidecarFields(rating: " 3 ").score == .none, "as the Mac app reads it")
        #expect(SidecarFields(Score(isRejected: true)) == SidecarFields(rating: "-1"))
        #expect(SidecarFields(Score(rating: Rating(3)!, label: .red)) == SidecarFields(rating: "3", label: "Red"))
        #expect(SidecarFields(Score.none) == .empty, "clearing removes the property")
        for label in ColorLabel.allCases {
            #expect(SidecarFields.colorLabel(named: SidecarFields.labelName(label)) == label)
        }
    }

    @Test func intentsMergeFieldByField() {
        let a = SidecarIntent.rating(of: Score(rating: Rating(2)!))
        let b = SidecarIntent.label(.blue)
        let c = SidecarIntent.rating(of: Score(isRejected: true))
        let merged = a.merged(with: b).merged(with: c)
        #expect(merged == SidecarIntent(rating: .some("-1"), label: .some("Blue")))
        #expect(merged.applied(to: SidecarFields(rating: "4", label: "Red")) == SidecarFields(rating: "-1", label: "Blue"))
        #expect(SidecarIntent.label(nil).applied(to: SidecarFields(rating: "4", label: "Red")) == SidecarFields(rating: "4"))
    }
}

struct SidecarEditorTests {
    private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000.25)
    private static let stamp = SidecarEditor.timestamp(now)

    private static let intents: [SidecarIntent] = {
        var out: [SidecarIntent] = []
        for r in ["-1", "1", "3", "5", nil] as [String?] { out.append(SidecarIntent(rating: .some(r))) }
        for l in ["Red", "Purple", nil] as [String?] { out.append(SidecarIntent(label: .some(l))) }
        out.append(SidecarIntent(rating: .some("2"), label: .some("Yellow")))
        out.append(SidecarIntent(rating: .some(nil), label: .some(nil)))
        return out
    }()

    /// Removes the properties an edit may touch, so the rest can be compared byte for byte.
    static func strippingEditable(_ data: Data) -> String {
        var text = String(decoding: data, as: UTF8.self)
        // The xmp namespace declaration too: an edit adds one when the file had none.
        let patterns = [#"\s+xmlns:xmp="http://ns\.adobe\.com/xap/1\.0/""#,
                        #"\s+[\w.-]+:(Rating|Label|MetadataDate)\s*=\s*"[^"]*""#,
                        #"\s*<([\w.-]+):(Rating|Label|MetadataDate)>[^<]*</\1:\2>"#]
        for p in patterns {
            text = text.replacingOccurrences(of: p, with: "", options: .regularExpression)
        }
        return text
    }

    @Test(arguments: SidecarCorpus.editable.map(\.name))
    func everyEditChangesOnlyWhatItShould(sampleName: String) throws {
        let sample = try #require(SidecarCorpus.editable.first { $0.name == sampleName })
        let original = sample.data
        let current = try SidecarEditor.read(original)
        for intent in Self.intents {
            let target = intent.applied(to: current)
            let outcome = try SidecarEditor.plan(onDisk: original, expected: current, intent: intent, now: Self.now)
            guard case .write(let updated) = outcome else {
                #expect(outcome == .unchanged && target == current, "\(sampleName) \(intent)")
                continue
            }
            #expect(try SidecarEditor.read(updated) == target, "\(sampleName) \(intent)")
            #expect(Self.strippingEditable(updated) == Self.strippingEditable(original), "\(sampleName) \(intent)")
            #expect(updated.starts(with: [0xEF, 0xBB, 0xBF]) == sample.bom)
            if sample.crlf {
                let text = String(decoding: updated, as: UTF8.self)
                #expect(text.replacingOccurrences(of: "\r\n", with: "").contains("\n") == false, "no bare LF added")
            }
            #expect(String(decoding: updated, as: UTF8.self).contains(Self.stamp), "MetadataDate updated")
            // Applying the same intent again changes nothing.
            #expect(try SidecarEditor.plan(onDisk: updated, expected: target, intent: intent, now: Self.now) == .unchanged)
        }
    }

    @Test func newSidecarMatchesTheMacApp() throws {
        let outcome = try SidecarEditor.plan(onDisk: nil, expected: .empty,
                                             intent: .score(Score(rating: Rating(5)!, label: .green)), now: Self.now)
        guard case .write(let data) = outcome else { Issue.record("expected a write"); return }
        let text = String(decoding: data, as: UTF8.self)
        #expect(text == SidecarCorpus.mac
            .replacingOccurrences(of: "<xmp:Rating>4</xmp:Rating>", with: "<xmp:Rating>5</xmp:Rating>")
            .replacingOccurrences(of: "2025-01-02T03:04:05.678Z", with: Self.stamp))
        #expect(try SidecarEditor.read(data) == SidecarFields(rating: "5", label: "Green"))
    }

    @Test func nothingToWrite() throws {
        #expect(try SidecarEditor.plan(onDisk: nil, expected: .empty, intent: .label(nil)) == .unchanged)
        #expect(try SidecarEditor.plan(onDisk: nil, expected: .empty, intent: SidecarIntent()) == .unchanged)
        let mac = Data(SidecarCorpus.mac.utf8)
        let fields = SidecarFields(rating: "4", label: "Green")
        #expect(try SidecarEditor.plan(onDisk: mac, expected: fields, intent: .label(.green)) == .unchanged)
    }

    @Test func changedElsewhereIsNeverOverwritten() throws {
        let mac = Data(SidecarCorpus.mac.utf8)
        // The app showed 2★ but the file now says 4★ Green.
        let outcome = try SidecarEditor.plan(onDisk: mac, expected: SidecarFields(rating: "2"),
                                             intent: .rating(of: Score(rating: Rating(5)!)))
        #expect(outcome == .changedElsewhere(onDisk: SidecarFields(rating: "4", label: "Green")))
        // The app showed no sidecar, but one appeared.
        #expect(try SidecarEditor.plan(onDisk: mac, expected: .empty, intent: .label(.red))
            == .changedElsewhere(onDisk: SidecarFields(rating: "4", label: "Green")))
        // The app showed a sidecar, but it was deleted.
        #expect(try SidecarEditor.plan(onDisk: nil, expected: SidecarFields(rating: "4"), intent: .label(.red))
            == .changedElsewhere(onDisk: .empty))
    }

    @Test(arguments: [
        ("exiftool single-quoted", SidecarCorpus.exiftoolSingleQuoted),
        ("not XML", SidecarCorpus.notXML),
    ])
    func unparseableSidecarsAreRefused(name: String, text: String) {
        #expect(throws: SidecarEditor.Refusal.self, "\(name)") {
            try SidecarEditor.read(Data(text.utf8))
        }
        #expect(throws: SidecarEditor.Refusal.self, "\(name)") {
            try SidecarEditor.plan(onDisk: Data(text.utf8), expected: .empty, intent: .label(.red))
        }
    }

    @Test(arguments: [
        ("comment", SidecarCorpus.ratingInComment),
        ("default namespace", SidecarCorpus.defaultNamespace),
        ("attributes", SidecarCorpus.ratingWithAttributes),
    ])
    func ratingFormsTheEditCantHandleAreRefused(name: String, text: String) throws {
        let data = Data(text.utf8)
        let current = try SidecarEditor.read(data)
        #expect(throws: SidecarEditor.Refusal.self, "\(name)") {
            try SidecarEditor.plan(onDisk: data, expected: current, intent: .rating(of: Score(rating: Rating(1)!)))
        }
    }

    @Test func labelsWithEntitiesAreReadButNotEdited() throws {
        let data = Data(SidecarCorpus.entityLabel.utf8)
        let current = try SidecarEditor.read(data)
        #expect(current == SidecarFields(label: "Red & Blue"))
        #expect(current.score.label == nil)
        // A rating change leaves the label alone and works.
        guard case .write(let updated) = try SidecarEditor.plan(onDisk: data, expected: current,
                                                                intent: .rating(of: Score(rating: Rating(2)!))) else {
            Issue.record("expected a write"); return
        }
        #expect(try SidecarEditor.read(updated) == SidecarFields(rating: "2", label: "Red & Blue"))
        // Replacing that label is refused rather than guessed at.
        #expect(throws: SidecarEditor.Refusal.self) {
            try SidecarEditor.plan(onDisk: data, expected: current, intent: .label(.red))
        }
    }

    @Test func valuesNeedingEscapesAreRefused() {
        #expect(throws: SidecarEditor.Refusal.self) {
            try SidecarEditor.plan(onDisk: nil, expected: .empty, intent: SidecarIntent(label: .some("A<B")))
        }
        #expect(SidecarEditor.isPlain("Purple"))
        #expect(!SidecarEditor.isPlain("a\"b"))
        #expect(!SidecarEditor.isPlain(""))
    }

    @Test func validationCatchesCollateralChanges() {
        let original = Data(SidecarCorpus.lightroom.utf8)
        let broken = Data(SidecarCorpus.lightroom.replacingOccurrences(of: "As Shot", with: "Auto").utf8)
        #expect(SidecarEditor.problem(original: original, updated: broken,
                                      intended: SidecarFields(rating: "3", label: "Red")) != nil)
        #expect(SidecarEditor.problem(original: original, updated: original,
                                      intended: SidecarFields(rating: "3", label: "Red")) == nil)
        #expect(SidecarEditor.problem(original: original, updated: original,
                                      intended: SidecarFields(rating: "4", label: "Red")) != nil)
        #expect(SidecarEditor.problem(original: original, updated: Data("junk".utf8),
                                      intended: .empty) != nil)
    }

    @Test func oversizedFilesAreRefused() {
        let big = Data(SidecarCorpus.mac.utf8) + Data(repeating: 0x20, count: SidecarXMP.maxSize)
        #expect(throws: SidecarEditor.Refusal.self) { try SidecarEditor.read(big) }
    }

    // MARK: Exact output per layout

    @Test func macLayoutGetsNewFieldsAsElements() throws {
        let ratingOnly = SidecarCorpus.mac.replacingOccurrences(of: "\n            <xmp:Label>Green</xmp:Label>", with: "")
        let outcome = try SidecarEditor.plan(onDisk: Data(ratingOnly.utf8), expected: SidecarFields(rating: "4"),
                                             intent: .label(.red), now: Self.now)
        let expected = ratingOnly
            .replacingOccurrences(of: "rdf:about=\"\">", with: "rdf:about=\"\">\n            <xmp:Label>Red</xmp:Label>")
            .replacingOccurrences(of: "<xmp:MetadataDate>2025-01-02T03:04:05.678Z<", with: "<xmp:MetadataDate>\(Self.stamp)<")
        #expect(outcome == .write(Data(expected.utf8)))
    }

    @Test func datesOnlyMacFileGetsARatingElement() throws {
        let outcome = try SidecarEditor.plan(onDisk: Data(SidecarCorpus.macDatesOnly.utf8), expected: .empty,
                                             intent: .rating(of: Score(rating: Rating(5)!)), now: Self.now)
        let expected = SidecarCorpus.macDatesOnly
            .replacingOccurrences(of: "rdf:about=\"\">", with: "rdf:about=\"\">\n            <xmp:Rating>5</xmp:Rating>")
            .replacingOccurrences(of: "<xmp:MetadataDate>2025-01-02T03:04:05.678Z<", with: "<xmp:MetadataDate>\(Self.stamp)<")
        #expect(outcome == .write(Data(expected.utf8)))
    }

    @Test func selfClosingDescriptionGetsAttributes() throws {
        let outcome = try SidecarEditor.plan(onDisk: Data(SidecarCorpus.lightroomBare.utf8), expected: .empty,
                                             intent: .label(.blue), now: Self.now)
        guard case .write(let data) = outcome else { Issue.record("expected a write"); return }
        let text = String(decoding: data, as: UTF8.self)
        #expect(try SidecarEditor.read(data) == SidecarFields(label: "Blue"))
        #expect(text.contains(" xmp:Label=\"Blue\""))
        #expect(text.contains(" xmp:MetadataDate=\"\(Self.stamp)\""))
        #expect(text.contains("xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\""))
        #expect(!text.contains("<xmp:"), "attribute form kept")
        #expect(text.hasSuffix(SidecarCorpus.lightroomBare.components(separatedBy: "tiff:Make=\"SONY\"").last!))
    }

    @Test func crlfFilesGetCRLFIndentedElements() throws {
        let ratingOnly = SidecarCorpus.mac.replacingOccurrences(of: "\n            <xmp:Label>Green</xmp:Label>", with: "")
            .replacingOccurrences(of: "\n", with: "\r\n")
        guard case .write(let data) = try SidecarEditor.plan(onDisk: Data(ratingOnly.utf8), expected: SidecarFields(rating: "4"),
                                                             intent: .label(.red), now: Self.now) else {
            Issue.record("expected a write"); return
        }
        #expect(String(decoding: data, as: UTF8.self).contains("rdf:about=\"\">\r\n            <xmp:Label>Red</xmp:Label>\r\n"))
    }

    @Test func attributeFileKeepsItsAttributes() throws {
        let outcome = try SidecarEditor.plan(onDisk: Data(SidecarCorpus.lightroom.utf8), expected: SidecarFields(rating: "3", label: "Red"),
                                             intent: .rating(of: Score(rating: Rating(5)!)), now: Self.now)
        let expected = SidecarCorpus.lightroom
            .replacingOccurrences(of: "xmp:Rating=\"3\"", with: "xmp:Rating=\"5\"")
            .replacingOccurrences(of: "xmp:MetadataDate=\"2025-01-02T03:04:05+01:00\"", with: "xmp:MetadataDate=\"\(Self.stamp)\"")
        #expect(outcome == .write(Data(expected.utf8)))
    }

    @Test(arguments: [
        ("processing instruction", "<?note  xmp:MetadataDate=\"old\"?>\n"),
        ("commented Description", "<!-- <rdf:Description rdf:about=\"\"> -->\n"),
    ])
    func metadataDateMustLandInTheRealDescription(name: String, prefix: String) throws {
        let text = prefix + """
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"/>
             </rdf:RDF>
            </x:xmpmeta>
            """
        let data = Data(text.utf8)
        let outcome: SidecarEditor.Outcome
        do {
            outcome = try SidecarEditor.plan(onDisk: data, expected: SidecarFields(rating: "3"), intent: .label(.red), now: Self.now)
        } catch {
            return   // refused: fine
        }
        guard case .write(let updated) = outcome else { Issue.record("\(name): \(outcome)"); return }
        // Written: the prefix untouched, and the date in the real Description.
        #expect(String(decoding: updated, as: UTF8.self).hasPrefix(prefix), "\(name)")
        #expect(try SidecarEditor.read(updated) == SidecarFields(rating: "3", label: "Red"))
    }

    @Test func metadataDateInAnotherValueIsRefusedOrUntouched() throws {
        let text = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="t xmp:MetadataDate='old'">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"/>
             </rdf:RDF>
            </x:xmpmeta>
            """
        let outcome: SidecarEditor.Outcome
        do {
            outcome = try SidecarEditor.plan(onDisk: Data(text.utf8), expected: SidecarFields(rating: "3"), intent: .label(.red), now: Self.now)
        } catch {
            return   // refused: fine
        }
        guard case .write(let updated) = outcome else { Issue.record("\(outcome)"); return }
        #expect(String(decoding: updated, as: UTF8.self).contains("x:xmptk=\"t xmp:MetadataDate='old'\""))
    }

    #if os(macOS)
    /// After a PhotoXKit edit, the Mac app's writer (its DOM logic,
    /// replayed here) must still be able to change and clear each field.
    @Test func theMacWriterCanStillChangeWhatTheKitWrote() throws {
        let ratingOnly = SidecarCorpus.mac.replacingOccurrences(of: "\n            <xmp:Label>Green</xmp:Label>", with: "")
        for start in [ratingOnly, SidecarCorpus.macDatesOnly] {
            let current = try SidecarEditor.read(Data(start.utf8))
            guard case .write(let kit) = try SidecarEditor.plan(onDisk: Data(start.utf8), expected: current,
                                                                intent: .score(Score(rating: Rating(5)!, label: .red))) else {
                Issue.record("expected a write"); continue
            }
            for (rating, label) in [("2", "Blue"), (nil, nil)] as [(String?, String?)] {
                let mac = try Self.macWriterApply(kit, rating: rating, label: label)
                #expect(try SidecarEditor.read(mac) == SidecarFields(rating: rating, label: label))
            }
        }
    }

    /// `XMPSidecarWriter.applyIntent`'s DOM steps: remove child elements of
    /// that name, add a new one.
    static func macWriterApply(_ data: Data, rating: String?, label: String?) throws -> Data {
        let doc = try XMLDocument(data: data, options: [.nodePreserveWhitespace])
        let desc = try #require(doc.rootElement()?.elements(forName: "rdf:RDF").first?.elements(forName: "rdf:Description").first)
        for (name, value) in [("xmp:Rating", rating), ("xmp:Label", label)] {
            for child in desc.elements(forName: name) { desc.removeChild(at: child.index) }
            if let value { desc.addChild(XMLElement(name: name, stringValue: value)) }
        }
        return doc.xmlData(options: [.nodePrettyPrint])
    }
    #endif
}
