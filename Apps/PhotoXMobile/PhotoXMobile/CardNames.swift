import Foundation
import Observation
import PhotoXFiles
import SwiftUI

/// The user's names for cards and drives. Kept in the app by the volume's ID
/// (`FolderName.card(of:)`), never on the card, and only for the screen: no
/// rating or export depends on one. The camera gives a card a new ID when it
/// formats it, so a name lasts until then; the list of names stays, to pick
/// one again.
@MainActor @Observable
final class CardNames {
    /// Every name used, in the user's order.
    private(set) var list: [String]
    /// Each card's name, by its ID. A name belongs to one card.
    private(set) var cards: [String: String]

    static let listKey = "cardNames.list"
    static let cardsKey = "cardNames.cards"
    static let longest = 60
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        list = defaults.stringArray(forKey: Self.listKey) ?? []
        cards = defaults.dictionary(forKey: Self.cardsKey) as? [String: String] ?? [:]
        for (id, name) in cards { FolderName.give(name, to: id) }
    }

    func name(_ id: String) -> String? { cards[id] }

    /// Names the card `id`; nothing (or only spaces) takes its name away.
    /// The card that had the name loses it: after a format, that's the same
    /// card under the ID it no longer has.
    func set(_ raw: String, for id: String) {
        let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.longest))
        guard name != cards[id] ?? "" else { return }
        var now = cards
        if name.isEmpty {
            now[id] = nil
        } else {
            for (other, its) in now where other != id && Self.same(its, name) { now[other] = nil }
            now[id] = name
            if let i = list.firstIndex(where: { Self.same($0, name) }) { list[i] = name } else { list.append(name) }
        }
        for id in Set(cards.keys).union(now.keys) where cards[id] != now[id] { FolderName.give(now[id], to: id) }
        cards = now
        save()
    }

    /// Takes a name off the list; a card that has it keeps it.
    func remove(_ name: String) {
        list.removeAll { $0 == name }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        list.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// "card 1" and "Card 1" are one name.
    static func same(_ a: String, _ b: String) -> Bool { a.localizedCaseInsensitiveCompare(b) == .orderedSame }

    private func save() {
        defaults.set(list, forKey: Self.listKey)
        defaults.set(cards, forKey: Self.cardsKey)
    }
}

/// The folder page's part about the card's name: the field, and the names
/// used so far to pick from.
struct CardNameSections: View {
    @Environment(WindowModel.self) private var model
    var card: FolderName.Card
    /// What's in the field. Saved by Return, a tap on a name or ✕, and when
    /// the page closes; never by scrolling or leaving the app halfway: a name
    /// half typed could be another card's, and take it.
    @Binding var typed: String
    @FocusState private var typing: Bool

    private var names: CardNames { model.app.cardNames }

    var body: some View {
        let name = names.name(card.id)
        Section {
            HStack(spacing: 12) {
                Text("Name").accessibilityHidden(true)
                TextField(card.name, text: $typed)
                    .accessibilityLabel("Card name")
                    .focused($typing)
                    .submitLabel(.done)
                    .autocorrectionDisabled()
                    .onSubmit(save)
                    .accessibilityIdentifier("folderInfo.cardName")
                if !typed.isEmpty {
                    Button("Clear name", systemImage: "xmark.circle.fill") { use("") }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("folderInfo.cardName.clear")
                }
            }
        } header: {
            Text("Card name")
        } footer: {
            Text("Only in PhotoX, on this \(FolderDetailsReader.device). Formatting the card clears it.")
        }
        if !names.list.isEmpty {
            Section("Your names") {
                ForEach(Array(names.list.enumerated()), id: \.element) { i, one in
                    let isUsed = name == one
                    HStack(spacing: 12) {
                        Button { use(one) } label: {
                            HStack(spacing: 8) {
                                Text(verbatim: one).lineLimit(2).truncationMode(.middle)
                                if isUsed { Image(systemName: "checkmark").font(.footnote.weight(.semibold)).accessibilityHidden(true) }
                                Spacer(minLength: 0)
                            }
                            .contentShape(.rect)
                        }
                        .accessibilityAddTraits(isUsed ? .isSelected : [])
                        .accessibilityHint("Names this card")
                        .accessibilityIdentifier("folderInfo.names.\(i)")
                        Button("Remove “\(one)” from the list", systemImage: "xmark") { withAnimation { names.remove(one) } }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("folderInfo.names.\(i).remove")
                    }
                    .buttonStyle(.borderless)
                }
                .onMove { names.move(from: $0, to: $1) }
            }
        }
    }

    private func save() {
        model.app.nameCard(card.id, typed)
        typed = names.name(card.id) ?? ""   // as it was saved
    }

    private func use(_ name: String) {
        typed = name
        typing = false
        save()
    }
}
