#if DEBUG
import Foundation
import SwiftUI

/// What UI tests read about the model, alongside the visible controls
/// (Debug builds only). Published as the accessibility value of an invisible
/// element `test.snapshot`, as JSON. Grows with the app: shoot, index,
/// current photo, scores, pending writes.
struct TestSnapshot: Codable, Equatable {
    var folderState: String
    var folderName: String?
    var fileCount: Int?

    @MainActor init(_ model: AppModel) {
        switch model.folder {
        case .none: folderState = "none"
        case .listing(let name): folderState = "listing"; folderName = name
        case .listed(let name, let count): folderState = "listed"; folderName = name; fileCount = count
        case .failed(let name, _): folderState = "failed"; folderName = name
        }
    }

    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? "{}"
    }
}

/// Present only when launched with `-PhotoXUITest YES`.
struct TestSnapshotView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if TestLaunch.current.uiTest {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("test.snapshot")
                .accessibilityValue(TestSnapshot(model).json)
                .allowsHitTesting(false)
        }
    }
}
#endif
