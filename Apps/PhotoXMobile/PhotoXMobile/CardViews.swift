import PhotoXIndexing
import PhotoXModel
import SwiftUI

/// The words for a camera card opened as one shoot (`CardContents`).
enum CardText {
    /// What of the card the shoot doesn't show: "12 videos, 1 other
    /// folder"; with `unreadable`, also "102MSDCF (couldn’t be read)".
    static func leftOut(_ card: CardContents, unreadable: Bool) -> String? {
        var parts: [String] = []
        if card.videos > 0 { parts.append(card.videos == 1 ? "1 video" : "\(card.videos.formatted()) videos") }
        if unreadable { parts += card.unreadable.map { "\(last($0)) (couldn’t be read)" } }
        if card.otherFolders > 0 { parts.append(card.otherFolders == 1 ? "1 other folder" : "\(card.otherFolders.formatted()) other folders") }
        if card.loosePhotos > 0 { parts.append(ExportNoun.photo.count(card.loosePhotos) + " outside the camera’s folders") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func leftOut(_ card: CardContents) -> String? { leftOut(card, unreadable: true) }

    /// The last part of a path in the shoot's folder: `100MSDCF`.
    static func last(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

    /// A folder that isn't open, by name. The camera's own are called the
    /// same on every card, so they come with the card's: `Untitled › 100MSDCF`.
    static func title(_ folder: URL) -> String {
        let name = folder.lastPathComponent
        let above = folder.deletingLastPathComponent(), parent = above.lastPathComponent.lowercased()
        guard CardLayout.isCameraFolder(name) && parent == "dcim" || name.lowercased() == "clip" && parent == "m4root" else { return name }
        var card = above.deletingLastPathComponent()
        if parent == "m4root", card.lastPathComponent.lowercased() == "private" { card.deleteLastPathComponent() }
        let title = card.lastPathComponent
        return title.isEmpty || title == "/" ? name : "\(title) › \(name)"
    }

    /// A camera folder the shoot shows no photos of; nil when there's
    /// nothing to say (an empty one nothing waits for). `waiting`: ratings
    /// kept for it, not on disk.
    static func note(_ folder: String, unreadable: Bool, waiting: Int) -> String? {
        guard unreadable || waiting > 0 else { return nil }
        let what = unreadable ? "\(last(folder)) couldn’t be read, so its photos aren’t shown." : "\(last(folder)) has no photos now."
        guard waiting > 0 else { return what }
        return what + " \(waiting.formatted()) unsaved \(waiting == 1 ? "rating waits" : "ratings wait") there."
    }
}

/// Camera folders of the open card that show no photos: which, how many
/// unsaved ratings wait there, and Try Again, which opens the card again.
/// Never a Discard: nothing is known about their photos.
struct CardNotes: View {
    @Environment(WindowModel.self) private var model
    var shoot: WindowModel.Shoot

    var body: some View {
        if let card = shoot.index.card {
            let notes = card.withoutPhotos.compactMap { folder in
                CardText.note(folder, unreadable: card.unreadable.contains(folder), waiting: model.waiting(in: folder, of: shoot))
            }
            if !notes.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    Text(notes.joined(separator: "\n"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("card.note")
                    Button("Try Again") { Task { await model.reopen() } }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("card.tryAgain")
                }
                .font(.footnote)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.orange.opacity(0.14), in: .rect(cornerRadius: 12))
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
        }
    }
}

/// The folder info's part about a card: its camera folders with their
/// photos, and what the shoot leaves out.
struct CardSection: View {
    var shoot: WindowModel.Shoot
    var card: CardContents

    var body: some View {
        let counts = Dictionary(shoot.index.photos.map { ($0.photo.folder, 1) }, uniquingKeysWith: +)
        Section {
            ForEach(card.folders, id: \.self) { folder in
                LabeledContent(CardText.last(folder)) { Text(verbatim: ExportNoun.photo.count(counts[folder] ?? 0)) }
                    .accessibilityIdentifier("folderInfo.camera.\(CardText.last(folder))")
            }
            ForEach(card.unreadable, id: \.self) { LabeledContent(CardText.last($0)) { Text("Couldn’t be read") } }
            ForEach(card.empty, id: \.self) { LabeledContent(CardText.last($0)) { Text("Empty") } }
            if card.videos > 0 { LabeledContent("Videos") { Text("\(card.videos.formatted()), not shown") } }
            if card.otherFolders > 0 { LabeledContent("Other folders") { Text("\(card.otherFolders.formatted()), not shown") } }
            if card.loosePhotos > 0 { LabeledContent("Photos outside them") { Text("\(card.loosePhotos.formatted()), not shown") } }
        } header: {
            Text("On this card")
        } footer: {
            if card.isDCIM {
                Text("You opened DCIM. The card’s videos are outside it.")
            } else if card.videos > 0 {
                Text("To see the videos: Settings → Labs → Open Videos.")
            }
        }
    }
}
