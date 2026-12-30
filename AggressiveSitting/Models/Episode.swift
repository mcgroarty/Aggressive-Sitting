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

    /// Podcasting 2.0 transcript links from this item. The transcript text
    /// itself is not stored here; only the URLs and format metadata are.
    /// That keeps the feed snapshot small and lets the player fetch a
    /// transcript on demand, the same way audio is streamed rather than saved.
    var transcripts: [EpisodeTranscript]

    init(
        id: String,
        title: String,
        publishedAt: Date? = nil,
        duration: TimeInterval? = nil,
        audioURL: URL,
        artworkURL: URL? = nil,
        transcripts: [EpisodeTranscript] = []
    ) {
        self.id = id
        self.title = title
        self.publishedAt = publishedAt
        self.duration = duration
        self.audioURL = audioURL
        self.artworkURL = artworkURL
        self.transcripts = transcripts
    }

    /// Older saved feeds have no `transcripts` key. Treat that as an empty
    /// list so a restore from before this feature still loads.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        publishedAt = try container.decodeIfPresent(Date.self, forKey: .publishedAt)
        duration = try container.decodeIfPresent(TimeInterval.self, forKey: .duration)
        audioURL = try container.decode(URL.self, forKey: .audioURL)
        artworkURL = try container.decodeIfPresent(URL.self, forKey: .artworkURL)
        transcripts = try container.decodeIfPresent([EpisodeTranscript].self, forKey: .transcripts) ?? []
    }
}

/// One `<podcast:transcript>` link from an RSS item.
///
/// The Podcasting 2.0 tag can appear more than once on the same episode,
/// once per file format. `rel` is stored because the feed provided it, but
/// format choice uses `type`. Some generators currently mark plain text as
/// `rel="captions"` even when the file has no timestamps.
struct EpisodeTranscript: Codable, Equatable, Hashable {
    /// HTTPS URL of the transcript file.
    var url: URL

    /// MIME type from the feed, such as `text/vtt` or `text/plain`.
    var type: String

    /// Optional language tag, such as `en`.
    var language: String?

    /// Optional relationship. `captions` means the publisher intended a
    /// timed file, but this app does not trust that attribute for format.
    var rel: String?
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
