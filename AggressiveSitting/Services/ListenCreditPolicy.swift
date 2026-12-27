// ListenCreditPolicy.swift
// Aggressive Sitting
//
// Pure rules for when a listen counts. Keeping this free of AVFoundation
// and HealthKit makes the 50% rule easy to unit-test with fictional times.

import Foundation

/// Decides when an episode should be marked played and credited.
enum ListenCreditPolicy {
    /// Fraction of the episode that must be reached or passed.
    static let creditThreshold = 0.5

    /// Returns true when playback has reached or passed halfway.
    ///
    /// Pausing does not matter: only the playhead position is used.
    /// Skipping directly past 50% also counts, because the new position
    /// is what this function inspects.
    ///
    /// - Parameters:
    ///   - position: Current playhead in seconds.
    ///   - duration: Episode length in seconds. Zero or negative lengths
    ///     cannot be credited, because "50% of unknown" is undefined.
    ///   - alreadyPlayed: Replays never earn a second credit.
    static func shouldCredit(
        position: TimeInterval,
        duration: TimeInterval,
        alreadyPlayed: Bool
    ) -> Bool {
        guard !alreadyPlayed else { return false }
        guard duration > 0 else { return false }
        guard position.isFinite, duration.isFinite else { return false }
        return position >= duration * creditThreshold
    }

    /// Start position when the user opens an episode.
    ///
    /// Played episodes restart at the beginning. Unfinished episodes
    /// resume where the user left off, clamped to the known duration.
    static func startPosition(
        played: Bool,
        resumePosition: TimeInterval,
        duration: TimeInterval?
    ) -> TimeInterval {
        if played {
            return 0
        }
        let clamped = max(0, resumePosition)
        if let duration, duration > 0 {
            return min(clamped, duration)
        }
        return clamped
    }
}
