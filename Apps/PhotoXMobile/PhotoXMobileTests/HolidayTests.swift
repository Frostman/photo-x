import Foundation
import Testing
@testable import PhotoXMobile

/// The holiday theme's season and switches. Nothing here changes the app
/// icon (`switchesIcon: false`, as in every unit test).
@MainActor
struct HolidayTests {
    private func freshDefaults() -> (UserDefaults, String) {
        let name = "PhotoXHolidayTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    @Test func theSeasonRunsFromTheFirstOfDecemberToTheSeventhOfJanuary() {
        #expect(!HolidayModel.inSeason(day(2026, 11, 30), calendar: calendar))
        #expect(HolidayModel.inSeason(day(2026, 12, 1), calendar: calendar))
        #expect(HolidayModel.inSeason(day(2026, 12, 31), calendar: calendar))
        #expect(HolidayModel.inSeason(day(2027, 1, 1), calendar: calendar))
        #expect(HolidayModel.inSeason(day(2027, 1, 7), calendar: calendar))
        #expect(!HolidayModel.inSeason(day(2027, 1, 8), calendar: calendar))
        #expect(!HolidayModel.inSeason(day(2027, 6, 15), calendar: calendar))
    }

    /// 1 December is the Gregorian one whatever calendar the device uses:
    /// in the Persian calendar 10 December 2026 is in its 9th month (Azar).
    @Test func theSeasonIsGregorianOnEveryDevice() {
        var persian = Calendar(identifier: .persian)
        persian.timeZone = TimeZone(identifier: "UTC")!
        let december = day(2026, 12, 10)
        #expect(persian.component(.month, from: december) != 12)
        #expect(HolidayModel.inSeason(december))
        #expect(!HolidayModel.inSeason(day(2026, 6, 15)))
        #expect(HolidayModel.calendar.identifier == .gregorian)
    }

    @Test func bothSwitchesAreOnByDefaultAndOnlyInSeason() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let december = HolidayModel(defaults: defaults, today: { self.day(2026, 12, 10) }, switchesIcon: false)
        #expect(december.snow && december.icon)
        #expect(december.showsSnow)
        #expect(december.wantedIcon == HolidayModel.iconName)

        let june = HolidayModel(defaults: defaults, today: { self.day(2027, 6, 15) }, switchesIcon: false)
        #expect(!june.showsSnow)
        #expect(june.wantedIcon == nil)
    }

    @Test func aSwitchTurnedOffStaysOff() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let holiday = HolidayModel(defaults: defaults, today: { self.day(2026, 12, 10) }, switchesIcon: false)
        holiday.snow = false
        holiday.icon = false
        #expect(!holiday.showsSnow)
        #expect(holiday.wantedIcon == nil)

        // Next year too.
        let later = HolidayModel(defaults: defaults, today: { self.day(2027, 12, 10) }, switchesIcon: false)
        #expect(!later.snow && !later.icon)
        #expect(later.wantedIcon == nil)
        later.icon = true
        #expect(later.wantedIcon == HolidayModel.iconName)
        #expect(later.showsSnow == false)
    }

    /// Without `switchesIcon` nothing is read or changed: the unit-test
    /// host's icon stays as it is.
    @Test func applyingDoesNothingWhenItMayNotSwitch() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let holiday = HolidayModel(defaults: defaults, today: { self.day(2026, 12, 10) }, switchesIcon: false)
        holiday.applyIcon()
        #expect(holiday.currentIcon == nil)
    }
}
