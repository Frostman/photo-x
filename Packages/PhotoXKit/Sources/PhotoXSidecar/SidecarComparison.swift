import Foundation

/// How two sidecars of one photo differ, for telling the user what putting
/// one over the other changes. Reads only.
public struct SidecarComparison: Sendable, Equatable {
    /// The rating and label in the one that goes, and in the one there.
    public var ours: SidecarFields
    public var theirs: SidecarFields
    /// Anything else that isn't the same (edits of another app), besides
    /// what every save sets: dates, the app's name, document IDs and history.
    public var otherwiseDiffers: Bool
    /// Some of that is in the one there, or a label or rating PhotoX
    /// doesn't know (Lightroom's in another language, a custom one): it's
    /// lost when ours goes over it, and the score doesn't show it.
    public var losesEdits: Bool

    /// nil when either can't be parsed.
    public init?(ours: Data, theirs: Data) {
        guard let a = SidecarXMP.parse(ours), let b = SidecarXMP.parse(theirs) else { return nil }
        self.ours = SidecarXMP.fields(a)
        self.theirs = SidecarXMP.fields(b)
        let x = Self.edits(SidecarXMP.flatten(a)), y = Self.edits(SidecarXMP.flatten(b))
        let label = self.theirs.label != self.ours.label && Self.unknownLabel(self.theirs)
        let rating = self.theirs.rating != self.ours.rating && Self.unknownRating(self.theirs)
        let ours = self.ours != self.theirs && (Self.unknownLabel(self.ours) || Self.unknownRating(self.ours))
        otherwiseDiffers = x != y || label || rating || ours
        losesEdits = y.contains { x[$0.key] != $0.value } || label || rating
    }

    /// As much as is ever read of a sidecar.
    public static let maxSize = SidecarXMP.maxSize

    private static func unknownLabel(_ fields: SidecarFields) -> Bool {
        fields.label.map { !$0.isEmpty && SidecarFields.colorLabel(named: $0) == nil } ?? false
    }

    /// Text PhotoX shows as unrated without it saying that ("0").
    private static func unknownRating(_ fields: SidecarFields) -> Bool {
        guard let text = fields.rating, !text.isEmpty else { return false }
        return Int(text).map { !(-1 ... 5).contains($0) } ?? true
    }

    private static let notEdits: Set<String> = Set(["Rating", "Label", "MetadataDate", "ModifyDate", "CreatorTool"].map { "{\(SidecarXMP.xmpNamespace)}\($0)" })
    /// xmpMM: InstanceID, DocumentID, History.
    private static let bookkeeping = "{http://ns.adobe.com/xap/1.0/mm/}"

    /// `values` (see `SidecarXMP.flatten`) without those.
    private static func edits(_ values: [String: String]) -> [String: String] {
        values.filter { value in
            guard !value.key.hasPrefix(bookkeeping), let brace = value.key.firstIndex(of: "}") else { return false }
            let name = value.key[value.key.index(after: brace)...].prefix { !"[/?#".contains($0) }
            return !notEdits.contains(String(value.key[...brace]) + String(name))
        }
    }
}
