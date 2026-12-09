import SwiftUI
import Testing
@testable import PhotoXMobile

/// Serialized: the launch-argument test changes the process's argument domain.
@MainActor @Suite(.serialized)
struct SettingsTests {
    private func freshDefaults() -> (UserDefaults, String) {
        let name = "PhotoXSettingsTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    /// A launch-only value (tests pass `-textSize`) is used but never saved.
    @Test func textSizeFromALaunchArgumentIsNotSaved() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        // As `-textSize accessibility3` on the command line.
        let arguments = UserDefaults.argumentDomain
        let before = defaults.volatileDomain(forName: arguments)
        defaults.setVolatileDomain(before.merging(["textSize": "accessibility3"]) { $1 }, forName: arguments)
        defer { defaults.setVolatileDomain(before, forName: arguments) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.textSize == .accessibility3)
        #expect(defaults.persistentDomain(forName: name)?["textSize"] == nil)
    }

    @Test func textSizeChoiceIsSavedAndSystemClearsIt() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.textSize == nil, "System by default")
        settings.textSize = .xxLarge
        #expect(AppSettings(defaults: defaults).textSize == .xxLarge)
        settings.textSize = nil
        #expect(AppSettings(defaults: defaults).textSize == nil)
    }

    @Test func everyTextSizeHasAStableName() {
        for (size, stored) in TextSize.names {
            #expect(TextSize.size(named: stored) == size)
            #expect(TextSize.name(size) == stored)
            #expect(!TextSize.title(size).isEmpty)
        }
        #expect(TextSize.names.count == DynamicTypeSize.allCases.count)
        #expect(TextSize.size(named: "huge") == nil)
    }
}
