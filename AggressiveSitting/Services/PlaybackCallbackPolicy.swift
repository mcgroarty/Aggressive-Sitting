// PlaybackCallbackPolicy.swift
// Aggressive Sitting
//
// Pure rules for stale player callbacks and interruption resume. Keeping
// them free of AVFoundation makes the review cases easy to unit-test.

import Foundation

enum PlaybackCallbackPolicy {
    /// A callback is valid only for the item and session that registered it.
    ///
    /// Mark Unplayed keeps the same `AVPlayerItem` but starts a new
    /// session, so an item-only check is not enough.
    static func accepts(
        callbackSession: UUID,
        currentSession: UUID,
        callbackItemID: ObjectIdentifier?,
        currentItemID: ObjectIdentifier?
    ) -> Bool {
        guard callbackSession == currentSession else { return false }
        guard let callbackItemID, let currentItemID else { return false }
        return callbackItemID == currentItemID
    }

    /// Resume after an interruption only when playback was running before
    /// it began, the system allows resume, and nothing later cancelled
    /// that intent.
    static func shouldResumeAfterInterruption(
        wasPlayingBeforeInterruption: Bool,
        systemAllowsResume: Bool,
        didReachEnd: Bool,
        itemFailed: Bool,
        userCancelledResume: Bool
    ) -> Bool {
        wasPlayingBeforeInterruption
            && systemAllowsResume
            && !didReachEnd
            && !itemFailed
            && !userCancelledResume
    }

    /// Play after a stream failure must reload the item. Calling play on
    /// the failed item would only change the UI.
    static func shouldReloadAfterFailure(itemFailed: Bool) -> Bool {
        itemFailed
    }

    /// Position to publish when playback fails.
    ///
    /// Before the initial seek completes, the player can still report 0.
    /// The requested resume point stays authoritative until that seek
    /// succeeds.
    static func positionAfterFailure(
        requestedPosition: TimeInterval,
        playerPosition: TimeInterval,
        seekPending: Bool
    ) -> TimeInterval {
        seekPending ? requestedPosition : playerPosition
    }
}
