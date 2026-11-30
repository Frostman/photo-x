import SwiftUI

/// M3 (tests 12–14): the three tests on a saved folder, the manual
/// checklist, what was recorded so far, and the latest events.
struct M3ChecksView: View {
    let model: ProbeModel
    private let log = M3Log.shared
    @State private var folderIndex = 0
    @State private var confirmingPull = false
    @State private var confirmingReset = false

    private var folder: SavedFolder? {
        model.folders.indices.contains(folderIndex) ? model.folders[folderIndex] : model.folders.first
    }
    private var idle: Bool { !model.busy && !model.closing }

    var body: some View {
        List {
            Section("Status") {
                HStack {
                    if model.busy || model.closing { ProgressView().padding(.trailing, 4) }
                    Text(model.status).font(.callout).accessibilityIdentifier("m3.status")
                }
                if model.busy {
                    Button("Stop and close folder", systemImage: "stop.circle", role: .destructive) { model.closeFolder() }
                        .disabled(model.closing)
                        .accessibilityIdentifier("m3.stop")
                }
            }

            Section {
                if let folder {
                    if model.folders.count > 1 {
                        Picker("Folder", selection: $folderIndex) {
                            ForEach(model.folders.indices, id: \.self) { i in
                                Text("Folder \(model.folders[i].folderHash)").tag(i)
                            }
                        }
                    }
                    Button("Suspend test", systemImage: "moon.zzz") { model.suspendTest(folder) }
                        .disabled(!idle)
                        .accessibilityIdentifier("m3.suspend")
                    Button("Background read test", systemImage: "arrow.down.app") { model.continuedTest(folder) }
                        .disabled(!idle)
                        .accessibilityIdentifier("m3.continued")
                    Button("Card pull test", systemImage: "sdcard") { confirmingPull = true }
                        .disabled(!idle)
                        .accessibilityIdentifier("m3.pull")
                        .confirmationDialog("Card pull test", isPresented: $confirmingPull, titleVisibility: .visible) {
                            Button("Start reading") { model.pullTest(folder) }
                        } message: {
                            Text("Use the spare card or the SSD copy, never a card with shoots you need. The probe only reads, but pulling any drive mid-read is a risk to it. Start, wait a few seconds, then pull it out.")
                        }
                } else {
                    Text("Pick a folder on the main screen first.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Tests")
            } footer: {
                Text("Suspend: holds a file open; leave the app (Home Screen or lock) for 30 s and come back. Background read: reads the folder for 2 minutes; leave the app while it runs. Card pull: reads until you pull the card, then waits up to 5 minutes for it to come back.")
            }

            Section {
                ForEach(Array(M3Log.checklist.enumerated()), id: \.element.id) { index, item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.text).font(.callout)
                        Picker(item.id, selection: Binding(get: { log.state.marks[item.id] ?? .notTried },
                                                           set: { log.mark(item.id, $0) })) {
                            ForEach(M3Log.Mark.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("m3.check.\(index)")
                    }
                }
            } header: {
                Text("Checklist")
            } footer: {
                Text("Mark each one you tried. Leave “–” for anything you couldn't try (no iPad, no keyboard).")
            }

            Section("Recorded") {
                Text((M3Summary(log.state)?.lines ?? ["Nothing yet."]).joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("m3.summary")
                Button("Copy report", systemImage: "doc.on.doc") {
                    model.buildReport()
                    model.copyReport()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("m3.copy")
                if model.copied {
                    Text("Copied. Paste it into a message to send it.").font(.caption).foregroundStyle(.secondary)
                }
                Button("Clear M3 data", systemImage: "trash", role: .destructive) { confirmingReset = true }
                    .disabled(!idle)
                    .confirmationDialog("Clear the checklist, results and events?", isPresented: $confirmingReset,
                                        titleVisibility: .visible) {
                        Button("Clear", role: .destructive) { log.reset() }
                    }
            }

            Section("Latest events") {
                ForEach(Array(log.state.events.suffix(20).reversed().enumerated()), id: \.offset) { _, e in
                    Text("\(e.at.formatted(date: .omitted, time: .standard)) \(e.kind) \(e.detail)")
                        .font(.caption.monospaced())
                }
            }
            .accessibilityIdentifier("m3.events")
        }
        .navigationTitle("M3 checks")
    }
}
