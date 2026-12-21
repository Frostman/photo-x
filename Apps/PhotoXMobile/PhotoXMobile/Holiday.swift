import Combine
import OSLog
import SwiftUI
import UIKit

/// The holiday theme, from 1 December to 7 January: snow on the start
/// screen and the holiday app icon, each with its own switch in Settings
/// (both on by default). Nothing else changes: never the grid, the viewer,
/// a photo or the TV.
@MainActor @Observable
final class HolidayModel {
    static let snowKey = "holidaySnow"
    static let iconKey = "holidayIcon"
    /// The alternate icon (`AppIconHoliday.icon`, listed in project.yml).
    static let iconName = "AppIconHoliday"

    private let defaults: UserDefaults
    /// Today, for the season (UI tests pin it).
    private let today: () -> Date
    /// Whether this process may change the app icon: not in unit tests, and
    /// in UI tests only when one pins the date.
    private let switchesIcon: Bool

    var snow: Bool { didSet { defaults.set(snow, forKey: Self.snowKey) } }
    var icon: Bool {
        didSet {
            defaults.set(icon, forKey: Self.iconKey)
            if icon != oldValue { applyIcon() }
        }
    }
    /// The icon the Home Screen shows (nil: the usual one), as last read.
    private(set) var currentIcon: String?

    init(defaults: UserDefaults, today: @escaping () -> Date = Date.init, switchesIcon: Bool = true) {
        self.defaults = defaults
        self.today = today
        self.switchesIcon = switchesIcon
        snow = defaults.object(forKey: Self.snowKey) == nil ? true : defaults.bool(forKey: Self.snowKey)
        icon = defaults.object(forKey: Self.iconKey) == nil ? true : defaults.bool(forKey: Self.iconKey)
        currentIcon = switchesIcon ? UIApplication.shared.alternateIconName : nil
    }

    /// The season's calendar: Gregorian whatever the device uses (1
    /// December means the same day everywhere), in the device's time zone.
    nonisolated static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    /// 1 December to 7 January (Orthodox Christmas).
    nonisolated static func inSeason(_ date: Date, calendar: Calendar = HolidayModel.calendar) -> Bool {
        let day = calendar.dateComponents([.month, .day], from: date)
        return day.month == 12 || (day.month == 1 && (day.day ?? 32) <= 7)
    }

    var inSeason: Bool { Self.inSeason(today()) }
    var showsSnow: Bool { inSeason && snow }
    /// The icon PhotoX should have now (nil: the usual one).
    var wantedIcon: String? { inSeason && icon ? Self.iconName : nil }

    @ObservationIgnored private var switching = false
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "PhotoX", category: "holiday")

    /// Puts the wanted icon on the Home Screen if it isn't there. iOS
    /// always shows its own message ("You have changed the icon…"), so this
    /// runs only with the app on screen: a moment after the start screen
    /// comes to the front, and when the switch in Settings changes. If iOS
    /// refuses, the next time the start screen comes to the front tries again.
    func applyIcon() {
        guard switchesIcon, !switching else { return }
        let app = UIApplication.shared
        guard app.supportsAlternateIcons, app.applicationState == .active else { return }
        let wanted = wantedIcon
        currentIcon = app.alternateIconName
        guard currentIcon != wanted else { return }
        switching = true
        Task {
            var failed = false
            do {
                // nil, never the main icon's name, puts the usual one back.
                try await app.setAlternateIconName(wanted)
            } catch {
                failed = true
                Self.log.warning("The app icon didn't change: \(error.localizedDescription, privacy: .public)")
            }
            switching = false
            currentIcon = app.alternateIconName
            // The switch in Settings changed while iOS was busy. (Only then:
            // retrying the same wish could show iOS's message again and again.)
            if !failed, wantedIcon != wanted { applyIcon() }
        }
    }
}

/// A few slow snowflakes and a soft drift along the bottom, behind the
/// start screen. Still with Reduce Motion or Low Power Mode on, while
/// `paused` (something covers the start screen), and in tests (UI tests wait
/// for the app to be idle).
struct HolidaySnow: View {
    var paused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    private struct Flake {
        var x: Double, y: Double, size: Double, speed: Double, sway: Double, phase: Double, opacity: Double
    }

    /// The same flakes every time (a fixed sequence, no randomness).
    private static let flakes: [Flake] = {
        var seed: UInt64 = 0x5EED
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        return (0 ..< 36).map { _ in
            Flake(x: next(), y: next(), size: 2.5 + next() * 3.5, speed: 14 + next() * 26,
                  sway: 4 + next() * 12, phase: next() * 2 * .pi, opacity: 0.35 + next() * 0.5)
        }
    }()

    private var still: Bool {
        #if DEBUG
        if TestLaunch.current.uiTest { return true }
        #endif
        return reduceMotion || lowPower || AppModel.inUnitTests
    }

    /// White on dark; a pale ice blue on light, where white wouldn't show.
    private var tint: Color {
        scheme == .dark ? .white : Color(red: 0.45, green: 0.62, blue: 0.84)
    }

    var body: some View {
        let tint = tint
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still || paused)) { context in
            Canvas { canvas, size in
                let t = still ? 0 : context.date.timeIntervalSinceReferenceDate
                let height = size.height + 10
                for flake in Self.flakes {
                    let y = (flake.y * height + flake.speed * t).truncatingRemainder(dividingBy: height) - 5
                    let x = flake.x * size.width + sin(t * 0.6 + flake.phase) * flake.sway
                    let rect = CGRect(x: x - flake.size / 2, y: y - flake.size / 2, width: flake.size, height: flake.size)
                    canvas.fill(Path(ellipseIn: rect), with: .color(tint.opacity(flake.opacity)))
                }
            }
        }
        .background(alignment: .bottom) {
            // The drift: a low, wide mound of faint white.
            Ellipse()
                .fill(LinearGradient(colors: [tint.opacity(0.16), tint.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                .frame(height: 90)
                .scaleEffect(x: 1.3, y: 1, anchor: .bottom)
                .offset(y: 45)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange)
            .receive(on: DispatchQueue.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}
