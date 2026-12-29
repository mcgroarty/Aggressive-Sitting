// EpisodeFormatting.swift
// Aggressive Sitting
//
// Display helpers for episode rows. Dates use the device calendar and
// time zone, and never include a time of day.

import Foundation

enum EpisodeFormatting {
    /// Formats elapsed playback time as `H:MM:SS` or `M:SS`.
    ///
    /// Zero is a real position, so the left end of the seek bar shows
    /// `0:00` rather than the unknown-length fallback.
    static func elapsedText(_ position: TimeInterval) -> String {
        guard position.isFinite, position >= 0 else {
            return "0:00"
        }
        return formatClock(position)
    }

    /// Formats a known episode length as `H:MM:SS` or `M:SS`. Missing,
    /// zero, or out-of-range lengths use the recorded fallback string.
    static func lengthText(_ duration: TimeInterval?) -> String {
        guard let duration, duration.isFinite, duration > 0 else {
            return EpisodeMetadata.unknownLength
        }
        return formatClock(duration)
    }

    /// Shared clock formatter. Callers decide whether zero is valid.
    private static func formatClock(_ duration: TimeInterval) -> String {
        // `Int(Double)` traps when the value is outside Int's range, even
        // if the Double is finite. `Int(exactly:)` is the failable form.
        guard let total = Int(exactly: duration.rounded()) else {
            return EpisodeMetadata.unknownLength
        }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// Formats a publication date with no time of day.
    ///
    /// `Calendar.current` and `TimeZone.current` follow the iPhone's
    /// settings, which is the recorded choice for this app.
    static func dateText(
        _ date: Date?,
        calendar: Calendar = .current,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        guard let date else {
            return EpisodeMetadata.unknownDate
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    /// Newest first. Episodes with no date sort after dated ones, then by
    /// title so the order stays stable across refreshes.
    static func sortedNewestFirst(_ episodes: [Episode]) -> [Episode] {
        episodes.sorted { lhs, rhs in
            switch (lhs.publishedAt, rhs.publishedAt) {
            case let (left?, right?):
                if left != right {
                    return left > right
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }
    }
}
