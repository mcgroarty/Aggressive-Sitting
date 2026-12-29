// Episode.swift
// Aggressive Sitting
//
// One playable item from a podcast RSS feed.

import Foundation

/// A single podcast episode.
///
/// Optional fields use Swift's `Optional` (`Type?`), which is closer to
/// `std::optional<T>` than to a nullable C pointer. `nil` means "the feed
/// did not provide this value."
struct Episode: Identifiable, Codable, Equatable, Hashable {
    /// Stable identity used to match local played/resume state across
    /// refreshes. Prefer the RSS `guid`; otherwise the enclosure URL.
    var id: String

    /// Display title. Missing titles become `EpisodeMetadata.untitled`.
    var title: String

    /// Publication date from the feed, if it could be parsed.
    var publishedAt: Date?

    /// Length in seconds from the feed, if the feed provided one.
    /// Playback may later fill this in from the audio stream.
    var duration: TimeInterval?

    /// Streaming URL of the audio enclosure.
    var audioURL: URL

    /// Episode artwork, falling back to channel artwork when the item has none.
    var artworkURL: URL?

    init(
        id: String,
        title: String,
        publishedAt: Date? = nil,
        duration: TimeInterval? = nil,
        audioURL: URL,
        artworkURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.publishedAt = publishedAt
        self.duration = duration
        self.audioURL = audioURL
        self.artworkURL = artworkURL
    }
}

/// Display fallbacks for incomplete RSS items.
///
/// These strings are part of the recorded design: missing metadata never
/// hides an otherwise playable episode.
enum EpisodeMetadata {
    static let untitled = "Untitled episode"
    static let unknownLength = "Unknown length"
    static let unknownDate = "Unknown date"
}
