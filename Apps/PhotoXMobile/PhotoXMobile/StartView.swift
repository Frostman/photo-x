import SwiftUI

/// The start screen. A placeholder until step 5 builds the real one: open a
/// folder and see how many files it lists.
struct StartView: View {
    @Environment(AppModel.self) private var model
    @State private var picking = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Text("PhotoX").font(.largeTitle.bold())
            Text("Culling for Sony shoots: rate, label and reject, written to XMP sidecars.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            folderStatus

            Button("Open Folder", systemImage: "folder") { picking = true }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .accessibilityIdentifier("start.openFolder")
            Spacer()
            Text(BuildInfo.label)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .accessibilityIdentifier("start.version")
        }
        .padding()
        .frame(maxWidth: 520)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { Task { await model.open(url) } }
        }
    }

    @ViewBuilder private var folderStatus: some View {
        switch model.folder {
        case .none:
            EmptyView()
        case .listing(let name):
            Label("Listing \(name)…", systemImage: "hourglass").accessibilityIdentifier("start.folder")
        case .listed(let name, let count):
            Label("\(name): \(count) files", systemImage: "folder.fill").accessibilityIdentifier("start.folder")
        case .failed(let name, let message):
            Label("\(name): \(message)", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .accessibilityIdentifier("start.folder")
        }
    }
}
