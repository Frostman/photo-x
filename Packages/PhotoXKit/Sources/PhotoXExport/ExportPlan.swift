import PhotoXModel

/// Which of a photo's images an export copies. The sidecar always goes
/// along when there is one.
public enum ExportKind: String, Sendable, Hashable, CaseIterable {
    /// HIF/JPG.
    case compressed
    case raw
    case both
}

/// What an export copies: the chosen images of each photo, in the grid's
/// order, plus each photo's sidecar as found on disk.
public struct ExportPlan: Sendable, Equatable {
    public var kind: ExportKind
    /// Photos in the export.
    public var photos: Int
    /// The files to copy, in order: each photo's HIF/JPG, ARW, then sidecar.
    public var files: [PhotoFile]
    /// Stems of photos without the RAW, or without the HIF/JPG (whether or
    /// not the kind asks for it, so the page can say so either way).
    public var missingRAW: [String]
    public var missingCompressed: [String]

    /// `photos` in order; `sidecars`: each photo's sidecar as found on disk
    /// now, by photo ID (the index can be out of date: a photo first rated
    /// this session has one the index doesn't know of).
    public init(_ photos: [Photo], kind: ExportKind, sidecars: [String: FileFingerprint]) {
        self.kind = kind
        self.photos = photos.count
        var files: [PhotoFile] = []
        var missingRAW: [String] = [], missingCompressed: [String] = []
        for photo in photos {
            if photo.raw == nil { missingRAW.append(photo.stem) }
            if photo.compressed == nil { missingCompressed.append(photo.stem) }
            let images = [kind != .raw ? photo.compressed : nil, kind != .compressed ? photo.raw : nil].compactMap(\.self)
            files += images
            // A sidecar goes with its photo's image, never on its own.
            if !images.isEmpty, let sidecar = sidecars[photo.id] { files.append(PhotoFile(fingerprint: sidecar, role: .sidecar, folder: photo.folder)) }
        }
        self.files = files
        self.missingRAW = missingRAW
        self.missingCompressed = missingCompressed
    }

    public struct Count: Sendable, Equatable {
        public var files = 0
        public var bytes: Int64 = 0
    }

    /// Files and bytes of `role`.
    public func count(_ role: PhotoFile.Role) -> Count {
        files.reduce(into: Count()) { c, file in
            guard file.role == role else { return }
            c.files += 1
            c.bytes += file.fingerprint.size
        }
    }

    public var total: Count {
        Count(files: files.count, bytes: files.reduce(0) { $0 + $1.fingerprint.size })
    }

    /// Photos that have nothing of the chosen kind (they're left out, their
    /// sidecar too).
    public var photosWithoutChosenImage: [String] {
        switch kind {
        case .compressed: missingCompressed
        case .raw: missingRAW
        case .both: missingRAW.filter(Set(missingCompressed).contains)
        }
    }
}
