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
/// order, plus each photo's sidecar as found on disk. Of a video clip,
/// always all its files: the full video, the proxy, the camera's thumbnail
/// and XML, and the sidecar.
public struct ExportPlan: Sendable, Equatable {
    public var kind: ExportKind
    /// Photos in the export, video clips included, and how many are clips.
    public var photos: Int
    public var clips = 0
    /// The photos with something to copy, in order. Export decides per
    /// photo, never per file: two photos can share a name (two cameras, a
    /// counter that started over), and one's sidecar must never end up
    /// beside the other's image.
    public let items: [Item]
    /// The items' files, in order: each photo's HIF/JPG, ARW, then sidecar.
    public let files: [ExportFile]
    /// IDs of items that share a name with another one (photos from two
    /// subfolders), or whose files would have one: the target is one folder,
    /// so none of them is copied.
    public let sameNamed: Set<String>
    /// Stems of photos without the RAW, or without the HIF/JPG (whether or
    /// not the kind asks for it, so the page can say so either way).
    public var missingRAW: [String]
    public var missingCompressed: [String]

    /// `photos` in order; `sidecars`: each photo's sidecar as found on disk
    /// now, by photo ID (the index can be out of date: a photo first rated
    /// this session has one the index doesn't know of). `captureTimes`, by
    /// photo ID, tell a photo from another one with its name in the target;
    /// `clipIDs` a clip (`ClipInfo.clipID`, where the MP4 itself holds it).
    /// `names`: what photos are called in the target, by photo ID, where
    /// that isn't the camera's name (`ExportNaming`). `shown`: what the app
    /// calls them on screen; nil, the folder in front of the name.
    public init(_ photos: [Photo], kind: ExportKind, sidecars: [String: FileFingerprint],
                captureTimes: [String: CaptureTime] = [:], clipIDs: [String: String] = [:],
                names: [String: String] = [:], shown: ShootNames? = nil) {
        self.kind = kind
        self.photos = photos.count
        var items: [Item] = []
        var missingRAW: [String] = [], missingCompressed: [String] = []
        func add(_ item: Item) { items.append(names[item.id].map(item.named) ?? item) }
        func place(_ photo: Photo) -> String { shown?.name(photo) ?? (photo.folder.isEmpty ? photo.stem : photo.folder + "/" + photo.stem) }
        for photo in photos {
            let sidecar = sidecars[photo.id].map { PhotoFile(fingerprint: $0, role: .sidecar, folder: photo.folder) }
            if let clip = photo.clip {
                clips += 1
                add(Item(id: photo.id, stem: photo.stem, place: place(photo), files: clip.files + [sidecar].compactMap(\.self), images: [clip.main],
                         captureTime: captureTimes[photo.id], clipID: clipIDs[photo.id]))
                continue
            }
            if photo.raw == nil { missingRAW.append(shown?.name(photo) ?? photo.stem) }
            if photo.compressed == nil { missingCompressed.append(shown?.name(photo) ?? photo.stem) }
            let images = [kind != .raw ? photo.compressed : nil, kind != .compressed ? photo.raw : nil].compactMap(\.self)
            // A sidecar goes with its photo's image, never on its own.
            guard !images.isEmpty else { continue }
            add(Item(id: photo.id, stem: photo.stem, place: place(photo), files: images + [sidecar].compactMap(\.self),
                     images: photo.files.filter(\.role.isImage), captureTime: captureTimes[photo.id]))
        }
        self.items = items
        files = items.flatMap(\.files)
        var ids: [String: [String]] = [:]
        for item in items {
            // Their sidecars' names too: a photo called like a clip's
            // thumbnail would share one with it.
            let names = (item.files + item.images).map(\.name)
            for name in Set([item.key + ".xmp"] + names.map { $0.lowercased() } + names.map { TargetName.stem($0) + ".xmp" }) { ids[name, default: []].append(item.id) }
        }
        sameNamed = Set(ids.values.filter { $0.count > 1 }.joined())
        self.missingRAW = missingRAW
        self.missingCompressed = missingCompressed
    }

    /// One photo, or video clip, in the export.
    public struct Item: Sendable, Equatable {
        /// `Photo.id`.
        public var id: String
        /// The camera's name.
        public var stem: String
        /// What it's called in the target.
        public var target: String
        /// What it's called on screen: with its folder, if it's in one.
        public let place: String
        /// What's copied, the images (a clip's full video) first.
        public var files: [ExportFile]
        /// Every image of the photo, copied or not (a JPG beside its HIF
        /// too): what's compared with the target (its RAW can be there
        /// already when the HIF/JPG goes). Of a clip its full video.
        public var images: [ExportFile]
        public var captureTime: CaptureTime?
        /// A clip's own ID, when its MP4 holds one.
        public var clipID: String?

        init(id: String, stem: String, place: String, files: [PhotoFile], images: [PhotoFile], captureTime: CaptureTime?, clipID: String? = nil) {
            self.id = id
            self.stem = stem
            target = stem
            self.place = place
            self.files = files.map { ExportFile($0) }
            self.images = images.map { ExportFile($0) }
            self.captureTime = captureTime
            self.clipID = clipID
        }

        /// The same photo called `target` there: all of its files, or none
        /// (it keeps the camera's name).
        func named(_ target: String) -> Item {
            let files = files.compactMap { $0.renamed(stem, to: target) }, images = images.compactMap { $0.renamed(stem, to: target) }
            guard files.count == self.files.count, images.count == self.images.count else { return self }
            var item = self
            item.target = target
            item.files = files
            item.images = images
            return item
        }

        /// The photo under this name, for what's known of the target
        /// (`TargetOwners`): the ID alone under the camera's.
        var claim: String { claim(target) }
        func claim(_ target: String) -> String { target == stem ? id : id + "\n" + target.lowercased() }

        public var isClip: Bool { images.first?.role == .video }

        /// The stem as the target's files are grouped by (`TargetName.stem`).
        var key: String { target.lowercased() }
        /// Whether `name` is the name of one of its files (or its sidecar's),
        /// in any case: a folder called that is in the way, another isn't.
        func uses(_ name: String) -> Bool {
            let name = name.lowercased()
            return name == key + ".xmp" || (files + images).contains { $0.name.lowercased() == name }
        }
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
