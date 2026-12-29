import PhotoXExport
import PhotoXModel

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
    /// `changes`: what differs in the .xmp files, when it was read.
    init(_ check: TargetCheck, choice: ConflictChoice, target: String, changes: [SidecarChange]? = nil, noun: ExportNoun = .photo) {
        // Only when it can say what changes; else the files are named below.
        if let ratings = RatingsText(check, changes, noun: noun), changes?.count == ratings.n, choice != .skip {
            self.choice = choice
            replaces = true
            title = "Update \(ratings.count) in “\(target)”?"
            message = ratings.lines.joined(separator: "\n")
            button = "Update"
            return
        }
        let going = check.conflicts.filter(choice.replaces), staying = check.conflicts.filter { !choice.replaces($0) }
        let changed = going.filter { $0.kind == .changed }.flatMap(\.overwritten)
        let others = going.filter { $0.kind == .otherPhoto }
        var parts: [String] = []
        if !changed.isEmpty { parts.append("Overwritten: \(Self.names(changed)).") }
        if !others.isEmpty {
            parts.append("\(others.count == 1 ? "A different \(noun.one) is" : "\(others.count.formatted()) different \(noun.many) are") replaced: \(Self.names(others.map(\.stem))).")
        }
        let removed = going.flatMap(\.removed)
        if !removed.isEmpty { parts.append("Deleted, \(removed.count == 1 ? "its old sidecar" : "their old sidecars"): \(Self.names(removed)).") }
        let overwritten = Set(changed)
        if let lost = RatingsText.lost((changes ?? []).filter { overwritten.contains($0.name) }) { parts.append(lost) }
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

/// What the look at the target after an export found, for the result.
struct CheckedText: Equatable {
    static let notChecked = "not checked"

    /// Everything that should be there is.
    var good: Bool
    /// The result's title, unless all is well (`notChecked`: not known).
    var title: String?
    var lines: [String]

    /// nil: nothing was there to check. `clips`: videos were exported.
    init?(_ check: ExportCheck.Result?, clips: Bool = false) {
        switch check {
        case nil: return nil
        case .stopped:
            good = false
            title = Self.notChecked
            lines = ["The check didn’t finish."]
        case .couldNot(let why):
            good = false
            title = Self.notChecked
            lines = ["The folder couldn’t be read again: \(why)."]
        case .done(let report):
            guard report.checked > 0 else { return nil }
            let bad = report.problems.count, n = report.checked
            let unread = report.unreadable.count
            good = bad == 0 && unread == 0
            title = good ? nil : bad == 0 ? "\(unread.formatted()) of \(n.formatted()) files couldn’t be checked" : "\(bad.formatted()) of \(n.formatted()) files \(bad == 1 ? "isn’t" : "aren’t") right"
            lines = good ? [n == 1 ? "Checked: the file is there." : "Checked: all \(n.formatted()) files are there."] : []
            for (what, names) in [("Missing", report.missing), ("Wrong size", report.wrongSize), (clips ? "Not the right file" : "Not the right image", report.wrongImage),
                                  ("Changed during the export", report.changed),
                                  ("Couldn’t be read, maybe in use by another app", report.unreadable)] where !names.isEmpty {
                lines.append("\(what): \(ConflictQuestion.names(names)).")
            }
            if !report.otherDate.isEmpty {
                let d = report.otherDate.count
                lines.append("The folder didn’t keep \(d == 1 ? "the date of a file" : "the dates of \(d.formatted()) files"). The next export may ask about \(d == 1 ? "it" : "them").")
            }
        }
    }
}

/// The words when the photos there are the same ones and only their .xmp
/// files differ: about ratings, not about photos that changed.
struct RatingsText: Equatable {
    /// How many .xmp files differ, and whether each is a rating or label.
    let n: Int
    let onlyScores: Bool
    let changes: [SidecarChange]?
    /// Photos exported, all there; or how many files are new.
    let photos: Int
    let newFiles: Int
    let noun: ExportNoun

    /// nil when anything else differs, or nothing does.
    init?(_ check: TargetCheck?, _ changes: [SidecarChange]?, photos: Int = 0, noun: ExportNoun = .photo) {
        guard let check, check.onlySidecarsDiffer, check.sameNamed.isEmpty else { return nil }
        n = check.sidecarPairs.count
        self.changes = changes
        self.photos = photos
        self.noun = noun
        onlyScores = Self.onlyScores(changes)
        newFiles = check.files(.skip).count
    }

    static func onlyScores(_ changes: [SidecarChange]?) -> Bool {
        guard let changes, !changes.isEmpty else { return false }
        return changes.allSatisfy { if case .score = $0.kind { true } else { false } }
    }

    /// "4 ratings", or "4 .xmp files" when it isn't only that (or not known).
    static func count(_ n: Int, _ changes: [SidecarChange]?) -> String {
        "\(n.formatted()) \(onlyScores(changes) ? n == 1 ? "rating" : "ratings" : n == 1 ? ".xmp file" : ".xmp files")"
    }

    var count: String { Self.count(n, changes) }

    /// "4 ratings are different".
    var differ: String { "\(count) \(n == 1 ? "is" : "are") different" }

    /// "All 60 photos are already here".
    var allHere: String { photos == 1 ? "The \(noun.one) is already here" : "All \(noun.count(photos)) are already here" }

    /// The first question.
    func question(_ target: String) -> String { newFiles > 0 ? "Export into “\(target)”?" : "Update \(onlyScores ? "ratings" : ".xmp files") in “\(target)”?" }
    /// "1 of them also has edits yours doesn’t."
    var alsoLost: String? {
        let lost = (changes ?? []).filter(\.losesEdits).count
        guard lost > 0 else { return nil }
        return n == 1 ? "It also has edits yours doesn’t." : "\(lost.formatted()) of them also \(lost == 1 ? "has" : "have") edits yours \(lost == 1 ? "doesn’t" : "don’t")."
    }
    var message: String {
        let there = newFiles == 0 ? photos == 1 ? "The \(noun.one) is already there." : "All \(noun.count(photos)) are already there."
            : "\(newFiles.formatted()) new \(newFiles == 1 ? "file is" : "files are") copied."
        let what = onlyScores ? "a different rating or label" : "a different .xmp (rating, label or other edits)"
        return "\(there) \(n.formatted()) \(newFiles == 0 ? "" : "already there ")\(n == 1 ? "has" : "have") \(what)." + (alsoLost.map { " " + $0 } ?? "")
    }
    var update: String { "Update \(count)" }
    var keep: String { n == 1 ? "Keep the one there" : "Keep the ones there" }

    /// The second one: what changes, photo by photo.
    var lines: [String] {
        var lines: [String] = []
        if let changes {
            let most = changes.count > ConflictQuestion.most ? ConflictQuestion.most - 1 : changes.count
            lines = changes.prefix(most).map(Self.line)
            if changes.count > most { lines.append("and \((changes.count - most).formatted()) more, all listed on the page under Details") }
            if let lost = Self.lost(changes) { lines.append(lost) }
        }
        lines.append("The \(noun.many) \(newFiles > 0 ? "already there " : "")aren’t touched. This can’t be undone.")
        if newFiles > 0 { lines.append("\(newFiles.formatted()) new \(newFiles == 1 ? "file is" : "files are") copied too.") }
        return lines
    }

    /// Edits there that ours don't have.
    static func lost(_ changes: [SidecarChange]) -> String? {
        let lost = changes.filter(\.losesEdits)
        guard !lost.isEmpty else { return nil }
        return "\(lost.count == 1 ? "1 .xmp there also has edits" : "\(lost.count.formatted()) .xmp files there also have edits") yours \(lost.count == 1 ? "doesn’t" : "don’t") (from Lightroom, for example). They’d be lost: \(ConflictQuestion.names(lost.map(\.stem)))."
    }

    /// "DSC04176: ★★★ → ★★★★★".
    static func line(_ change: SidecarChange) -> String {
        "\(change.stem): " + {
            switch change.kind {
            case .score(let from, let to): scores(from, to)
            case .otherEdits: "same rating, other edits"
            case .dateOnly: "same rating, saved at another time"
            case .unreadable: "couldn’t be compared"
            }
        }()
    }

    /// Only the part that changes; both when both do.
    static func scores(_ from: Score, _ to: Score) -> String {
        let (a, b) = (rating(from), rating(to)), (x, y) = (label(from), label(to))
        if a == b { return "\(x) → \(y)" }
        if from.label == to.label { return "\(a) → \(b)" }
        return "\(a), \(x) → \(b), \(y)"
    }

    private static func rating(_ score: Score) -> String {
        score.isRejected ? "rejected" : score.rating == .unrated ? "unrated" : String(repeating: "★", count: score.rating.stars)
    }

    private static func label(_ score: Score) -> String { score.label.map { $0.rawValue } ?? "no label" }
}
