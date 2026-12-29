// EpisodeFormattingTests.swift
// Aggressive Sitting

import XCTest
@testable import AggressiveSitting

final class EpisodeFormattingTests: XCTestCase {
    func testLengthFormatting() {
        XCTAssertEqual(EpisodeFormatting.lengthText(65), "1:05")
        XCTAssertEqual(EpisodeFormatting.lengthText(3723), "1:02:03")
        XCTAssertEqual(EpisodeFormatting.lengthText(nil), EpisodeMetadata.unknownLength)
        XCTAssertEqual(EpisodeFormatting.lengthText(0), EpisodeMetadata.unknownLength)
        XCTAssertEqual(EpisodeFormatting.lengthText(1e20), EpisodeMetadata.unknownLength)
    }

    func testZeroElapsedTimeDisplaysAsZero() {
        // The seek thumb at the start of an episode is position 0, which
        // is a real elapsed time, not an unknown length.
        XCTAssertEqual(EpisodeFormatting.elapsedText(0), "0:00")
        XCTAssertEqual(EpisodeFormatting.elapsedText(65), "1:05")
        XCTAssertEqual(EpisodeFormatting.lengthText(1800), "30:00")
    }

    func testDateOmitsTimeOfDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_US_POSIX")
        let timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1_736_928_600) // 2025-01-15 08:30:00 UTC
        let text = EpisodeFormatting.dateText(date, calendar: calendar, locale: locale, timeZone: timeZone)
        XCTAssertFalse(text.contains("8:30"))
        XCTAssertFalse(text.contains("08:30"))
        XCTAssertTrue(text.contains("2025"))
    }

    func testMissingDateUsesFallback() {
        XCTAssertEqual(EpisodeFormatting.dateText(nil), EpisodeMetadata.unknownDate)
    }
}
