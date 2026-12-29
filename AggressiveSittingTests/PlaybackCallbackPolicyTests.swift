// PlaybackCallbackPolicyTests.swift
// Aggressive Sitting
//
// Regression tests for stale player callbacks, failure retry, and
// interruption resume. All identifiers are fictional.

import XCTest
@testable import AggressiveSitting

final class PlaybackCallbackPolicyTests: XCTestCase {
    func testStaleSessionCallbackIsRejectedEvenForTheSameItem() {
        let item = NSObject()
        let oldSession = UUID()
        let newSession = UUID()
        XCTAssertFalse(
            PlaybackCallbackPolicy.accepts(
                callbackSession: oldSession,
                currentSession: newSession,
                callbackItemID: ObjectIdentifier(item),
                currentItemID: ObjectIdentifier(item)
            )
        )
    }

    func testCallbackFromReplacedItemIsRejected() {
        let oldItem = NSObject()
        let newItem = NSObject()
        let session = UUID()
        XCTAssertFalse(
            PlaybackCallbackPolicy.accepts(
                callbackSession: session,
                currentSession: session,
                callbackItemID: ObjectIdentifier(oldItem),
                currentItemID: ObjectIdentifier(newItem)
            )
        )
    }

    func testCurrentItemAndSessionAreAccepted() {
        let item = NSObject()
        let session = UUID()
        XCTAssertTrue(
            PlaybackCallbackPolicy.accepts(
                callbackSession: session,
                currentSession: session,
                callbackItemID: ObjectIdentifier(item),
                currentItemID: ObjectIdentifier(item)
            )
        )
    }

    func testPlayAfterFailureReloadsTheStream() {
        XCTAssertTrue(PlaybackCallbackPolicy.shouldReloadAfterFailure(itemFailed: true))
        XCTAssertFalse(PlaybackCallbackPolicy.shouldReloadAfterFailure(itemFailed: false))
    }

    func testInterruptionDoesNotResumeAnAlreadyPausedEpisode() {
        XCTAssertFalse(
            PlaybackCallbackPolicy.shouldResumeAfterInterruption(
                wasPlayingBeforeInterruption: false,
                systemAllowsResume: true,
                didReachEnd: false,
                itemFailed: false,
                userCancelledResume: false
            )
        )
    }

    func testInterruptionDoesNotResumeAFinishedOrFailedEpisode() {
        XCTAssertFalse(
            PlaybackCallbackPolicy.shouldResumeAfterInterruption(
                wasPlayingBeforeInterruption: true,
                systemAllowsResume: true,
                didReachEnd: true,
                itemFailed: false,
                userCancelledResume: false
            )
        )
        XCTAssertFalse(
            PlaybackCallbackPolicy.shouldResumeAfterInterruption(
                wasPlayingBeforeInterruption: true,
                systemAllowsResume: true,
                didReachEnd: false,
                itemFailed: true,
                userCancelledResume: false
            )
        )
    }

    func testFailureDuringInitialSeekKeepsRequestedResumePoint() {
        XCTAssertEqual(
            PlaybackCallbackPolicy.positionAfterFailure(
                requestedPosition: 42,
                playerPosition: 0,
                seekPending: true
            ),
            42
        )
        XCTAssertEqual(
            PlaybackCallbackPolicy.positionAfterFailure(
                requestedPosition: 42,
                playerPosition: 45,
                seekPending: false
            ),
            45
        )
    }

    func testInterruptionResumesOnlyWhenPlaybackWasActive() {
        XCTAssertTrue(
            PlaybackCallbackPolicy.shouldResumeAfterInterruption(
                wasPlayingBeforeInterruption: true,
                systemAllowsResume: true,
                didReachEnd: false,
                itemFailed: false,
                userCancelledResume: false
            )
        )
    }
}
