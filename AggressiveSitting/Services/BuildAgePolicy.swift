// BuildAgePolicy.swift
// Aggressive Sitting
//
// Decides whether this build is old enough to warn about TestFlight's
// 90-day expiry. The math uses UTC calendar dates only, with no time of
// day, so the result does not depend on the phone's time zone.

import Foundation

/// How strongly the feed list should warn about an aging build.
enum BuildAgeWarning: Equatable {
    /// The build is newer than the warning threshold, or the build date
    /// is missing or unreadable. The feed list shows nothing.
    case none

    /// At least `BuildAgePolicy.warningAgeDays` old, but not yet urgent.
    case aging(days: Int)

    /// At least `BuildAgePolicy.urgentAgeDays` old. The same message is
    /// shown on a red background so it is hard to miss.
    case urgent(days: Int)

    /// Days shown in the warning, or nil when there is no warning.
    var days: Int? {
        switch self {
        case .none:
            return nil
        case .aging(let days), .urgent(let days):
            return days
        }
    }
}

/// Rules for the build-age warning.
///
/// Thresholds live here so the view and the tests share one definition.
/// In C++ these would be `constexpr` integers in one header.
enum BuildAgePolicy {
    /// Info.plist key written by `Scripts/stamp-build-date.sh`.
    static let infoPlistKey = "ASBuildDate"

    /// First age, in whole UTC days, that shows the warning.
    static let warningAgeDays = 70

    /// First age that switches the warning to the red urgent style.
    /// The spec says "past 82 days", which is an age of 83 or more.
    static let urgentAgeDays = 83

    /// TestFlight builds expire after this many days. The warning text
    /// names this limit; the urgent style starts earlier so there is
    /// time to upload a replacement.
    static let expiryAgeDays = 90

    /// Whole calendar days from the recorded UTC build date to `today`.
    ///
    /// Returns nil when `buildDate` is missing or not a real `YYYY-MM-DD`
    /// date. A missing date is not treated as age zero.
    static func ageInDays(buildDate: String?, today: Date) -> Int? {
        guard let buildDate, let built = utcDate(from: buildDate) else {
            return nil
        }
        let calendar = utcCalendar()
        // `startOfDay` drops the time. Both dates are interpreted in UTC,
        // so a phone in another time zone still counts the same days.
        let startOfToday = calendar.startOfDay(for: today)
        return calendar.dateComponents([.day], from: built, to: startOfToday).day
    }

    /// Chooses the warning for a recorded build date and a given "today".
    ///
    /// Tests pass a fixed `today` so the 69/70/82/83 boundaries do not
    /// depend on the day the test runs.
    static func warning(buildDate: String?, today: Date) -> BuildAgeWarning {
        guard let days = ageInDays(buildDate: buildDate, today: today) else {
            return .none
        }
        if days >= urgentAgeDays {
            return .urgent(days: days)
        }
        if days >= warningAgeDays {
            return .aging(days: days)
        }
        return .none
    }

    /// Short sentence shown under the title image.
    static func message(for warning: BuildAgeWarning) -> String? {
        guard let days = warning.days else { return nil }
        return "This build is \(days) days old. Install a new build before it expires at \(expiryAgeDays) days."
    }

    /// Parses `YYYY-MM-DD` as midnight UTC.
    ///
    /// The formatter is not lenient, and the parsed date must format back
    /// to the same string. That rejects impossible dates such as
    /// `2027-02-31`, which a lenient parser would roll into March.
    static func utcDate(from raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 10 else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = utcCalendar()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: trimmed) else { return nil }
        guard formatter.string(from: date) == trimmed else { return nil }
        return date
    }

    /// Gregorian calendar fixed to UTC. `Calendar` is a value type, so
    /// callers can use the returned copy without sharing mutable state.
    static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
}
