import PhotoXModel

/// What two photos of a shoot that share a name are called instead: each
/// gets its own capture time, `DSC00012-142307`. The time belongs to the
/// photo, so the name is the same in every export, whatever else goes along
/// and in whatever order.
public enum NameSuffix {
    /// `stem-HHMMSS` on the camera's clock; with `fine`, `-HHMMSS-mmm`,
    /// nil when the camera wrote no milliseconds.
    static func named(_ stem: String, _ time: CaptureTime, fine: Bool = false) -> String? {
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        let short = "\(stem)-\(two(time.hour))\(two(time.minute))\(two(time.second))"
        guard fine else { return short }
        guard let digits = time.subsecondDigits, !digits.isEmpty else { return nil }
        return short + "-" + (digits.prefix(3) + String(repeating: "0", count: max(0, 3 - digits.count)))
    }

    /// Both forms, the short one first.
    static func forms(_ stem: String, _ time: CaptureTime?) -> [String] {
        guard let time else { return [] }
        return [named(stem, time), named(stem, time, fine: true)].compactMap(\.self)
    }
}

/// The photos of a whole shoot that share a name with another one (in two
/// camera folders, or a photo called like a clip's side file), and what each
/// is called instead.
public struct SharedNames: Sendable, Equatable {
    /// By photo ID. A photo without a capture time, or that can't be told
    /// from its twin by it, isn't here.
    public let names: [String: String]
    /// Every photo that shares its name, with or without another one.
    public let ids: Set<String>
    /// Every name the camera gave in the shoot, lowercased: never given to
    /// another photo.
    let cameras: Set<String>

    public static let none = SharedNames([], captureTimes: [:])

    /// `photos`: the whole shoot, not only what's exported, so a photo's
    /// name doesn't depend on the filter.
    public init(_ photos: [Photo], captureTimes: [String: CaptureTime]) {
        let ids = ExportPlan([Photo](photos), kind: .both, sidecars: [:]).sameNamed
        self.ids = ids
        cameras = Set(photos.map { $0.stem.lowercased() })
        var names: [String: String] = [:]
        // The time to the second where that tells them apart, else finer.
        var left = photos.filter { ids.contains($0.id) }
        for fine in [false, true] {
            let named = left.compactMap { photo in
                captureTimes[photo.id].flatMap { NameSuffix.named(photo.stem, $0, fine: fine) }.map { (photo.id, $0) }
            }
            let count = Dictionary(named.map { ($0.1.lowercased(), 1) }, uniquingKeysWith: +)
            for (id, name) in named where count[name.lowercased()] == 1 { names[id] = name }
            left.removeAll { names[$0.id] != nil }
        }
        self.names = names
    }
}

/// What each exported photo is called in one target.
public struct ExportNaming: Sendable, Equatable {
    /// Names in the target by photo ID, where they aren't the camera's.
    public private(set) var names: [String: String] = [:]
    /// Photos named by their capture time because another photo of the shoot
    /// has their name, in the plan's order.
    public private(set) var suffixed: [String] = []
    /// Photos whose name a different photo has in the target, and what they
    /// could be called to keep both. In `names` too once the user chose that.
    public private(set) var keepBoth: [String: String] = [:]
    /// Photos already in the target under another of their names than an
    /// export would give them now: they keep the one they have there.
    public private(set) var alreadyNamed: [String: String] = [:]
    /// Photos that may be there under another of their names, but nothing
    /// says so for certain (no milliseconds): said, never joined.
    public private(set) var maybeThere: [String: String] = [:]

    public init() {}

    /// `items` under the camera's names, all of their files. `owners`: the
    /// target, read for `candidates(items)`; nil while there is none.
    /// `suffixes`: photos that share a name get one; `keepingBoth`: those
    /// whose name is taken there too.
    public init(_ items: [ExportPlan.Item], shared: SharedNames, owners: TargetOwners?, suffixes: Bool, keepingBoth: Bool) {
        // A name of the camera's isn't given to another photo.
        let cameras = shared.cameras.union(items.map(\.key))
        func state(_ item: ExportPlan.Item, _ name: String) -> State { owners?.state(item.claim(name)) ?? .free }
        for item in items {
            // Left out, as the user said: under the camera's names they clash.
            if !suffixes, shared.ids.contains(item.id) { continue }
            let own = shared.names[item.id]
            // Nothing there, nothing shared: the camera's name.
            guard owners != nil || own != nil else { continue }
            let forms = NameSuffix.forms(item.stem, item.captureTime).filter { !cameras.contains($0.lowercased()) }
            let camera = state(item, item.stem)
            // There under one of the suffixed names already: it stays there.
            let known = forms.first { state(item, $0) == .certain }
            if let own {
                if let known {
                    names[item.id] = known
                    suffixed.append(item.id)
                } else if camera == .certain {
                    // Never its twin's: one with the same milliseconds has
                    // no name of its own here, so both are left out.
                    alreadyNamed[item.id] = item.stem
                } else {
                    if camera == .likely || camera == .certain { maybeThere[item.id] = item.stem }
                    // Another photo of the shoot is really called that, or
                    // one there: the finer form, if that's free.
                    let reserved = cameras.contains(own.lowercased())
                    let finer = reserved || state(item, own) == .taken ? forms.last { $0.count > own.count && state(item, $0) != .taken } : nil
                    guard let name = finer ?? (reserved ? nil : own) else { continue }
                    names[item.id] = name
                    suffixed.append(item.id)
                }
                continue
            }
            switch camera {
            case .certain, .likely: break
            case .free:
                if let known {
                    names[item.id] = known
                    alreadyNamed[item.id] = known
                } else if let likely = forms.first(where: { state(item, $0) == .likely }) {
                    maybeThere[item.id] = likely
                }
            case .taken:
                // Without milliseconds, under its own suffixed name: what an
                // earlier Keep Both copied, when a file there is ours by
                // size and date. The second alone could be another camera's.
                if let known = known ?? forms.first(where: { state(item, $0) == .likely && owners?.copied.contains(item.claim($0)) == true }) {
                    names[item.id] = known
                    alreadyNamed[item.id] = known
                } else if let free = forms.first(where: { state(item, $0) == .free }) {
                    keepBoth[item.id] = free
                    if keepingBoth { names[item.id] = free }
                }
            }
        }
    }

    /// The items under every name they can have in a target: what it's read
    /// for.
    public static func candidates(_ items: [ExportPlan.Item]) -> [ExportPlan.Item] {
        items + items.flatMap { item in NameSuffix.forms(item.stem, item.captureTime).map(item.named) }
    }

    /// What's in the target under a name a photo can have.
    fileprivate enum State {
        /// Nothing.
        case free
        /// This photo, by its milliseconds or the clip's ID.
        case certain
        /// This photo as far as can be told.
        case likely
        /// Another photo, or something that can't be told.
        case taken
    }
}

private extension TargetOwners {
    func state(_ claim: String) -> ExportNaming.State {
        others.contains(claim) ? .taken : certain.contains(claim) ? .certain : own.contains(claim) ? .likely : .free
    }
}
