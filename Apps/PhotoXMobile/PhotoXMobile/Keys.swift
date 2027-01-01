import PhotoXModel
import PhotoXSidecar
import UIKit

/// What a key or menu-bar item does in the viewer.
enum ViewerCommand: Equatable {
    case score(ScoreAction)
    /// Photos forward (positive) or back; ±10 stops at the ends.
    case step(Int)
    case first
    case last
    /// The next (1) or previous (-1) burst's first frame.
    case burst(Int)
    /// Keep this frame, reject the burst's other frames (G).
    case rejectRest
    case previousUnrated
    case nextUnrated
    case jump
    case grid
    case toggleDetails
    case toggleAFOverlay
    case toggleFilmstrip
    case toggleZen
    /// Space: Fit ↔ 100% on a photo, play or pause on a video clip.
    case toggleZoom
    /// Z: Fit ↔ 100% on both.
    case zoom
    /// Pictures forward (1) or back (-1) in a clip.
    case frame(Int)
    /// Seconds forward or back in a clip.
    case second(Int)
    case toggleSound
    case help

    /// Only moving (between photos, or in a clip) repeats while a key is
    /// held: a held 3 or R must never score a run of photos.
    var repeats: Bool {
        switch self {
        case .step, .frame, .second: true
        default: false
        }
    }

    /// Only for a video clip.
    static let clipCommands: [ViewerCommand] = [.frame(1), .frame(-1), .second(1), .second(-1), .toggleSound]

    /// Stars, Clear and Reject.
    static let ratingCommands: [ViewerCommand] = (1 ... 5).reversed().map { .score(.setRating(Rating($0)!)) }
        + [.score(.clearRating), .score(.rejectTap), .rejectRest]
    /// The colours and No Label.
    static let labelCommands: [ViewerCommand] = ColorLabel.allCases.map { .score(.setLabel($0)) } + [.score(.setLabel(nil))]

    /// Every command, in menu order.
    static let all: [ViewerCommand] = ratingCommands + labelCommands
        + [.step(1), .step(-1), .step(10), .step(-10), .first, .last, .burst(1), .burst(-1),
           .nextUnrated, .previousUnrated, .jump, .grid]
        + [.toggleDetails, .toggleAFOverlay, .toggleFilmstrip, .toggleZen, .toggleZoom, .zoom] + clipCommands + [.help]

    /// Stable name, carried by the menu-bar item.
    var id: String {
        switch self {
        case .score(.setRating(let r)): "rate\(r.stars)"
        case .score(.clearRating): "clearRating"
        case .score(.rejectTap): "reject"
        case .score(.setLabel(let c)): "label-\(c?.rawValue ?? "none")"
        case .score: "score"
        case .step(let n): "step\(n)"
        case .first: "first"
        case .last: "last"
        case .burst(let n): n > 0 ? "nextBurst" : "previousBurst"
        case .rejectRest: "rejectRest"
        case .previousUnrated: "previousUnrated"
        case .nextUnrated: "nextUnrated"
        case .jump: "jump"
        case .grid: "grid"
        case .toggleDetails: "details"
        case .toggleAFOverlay: "afOverlay"
        case .toggleFilmstrip: "filmstrip"
        case .toggleZen: "zen"
        case .toggleZoom: "zoom"
        case .zoom: "zoomOnly"
        case .frame(let n): "frame\(n)"
        case .second(let n): "second\(n)"
        case .toggleSound: "sound"
        case .help: "help"
        }
    }

    init?(id: String) {
        guard let c = Self.all.first(where: { $0.id == id }) else { return nil }
        self = c
    }

    var title: String {
        switch self {
        case .score(.setRating(let r)): r.stars == 1 ? "1 Star" : "\(r.stars) Stars"
        case .score(.clearRating): "Clear Rating"
        case .score(.rejectTap): "Reject"
        case .score(.setLabel(let c)): c.map(SidecarFields.labelName) ?? "No Label"
        case .score: ""
        case .step(1): "Next Photo"
        case .step(-1): "Previous Photo"
        case .step(let n): n > 0 ? "Forward \(n)" : "Back \(-n)"
        case .first: "First Photo"
        case .last: "Last Photo"
        case .burst(let n): n > 0 ? "Next Burst" : "Previous Burst"
        case .rejectRest: "Reject Rest of Burst"
        case .previousUnrated: "Previous Unrated"
        case .nextUnrated: "Next Unrated"
        case .jump: "Go to Photo…"
        case .grid: "Back to Grid"
        case .toggleDetails: "Details"
        case .toggleAFOverlay: "AF Overlay"
        case .toggleFilmstrip: "Filmstrip"
        case .toggleZen: "Zen"
        case .toggleZoom: "Fit / 100%, or Play Video"
        case .zoom: "Fit / 100%"
        case .frame(let n): n > 0 ? "Next Frame" : "Previous Frame"
        case .second(let n): n > 0 ? "Forward 1 Second" : "Back 1 Second"
        case .toggleSound: "Sound"
        case .help: "Keyboard Shortcuts"
        }
    }

    /// The key as the help screen shows it.
    var keyLabel: String {
        switch self {
        case .score(.setRating(let r)): "\(r.stars)"
        case .score(.clearRating): "0"
        case .score(.rejectTap): "R"
        case .score(.setLabel(let c)): "⇧" + (c.flatMap { ColorLabel.allCases.firstIndex(of: $0) }.map { "\($0 + 1)" } ?? "0")
        case .score: ""
        case .step(1): "→"
        case .step(-1): "←"
        case .step(let n): n > 0 ? "⌥→" : "⌥←"
        case .first: "Home"
        case .last: "End"
        case .burst(let n): n > 0 ? "⌘→" : "⌘←"
        case .rejectRest: "G"
        case .previousUnrated: "["
        case .nextUnrated: "]"
        case .jump: "J"
        case .grid: "Esc"
        case .toggleDetails: "I"
        case .toggleAFOverlay: "A"
        case .toggleFilmstrip: "T"
        case .toggleZen: "H"
        case .toggleZoom: "Space"
        case .zoom: "Z"
        case .frame(let n): n > 0 ? "." : ","
        case .second(let n): n > 0 ? "⇧→" : "⇧←"
        case .toggleSound: "M"
        case .help: "?"
        }
    }
}

/// A key press as the key map sees it: the key's position (HID usage),
/// what it types on the current layout, and the modifiers held.
struct KeyPress: Equatable {
    struct Modifiers: OptionSet, Hashable {
        let rawValue: Int
        static let shift = Modifiers(rawValue: 1)
        static let option = Modifiers(rawValue: 2)
        static let command = Modifiers(rawValue: 4)
        static let control = Modifiers(rawValue: 8)
    }

    /// HID usage (page 7), e.g. 0x15 for the key US keyboards label R.
    var code: Int
    /// What the key types with its modifiers (⇧/ types "?").
    var characters: String
    /// What it types without them.
    var base: String
    var modifiers: Modifiers = []

    init(code: Int, characters: String, base: String? = nil, modifiers: Modifiers = []) {
        self.code = code
        self.characters = characters
        self.base = base ?? characters
        self.modifiers = modifiers
    }

    @MainActor init(_ key: UIKey) {
        var m: Modifiers = []
        // Caps lock and the keypad flag are ignored; they'd break exact matches.
        if key.modifierFlags.contains(.shift) { m.insert(.shift) }
        if key.modifierFlags.contains(.alternate) { m.insert(.option) }
        if key.modifierFlags.contains(.command) { m.insert(.command) }
        if key.modifierFlags.contains(.control) { m.insert(.control) }
        self.init(code: key.keyCode.rawValue, characters: key.characters, base: key.charactersIgnoringModifiers, modifiers: m)
    }
}

/// The viewer's keys, by the Mac's map with mobile's no-toggle rules
/// (decisions: 1–5 set stars, 0 clears, R rejects, ⇧1–5 set a label, ⇧0
/// removes it). Digits match by position, so ⇧3 is green on any layout
/// (AZERTY types digits with ⇧, so there 3 is the key labelled 3).
/// Letters match by what they type, or by position when that isn't a
/// Latin letter (a Russian layout's R key types "к").
enum KeyMap {
    enum HID {
        static let a = 0x04, g = 0x0A, h = 0x0B, i = 0x0C, j = 0x0D, m = 0x10, r = 0x15, t = 0x17, z = 0x1D
        static let comma = 0x36, period = 0x37
        /// 1…9 are 0x1E…0x26; 0 is 0x27.
        static let one = 0x1E, zero = 0x27
        static let escape = 0x29, space = 0x2C
        static let openBracket = 0x2F, closeBracket = 0x30, slash = 0x38
        static let home = 0x4A, end = 0x4D, right = 0x4F, left = 0x50
        /// Keypad 1…9 are 0x59…0x61; keypad 0 is 0x62.
        static let keypadOne = 0x59, keypadZero = 0x62
    }

    static func command(for key: KeyPress) -> ViewerCommand? {
        let m = key.modifiers
        // ⌘← / ⌘→: bursts, as on the Mac.
        if m == [.command], key.code == HID.right { return .burst(1) }
        if m == [.command], key.code == HID.left { return .burst(-1) }
        // Otherwise ⌘ and ⌃ belong to the system and the menus.
        guard !m.contains(.command), !m.contains(.control) else { return nil }
        switch key.code {
        case HID.right: return m == [] ? .step(1) : m == [.option] ? .step(10) : m == [.shift] ? .second(1) : nil
        case HID.left: return m == [] ? .step(-1) : m == [.option] ? .step(-10) : m == [.shift] ? .second(-1) : nil
        case HID.home: return m == [] ? .first : nil
        case HID.end: return m == [] ? .last : nil
        case HID.escape: return m == [] ? .grid : nil
        case HID.space: return m == [] ? .toggleZoom : nil
        default: break
        }
        guard !m.contains(.option) else { return nil }
        if let d = digit(key.code) {
            if m.contains(.shift) { return .score(.setLabel(d == 0 ? nil : ColorLabel.allCases[d - 1])) }
            return .score(d == 0 ? .clearRating : .setRating(Rating(d)!))
        }
        if let d = keypadDigit(key.code), m == [] {
            return .score(d == 0 ? .clearRating : .setRating(Rating(d)!))
        }
        // "?" wherever the layout has it (⇧/ on US keyboards).
        if key.characters == "?" { return .help }
        switch character(key) {
        case "r": return .score(.rejectTap)
        case "g": return .rejectRest
        case "i": return .toggleDetails
        case "a": return .toggleAFOverlay
        case "t": return .toggleFilmstrip
        case "h": return .toggleZen
        case "j": return .jump
        case "z": return .zoom
        case "m": return .toggleSound
        case "," where m == []: return .frame(-1)
        case "." where m == []: return .frame(1)
        case "[" where m == []: return .previousUnrated
        case "]" where m == []: return .nextUnrated
        default: return nil
        }
    }

    /// 0…5 on the number row, by position.
    private static func digit(_ code: Int) -> Int? {
        if code == HID.zero { return 0 }
        let d = code - HID.one + 1
        return (1 ... 5).contains(d) ? d : nil
    }

    private static func keypadDigit(_ code: Int) -> Int? {
        if code == HID.keypadZero { return 0 }
        let d = code - HID.keypadOne + 1
        return (1 ... 5).contains(d) ? d : nil
    }

    /// The key's letter or bracket: what it types when that's ASCII, else
    /// the US key at its position.
    private static func character(_ key: KeyPress) -> String? {
        let typed = key.base.lowercased()
        if typed.count == 1, typed.unicodeScalars.allSatisfy(\.isASCII) { return typed }
        return [HID.r: "r", HID.g: "g", HID.h: "h", HID.i: "i", HID.a: "a", HID.t: "t", HID.j: "j", HID.z: "z", HID.m: "m",
                HID.openBracket: "[", HID.closeBracket: "]", HID.comma: ",", HID.period: "."][key.code]
    }
}

/// The viewer's key commands: one per key that keeps its meaning on every
/// layout, with repeat set explicitly (only moving between photos repeats).
/// They live on the viewer's key responder; keys a layout types
/// differently reach it through `pressesBegan` and `KeyMap` instead.
@MainActor
enum ViewerKeyCommands {
    /// The selector every viewer key command sends.
    static let action = #selector(KeyResponderView.photoXCommand(_:))

    static let all: [UIKeyCommand] = ViewerCommand.all.compactMap { command($0) }

    static func command(_ command: ViewerCommand) -> UIKeyCommand? {
        guard let (input, modifiers) = shortcut(command) else { return nil }
        let key = UIKeyCommand(title: command.title, action: action, input: input, modifierFlags: modifiers,
                               propertyList: command.id, discoverabilityTitle: command.title)
        key.repeatBehavior = command.repeats ? .repeatable : .nonRepeatable
        // KeyMap decides other layouts; UIKit mustn't remap these (or swap
        // ← and → in a right-to-left language) behind its back.
        key.allowsAutomaticLocalization = false
        key.allowsAutomaticMirroring = false
        // Arrows stay ours over focus movement and Esc over the system's
        // own use of it; letters and digits yield to a text field (they
        // never reach one here anyway).
        switch command {
        case .step, .second, .grid: key.wantsPriorityOverSystemBehavior = true
        default: break
        }
        return key
    }

    /// Whether a key command matches this key exactly.
    static func owns(_ key: UIKey) -> Bool {
        guard let command = KeyMap.command(for: KeyPress(key)), let (input, modifiers) = shortcut(command) else { return false }
        let held = key.modifierFlags.intersection([.shift, .alternate, .command, .control])
        return held == modifiers && key.charactersIgnoringModifiers.lowercased() == input.lowercased()
    }

    static func shortcut(_ command: ViewerCommand) -> (String, UIKeyModifierFlags)? {
        switch command {
        case .score(.setRating(let r)): ("\(r.stars)", [])
        case .score(.clearRating): ("0", [])
        case .score(.rejectTap): ("r", [])
        case .score(.setLabel(let c)):
            (c.flatMap { ColorLabel.allCases.firstIndex(of: $0) }.map { "\($0 + 1)" } ?? "0", .shift)
        case .score: nil
        case .step(let n):
            (n > 0 ? UIKeyCommand.inputRightArrow : UIKeyCommand.inputLeftArrow, abs(n) > 1 ? .alternate : [])
        case .first: (UIKeyCommand.inputHome, [])
        case .last: (UIKeyCommand.inputEnd, [])
        case .burst(let n): (n > 0 ? UIKeyCommand.inputRightArrow : UIKeyCommand.inputLeftArrow, .command)
        case .rejectRest: ("g", [])
        case .previousUnrated: ("[", [])
        case .nextUnrated: ("]", [])
        case .jump: ("j", [])
        case .grid: (UIKeyCommand.inputEscape, [])
        case .toggleDetails: ("i", [])
        case .toggleAFOverlay: ("a", [])
        case .toggleFilmstrip: ("t", [])
        case .toggleZen: ("h", [])
        case .toggleZoom: (" ", [])
        case .zoom: ("z", [])
        case .frame(let n): (n > 0 ? "." : ",", [])
        case .second(let n): (n > 0 ? UIKeyCommand.inputRightArrow : UIKeyCommand.inputLeftArrow, .shift)
        case .toggleSound: ("m", [])
        // "?" is ⇧/ on some layouts and its own key on others: KeyMap.
        case .help: nil
        }
    }
}
