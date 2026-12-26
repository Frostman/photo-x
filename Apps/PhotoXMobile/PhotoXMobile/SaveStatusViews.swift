import SwiftUI

/// One save state's glyph (SS1–SS3), the same wherever it shows: the
/// viewer, the grid, the banners and the list of unsaved scores.
struct SaveGlyph: View {
    var state: SaveState

    var body: some View {
        Image(systemName: Self.symbol(state))
            .foregroundStyle(Self.tint(state))
            .accessibilityLabel(Self.words(state))
    }

    static func symbol(_ state: SaveState) -> String {
        switch state {
        case .saved: "checkmark.circle"
        case .saving: "arrow.triangle.2.circlepath"
        case .waiting: "hourglass"
        case .needsYou: "exclamationmark.triangle.fill"
        }
    }

    /// Amber only where PhotoX tries again by itself; red where only the
    /// user can settle it.
    static func tint(_ state: SaveState) -> Color {
        switch state {
        case .saved, .saving: .secondary
        case .waiting: .orange
        case .needsYou: .red
        }
    }

    static func words(_ state: SaveState) -> String {
        switch state {
        case .saved: "All saved"
        case .saving: "Saving"
        case .waiting: "Waiting to save"
        case .needsYou: "Not saved"
        }
    }
}

/// The viewer's save status (SS1): a small pill right after the info pill,
/// showing the open shoot's worst state; nothing while all is saved. Its
/// slot is always kept, the size of the pill at its widest, so nothing
/// moves when it shows. Not for the demo or a folder nothing is written in.
struct SaveStatusSlot: View {
    @Environment(WindowModel.self) private var app

    var body: some View {
        if app.showsSaveStatus {
            let summary = app.saveSummary
            ZStack {
                // Holds the slot's size: its widest pill.
                ForEach([SaveState.saving, .waiting, .needsYou], id: \.self) { Self.pill($0).hidden() }
                if summary.state != .saved {
                    Self.pill(summary.state)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: summary.state)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.words(summary))
            .accessibilityHidden(summary.state == .saved)
            .accessibilityIdentifier("viewer.saveStatus")
            .accessibilityValue(Self.value(summary.state))
        }
    }

    static func pill(_ state: SaveState) -> some View {
        SaveGlyph(state: state)
            .font(.caption)
            .padding(.horizontal, 7).padding(.vertical, 5)
            .glassEffect()
    }

    /// For VoiceOver: "Saving 3 scores", "2 scores not saved".
    static func words(_ summary: SaveSummary) -> String {
        let n = summary.count
        let scores = n == 1 ? "1 score" : "\(n) scores"
        switch summary.state {
        case .saved: return "All saved"
        case .saving: return n > 0 ? "Saving \(scores)" : "Saving"
        case .waiting: return "\(scores) waiting to save"
        case .needsYou: return n > 0 ? "\(scores) not saved" : "Scores can’t be saved on this device"
        }
    }

    /// For tests: the state shown.
    static func value(_ state: SaveState) -> String {
        switch state {
        case .saved: "saved"
        case .saving: "saving"
        case .waiting: "waiting"
        case .needsYou: "needs you"
        }
    }
}

/// One photo's own save state, as a small glyph over a corner (the
/// viewer's score pill, a grid tile): saving (after a second), waiting or
/// needs you; nothing once it's saved.
struct PhotoSaveBadge: View {
    @Environment(WindowModel.self) private var app
    var photoID: String

    var body: some View {
        if app.showsSaveStatus, let state = app.saveState(photoID) {
            SaveGlyph(state: state)
                .font(.caption2)
                .padding(3)
                .background(.regularMaterial, in: .circle)
                .accessibilityIdentifier("saveBadge")
                .accessibilityValue(SaveStatusSlot.value(state))
                .transition(.opacity)
        }
    }
}

/// The grid's save status (SS2): a glyph and a few words ending the stats
/// line ("All saved", "Saving 3…", "3 waiting", "2 not saved"), in a slot
/// as wide as its widest words, so the line never shifts or wraps when it
/// changes.
struct GridSaveStatus: View {
    @Environment(WindowModel.self) private var app

    var body: some View {
        if app.showsSaveStatus {
            let summary = app.saveSummary
            ZStack(alignment: .leading) {
                // Holds the slot's size: its widest words.
                Self.line(.needsYou, "8,888 not saved").hidden()
                Self.line(.saving, "Saving 8,888…").hidden()
                Self.line(summary.state, Self.text(summary))
                    .id(summary.state)
                    .transition(.opacity)
            }
            .animation(.easeInOut(duration: 0.3), value: summary.state)
            .lineLimit(1)
            .font(.footnote.monospacedDigit())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SaveStatusSlot.words(summary))
            .accessibilityIdentifier("grid.saveStatus")
            .accessibilityValue(SaveStatusSlot.value(summary.state))
        }
    }

    static func line(_ state: SaveState, _ text: String) -> some View {
        HStack(spacing: 4) {
            // As wide as the widest glyph: the words never shift.
            ZStack {
                ForEach([SaveState.saved, .saving, .waiting, .needsYou], id: \.self) { SaveGlyph(state: $0).hidden() }
                SaveGlyph(state: state)
            }
            Text(text).foregroundStyle(state == .saved ? .secondary : .primary)
        }
    }

    static func text(_ summary: SaveSummary) -> String {
        let n = summary.count.formatted()
        switch summary.state {
        case .saved: return "All saved"
        case .saving: return summary.count > 0 ? "Saving \(n)…" : "Saving…"
        case .waiting: return "\(n) waiting"
        case .needsYou: return summary.count > 0 ? "\(n) not saved" : "Not saving"
        }
    }
}
