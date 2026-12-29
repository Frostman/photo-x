import PhotoXExport

/// The words for an export's conflicts: what's skipped, replaced or deleted
/// is always said with its names, before anything happens. Nothing is done
/// to a conflict without two yeses (the choice, then this).
struct ConflictQuestion: Equatable {
    var title: String
    var message: String
    var button: String
    /// Something there is overwritten or deleted.
    var replaces: Bool
    var choice: ConflictChoice

    /// The second question, for `choice` on what the first one showed.
    init(_ check: TargetCheck, choice: ConflictChoice, target: String) {
        let going = check.conflicts.filter(choice.replaces), staying = check.conflicts.filter { !choice.replaces($0) }
        let changed = going.filter { $0.kind == .changed }.flatMap(\.overwritten)
        let others = going.filter { $0.kind == .otherPhoto }
        var parts: [String] = []
        if !changed.isEmpty { parts.append("Overwritten: \(Self.names(changed)).") }
        if !others.isEmpty {
            parts.append("\(others.count == 1 ? "A different photo is" : "\(others.count.formatted()) different photos are") replaced: \(Self.names(others.map(\.stem))).")
        }
        let removed = going.flatMap(\.removed)
        if !removed.isEmpty { parts.append("Deleted, \(removed.count == 1 ? "its old sidecar" : "their old sidecars"): \(Self.names(removed)).") }
        if !going.isEmpty { parts.append("This can’t be undone.") }
        let kept = staying.filter { $0.kind == .changed }.flatMap(\.overwritten)
        if !kept.isEmpty { parts.append("Kept as they are there: \(Self.names(kept)).") }
        // An image that's kept keeps the rest of its photo out too.
        let left = staying.filter { $0.kind == .otherPhoto || $0.replacesImage }.map(\.stem) + check.sameNamed
        if !left.isEmpty { parts.append("Not exported: \(Self.names(left)).") }
        self.choice = choice
        if [changed, others.map(\.stem), removed, kept, left].contains(where: { $0.count > Self.most }) {
            parts.append("They’re all listed on the page, under Details.")
        }
        replaces = !going.isEmpty
        let files = changed.count + others.flatMap(\.overwritten).count + removed.count
        title = going.isEmpty ? "Export without them?" : "Replace \(files.formatted()) \(files == 1 ? "file" : "files") in “\(target)”?"
        button = going.isEmpty ? "Export the Rest" : "Replace"
        message = parts.joined(separator: "\n")
    }

    /// Names said before the rest is a number (the page lists them all).
    static let most = 6

    /// "DSC00001.xmp, DSC00002.xmp and 7 more".
    static func names(_ all: [String]) -> String {
        guard all.count > most else { return all.joined(separator: ", ") }
        return all.prefix(most - 1).joined(separator: ", ") + " and \((all.count - most + 1).formatted()) more"
    }
}
