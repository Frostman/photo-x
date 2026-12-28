import PhotoXModel

/// Groups a folder's file names into photos by stem, ignoring case.
public enum PhotoGrouping {
    /// Names that are never part of a photo: hidden files, AppleDouble
    /// `._*` files and PhotoX's own temp files all start with a dot.
    public static func isVisible(_ name: String) -> Bool { !name.hasPrefix(".") && !name.isEmpty }

    private static let compressedPreference = ["hif", "heif", "heic", "jpg", "jpeg"]

    /// Photos in file-name order, ignoring case. Names with no image file
    /// (a sidecar or voice memo alone) aren't photos. `dngIsRAW`: `.dng`
    /// files are RAWs (the demo shoot only; see `PhotoFile.Role.raw`).
    /// `folder`: the subfolder the files are in (`PhotoFile.folder`).
    public static func photos(from files: [FileFingerprint], dngIsRAW: Bool = false, folder: String = "") -> [Photo] {
        struct Slot {
            var raws: [PhotoFile] = []
            var compressed: [PhotoFile] = []
            var sidecars: [PhotoFile] = []
            var memos: [PhotoFile] = []
            var ignored: [PhotoFile] = []
        }
        // The camera's thumbnail of a clip beside it (`C0001T01.JPG`) isn't a photo.
        let videos = Set(files.compactMap { file -> String? in
            if case .video(let stem)? = ClipFileName(file.name) { stem.lowercased() } else { nil }
        })
        var slots: [String: Slot] = [:]
        for fingerprint in files where isVisible(fingerprint.name) {
            let name = fingerprint.name
            guard let role = PhotoFile.Role(fileName: name, dngIsRAW: dngIsRAW), let dot = name.lastIndex(of: ".") else { continue }
            if !videos.isEmpty, case .thumbnail(let clip)? = ClipFileName(name), videos.contains(clip.lowercased()) { continue }
            var stem = String(name[..<dot])
            let file = PhotoFile(fingerprint: fingerprint, role: role, folder: folder)
            // `<stem>.ARW.xmp` (some apps): noted with the photo, not used.
            if role == .sidecar, let inner = stem.lastIndex(of: "."),
               PhotoFile.Role(fileName: stem, dngIsRAW: dngIsRAW).map({ $0 == .raw || $0 == .compressed }) == true {
                stem = String(stem[..<inner])
                slots[stem.lowercased(), default: Slot()].ignored.append(file)
                continue
            }
            switch role {
            case .raw: slots[stem.lowercased(), default: Slot()].raws.append(file)
            case .compressed: slots[stem.lowercased(), default: Slot()].compressed.append(file)
            case .sidecar: slots[stem.lowercased(), default: Slot()].sidecars.append(file)
            case .voiceMemo: slots[stem.lowercased(), default: Slot()].memos.append(file)
            case .video, .proxy, .clipThumbnail, .clipInfo: break   // never from a name
            }
        }
        var photos: [Photo] = []
        for (_, var slot) in slots {
            // An ARW before a DNG of the same stem, then by name.
            slot.raws.sort { a, b in
                let (x, y) = (a.name.lowercased().hasSuffix(".arw"), b.name.lowercased().hasSuffix(".arw"))
                return x == y ? a.name < b.name : x
            }
            slot.compressed.sort { rank($0) == rank($1) ? $0.name < $1.name : rank($0) < rank($1) }
            slot.sidecars.sort { $0.name < $1.name }
            let raw = slot.raws.first
            let compressed = slot.compressed.first
            // The stem as the camera spelled it: the ARW's, else the HIF/JPG's.
            guard let named = raw ?? compressed, let dot = named.name.lastIndex(of: ".") else { continue }
            let ignored = Array(slot.raws.dropFirst()) + Array(slot.compressed.dropFirst())
                + Array(slot.sidecars.dropFirst()) + Array(slot.memos.dropFirst()) + slot.ignored
            photos.append(Photo(stem: String(named.name[..<dot]), raw: raw, compressed: compressed,
                                sidecar: slot.sidecars.first, voiceMemo: slot.memos.first,
                                ignored: ignored.sorted { $0.name < $1.name }))
        }
        return photos.sorted { a, b in
            let (x, y) = (a.stem.lowercased(), b.stem.lowercased())
            return x == y ? a.stem < b.stem : x < y
        }
    }

    private static func rank(_ file: PhotoFile) -> Int {
        let ext = file.name.split(separator: ".").last.map { $0.lowercased() } ?? ""
        return compressedPreference.firstIndex(of: ext) ?? compressedPreference.count
    }
}
