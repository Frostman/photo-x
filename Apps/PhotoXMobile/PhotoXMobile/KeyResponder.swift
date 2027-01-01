import SwiftUI
import UIKit

/// The viewer's keyboard: an invisible UIKit view that stays first
/// responder for as long as the viewer shows (SwiftUI focus can't be set
/// programmatically with a hardware keyboard on iPadOS 27). Its key
/// commands own the keys that mean the same on every layout; other keys
/// (another layout's letters) reach `pressesBegan` and `KeyMap`. The menu
/// bar's viewer items call it too (`runFromMenu`).
struct ViewerKeys: UIViewRepresentable {
    /// Changes whenever the viewer may have lost the keyboard (a sheet or
    /// alert closed, a value list was used, the photo changed): the view
    /// takes first responder back.
    var token: String
    var perform: (ViewerCommand) -> Void
    var isEnabled: (ViewerCommand) -> Bool
    /// Checkmark state for toggles; nil for plain commands.
    var isOn: (ViewerCommand) -> Bool?
    /// Hands the view to the menu bar's items.
    var onMake: (KeyResponderView) -> Void = { _ in }

    func makeUIView(context: Context) -> KeyResponderView {
        let view = KeyResponderView()
        view.isAccessibilityElement = false
        onMake(view)
        return view
    }

    func updateUIView(_ view: KeyResponderView, context: Context) {
        view.perform = perform
        view.isEnabled = isEnabled
        view.isOn = isOn
        if view.token != token {
            view.token = token
            view.reclaim()
        }
    }

    static func dismantleUIView(_ view: KeyResponderView, coordinator: ()) {
        view.leaving = true
        _ = view.resignFirstResponder()
    }
}

final class KeyResponderView: UIView {
    var token = ""
    var perform: (ViewerCommand) -> Void = { _ in }
    var isEnabled: (ViewerCommand) -> Bool = { _ in false }
    var isOn: (ViewerCommand) -> Bool? = { _ in nil }
    /// Presses `pressesBegan` handled, so their later phases aren't passed on.
    private var handled: Set<UIPress> = []

    override var canBecomeFirstResponder: Bool { true }

    #if DEBUG
    /// The last press `pressesBegan` saw (test snapshot).
    static var lastPress: String?
    /// Commands run by key commands, by `pressesBegan`, and on key-up for a
    /// press its key command didn't take.
    static var commandRuns = 0
    static var pressRuns = 0
    static var fallbacks = 0
    #endif

    /// Never takes touches: they go to the photo and controls above it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            NotificationCenter.default.addObserver(self, selector: #selector(sceneActivated),
                                                   name: UIScene.didActivateNotification, object: nil)
            reclaim()
        } else {
            NotificationCenter.default.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
        }
    }

    @objc private func sceneActivated() { reclaim() }

    /// True when nothing (sheet, alert) is presented over the viewer.
    var isFrontmost: Bool {
        guard let window, var top = window.rootViewController else { return false }
        while let presented = top.presentedViewController { top = presented }
        return isDescendant(of: top.view)
    }

    /// Takes first responder back once the viewer is frontmost again (a
    /// closing sheet stays presented until its animation ends). Keeps trying
    /// while the view is in a window: whatever took the keyboard (a sheet,
    /// an alert, a menu), the viewer gets it back once that's gone.
    func reclaim() {
        guard !reclaiming else { return }
        reclaiming = true
        tryReclaim()
    }

    private var reclaiming = false

    private func tryReclaim() {
        guard window != nil, !leaving, !isFirstResponder else {
            reclaiming = false
            return
        }
        // UIKit can refuse mid-transition, so check it took.
        if isFrontmost, becomeFirstResponder() {
            reclaiming = false
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.tryReclaim() }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, !leaving { DispatchQueue.main.async { [weak self] in self?.reclaim() } }
        return resigned
    }

    /// Set when the viewer closes, so it doesn't take the keyboard back.
    var leaving = false

    // MARK: Key commands

    /// The keys that keep one meaning on every layout (and the arrows,
    /// which must repeat), as UIKit key commands with repeat set.
    override var keyCommands: [UIKeyCommand]? {
        guard isFrontmost else { return [] }
        return ViewerKeyCommands.all
    }

    @objc func photoXCommand(_ sender: UICommand) {
        guard let id = sender.propertyList as? String, let command = ViewerCommand(id: id) else { return }
        run(command, fromCommand: true)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == ViewerKeyCommands.action {
            guard isFrontmost, let id = (sender as? UICommand)?.propertyList as? String,
                  let command = ViewerCommand(id: id) else { return false }
            return isEnabled(command)
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        guard command.action == ViewerKeyCommands.action, let id = command.propertyList as? String,
              let viewer = ViewerCommand(id: id), let on = isOn(viewer) else { return }
        command.state = on ? .on : .off
    }

    /// A menu-bar item: runs `command` when the viewer is frontmost.
    func runFromMenu(_ command: ViewerCommand) {
        guard isFrontmost, isEnabled(command) else { return }
        perform(command)
    }

    // MARK: Presses

    /// Presses a key command should take, with what `KeyMap` would do if it
    /// doesn't: run once on key-up.
    private var waiting: [UIPress: ViewerCommand] = [:]
    /// Key-command runs so far, to tell whether a waiting press was taken.
    private var commandRunCount = 0
    private var commandRunsAtPress: [UIPress: Int] = [:]

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = Set<UIPress>()
        for press in presses {
            #if DEBUG
            if let key = press.key {
                Self.lastPress = "\(key.keyCode.rawValue) \(key.characters.debugDescription) \(key.modifierFlags.rawValue)"
            }
            #endif
            guard let key = press.key, isFrontmost, let command = KeyMap.command(for: KeyPress(key)), isEnabled(command) else {
                rest.insert(press)
                continue
            }
            if ViewerKeyCommands.owns(key) {
                // Up the chain to its key command (which repeats when it should).
                waiting[press] = command
                commandRunsAtPress[press] = commandRunCount
                rest.insert(press)
            } else {
                handled.insert(press)
                run(command, fromCommand: false)
            }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            if let command = waiting.removeValue(forKey: press), let before = commandRunsAtPress.removeValue(forKey: press),
               commandRunCount == before, isFrontmost, isEnabled(command) {
                // Its key command didn't take it: act once, on key-up.
                #if DEBUG
                Self.fallbacks += 1
                #endif
                run(command, fromCommand: false)
            }
        }
        let rest = presses.subtracting(handled)
        handled.subtract(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            waiting[press] = nil
            commandRunsAtPress[press] = nil
        }
        let rest = presses.subtracting(handled)
        handled.subtract(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.subtracting(handled)
        if !rest.isEmpty { super.pressesChanged(rest, with: event) }
    }

    private func run(_ command: ViewerCommand, fromCommand: Bool) {
        if fromCommand { commandRunCount += 1 }
        #if DEBUG
        if fromCommand { Self.commandRuns += 1 } else { Self.pressRuns += 1 }
        #endif
        perform(command)
    }
}

/// Every viewer key (`?`). The menu bar lists the commands too, but it's
/// often hidden on iPadOS.
struct KeyboardHelp: View {
    @Environment(\.dismiss) private var dismiss

    private static let sections: [(String, [ViewerCommand])] = [
        ("Rating", ViewerCommand.ratingCommands),
        ("Label", ViewerCommand.labelCommands),
        ("Go", [.step(1), .step(-1), .step(10), .step(-10), .first, .last, .nextUnrated, .previousUnrated, .jump, .grid]),
        ("View", [.toggleDetails, .toggleAFOverlay, .toggleFilmstrip, .toggleZen, .toggleZoom, .zoom, .help]),
        ("Video", ViewerCommand.clipCommands),
    ]

    var body: some View {
        NavigationStack {
            List {
                ForEach(Self.sections, id: \.0) { section in
                    Section(section.0) {
                        ForEach(section.1, id: \.id) { command in
                            LabeledContent(command.title) {
                                Text(command.keyLabel).font(.body.monospaced())
                            }
                            .accessibilityIdentifier("help.\(command.id)")
                        }
                    }
                }
                Section {
                    Text("1–5 set the stars and ⇧1–5 the label, also when the photo already has them; 0 and ⇧0 remove them. Only the arrows repeat when held.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Keyboard Shortcuts")
            .toolbar { ToolbarItem(placement: .confirmationAction) { SheetBarButton(title: "Done", systemImage: "checkmark") { dismiss() } } }
        }
    }
}

/// The viewer's commands in the iPad menu bar (Photo, Go, View, Help).
/// The items carry no shortcuts: each key has one owner, the viewer's key
/// responder, which the items call. Outside the viewer only Zen
/// works (the others aren't dimmed: whether a menu's enabled state follows
/// the model is unverified, and a stuck-disabled menu would be worse).
struct ViewerMenuCommands: Commands {
    /// The front window's model (nil: no PhotoX window in front).
    @FocusedValue(\.windowModel) private var model

    var body: some Commands {
        CommandMenu("Photo") {
            items(ViewerCommand.ratingCommands)
            Divider()
            items(ViewerCommand.labelCommands)
        }
        CommandMenu("Go") {
            items([.step(1), .step(-1), .step(10), .step(-10)])
            Divider()
            items([.first, .last, .burst(1), .burst(-1), .nextUnrated, .previousUnrated, .jump])
            Divider()
            items([.grid])
        }
        CommandGroup(before: .toolbar) {
            items([.toggleDetails, .toggleAFOverlay, .toggleFilmstrip, .toggleZen, .toggleZoom, .zoom])
            Divider()
            items(ViewerCommand.clipCommands)
        }
        CommandGroup(replacing: .help) {
            items([.help])
        }
    }

    private func items(_ commands: [ViewerCommand]) -> some View {
        ForEach(commands, id: \.id) { command in
            if let on = isOn(command) {
                Toggle(title(command), isOn: Binding(get: { on }, set: { _ in run(command) }))
            } else {
                Button(title(command)) { run(command) }
            }
        }
    }

    /// Zen works from the grid too.
    private func run(_ command: ViewerCommand) {
        if command == .toggleZen, let model, model.viewer == nil {
            model.toggleZen()
        } else {
            model?.viewerKeys?.runFromMenu(command)
        }
    }

    /// The title with its key, since the items can't show the shortcut
    /// without also owning it.
    private func title(_ command: ViewerCommand) -> String {
        "\(command.title)    \(command.keyLabel)"
    }

    private func isOn(_ command: ViewerCommand) -> Bool? {
        switch command {
        case .toggleDetails: model?.detailsOpen ?? false
        case .toggleAFOverlay: model?.settings.showAFOverlay ?? false
        case .toggleFilmstrip: model?.settings.showFilmstrip ?? false
        case .toggleZen: model?.zen ?? false
        default: nil
        }
    }
}
