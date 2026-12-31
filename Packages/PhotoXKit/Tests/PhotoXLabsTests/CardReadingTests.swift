import Foundation
import Testing
import PhotoXFiles
@testable import PhotoXLabs

/// Labs' card check: what a card says about itself, and what changed.
struct CardReadingTests {
    /// The start of the camera's list of its clips, with made-up IDs.
    static let list = """
        <?xml version="1.0" encoding="UTF-8"?>
        <MediaProfile xmlns="http://xmlns.sony.net/pro/metadata/mediaprofile" createdAt="2026-01-02T03:04:05+00:00" version="2.30">
        \t<Properties>
        \t\t<System systemId="A1A2A3A4A5A6A7A8" systemKind="ILCE-1M2" masterVersion="XAVC-M4@2.00.00"/>
        \t\t<Attached mediaId="000000000A0B0C0D0E0F101112131415" mediaKind="AffordableMemoryCard" mediaName=""/>
        \t</Properties>
        """

    static func card(_ label: String, id: String? = nil, media: String? = nil, name: String? = "Untitled", size: Int64 = 1000, at seconds: Double = 0) -> CardReading {
        CardReading(date: Date(timeIntervalSince1970: seconds), label: label, volumeName: name, volumeID: id, capacity: size,
                    dcimCreated: Date(timeIntervalSince1970: seconds), mediaID: media)
    }

    @Test func readsTheCamerasList() {
        var r = Self.card("A")
        r.take(mediaList: Self.list)
        #expect(r.mediaID == "000000000A0B0C0D0E0F101112131415" && r.mediaName == "" && r.mediaListDate == "2026-01-02T03:04:05+00:00")
        #expect(!r.text.contains("A1A2A3A4") && !r.text.contains("ILCE"), "nothing about the camera itself")
        for broken in ["", "<Attached ", "<Attached mediaId=", "<Attached mediaId=\"0", "nothing here"] {
            var r = Self.card("A")
            r.take(mediaList: broken)
            #expect(r.mediaID == nil && r.mediaName == nil && r.mediaListDate == nil, "\(broken)")
        }
    }

    /// Both places the camera's folder can be; nothing on the card changes.
    @Test(arguments: ["PRIVATE/M4ROOT", "M4ROOT"]) func readsACardAndWritesNothing(_ place: String) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CardReadingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for dir in ["DCIM/100MSDCF", place] { try FileManager.default.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true) }
        try Data(Self.list.utf8).write(to: root.appending(path: place + "/MEDIAPRO.XML"))
        let before = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()
        let r = CardReading.read(root, label: " A ")
        #expect(r.label == "A" && r.mediaID?.isEmpty == false && r.dcimCreated != nil && r.capacity != nil)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted() == before)
        // Not a card: nothing to say, no failure.
        let none = CardReading.read(root.appending(path: "gone"), label: "")
        #expect(none.mediaID == nil && none.dcimCreated == nil && none.title == "Untitled")
        // A folder on the card: it says so.
        #expect(CardReading.read(root.appending(path: "DCIM/100MSDCF"), label: "A").summary([r]).hasPrefix("There’s no DCIM folder here."))
        #expect(!r.summary([]).contains("DCIM"))
    }

    @Test func whatAFormatChanged() {
        let old = Self.card("A", id: "11", media: "m1"), new = Self.card("a", id: "22", media: "m1", at: 60)
        let c = new.compared(with: old)
        #expect(c.same == ["Name", "Size", "Camera’s ID"] && c.changed == ["ID", "DCIM made"] && c.missing.isEmpty)
        let said = new.summary([old])
        #expect(said.hasPrefix("Against “a” of ") && said.hasSuffix(":\nSame: Name, Size, Camera’s ID\nChanged: ID, DCIM made"), "\(said)")
        // No video since the format: the camera's list isn't there yet.
        #expect(Self.card("A", id: "22", at: 60).summary([old]).hasSuffix("\nRead only once: Camera’s ID"))
        #expect(old.summary([]) == "First card read.")
    }

    @Test func anotherCardWithTheSameID() {
        let a = Self.card("A", id: CardReading.noSerial), b = Self.card("B", id: CardReading.noSerial, at: 60)
        // Every card without a serial number has this one: the same says
        // nothing, neither about another card nor about a format.
        #expect(!a.hasOwnID && b.summary([a]).hasPrefix("This card has no serial number") && b.summary([a]).hasSuffix("Not seen before."))
        let again = Self.card("A", id: CardReading.noSerial, at: 60)
        #expect(again.compared(with: a).same == ["Name", "Size"] && again.summary([a]).contains("no serial number"))
        #expect(Self.card("A", id: "22").compared(with: a).changed.contains("ID"), "it has one now")
        #expect(Self.card("B", id: "11").summary([Self.card("A", id: "11")]).hasPrefix("Same ID as “A”"))
        #expect(a.text.contains("shared by every card without a serial number"))
        #expect(Self.card("B", id: "22").summary([Self.card("A", id: "11")]) == "Not seen before.")
        // Unnamed readings find each other by their IDs.
        #expect(Self.card("", id: "11", media: "m").summary([Self.card("", id: "11", media: "m")]).hasPrefix("Same ID and camera’s ID as “Untitled”"))
        #expect(Self.card("", id: nil).summary([Self.card("", id: nil)]) == "Not seen before.", "no ID is no match")
    }

    /// Kept over a restart, beside results from a build without them; Clear
    /// results leaves them.
    @Test func readingsAreKept() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "CardReadingTests-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"runs":[],"opens":[],"volumes":{"x":{"kind":"volumeUUID","value":"1"}}}"#.utf8).write(to: url)
        let history = LabsHistory(url: url)
        #expect(history.current.volumes.count == 1, "an earlier build's file still reads")
        history.add(Self.card("A", id: "11"))
        history.add(Self.card("B", id: "22"))
        history.clear()
        #expect(history.current.volumes.isEmpty && LabsHistory(url: url).current.cards?.map(\.label) == ["B", "A"])
        history.clearCards()
        #expect(LabsHistory(url: url).current.cards == nil)
    }
}
