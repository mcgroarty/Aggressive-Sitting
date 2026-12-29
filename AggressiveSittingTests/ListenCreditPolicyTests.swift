// ListenCreditPolicyTests.swift
// Aggressive Sitting
//
// Unit tests for the 50% credit rule and resume behavior. All values are
// fictional durations, not real listening history.

import XCTest
@testable import AggressiveSitting

final class ListenCreditPolicyTests: XCTestCase {
    func testCreditsWhenPlaybackReachesHalfway() {
        XCTAssertTrue(
            ListenCreditPolicy.shouldCredit(position: 50, duration: 100, alreadyPlayed: false)
        )
    }

    func testCreditsWhenPlaybackPassesHalfway() {
        XCTAssertTrue(
            ListenCreditPolicy.shouldCredit(position: 80, duration: 100, alreadyPlayed: false)
        )
    }

    func testDoesNotCreditBeforeHalfway() {
        XCTAssertFalse(
            ListenCreditPolicy.shouldCredit(position: 49.9, duration: 100, alreadyPlayed: false)
        )
    }

    func testReplayDoesNotCreditAgain() {
        XCTAssertFalse(
            ListenCreditPolicy.shouldCredit(position: 90, duration: 100, alreadyPlayed: true)
        )
    }

    func testUnknownDurationCannotBeCredited() {
        XCTAssertFalse(
            ListenCreditPolicy.shouldCredit(position: 10, duration: 0, alreadyPlayed: false)
        )
    }

    func testPlayedEpisodeRestartsAtBeginning() {
        XCTAssertEqual(
            ListenCreditPolicy.startPosition(played: true, resumePosition: 42, duration: 100),
            0
        )
    }

    func testUnplayedEpisodeResumesWhereLeftOff() {
        XCTAssertEqual(
            ListenCreditPolicy.startPosition(played: false, resumePosition: 42, duration: 100),
            42
        )
    }

    func testResumePositionIsClampedToDuration() {
        XCTAssertEqual(
            ListenCreditPolicy.startPosition(played: false, resumePosition: 150, duration: 100),
            100
        )
    }
}
