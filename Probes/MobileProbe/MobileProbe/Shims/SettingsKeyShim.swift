import Foundation

/// Probe-only stand-in for the Mac app's `SettingsKey`, which lives inside
/// the AppKit `PhotoX/Settings/SettingsView.swift` and so can't be compiled
/// for iOS. The shared caches (`PreviewBytesCache`, `MTLTextureCache`) read
/// only these two keys. Porting finding: `SettingsKey` should move to its
/// own UI-free file.
///
/// Defaults are deliberately small: the Mac's 32 textures / 2 GB don't fit
/// any iOS device (~6 GB app cap on a 12 GB iPhone). The memory test (M2)
/// sets real budgets explicitly.
enum SettingsKey {
    static let textureCacheCapacity = "settings.textureCacheCapacity"
    static let previewBytesCacheMB = "settings.previewBytesCacheMB"

    enum Defaults {
        static let textureCacheCapacity = 4
        static let previewBytesCacheMB = 256
    }
}
