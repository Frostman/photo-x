import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import SwiftUI
import UIKit

/// Reads folder details one at a time on a queue of their own: a read stuck
/// on a dropped share holds that one thread, never Swift's shared pool, and
/// opening the sheet again just waits behind it.
enum FolderDetailsReader {
    /// The open folder and an export target read on separate queues, so a
    /// stuck share on one side doesn't hold up the other.
    enum Lane { case open, target }
    private static let openQueue = DispatchQueue(label: "PhotoX.folderDetails.open", qos: .userInitiated)
    private static let targetQueue = DispatchQueue(label: "PhotoX.folderDetails.target", qos: .userInitiated)

    @MainActor static var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    /// The saved server a server folder is on (set by the app model).
    @MainActor static var savedServer: ((UUID) -> SavedServer?)?

    @MainActor static func read(_ folder: URL, lane: Lane = .open) async -> FolderDetails {
        if let place = SMBLocation(folder) { return serverDetails(place) }
        let device = Self.device
        return await withCheckedContinuation { done in
            (lane == .open ? openQueue : targetQueue).async {
                done.resume(returning: FolderDetails.of(folder, deviceName: device))
            }
        }
    }
}

extension FolderDetailsReader {
    /// A folder on a saved server: where it is inside the share, and the
    /// server as the user named it (never read from the network here).
    @MainActor static func serverDetails(_ place: SMBLocation) -> FolderDetails {
        let server = savedServer?(place.server)
        let folders = place.path.split(separator: "/").map(String.init)
        return FolderDetails(kind: .networkShare, place: place.share, folders: folders,
                             fullPath: ([place.share] + folders).joined(separator: "/"), volumeName: place.share,
                             fileSystem: "SMB (PhotoX)", server: server?.title, user: server?.user, share: place.share)
    }
}

/// A folder as PhotoX shows it everywhere (Export's target and source, the
/// grid's folder info): its kind and name, then one row each for the path,
/// the server, the space and the format, so nothing is cut off.
struct FolderCard<Accessory: View>: View {
    var name: String
    var kind: FolderLocation.Kind
    var details: FolderDetails?
    /// Only the path and the server (Export's source).
    var short = false
    /// Under the kind while the folder is being read ("Reading the folder…").
    var status: String?
    /// The grid's card: whether ratings can be saved here.
    var ratings: String?
    /// For accessibility IDs: `<id>.path` and so on.
    var id: String
    @ViewBuilder var accessory: Accessory
    @State private var copied = false
    @State private var copies = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: LocationChip.symbol(kind))
                    .frame(width: 32, height: 32)
                    .background(.fill.secondary, in: .rect(cornerRadius: 8))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).fontWeight(.semibold).lineLimit(2)
                    Text(status ?? (details?.place == "iCloud Drive" ? "iCloud Drive" : FolderInfoView.kindName(kind)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                accessory
            }
            if let details {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        label("Path").accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: path(details)).textSelection(.enabled)
                                .accessibilityLabel("Path: " + path(details).replacingOccurrences(of: " › ", with: ", "))
                                .accessibilityIdentifier("\(id).path")
                            Button(copied ? "Copied" : "Copy Path", systemImage: copied ? "checkmark" : "doc.on.doc") {
                                UIPasteboard.general.string = path(details)
                                copied = true
                                copies += 1
                                let mine = copies
                                Task {
                                    try? await Task.sleep(for: .seconds(2))
                                    // A later tap keeps its own full time.
                                    if copies == mine { copied = false }
                                }
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("\(id).copyPath")
                        }
                    }
                    if let server = details.server {
                        row("Server", server + (details.user.map { " · as \($0)" } ?? ""), "\(id).server")
                    }
                    if !short {
                        if let capacity = details.capacity {
                            row("Space", details.free.map { "\(ExportModel.size($0)) free of \(ExportModel.size(capacity))" }
                                ?? ExportModel.size(capacity), "\(id).space")
                        }
                        if let format = details.fileSystem { row("Format", format, "\(id).format") }
                        if let ratings { row("Ratings", ratings, "\(id).ratings") }
                    }
                }
                .font(.subheadline)
            } else if status == nil {
                HStack(spacing: 8) {
                    ProgressView().accessibilityHidden(true)
                    Text("Reading where it is…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.tertiary, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    /// The path as Files shows it, or the folder's name when nothing more is known.
    private func path(_ d: FolderDetails) -> String { d.path.isEmpty ? name : d.path }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).gridColumnAlignment(.leading)
    }

    private func row(_ title: String, _ value: String, _ id: String) -> some View {
        GridRow {
            label(title).accessibilityHidden(true)
            Text(verbatim: value).textSelection(.enabled)
                .accessibilityLabel("\(title): \(value)")
                .accessibilityIdentifier(id)
        }
    }
}

extension FolderCard where Accessory == EmptyView {
    init(name: String, kind: FolderLocation.Kind, details: FolderDetails?, short: Bool = false,
         status: String? = nil, ratings: String? = nil, id: String) {
        self.init(name: name, kind: kind, details: details, short: short, status: status, ratings: ratings, id: id) { EmptyView() }
    }
}

/// The open folder: the folder card, then what's in it. Opened from the
/// grid's folder chip.
struct FolderInfoView: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var shoot: WindowModel.Shoot
    @State private var details: FolderDetails?
    @State private var contents: ShootContents?
    /// What's typed as the card's name (`CardNameSections`).
    @State private var typedName = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    FolderCard(name: shoot.folderName, kind: details?.kind ?? shoot.location.kind, details: details,
                               ratings: details.map(ratings), id: "folderInfo")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                if let card { CardNameSections(card: card, typed: $typedName) }
                if let contents {
                    Section("Photos") {
                        item("Photos", (contents.photos - contents.clips).formatted(), id: "folderInfo.photos")
                        if contents.clips > 0 {
                            item("Videos", "\(contents.clips.formatted()) · \(ClipText.length(contents.clipSeconds))", id: "folderInfo.videos")
                        }
                        if contents.pairs > 0 { item("RAW + HIF/JPG", contents.pairs.formatted()) }
                        if contents.rawOnly > 0 { item("RAW only", contents.rawOnly.formatted()) }
                        if contents.compressedOnly > 0 { item("HIF/JPG only", contents.compressedOnly.formatted()) }
                        item(".xmp sidecars", contents.sidecars.formatted())
                        if shoot.index.otherFiles > 0 { item("Other files", shoot.index.otherFiles.formatted()) }
                        item("Photos’ size", ExportModel.size(contents.bytes))
                        if !shoot.bursts.isEmpty { item("Bursts", shoot.bursts.ranges.count.formatted()) }
                    }
                    if contents.first != nil || !contents.cameras.isEmpty {
                        Section("Shoot") {
                            if let first = contents.first, let last = contents.last {
                                item("Taken", Self.range(first, last), id: "folderInfo.taken")
                            }
                            if contents.days > 1 { item("Days", contents.days.formatted()) }
                            if !contents.cameras.isEmpty { item("Cameras", contents.cameras.joined(separator: ", ")) }
                            if !contents.lenses.isEmpty { item("Lenses", contents.lenses.joined(separator: ", ")) }
                        }
                    }
                }
                if let card = shoot.index.card { CardSection(shoot: shoot, card: card, go: show) }
                if let tree = shoot.index.tree { TreeSection(shoot: shoot, tree: tree, go: show) }
                let stats = shoot.stats
                Section("Scores") {
                    item("Rated", stats.rated.formatted())
                    item("Rejected", stats.rejected.formatted())
                    item("Unrated", stats.unrated.formatted())
                }
                if let details {
                    Section {
                        Text(verbatim: details.fullPath)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .accessibilityIdentifier("folderInfo.fullPath")
                    } header: {
                        Text("Path on this \(FolderDetailsReader.device)")
                    } footer: {
                        Text("As iOS gives it to PhotoX. For cards and shares, part of it changes each time they're connected.")
                    }
                }
            }
            // The names' drag handles.
            .environment(\.editMode, .constant(card != nil && !model.app.cardNames.list.isEmpty ? .active : .inactive))
            .navigationTitle(Text(verbatim: shoot.folderName))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { SheetBarButton(title: "Done", systemImage: "checkmark") { dismiss() } } }
        }
        .accessibilityIdentifier("folderInfo.sheet")
        .task {
            // Counted once, not on every redraw.
            let index = shoot.index
            contents = await Task.detached(priority: .userInitiated) { ShootContents(index) }.value
        }
        // Beside it, and again once the card is named: its path starts with it.
        .task(id: cardName) {
            let read = await FolderDetailsReader.read(shoot.folder)
            if !Task.isCancelled { details = read }
        }
        .onChange(of: cardName, initial: true) { typedName = cardName ?? "" }
        .onDisappear { if let card { model.app.nameCard(card.id, typedName) } }
    }

    private var cardName: String? { card.flatMap { model.app.cardNames.name($0.id) } }

    /// The card or drive the shoot is on, if the user can name it.
    private var card: FolderName.Card? { FolderName.card(of: shoot.folder) }

    private func show(_ group: FolderGroup) {
        dismiss()
        model.jump(to: group)
    }

    /// Whether ratings can be saved here: the write path's own check, then
    /// the volume's read-only flag.
    private func ratings(_ details: FolderDetails) -> String {
        if let reason = model.savingBlocked(shoot) { return "Can’t be saved here. \(reason)" }
        if details.readOnly { return "Can’t be saved here: the volume is read-only." }
        return "Saved as .xmp next to each photo"
    }

    @ViewBuilder private func item(_ title: String, _ value: String, id: String? = nil) -> some View {
        if let id {
            LabeledContent(title) { Text(verbatim: value) }.accessibilityIdentifier(id)
        } else {
            LabeledContent(title) { Text(verbatim: value) }
        }
    }

    static func kindName(_ kind: FolderLocation.Kind) -> String {
        switch kind {
        case .card: "Card or drive"
        case .networkShare: "Network share"
        case .onDevice: "This \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")"
        }
    }

    /// When the photos were taken, in the device's own date style: one date
    /// and two times on one day, else both dates.
    static func range(_ first: CaptureTime, _ last: CaptureTime, calendar: Calendar = .current, locale: Locale = .current) -> String {
        func date(_ t: CaptureTime) -> Date? {
            calendar.date(from: DateComponents(year: t.year, month: t.month, day: t.day, hour: t.hour, minute: t.minute))
        }
        guard let a = date(first), let b = date(last) else { return "" }
        var day = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar)
        var time = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar)
        day.timeZone = calendar.timeZone
        time.timeZone = calendar.timeZone
        if calendar.isDate(a, inSameDayAs: b) {
            return "\(a.formatted(day)), \(a.formatted(time)) – \(b.formatted(time))"
        }
        return "\(a.formatted(day)) \(a.formatted(time)) – \(b.formatted(day)) \(b.formatted(time))"
    }
}
