// EpisodeProgress.swift
// Aggressive Sitting
//
// Local listening state for one episode. This is stored in Application
// Support so it is included in iCloud device backups.

import Foundation

/// Played status, resume point, and the HealthKit link for one episode.
struct EpisodeProgress: Codable, Equatable {
    /// True after a listen has been credited (the 50% rule).
    var played: Bool

    /// Seconds into the episode where the user left off. Ignored when
    /// `played` is true, because a played episode restarts at the beginning.
    var resumePosition: TimeInterval

    /// Duration discovered from the stream when the RSS item had none.
    var discoveredDuration: TimeInterval?

    /// App-generated identifier written both here and into the Health
    /// sample metadata (`HKMetadataKeyExternalUUID`). Withdrawal looks
    /// the Health record up by this value, including after a restore.
    var healthSampleID: UUID?

    /// Full episode length credited to Apple Health, in seconds.
    var creditedDuration: TimeInterval?

    init(
        played: Bool = false,
        resumePosition: TimeInterval = 0,
        discoveredDuration: TimeInterval? = nil,
        healthSampleID: UUID? = nil,
        creditedDuration: TimeInterval? = nil
    ) {
        self.played = played
        self.resumePosition = resumePosition
        self.discoveredDuration = discoveredDuration
        self.healthSampleID = healthSampleID
        self.creditedDuration = creditedDuration
    }
}

/// Persistent snapshot of everything except Keychain credentials.
struct AppSnapshot: Codable, Equatable {
    var feeds: [Feed]

    /// Progress keyed by feed ID, then episode ID.
    ///
    /// JSON object keys must be strings, so feed UUIDs are stored as
    /// `uuidString`. Nested dictionaries are ordinary Swift `Dictionary`s,
    /// comparable to `std::unordered_map` but ordered only by chance.
    var progressByFeed: [String: [String: EpisodeProgress]]

    init(
        feeds: [Feed] = [],
        progressByFeed: [String: [String: EpisodeProgress]] = [:]
    ) {
        self.feeds = feeds
        self.progressByFeed = progressByFeed
    }
}
