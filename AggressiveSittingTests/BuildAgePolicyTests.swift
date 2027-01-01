// BuildAgePolicyTests.swift
// Aggressive Sitting
//
// Day-count and threshold tests use a fixed "today" so they do not
// depend on the date of the test run.

import XCTest
@testable import AggressiveSitting

final class BuildAgePolicyTests: XCTestCase {
    func testAgeUsesWholeUTCCalendarDays() throws {
        // 2027-01-01 00:30 UTC is still 2027-01-01 in UTC, even though
        // some local time zones would already call it the next morning
        // or still call it the previous evening.
        let today = try utcDate("2027-01-02T00:30:00Z")
        XCTAssertEqual(BuildAgePolicy.ageInDays(buildDate: "2027-01-01", today: today), 1)
        XCTAssertEqual(BuildAgePolicy.ageInDays(buildDate: "2027-01-02", today: today), 0)
    }

    func testAgeCrossesUTCMidnightRatherThanLocalMidnight() throws {
        // 2027-01-01 23:30 UTC is 2027-01-02 in time zones east of UTC.
        // The age must stay 0 until the UTC date changes.
        let beforeMidnight = try utcDate("2027-01-01T23:30:00Z")
        XCTAssertEqual(BuildAgePolicy.ageInDays(buildDate: "2027-01-01", today: beforeMidnight), 0)

        let afterMidnight = try utcDate("2027-01-02T00:00:00Z")
        XCTAssertEqual(BuildAgePolicy.ageInDays(buildDate: "2027-01-01", today: afterMidnight), 1)
    }

    func testMissingOrInvalidBuildDateHasNoAge() throws {
        let today = try utcDate("2027-03-15T12:00:00Z")
        XCTAssertNil(BuildAgePolicy.ageInDays(buildDate: nil, today: today))
        XCTAssertNil(BuildAgePolicy.ageInDays(buildDate: "", today: today))
        XCTAssertNil(BuildAgePolicy.ageInDays(buildDate: "2027-03-15T00:00:00Z", today: today))
        XCTAssertNil(BuildAgePolicy.ageInDays(buildDate: "03/15/2027", today: today))
        XCTAssertNil(BuildAgePolicy.ageInDays(buildDate: "2027-02-31", today: today))
        XCTAssertEqual(BuildAgePolicy.warning(buildDate: nil, today: today), .none)
        XCTAssertEqual(BuildAgePolicy.warning(buildDate: "not-a-date", today: today), .none)
    }

    func testThresholdsAt69Through83Days() throws {
        let today = try utcDate("2027-04-10T08:00:00Z")
        XCTAssertEqual(warning(age: 69, today: today), .none)
        XCTAssertEqual(warning(age: 70, today: today), .aging(days: 70))
        XCTAssertEqual(warning(age: 82, today: today), .aging(days: 82))
        XCTAssertEqual(warning(age: 83, today: today), .urgent(days: 83))
    }

    func testWarningMessageNamesTheDayCountAndExpiry() {
        XCTAssertEqual(
            BuildAgePolicy.message(for: .aging(days: 74)),
            "This build is 74 days old. Install a new build before it expires at 90 days."
        )
        XCTAssertNil(BuildAgePolicy.message(for: .none))
    }

    /// Builds a warning for a build that is `age` UTC days before `today`.
    private func warning(age: Int, today: Date) -> BuildAgeWarning {
        let calendar = BuildAgePolicy.utcCalendar()
        let built = calendar.date(byAdding: .day, value: -age, to: calendar.startOfDay(for: today))!
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return BuildAgePolicy.warning(buildDate: formatter.string(from: built), today: today)
    }

    private func utcDate(_ raw: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return try XCTUnwrap(formatter.date(from: raw))
    }
}
