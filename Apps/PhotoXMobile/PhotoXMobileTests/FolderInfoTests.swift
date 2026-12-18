import Foundation
import PhotoXModel
import Testing
@testable import PhotoXMobile

/// The folder info's date range, in the device's date style.
struct FolderInfoTests {
    @Test @MainActor func oneDayShowsTheDateOnceTwoDaysBoth() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_GB")
        let a = CaptureTime(year: 2026, month: 11, day: 16, hour: 8, minute: 42, second: 0)
        let b = CaptureTime(year: 2026, month: 11, day: 16, hour: 18, minute: 3, second: 9)
        let c = CaptureTime(year: 2026, month: 11, day: 17, hour: 7, minute: 5, second: 0)
        let one = FolderInfoView.range(a, b, calendar: calendar, locale: locale)
        #expect(one.components(separatedBy: "2026").count == 2, "one date: \(one)")
        #expect(one.contains("8:42") && one.contains("18:03") && one.contains("16"), "\(one)")
        let two = FolderInfoView.range(a, c, calendar: calendar, locale: locale)
        #expect(two.components(separatedBy: "2026").count == 3, "both dates: \(two)")
        #expect(two.contains("17") && two.contains("7:05"), "\(two)")
    }
}
