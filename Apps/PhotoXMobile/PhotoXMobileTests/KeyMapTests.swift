import PhotoXModel
import Testing
import UIKit
@testable import PhotoXMobile

/// The viewer's key map on US, AZERTY, QWERTZ and Russian layouts: each
/// case is a key's position (HID usage), what it types and the modifiers.
@MainActor
struct KeyMapTests {
    typealias H = KeyMap.HID

    private func command(_ code: Int, _ typed: String, base: String? = nil, _ modifiers: KeyPress.Modifiers = []) -> ViewerCommand? {
        KeyMap.command(for: KeyPress(code: code, characters: typed, base: base, modifiers: modifiers))
    }

    @Test func digitsSetStarsAndClear() {
        for d in 1 ... 5 {
            #expect(command(H.one + d - 1, "\(d)") == .score(.setRating(Rating(d)!)))
        }
        #expect(command(H.zero, "0") == .score(.clearRating))
        // 6–9 do nothing.
        #expect(command(H.one + 5, "6") == nil)
    }

    @Test func shiftedDigitsSetLabelsByPosition() {
        // US: ⇧3 types "#".
        #expect(command(H.one + 2, "#", base: "3", .shift) == .score(.setLabel(.green)))
        #expect(command(H.one, "!", base: "1", .shift) == .score(.setLabel(.red)))
        #expect(command(H.one + 4, "%", base: "5", .shift) == .score(.setLabel(.purple)))
        #expect(command(H.zero, ")", base: "0", .shift) == .score(.setLabel(nil)))
        // AZERTY: unshifted the row types & é " ' ( and ⇧ types the digit.
        #expect(command(H.one + 2, "\"") == .score(.setRating(Rating(3)!)))
        #expect(command(H.one + 2, "3", base: "\"", .shift) == .score(.setLabel(.green)))
    }

    @Test func keypadDigitsRate() {
        #expect(command(H.keypadOne + 3, "4") == .score(.setRating(Rating(4)!)))
        #expect(command(H.keypadZero, "0") == .score(.clearRating))
    }

    @Test func lettersByWhatTheyTypeElseByPosition() {
        #expect(command(H.r, "r") == .score(.rejectTap))
        #expect(command(H.r, "R", base: "r", .shift) == .score(.rejectTap))
        #expect(command(H.i, "i") == .toggleDetails)
        #expect(command(H.a, "a") == .toggleAFOverlay)
        #expect(command(H.j, "j") == .jump)
        // AZERTY: the US A key types "q" (nothing), the US Q key types "a".
        #expect(command(H.a, "q") == nil)
        #expect(command(0x14, "a") == .toggleAFOverlay)
        // QWERTZ: R, I, A and J are where US has them.
        #expect(command(H.r, "r") == .score(.rejectTap))
        // Russian: the keys type Cyrillic, so their position counts.
        #expect(command(H.r, "к") == .score(.rejectTap))
        #expect(command(H.i, "ш") == .toggleDetails)
        #expect(command(H.a, "ф") == .toggleAFOverlay)
        #expect(command(H.t, "t") == .toggleFilmstrip)
        #expect(command(H.t, "е") == .toggleFilmstrip)
        #expect(command(H.j, "о") == .jump)
    }

    @Test func bracketsMoveBetweenUnratedPhotos() {
        #expect(command(H.openBracket, "[") == .previousUnrated)
        #expect(command(H.closeBracket, "]") == .nextUnrated)
        // Russian types х and ъ there; QWERTZ ü and +: ü isn't ASCII, + is.
        #expect(command(H.openBracket, "х") == .previousUnrated)
        #expect(command(H.closeBracket, "ъ") == .nextUnrated)
        #expect(command(H.openBracket, "ü") == .previousUnrated)
        #expect(command(H.closeBracket, "+") == nil)
        // ⇧[ types "{": not a bracket command.
        #expect(command(H.openBracket, "{", base: "[", .shift) == nil)
    }

    @Test func navigationAndViewKeys() {
        #expect(command(H.right, "UIKeyInputRightArrow") == .step(1))
        #expect(command(H.left, "UIKeyInputLeftArrow") == .step(-1))
        #expect(command(H.right, "UIKeyInputRightArrow", .option) == .step(10))
        #expect(command(H.left, "UIKeyInputLeftArrow", .option) == .step(-10))
        #expect(command(H.right, "UIKeyInputRightArrow", .shift) == .second(1))
        #expect(command(H.left, "UIKeyInputLeftArrow", .shift) == .second(-1))
        #expect(command(H.comma, ",") == .frame(-1) && command(H.period, ".") == .frame(1))
        #expect(command(H.comma, "<", base: ",", .shift) == nil)
        #expect(command(H.z, "z") == .zoom && command(H.m, "m") == .toggleSound && command(H.m, "ь") == .toggleSound)
        #expect(command(H.home, "UIKeyInputHome") == .first)
        #expect(command(H.end, "UIKeyInputEnd") == .last)
        #expect(command(H.escape, "UIKeyInputEscape") == .grid)
        #expect(command(H.space, " ") == .toggleZoom)
        // US ⇧/ and a layout's own "?" key.
        #expect(command(H.slash, "?", base: "/", .shift) == .help)
        #expect(command(0x10, "?", base: ",", .shift) == .help)
        // QWERTZ ⇧ on that key types "_": not help.
        #expect(command(H.slash, "_", base: "-", .shift) == nil)
    }

    @Test func commandAndControlBelongToTheSystem() {
        #expect(command(H.one + 2, "3", .command) == nil)
        #expect(command(H.r, "r", .control) == nil)
        #expect(command(H.right, "UIKeyInputRightArrow", [.command, .shift]) == nil)
        #expect(command(H.right, "UIKeyInputRightArrow", .control) == nil)
        #expect(command(H.r, "®", base: "r", .option) == nil)
        #expect(command(H.one + 2, "£", base: "3", .option) == nil)
    }

    @Test func commandArrowsMoveBetweenBursts() {
        #expect(command(H.right, "UIKeyInputRightArrow", .command) == .burst(1))
        #expect(command(H.left, "UIKeyInputLeftArrow", .command) == .burst(-1))
    }

    /// A held 3 or R must never score a run of photos: only moving repeats.
    @Test func onlyMovingRepeats() {
        for c in ViewerCommand.all {
            switch c {
            case .step, .frame, .second: #expect(c.repeats)
            default: #expect(!c.repeats, "\(c.id)")
            }
        }
        for key in ViewerKeyCommands.all {
            let c = ViewerCommand(id: key.propertyList as? String ?? "")
            #expect(c != nil)
            #expect(key.repeatBehavior == (c?.repeats == true ? .repeatable : .nonRepeatable), "\(key.title)")
        }
    }

    /// Each key command's key maps to the same command, so the key command
    /// and `KeyMap` never disagree.
    @Test func keyCommandsAgreeWithTheKeyMap() {
        let positions: [String: Int] = ["1": H.one, "2": H.one + 1, "3": H.one + 2, "4": H.one + 3, "5": H.one + 4,
                                        "0": H.zero, "r": H.r, "g": H.g, "i": H.i, "a": H.a, "t": H.t, "h": H.h, "j": H.j, "[": H.openBracket,
                                        "]": H.closeBracket, " ": H.space,
                                        "z": H.z, "m": H.m, ",": H.comma, ".": H.period,
                                        UIKeyCommand.inputRightArrow: H.right, UIKeyCommand.inputLeftArrow: H.left,
                                        UIKeyCommand.inputHome: H.home, UIKeyCommand.inputEnd: H.end,
                                        UIKeyCommand.inputEscape: H.escape]
        for c in ViewerCommand.all {
            guard let (input, flags) = ViewerKeyCommands.shortcut(c) else {
                #expect(c == .help, "only ? has no key command")
                continue
            }
            var m: KeyPress.Modifiers = []
            if flags.contains(.shift) { m.insert(.shift) }
            if flags.contains(.alternate) { m.insert(.option) }
            if flags.contains(.command) { m.insert(.command) }
            guard let code = positions[input] else {
                Issue.record("no position for \(input)")
                continue
            }
            #expect(command(code, input, m) == c, "\(c.id)")
        }
    }

    @Test func idsRoundTripAndAreUnique() {
        let ids = ViewerCommand.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        for c in ViewerCommand.all { #expect(ViewerCommand(id: c.id) == c) }
        #expect(ViewerCommand(id: "nope") == nil)
    }

    /// A second key while the first is saving: ignored only when the first
    /// moves on (it was typed ahead for the next photo).
    @Test func aSecondKeyWaitsOnlyWhenTheFirstStaysOnThePhoto() {
        #expect(ViewerView.movesOn(.setRating(Rating(3)!), nextPhotoAfterRating: true))
        #expect(!ViewerView.movesOn(.setRating(Rating(3)!), nextPhotoAfterRating: false))
        #expect(!ViewerView.movesOn(.setLabel(.green), nextPhotoAfterRating: true))
    }
}
