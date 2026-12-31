import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import SwiftUI

/// The words for a shoot of several folders: a camera card's
/// (`CardContents`), or a folder with its subfolders (`TreeContents`).
enum CardText {
    /// What of the card the shoot doesn't show: "12 videos, 1 other
    /// folder"; with `unreadable`, also "102MSDCF (couldn’t be read)".
    static func leftOut(_ card: CardContents, unreadable: Bool) -> String? {
        var parts: [String] = []
        if unreadable, let some = unread(card.unreadable.map { isVideos($0) ? "videos" : last($0) }) { parts.append(some) }
        if card.otherFolders > 0 { parts.append(card.otherFolders == 1 ? "1 other folder" : "\(card.otherFolders.formatted()) other folders") }
        if card.loosePhotos > 0 { parts.append(ExportNoun.photo.count(card.loosePhotos) + " outside the camera’s folders") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func leftOut(_ card: CardContents) -> String? { leftOut(card, unreadable: true) }

    /// "102MSDCF (couldn’t be read)"; many: the first ones and how many more.
    static func unread(_ names: [String]) -> String? {
        names.isEmpty ? nil : list(names) + " (couldn’t be read)"
    }

    /// The first three names, and how many more.
    static func list(_ names: [String]) -> String {
        names.count > 4 ? names.prefix(3).joined(separator: ", ") + " and \((names.count - 3).formatted()) more" : names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }

    /// A folder of `index` in words: a card's by its own name, any other by
    /// its path; `name`: the shoot's own folder.
    static func folder(_ path: String, of index: ShootIndex, name: String) -> String {
        path.isEmpty ? name : index.card != nil ? (isVideos(path) ? "The videos’ folder" : last(path)) : path.split(separator: "/").joined(separator: " › ")
    }

    static func leftOut(_ index: ShootIndex, unreadable: Bool = true, name: String) -> String? {
        let hidden = index.hiddenVideos == 0 ? nil : index.hiddenVideos == 1 ? "1 video with a photo’s name" : "\(index.hiddenVideos.formatted()) videos with photos’ names"
        guard let tree = index.tree else {
            let parts = [index.card.flatMap { leftOut($0, unreadable: unreadable) }, hidden].compactMap(\.self)
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
        var parts = [unreadable ? unread(tree.unreadable.map { folder($0, of: index, name: name) }) : nil].compactMap(\.self)
        if !tree.notFollowed.isEmpty { parts.append(list(tree.notFollowed.map { folder($0, of: index, name: name) }) + " (a link back, or too deep to look into)") }
        if let hidden { parts.append(hidden) }
        if tree.otherVolumes > 0 { parts.append(tree.otherVolumes == 1 ? "1 folder on another drive" : "\(tree.otherVolumes.formatted()) folders on other drives") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// A card's folder of videos.
    static func isVideos(_ path: String) -> Bool { last(path).lowercased() == "clip" }

    /// The last part of a path in the shoot's folder: `100MSDCF`.
    static func last(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

    /// A folder that isn't open, by name. The camera's own are called the
    /// same on every card, so they come with the card's: `Untitled › 100MSDCF`.
    static func title(_ folder: URL) -> String {
        let name = folder.lastPathComponent
        let above = folder.deletingLastPathComponent(), parent = above.lastPathComponent.lowercased()
        guard CardLayout.isCameraFolder(name) && parent == "dcim" || name.lowercased() == "clip" && parent == "m4root" else { return FolderName.of(folder) }
        var card = above.deletingLastPathComponent()
        if parent == "m4root", card.lastPathComponent.lowercased() == "private" { card.deleteLastPathComponent() }
        let title = FolderName.of(card)
        let its = parent == "m4root" ? "Videos" : name
        return title.isEmpty || title == "/" ? its : "\(title) › \(its)"
    }

    /// The folders the shoot shows no photos of; empty when there's nothing
    /// to say (one that's empty and nothing waits for). `waiting`: changes
    /// kept for each, not on disk. More than three are said together.
    static func notes(_ folders: [(name: String, unreadable: Bool, waiting: Int)]) -> [String] {
        let said = folders.filter { $0.unreadable || $0.waiting > 0 }
        guard said.count <= 3 else {
            let kept = said.reduce(0) { $0 + $1.waiting }
            return ["\(list(said.map(\.name))) aren’t shown: they couldn’t be read or are empty." + (kept > 0 ? " " + waits(kept) : "")]
        }
        return said.map { folder in
            let what = folder.unreadable ? "\(folder.name) couldn’t be read, so what’s in it isn’t shown." : "\(folder.name) has nothing in it now."
            return folder.waiting > 0 ? what + " " + waits(folder.waiting) : what
        }
    }

    private static func waits(_ n: Int) -> String { "\(n.formatted()) unsaved \(n == 1 ? "rating waits" : "ratings wait") there." }
}

/// Folders of the open shoot that show no photos: which, how many unsaved
/// ratings wait there, and Try Again, which opens the shoot again.
/// Never a Discard: nothing is known about their photos.
struct CardNotes: View {
    @Environment(WindowModel.self) private var model
    var shoot: WindowModel.Shoot

    var body: some View {
        let index = shoot.index
        if !index.withoutPhotos.isEmpty {
            let notes = CardText.notes(index.withoutPhotos.map { folder in
                (CardText.folder(folder, of: index, name: shoot.folderName), index.unreadable.contains(folder), model.waiting(in: folder, of: shoot))
            })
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
    @Environment(WindowModel.self) private var model
    var shoot: WindowModel.Shoot
    var card: CardContents
    var go: (FolderGroup) -> Void

    var body: some View {
        @Bindable var model = model
        Section {
            if shoot.groups.count > 1 {
                Toggle("A divider for each folder", isOn: $model.byFolder)
                    .accessibilityIdentifier("folderInfo.byFolder")
            }
            ForEach(Array(shoot.groups.enumerated()), id: \.element.id) { i, group in FolderRow(group: group, index: i, title: group.title, go: go) }
            ForEach(card.unreadable, id: \.self) { LabeledContent(CardText.isVideos($0) ? "Videos" : CardText.last($0)) { Text("Couldn’t be read") } }
            // A card without videos has nothing to say about them.
            ForEach(card.empty.filter { !CardText.isVideos($0) }, id: \.self) { LabeledContent(CardText.last($0)) { Text("Empty") } }
            if card.otherFolders > 0 { LabeledContent("Other folders") { Text("\(card.otherFolders.formatted()), not shown") } }
            if card.loosePhotos > 0 { LabeledContent("Photos outside them") { Text("\(card.loosePhotos.formatted()), not shown") } }
        } header: {
            Text("On this card")
        } footer: {
            if card.isDCIM {
                Text("You opened DCIM. If the card has videos, they’re outside it: open the card itself to see them.")
            }
        }
    }
}

/// A folder of the shoot on its page, with its photos; a tap shows it in
/// the grid.
struct FolderRow: View {
    var group: FolderGroup
    /// Its place among the shoot's folders.
    var index: Int
    var title: String
    var go: (FolderGroup) -> Void

    var body: some View {
        Button { go(group) } label: {
            LabeledContent(title) { MediaCounts(photos: group.count - group.clips, clips: group.clips).foregroundStyle(.secondary) }
                .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .accessibilityLabel("\(title), \(ClipText.count(photos: group.count - group.clips, clips: group.clips))")
        .accessibilityHint("Shows it in the grid")
        .accessibilityIdentifier("folderInfo.folder.\(index)")
    }
}

/// The folder page's part about a folder opened with its subfolders.
struct TreeSection: View {
    @Environment(WindowModel.self) private var model
    var shoot: WindowModel.Shoot
    var tree: TreeContents
    var go: (FolderGroup) -> Void

    var body: some View {
        Section("Folders") {
            ForEach(Array(shoot.groups.enumerated()), id: \.element.id) { i, group in FolderRow(group: group, index: i, title: model.title(group), go: go) }
            ForEach(tree.unreadable, id: \.self) { LabeledContent(CardText.folder($0, of: shoot.index, name: shoot.folderName)) { Text("Couldn’t be read") } }
            ForEach(tree.notFollowed, id: \.self) { LabeledContent(CardText.folder($0, of: shoot.index, name: shoot.folderName)) { Text("Link back, or too deep") } }
            if tree.otherVolumes > 0 { LabeledContent("On another drive") { Text("\(tree.otherVolumes.formatted()), not shown") } }
        }
    }
}

/// The end of the header's status line on a grid with dividers: how many
/// folders, and folding them all, or opening them all once every one seen is
/// folded. It's there whatever a filter hides, so nothing jumps.
struct FoldAll: View {
    /// Every folder of the shoot.
    var groups: [FolderGroup]
    /// Those the grid shows are all folded.
    var allFolded: Bool
    var fold: (Set<String>) -> Void

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                Image(systemName: "folder").imageScale(.small).foregroundStyle(.secondary)
                Text(verbatim: groups.count.formatted())
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(groups.count.formatted()) folders")
            .accessibilityIdentifier("grid.folders.count")
            Button { fold(allFolded ? [] : Set(groups.map(\.id))) } label: {
                // Easier to hit than the line is tall, up to the line above.
                Text(allFolded ? "Expand All" : "Collapse All").contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("grid.folders.all")
        }
        .lineLimit(1)
        .font(.footnote.monospacedDigit())
    }
}

/// Photos and videos as icons with their numbers, as in the header:
/// `▣ 300  ▷ 7`; with `shown`, `▣ 5 of 300  ▷ 1 of 7`. Only the kinds there
/// are.
struct MediaCounts: View {
    var photos: Int
    var clips: Int
    /// What a filter shows of each; nil: just how many there are.
    var shown: (photos: Int, clips: Int)? = nil
    var spacing: CGFloat = 10
    /// The icons in a quieter colour than the numbers, as the header's others.
    var quietIcons = false
    /// Each number keeps the room "300 of 300" takes, so that nothing after
    /// it moves when a filter changes what's shown.
    var keepsRoom = false

    var body: some View {
        HStack(spacing: spacing) {
            if photos > 0 || clips == 0 { part("photo", shown?.photos, of: photos) }
            if clips > 0 { part("video", shown?.clips, of: clips) }
        }
        .lineLimit(1)
    }

    private func part(_ icon: String, _ shown: Int?, of all: Int) -> some View {
        HStack(spacing: 3) {
            if quietIcons {
                Image(systemName: icon).imageScale(.small).foregroundStyle(.secondary)
            } else {
                Image(systemName: icon).imageScale(.small)   // the text's colour, or the button's
            }
            ZStack(alignment: .leading) {
                if keepsRoom { Text(verbatim: "\(all.formatted()) of \(all.formatted())").hidden() }
                Text(verbatim: shown.map { "\($0.formatted()) of \(all.formatted())" } ?? all.formatted())
            }
        }
    }
}

/// A folder's divider in the grid: its name and counts. A tap folds
/// its photos away and back; touch and hold for all of them.
struct FolderDivider: View {
    @Environment(WindowModel.self) private var model
    var group: FolderGroup
    /// Its place among the shoot's folders.
    var index: Int
    /// Its photos and clips the filter shows, and how many are clips.
    var shown: Int
    var shownClips: Int
    var isFolded: Bool
    var fold: (Set<String>) -> Void

    var body: some View {
        let title = model.title(group)
        let count = ClipText.count(photos: shown - shownClips, clips: shownClips, ofPhotos: group.count - group.clips, clips: group.clips)
        Button { fold(model.folded.symmetricDifference([group.id])) } label: {
            let name = Text(verbatim: title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            // "5 of 300" only while the filter hides some of it.
            let counts = MediaCounts(photos: group.count - group.clips, clips: group.clips,
                                     shown: shown == group.count ? nil : (shown - shownClips, shownClips))
                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isFolded ? 0 : 90))
                // One line, or the counts under the name: they never squeeze
                // it out (a long name, a narrow screen, large text).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { name; counts }
                    VStack(alignment: .leading, spacing: 2) { name; counts }
                }
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .padding(.horizontal, 4)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Collapse All", systemImage: "rectangle.compress.vertical") { fold(Set(model.dividers.map(\.id))) }
            Button("Expand All", systemImage: "rectangle.expand.vertical") { fold([]) }
        }
        .accessibilityLabel("\(title), \(count)")
        .accessibilityValue(isFolded ? "collapsed" : "expanded")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("grid.folder.\(index)")
    }
}
