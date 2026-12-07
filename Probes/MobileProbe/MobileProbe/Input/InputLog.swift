import Foundation
import GameController
import Observation
import QuartzCore
import UIKit

/// Step 0 of the mobile M1 plan: every key and pointer event the input
/// checks see, with the path that delivered it (UIKit key command, raw
/// presses, SwiftUI, menu bar, gestures). The owner copies the log into a
/// message, so the M1 input design rests on what iPadOS 27 actually does.
/// Nothing here touches a folder or a drive.
@MainActor @Observable
final class InputLog {
    static let shared = InputLog()

    struct Row: Identifiable {
        let id = UUID()
        let seconds: Double
        let path: String
        let text: String
    }

    /// Paths that mean "a key arrived" (focus, sheet and marker rows don't count).
    static let keyPaths: Set<String> = ["UIKeyCommand", "pressesBegan", "menu bar", "SwiftUI onKeyPress", "SwiftUI .keyboardShortcut"]

    private(set) var rows: [Row] = []
    /// Live line for the key area: does it hold first responder right now.
    var keyAreaFocused = false
    /// Key area passes every key up the chain instead of keeping letters and digits.
    var forwardAll = false { didSet { add("setting", "key area forwards every key → \(forwardAll)") } }
    /// Key area also registers 1, ⇧1 and [ as key commands.
    var characterCommands = false { didSet { add("setting", "key commands for 1, ⇧1, [ → \(characterCommands)") } }
    /// Last finished hold of an arrow key.
    private(set) var repeatSummary = "Hold → or ← for a few seconds."
    /// Where the pointer is over the trackpad area (live, not logged).
    var pointer = "—"
    private(set) var keyEvents = 0
    private(set) var lastKey = "none yet"

    private let start = CACurrentMediaTime()
    private var holdKey: String?
    private var holdTimes: [Double] = []
    private var observer: NSObjectProtocol?

    private var now: Double { CACurrentMediaTime() - start }

    private init() {
        // Layout switches (Globe key) show up in the log between key rows.
        observer = NotificationCenter.default.addObserver(forName: UITextInputMode.currentInputModeDidChangeNotification,
                                                          object: nil, queue: .main) { note in
            let mode = (note.object as? UITextInputMode)?.primaryLanguage ?? "unknown"
            MainActor.assumeIsolated { InputLog.shared.add("layout", "input mode changed → \(mode)") }
        }
        _ = GCKeyboard.coalesced
    }

    func add(_ path: String, _ text: String) {
        rows.append(Row(seconds: now, path: path, text: text))
        if rows.count > 600 { rows.removeFirst(rows.count - 600) }
        if Self.keyPaths.contains(path) {
            keyEvents += 1
            lastKey = "\(path): \(text)"
        }
    }

    /// Called for every arrow key command. Events less than 1.5 s apart
    /// with the same key count as one hold. Reports the delay before repeat
    /// starts (first gap) and the steady rate after it, separately.
    func arrowEvent(_ key: String) {
        let t = now
        if key == holdKey, let last = holdTimes.last, t - last < 1.5 {
            holdTimes.append(t)
            repeatSummary = Self.summary(key, holdTimes)
        } else {
            if holdTimes.count > 2 { add("repeat", repeatSummary) }
            holdKey = key
            holdTimes = [t]
            repeatSummary = "\(key) pressed (hold it to measure repeat)"
        }
    }

    static func summary(_ key: String, _ times: [Double]) -> String {
        guard times.count >= 2 else { return "\(key) pressed" }
        let firstGap = times[1] - times[0]
        guard times.count >= 3 else { return String(format: "%@: delay before repeat %.2f s", key, firstGap) }
        let steady = Double(times.count - 2) / (times.last! - times[1])
        return String(format: "%@ held %.1f s: delay before repeat %.2f s, then %.1f events/s (%d events)",
                      key, times.last! - times[0], firstGap, steady, times.count)
    }

    func clear() {
        rows.removeAll()
        holdKey = nil
        holdTimes = []
        keyEvents = 0
        lastKey = "none yet"
        repeatSummary = "Hold → or ← for a few seconds."
    }

    /// Plain text for Copy / Share.
    var text: String {
        if holdTimes.count > 2 { add("repeat", repeatSummary); holdTimes = [] }
        var out = ["PhotoX Probe input checks · \(DeviceInfo.modelIdentifier) · \(DeviceInfo.osVersion) · \(DeviceInfo.appVersion)"]
        let layouts = UITextInputMode.activeInputModes.compactMap(\.primaryLanguage).joined(separator: ", ")
        out.append("Input languages enabled: \(layouts.isEmpty ? "?" : layouts) · hardware keyboard seen: \(GCKeyboard.coalesced != nil ? "yes" : "no/unknown")")
        out.append("Key area has focus now: \(keyAreaFocused) · forwards every key: \(forwardAll) · character key commands: \(characterCommands)")
        out.append("Arrow repeat: \(repeatSummary)")
        for r in rows {
            out.append(String(format: "%7.3f  %@  %@", r.seconds, r.path, r.text))
        }
        return out.joined(separator: "\n")
    }

    /// "keyCode 0x1E · '1' / ignoring modifiers '1' · ⇧"
    static func describe(_ key: UIKey) -> String {
        "keyCode 0x\(String(key.keyCode.rawValue, radix: 16, uppercase: true)) · '\(printable(key.characters))' / ignoring modifiers '\(printable(key.charactersIgnoringModifiers))'\(flags(key.modifierFlags))"
    }

    static func describe(_ command: UIKeyCommand) -> String {
        "\(name(command.input ?? "?"))\(flags(command.modifierFlags))"
    }

    static func flags(_ f: UIKeyModifierFlags) -> String {
        var s: [String] = []
        if f.contains(.command) { s.append("⌘") }
        if f.contains(.shift) { s.append("⇧") }
        if f.contains(.alternate) { s.append("⌥") }
        if f.contains(.control) { s.append("⌃") }
        if f.contains(.alphaShift) { s.append("⇪") }
        if f.contains(.numericPad) { s.append("numpad") }
        return s.isEmpty ? "" : " · " + s.joined(separator: " ")
    }

    static func name(_ input: String) -> String {
        switch input {
        case UIKeyCommand.inputRightArrow: "→"
        case UIKeyCommand.inputLeftArrow: "←"
        case UIKeyCommand.inputUpArrow: "↑"
        case UIKeyCommand.inputDownArrow: "↓"
        case UIKeyCommand.inputHome: "Home"
        case UIKeyCommand.inputEnd: "End"
        case UIKeyCommand.inputEscape: "Esc"
        case " ": "Space"
        default: input
        }
    }

    /// Control characters and private-use code points as U+XXXX, so the log
    /// shows exactly what UIKit reported (arrows may come as names or codes).
    static func printable(_ s: String) -> String {
        s.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F || (0xE000 ... 0xF8FF).contains($0.value) ? String(format: "U+%04X", $0.value) : String($0) }.joined()
    }
}
