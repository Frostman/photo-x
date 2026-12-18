import PhotoXFiles
import PhotoXModel
import SwiftUI
import Synchronization
import UIKit

/// What the share sheet gets: a copy of a photo's files in this app's own
/// temporary folder, never the originals. Some editors open a file in place
/// and save into it, which must never happen to a photo on a card or NAS
/// (invariants 1 and 5). The copy is read through the `FileSystem`, like
/// every other read. A share's copies stay while it's copying and its
/// sheet is open, whatever other windows share meanwhile. When the sheet
/// closes they go at once if nothing was done with them; after Copy, an
/// extension and the like (which can read the file after the sheet is
/// gone) they stay at least `keepUsed`, then go with a later share or the
/// next launch.
enum ShareCopies {
    enum Choice: Hashable, CaseIterable {
        case compressed, raw, both
    }

    /// Where the copies go: `<tmp>/Share/<uuid>/`, one folder per share.
    static var root: URL { FileManager.default.temporaryDirectory.appending(path: "Share", directoryHint: .isDirectory) }

    /// Share folders by name: those in use (copying, or their sheet is
    /// open), and when each one's sheet went.
    private struct Folders {
        var live: Set<String> = []
        var released: [String: Date] = [:]
    }

    private static let shares = Mutex(Folders())

    /// How long copies stay after their sheet went (Copy and extensions can
    /// read them later), unless nothing was chosen in it.
    static let keepUsed: TimeInterval = 10 * 60

    /// What a photo offers: both files, or just the one it has.
    static func choices(for photo: Photo) -> [Choice] {
        switch (photo.compressed, photo.raw) {
        case (_?, _?): [.compressed, .raw, .both]
        case (_?, nil): [.compressed]
        case (nil, _?): [.raw]
        case (nil, nil): []
        }
    }

    static func files(of photo: Photo, _ choice: Choice) -> [PhotoFile] {
        switch choice {
        case .compressed: [photo.compressed].compactMap(\.self)
        case .raw: [photo.raw].compactMap(\.self)
        case .both: [photo.compressed, photo.raw].compactMap(\.self)
        }
    }

    /// The menu's name for `choice`: "HIF", "JPG", "RAW (ARW)", "RAW (DNG)", "HIF + RAW".
    static func title(_ choice: Choice, for photo: Photo) -> String {
        let compressed = photo.compressed.map { ViewerView.typeName($0.name) } ?? "HIF/JPG"
        switch choice {
        case .compressed: return compressed
        case .raw: return "RAW (\(photo.raw.map { ViewerView.typeName($0.name) } ?? "ARW"))"
        case .both: return "\(compressed) + RAW"
        }
    }

    struct CopyError: Error, CustomStringConvertible {
        var description: String
    }

    /// Copies `files` from `folder` into a new folder under `root`, under
    /// their own names, and returns the copies (in use until `Sheet` lets
    /// them go, or `remove`). Earlier shares' copies no share uses any more are deleted
    /// first (used ones once `keepUsed` has passed). Reads only: nothing is written
    /// anywhere but `root`. A copy that doesn't come out the size the file
    /// had when indexed is an error (the card changed under us).
    static func make(_ files: [PhotoFile], in folder: URL, using fs: any FileSystem,
                     chunk: Int = 4 << 20, now: Date = Date()) throws -> [URL] {
        let id = UUID().uuidString
        let dir = root.appending(path: id, directoryHint: .isDirectory)
        // In use before anything else, so another window's share never
        // deletes it; then the finished shares' copies go.
        shares.withLock { f in
            f.live.insert(id)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where !f.live.contains(name) {
                if let gone = f.released[name], now.timeIntervalSince(gone) < keepUsed { continue }
                try? FileManager.default.removeItem(at: root.appending(path: name, directoryHint: .isDirectory))
                f.released[name] = nil
            }
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            _ = shares.withLock { $0.live.remove(id) }
            throw error
        }
        do {
            return try files.map { file in
                let source = folder.appending(path: file.name, directoryHint: .notDirectory)
                let copy = dir.appending(path: file.name, directoryHint: .notDirectory)
                guard !file.name.contains("/"), file.name != "..", file.name != ".",
                      copy.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL else {
                    throw CopyError(description: "Couldn't share \(file.name): unexpected file name.")
                }
                guard FileManager.default.createFile(atPath: copy.path, contents: nil) else {
                    throw CopyError(description: "Couldn't make a copy of \(file.name) to share.")
                }
                let out = try FileHandle(forWritingTo: copy)
                defer { try? out.close() }
                var offset: Int64 = 0
                while true {
                    let data = try fs.read(source, offset: offset, length: chunk)
                    if data.isEmpty { break }
                    try out.write(contentsOf: data)
                    offset += Int64(data.count)
                    if data.count < chunk { break }
                }
                guard offset == file.fingerprint.size else {
                    throw CopyError(description: "\(file.name) changed since the folder was opened. Open the folder again to share it.")
                }
                return copy
            }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            _ = shares.withLock { $0.live.remove(id) }
            throw error
        }
    }

    /// `make`, on `BlockingIO`'s threads (not Swift's cooperative pool: a
    /// read stuck on a dropped share must not hold a pool thread).
    static func copy(_ files: [PhotoFile], in folder: URL, using fs: any FileSystem) async -> Result<[URL], any Error> {
        await BlockingIO.run { Result { try make(files, in: folder, using: fs) } }
    }

    /// The share's sheet is gone: its copies are no longer in use, and a
    /// later share deletes them once `keepUsed` has passed.
    static func release(_ copies: [URL], now: Date = Date()) {
        shares.withLock { f in
            for dir in folders(of: copies) where f.live.remove(dir.lastPathComponent) != nil {
                f.released[dir.lastPathComponent] = now
            }
        }
    }

    /// Deletes released copies now (nothing was chosen in their sheet).
    /// Copies still in use are left alone.
    static func discard(_ copies: [URL]) {
        shares.withLock { f in
            for dir in folders(of: copies) where !f.live.contains(dir.lastPathComponent) {
                try? FileManager.default.removeItem(at: dir)
                f.released[dir.lastPathComponent] = nil
            }
        }
    }

    /// Deletes one share's copies (a share that never reached the sheet):
    /// the folder holding them, and only if it is under `root`.
    static func remove(_ copies: [URL]) {
        shares.withLock { f in
            for dir in folders(of: copies) {
                try? FileManager.default.removeItem(at: dir)
                f.live.remove(dir.lastPathComponent)
                f.released[dir.lastPathComponent] = nil
            }
        }
    }

    /// One share sheet's copies. They're let go only once the sheet itself
    /// is gone, and kept a while then, unless the sheet's handler said it
    /// was closed with nothing chosen. The handler can run more than once
    /// (an activity cancelled returns to the sheet) and before or after
    /// the sheet goes, so neither order is assumed.
    @MainActor final class Sheet {
        let copies: [URL]
        private var used = false
        private var nothingChosen = false
        private var isGone = false
        /// The sheet's close was told already (by its handler or its going).
        private var closeTold = false

        init(_ copies: [URL]) { self.copies = copies }

        /// The sheet's handler. True the first time the sheet is said to
        /// close (an activity done, or closed with nothing chosen); false for
        /// an activity cancelled back to the open sheet, and once told.
        @discardableResult
        func activityEnded(_ activity: UIActivity.ActivityType?, completed: Bool) -> Bool {
            if completed || activity != nil { used = true } else { nothingChosen = true }
            settle()
            return (completed || activity == nil) && tellClose()
        }

        /// The sheet is off screen for good. True if that's the first word
        /// of its closing.
        @discardableResult
        func gone(now: Date = Date()) -> Bool {
            if !isGone {
                isGone = true
                ShareCopies.release(copies, now: now)
            }
            settle()
            return tellClose()
        }

        private func tellClose() -> Bool {
            defer { closeTold = true }
            return !closeTold
        }

        private func settle() {
            if isGone, nothingChosen, !used { ShareCopies.discard(copies) }
        }
    }

    private static func folders(of copies: [URL]) -> [URL] {
        Array(Set(copies.map { $0.deletingLastPathComponent().standardizedFileURL })).filter(isInsideRoot)
    }

    /// Every share's copies: at launch (an earlier run's).
    static func removeAll() {
        shares.withLock { f in
            try? FileManager.default.removeItem(at: root)
            f = Folders()
        }
    }

    static func isInsideRoot(_ url: URL) -> Bool {
        let base = root.standardizedFileURL.path(percentEncoded: false)
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.hasPrefix(base.hasSuffix("/") ? base : base + "/") && path.count > base.count + 1
    }
}

/// The viewer's Share button. A photo with HIF/JPG and RAW asks which to
/// share first; then the system share sheet opens with copies of those
/// files (Save to Photos, AirDrop, Files, editors…). In the demo it only
/// says what Share does: the demo's made-up photos never leave the app.
struct ShareButton: View {
    let photo: Photo
    let folder: URL
    let fs: any FileSystem
    /// Copying or the sheet is up (the viewer turns its keys off).
    @Binding var sharing: Bool
    /// Whether photo `id` is still the one on screen.
    let isCurrent: @MainActor (String) -> Bool
    /// The demo shoot is open: required, so no Share button shares demo files by default.
    let demo: Bool
    /// An item in the iPhone Duo's column: the system draws it, from its
    /// icon and title, so it gets neither the glass nor the spinner, and its
    /// share sheet points at the column's button (`windowAnchor` gives the
    /// window to look in).
    var inColumn = false
    var windowAnchor: Anchor? = nil
    /// The column's side, from the viewer: an item the system draws may
    /// not get the environment.
    var columnEdge: HorizontalEdge? = nil
    /// Shows an alert (title, message) for it: in the column the item may be
    /// in the overflow menu, where its own alerts can't show.
    var report: ((_ title: String, _ message: String) -> Void)? = nil
    @State private var preparing = false
    @State private var demoNote = false
    @State private var problem: String?
    @State private var anchor = Anchor()

    var body: some View {
        let choices = ShareCopies.choices(for: photo)
        Group {
            if demo {
                Button {
                    if let report { report(Self.demoTitle, Self.demoMessage) } else { demoNote = true }
                } label: { label }
            } else if choices.count > 1 {
                Menu {
                    ForEach(choices, id: \.self) { choice in
                        Button(ShareCopies.title(choice, for: photo)) { share(choice) }
                            .accessibilityIdentifier("share.\(choice)")
                    }
                } label: {
                    label
                }
                .menuStyle(.button)
            } else {
                Button { if let only = choices.first { share(only) } } label: { label }
            }
        }
        .modifier(GlassUnlessInColumn(inColumn: inColumn))
        .disabled(choices.isEmpty || preparing)
        .accessibilityIdentifier("viewer.share")
        .accessibilityValue(preparing ? "preparing" : "")
        // After the identifier, and hidden: the anchor is never a second
        // "viewer.share" element.
        .background(AnchorView(anchor: anchor).accessibilityHidden(true))
        .alert(Self.problemTitle, isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
        .alert(Self.demoTitle, isPresented: $demoNote) {
            Button("OK") { demoNote = false }
        } message: {
            Text(Self.demoMessage)
        }
    }

    @ViewBuilder private var label: some View {
        if inColumn {
            Label("Share", systemImage: "square.and.arrow.up")
        } else if preparing {
            IconBox { ProgressView().accessibilityLabel("Share") }
        } else {
            Label("Share", systemImage: "square.and.arrow.up").labelStyle(.iconButton)
        }
    }

    private func share(_ choice: Choice) {
        let files = ShareCopies.files(of: photo, choice)
        let folder = folder, fs = fs, id = photo.id, isCurrent = isCurrent, sharing = $sharing
        preparing = true
        sharing.wrappedValue = true
        Task {
            let result = await ShareCopies.copy(files, in: folder, using: fs)
            preparing = false
            switch result {
            case .success(let copies):
                // Moved on to another photo while copying: never open the
                // sheet over it with this photo's files.
                guard isCurrent(id) else {
                    ShareCopies.remove(copies)
                    sharing.wrappedValue = false
                    return
                }
                guard let (view, rect) = source, present(copies, from: view, rect: rect, onClose: { sharing.wrappedValue = false }) else {
                    ShareCopies.remove(copies)
                    sharing.wrappedValue = false
                    fail("The share sheet couldn't open. Try again.")
                    return
                }
            case .failure(let error):
                sharing.wrappedValue = false
                fail((error as? ShareCopies.CopyError)?.description ?? "Couldn't make a copy to share: \(error)")
            }
        }
    }

    typealias Choice = ShareCopies.Choice

    static let problemTitle = "Couldn't share"
    static let demoTitle = "This is where the demo stops"
    static let demoMessage = "With your own photos, Share sends a copy to Photos, AirDrop, Files or another app."

    private func fail(_ text: String) {
        if let report { report(Self.problemTitle, text) } else { problem = text }
    }

    /// Where the share sheet comes from: this button, or its item in the
    /// Duo's column; else (the item in the overflow menu) the viewer's top
    /// corner beside the column.
    private var source: (UIView, CGRect)? {
        guard inColumn else { return anchor.view.map { ($0, $0.bounds) } }
        guard let viewer = windowAnchor?.view else { return nil }
        if let item = ColumnItems.view("viewer.share", in: viewer.window) { return (item, item.bounds) }
        // The column's side of the viewer (leading is the right in right-to-left).
        let rtl = viewer.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let left = (columnEdge == .leading) != rtl
        let edge = left ? viewer.bounds.minX : viewer.bounds.maxX - 1
        return (viewer, CGRect(x: edge, y: viewer.bounds.minY + 40, width: 1, height: 1))
    }

    /// Presents the system share sheet over whatever is on screen. False
    /// when it can't (no window, or something on top is closing).
    /// The copies stay in use until the sheet itself is gone (`ShareCopies.Sheet`).
    private func present(_ copies: [URL], from view: UIView, rect: CGRect, onClose: @escaping @MainActor () -> Void) -> Bool {
        guard var top = view.window?.rootViewController else { return false }
        while let next = top.presentedViewController { top = next }
        guard !top.isBeingDismissed, !top.isBeingPresented else { return false }
        let sheet = ShareSheet(activityItems: copies, applicationActivities: nil)
        let session = ShareCopies.Sheet(copies)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = rect
        sheet.completionWithItemsHandler = { activity, completed, _, _ in
            MainActor.assumeIsolated {
                // Not after an activity cancelled back to the open sheet.
                if session.activityEnded(activity, completed: completed) { onClose() }
            }
        }
        // Once per sheet: a late handler never turns the viewer's keys
        // back on under the next share's sheet.
        sheet.onGone = {
            if session.gone() { onClose() }
        }
        top.present(sheet, animated: true)
        return true
    }

    /// The share sheet, saying when it's dismissed (not when an activity's
    /// own screen covers it).
    private final class ShareSheet: UIActivityViewController {
        var onGone: (@MainActor () -> Void)?

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            guard isBeingDismissed || presentingViewController == nil else { return }
            onGone?()
            onGone = nil
        }
    }

    /// The button's UIKit view, where the share sheet's popover points on iPad.
    @MainActor final class Anchor {
        weak var view: UIView?
    }

    struct AnchorView: UIViewRepresentable {
        let anchor: Anchor
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            anchor.view = view
            return view
        }
        func updateUIView(_ view: UIView, context: Context) { anchor.view = view }
    }
}
