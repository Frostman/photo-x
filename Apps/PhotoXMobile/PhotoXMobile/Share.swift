import PhotoXFiles
import PhotoXModel
import SwiftUI
import UIKit

/// What the share sheet gets: a copy of a photo's files in this app's own
/// temporary folder, never the originals. Some editors open a file in place
/// and save into it, which must never happen to a photo on a card or NAS
/// (invariants 1 and 5). The copy is read through the `FileSystem`, like
/// every other read. It stays until the next share or the next launch,
/// not just until the sheet closes: Copy, and some extensions, read the
/// file after the sheet is gone.
enum ShareCopies {
    enum Choice: Hashable, CaseIterable {
        case compressed, raw, both
    }

    /// Where the copies go: `<tmp>/Share/<uuid>/`, one folder per share.
    static var root: URL { FileManager.default.temporaryDirectory.appending(path: "Share", directoryHint: .isDirectory) }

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
    /// their own names, and returns the copies. Earlier shares' copies are
    /// deleted first: one share at a time (one window in M1), so an app
    /// still reading the last share in the background loses it. Reads only: nothing is written
    /// anywhere but `root`. A copy that doesn't come out the size the file
    /// had when indexed is an error (the card changed under us).
    static func make(_ files: [PhotoFile], in folder: URL, using fs: any FileSystem,
                     chunk: Int = 4 << 20) throws -> [URL] {
        removeAll()
        let dir = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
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
            throw error
        }
    }

    /// Deletes one share's copies (a share that never reached the sheet):
    /// the folder holding them, and only if it is under `root`.
    static func remove(_ copies: [URL]) {
        let dirs = Set(copies.map { $0.deletingLastPathComponent().standardizedFileURL })
        for dir in dirs where isInsideRoot(dir) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Every share's copies: before a new share, and at launch.
    static func removeAll() {
        try? FileManager.default.removeItem(at: root)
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
    @State private var preparing = false
    @State private var demoNote = false
    @State private var problem: String?
    @State private var anchor = Anchor()

    var body: some View {
        let choices = ShareCopies.choices(for: photo)
        Group {
            if demo {
                Button { demoNote = true } label: { label }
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
        .buttonStyle(.glass)
        .disabled(choices.isEmpty || preparing)
        .accessibilityIdentifier("viewer.share")
        .accessibilityValue(preparing ? "preparing" : "")
        // After the identifier, and hidden: the anchor is never a second
        // "viewer.share" element.
        .background(AnchorView(anchor: anchor).accessibilityHidden(true))
        .alert("Couldn't share", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
        .alert("This is where the demo stops", isPresented: $demoNote) {
            Button("OK") { demoNote = false }
        } message: {
            Text("With your own photos, Share sends a copy to Photos, AirDrop, Files or another app.")
        }
    }

    @ViewBuilder private var label: some View {
        if preparing {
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
            let result = await Task.detached(priority: .userInitiated) {
                Result { try ShareCopies.make(files, in: folder, using: fs) }
            }.value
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
                guard let view = anchor.view, present(copies, from: view, onClose: { sharing.wrappedValue = false }) else {
                    ShareCopies.remove(copies)
                    sharing.wrappedValue = false
                    problem = "The share sheet couldn't open. Try again."
                    return
                }
            case .failure(let error):
                sharing.wrappedValue = false
                problem = (error as? ShareCopies.CopyError)?.description ?? "Couldn't make a copy to share: \(error)"
            }
        }
    }

    typealias Choice = ShareCopies.Choice

    /// Presents the system share sheet over whatever is on screen. False
    /// when it can't (no window, or something on top is closing).
    private func present(_ copies: [URL], from view: UIView, onClose: @escaping @MainActor () -> Void) -> Bool {
        guard var top = view.window?.rootViewController else { return false }
        while let next = top.presentedViewController { top = next }
        guard !top.isBeingDismissed, !top.isBeingPresented else { return false }
        let sheet = UIActivityViewController(activityItems: copies, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = view.bounds
        sheet.completionWithItemsHandler = { _, _, _, _ in MainActor.assumeIsolated { onClose() } }
        top.present(sheet, animated: true)
        return true
    }

    /// The button's UIKit view, where the share sheet's popover points on iPad.
    @MainActor final class Anchor {
        weak var view: UIView?
    }

    private struct AnchorView: UIViewRepresentable {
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
