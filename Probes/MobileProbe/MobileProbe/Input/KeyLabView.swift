import SwiftUI
import UIKit

/// The key area: a UIKit view that holds first responder, the way the M1
/// viewer's canvas will. Arrows, Home/End, Esc and Space arrive as
/// `UIKeyCommand`s (arrows repeat, with priority over focus movement).
/// Letters, digits and punctuation (by physical HID key code, without ⌘ or
/// ⌃) are logged from `pressesBegan` and kept, like the real app would;
/// everything else goes up the responder chain. With "forward every key"
/// on, nothing is kept, so the menu bar and SwiftUI can show whether they'd
/// have received the key. Optionally, 1 and [ are also registered as key
/// commands, to see how a character-based command matches on other layouts.
struct KeyLabView: UIViewRepresentable {
    func makeUIView(context: Context) -> KeyLabUIView { KeyLabUIView() }
    func updateUIView(_ uiView: KeyLabUIView, context: Context) {}
}

final class KeyLabUIView: UIView {
    private let label = UILabel()
    /// Presses this view kept in `pressesBegan`; their end isn't passed on either.
    private var handled = Set<ObjectIdentifier>()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.systemBlue.withAlphaComponent(0.12)
        layer.cornerRadius = 12
        label.text = "Key area: tap here, then type"
        label.font = .preferredFont(forTextStyle: .callout)
        label.textColor = .secondaryLabel
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityIdentifier = "input.keyArea"
        accessibilityLabel = "Key area"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        // Programmatic focus on appear: the step-0 question is whether this
        // sticks with a hardware keyboard attached (SwiftUI's custom focus
        // doesn't, per Apple forum 857442).
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            InputLog.shared.add("focus", "key area asked for focus on appear")
            _ = self.becomeFirstResponder()
        }
    }

    @objc private func tapped() {
        InputLog.shared.add("focus", "key area asked for focus on tap")
        _ = becomeFirstResponder()
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        InputLog.shared.keyAreaFocused = isFirstResponder
        InputLog.shared.add("focus", "key area becomeFirstResponder → \(ok)")
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        InputLog.shared.keyAreaFocused = isFirstResponder
        InputLog.shared.add("focus", "key area resignFirstResponder → \(ok)")
        return ok
    }

    override var keyCommands: [UIKeyCommand]? {
        func command(_ input: String, _ flags: UIKeyModifierFlags = [], repeats: Bool) -> UIKeyCommand {
            let c = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(keyCommand(_:)))
            c.wantsPriorityOverSystemBehavior = true
            c.repeatBehavior = repeats ? .repeatable : .nonRepeatable
            return c
        }
        var list = [
            command(UIKeyCommand.inputRightArrow, repeats: true),
            command(UIKeyCommand.inputLeftArrow, repeats: true),
            command(UIKeyCommand.inputRightArrow, .alternate, repeats: true),
            command(UIKeyCommand.inputLeftArrow, .alternate, repeats: true),
            command(UIKeyCommand.inputHome, repeats: false),
            command(UIKeyCommand.inputEnd, repeats: false),
            command(UIKeyCommand.inputEscape, repeats: false),
            command(" ", repeats: false),
        ]
        if InputLog.shared.characterCommands {
            list += [command("1", repeats: false), command("1", .shift, repeats: false), command("[", repeats: false)]
        }
        return list
    }

    @objc private func keyCommand(_ c: UIKeyCommand) {
        InputLog.shared.add("UIKeyCommand", InputLog.describe(c))
        if c.input == UIKeyCommand.inputRightArrow || c.input == UIKeyCommand.inputLeftArrow, c.modifierFlags.isEmpty {
            InputLog.shared.arrowEvent(InputLog.name(c.input ?? "?"))
        }
    }

    /// Letters, digits and punctuation by physical key (HID usage page 7),
    /// and only without ⌘ or ⌃, so system and app shortcuts still go up.
    private static func isOurs(_ key: UIKey) -> Bool {
        if key.modifierFlags.contains(.command) || key.modifierFlags.contains(.control) { return false }
        let code = key.keyCode.rawValue
        return (0x04 ... 0x27).contains(code)   // a–z, 1–0
            || (0x2D ... 0x38).contains(code)   // - = [ ] \ # ; ' ` , . /
            || code == 0x64                     // the extra key left of Z on ISO keyboards
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for p in presses {
            guard let key = p.key else { rest.insert(p); continue }
            InputLog.shared.add("pressesBegan", InputLog.describe(key))
            if !InputLog.shared.forwardAll, Self.isOurs(key) {
                handled.insert(ObjectIdentifier(p))
            } else {
                rest.insert(p)
            }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    private func finish(_ presses: Set<UIPress>, _ what: String) -> Set<UIPress> {
        var rest = Set<UIPress>()
        for p in presses {
            if let key = p.key { InputLog.shared.add(what, InputLog.describe(key)) }
            if handled.remove(ObjectIdentifier(p)) == nil { rest.insert(p) }
        }
        return rest
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { !handled.contains(ObjectIdentifier($0)) }
        if !rest.isEmpty { super.pressesChanged(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = finish(presses, "pressesEnded")
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = finish(presses, "pressesCancelled")
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}
