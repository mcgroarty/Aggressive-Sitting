// TranscriptParser.swift
// Aggressive Sitting
//
// Hand-written WebVTT and SubRip parsers. No third-party library is used.
// The player highlights one cue at a time, so each cue is one sentence
// when the feed provides sentence-level timings.

import Foundation

/// One timed sentence, or one caption cue, from a VTT or SRT file.
struct TranscriptCue: Identifiable, Equatable, Hashable {
    /// Position in the parsed list. Stable for one loaded transcript.
    var id: Int

    /// Cue start, in seconds from the beginning of the episode.
    var start: TimeInterval

    /// Cue end, in seconds. A cue is current while start <= time < end.
    var end: TimeInterval

    /// Display text after entity unescaping and tag stripping.
    var text: String
}

/// Result of reading one transcript file.
enum ParsedTranscript: Equatable {
    /// Timed cues, already sorted by start time.
    case timed([TranscriptCue])

    /// Untimed script text.
    case plain(String)
}

enum TranscriptParseError: Error, Equatable {
    case empty
    case noCues
    case invalidText
}

/// Parses the transcript formats this app supports.
enum TranscriptParser {
    /// Largest transcript the app will keep in memory. Feeds are expected
    /// to publish short scripts; this cap stops a bad URL from filling RAM.
    static let maximumByteCount = 1_048_576

    /// Parses `data` according to a MIME type. Unsupported types return nil
    /// so the caller can try the next candidate.
    static func parse(data: Data, type: String) -> ParsedTranscript? {
        guard data.count <= maximumByteCount else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        switch TranscriptFormat.normalized(type) {
        case .vtt:
            guard let cues = parseVTT(text), !cues.isEmpty else { return nil }
            return .timed(cues)
        case .srt:
            guard let cues = parseSRT(text), !cues.isEmpty else { return nil }
            return .timed(cues)
        case .plain:
            let plain = plainText(from: text)
            return plain.isEmpty ? nil : .plain(plain)
        case .unsupported:
            return nil
        }
    }

    /// Parses WebVTT. Returns nil when the file has no usable cues.
    ///
    /// A bad timestamp skips that cue. It does not throw, because one
    /// broken cue should not hide the rest of the transcript.
    static func parseVTT(_ raw: String) -> [TranscriptCue]? {
        let text = stripBOM(raw).replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        if index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("WEBVTT") {
            index += 1
        }

        var cues: [TranscriptCue] = []
        while index < lines.count {
            // Skip blank lines between blocks.
            if lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                index += 1
                continue
            }

            let header = lines[index].trimmingCharacters(in: .whitespaces)
            // NOTE, STYLE, and REGION blocks run until the next blank line.
            if header == "NOTE" || header.hasPrefix("NOTE ") || header.hasPrefix("NOTE\t")
                || header == "STYLE" || header == "REGION" {
                index += 1
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    index += 1
                }
                continue
            }

            // A cue may start with an identifier line, then the timestamp.
            var timingLine = lines[index]
            if !timingLine.contains("-->") {
                index += 1
                guard index < lines.count else { break }
                timingLine = lines[index]
            }
            index += 1

            guard let timing = parseTimingLine(timingLine, decimalSeparator: ".") else {
                // Skip the rest of this malformed cue.
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    index += 1
                }
                continue
            }

            var cueLines: [String] = []
            while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                cueLines.append(lines[index])
                index += 1
            }
            let cueText = cleanedCueText(cueLines.joined(separator: " "))
            guard !cueText.isEmpty, timing.end >= timing.start else { continue }
            cues.append(TranscriptCue(id: cues.count, start: timing.start, end: timing.end, text: cueText))
        }

        return cues.isEmpty ? nil : cues.sorted { $0.start < $1.start }.enumerated().map { offset, cue in
            var copy = cue
            copy.id = offset
            return copy
        }
    }

    /// Parses SubRip. Hours may be omitted. The decimal mark is a comma,
    /// but a period is accepted too so a slightly nonstandard file still loads.
    static func parseSRT(_ raw: String) -> [TranscriptCue]? {
        let text = stripBOM(raw).replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = text.components(separatedBy: "\n\n")
        var cues: [TranscriptCue] = []
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard !lines.isEmpty else { continue }
            // The first line is often a cue number. If it is not a timing
            // line, the timing line is the next one.
            let timingIndex = lines[0].contains("-->") ? 0 : 1
            guard timingIndex < lines.count else { continue }
            let separator: Character = lines[timingIndex].contains(",") ? "," : "."
            guard let timing = parseTimingLine(lines[timingIndex], decimalSeparator: separator) else {
                continue
            }
            let cueText = cleanedCueText(lines.dropFirst(timingIndex + 1).joined(separator: " "))
            guard !cueText.isEmpty, timing.end >= timing.start else { continue }
            cues.append(TranscriptCue(id: cues.count, start: timing.start, end: timing.end, text: cueText))
        }
        guard !cues.isEmpty else { return nil }
        // Lookup uses binary search, so cues must be ordered by start.
        return cues.sorted { $0.start < $1.start }.enumerated().map { offset, cue in
            var copy = cue
            copy.id = offset
            return copy
        }
    }

    /// Finds the cue that should be highlighted at `time`.
    ///
    /// Cues are sorted by start. The search is binary, so a long transcript
    /// stays cheap on every playback tick. A cue is current from its start
    /// up to, but not including, its end. At an exact boundary the next cue
    /// wins. A gap between cues highlights nothing.
    static func cueIndex(at time: TimeInterval, in cues: [TranscriptCue]) -> Int? {
        guard time.isFinite, !cues.isEmpty else { return nil }
        var low = 0
        var high = cues.count - 1
        var candidate: Int?
        while low <= high {
            let mid = (low + high) / 2
            if cues[mid].start <= time {
                candidate = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        guard let candidate else { return nil }
        let cue = cues[candidate]
        guard time < cue.end else { return nil }
        return candidate
    }

    // MARK: - Timing

    private static func parseTimingLine(
        _ line: String,
        decimalSeparator: Character
    ) -> (start: TimeInterval, end: TimeInterval)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2 else { return nil }
        guard let start = parseTimestamp(parts[0], decimalSeparator: decimalSeparator) else { return nil }
        // Cue settings such as `align:start` follow the end timestamp.
        let endToken = parts[1].trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? ""
        guard let end = parseTimestamp(endToken, decimalSeparator: decimalSeparator) else { return nil }
        return (start, end)
    }

    /// Parses `HH:MM:SS.mmm`, `MM:SS.mmm`, or the SubRip comma form.
    /// Returns nil for malformed input instead of trapping.
    static func parseTimestamp(_ raw: String, decimalSeparator: Character) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pieces = trimmed.split(separator: decimalSeparator, omittingEmptySubsequences: false)
        guard pieces.count == 1 || pieces.count == 2 else { return nil }

        let clock = pieces[0].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (2...3).contains(clock.count) else { return nil }
        let numbers = clock.compactMap { Int($0) }
        guard numbers.count == clock.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }

        let hours: Int
        let minutes: Int
        let seconds: Int
        if numbers.count == 3 {
            hours = numbers[0]
            minutes = numbers[1]
            seconds = numbers[2]
        } else {
            hours = 0
            minutes = numbers[0]
            seconds = numbers[1]
        }
        guard minutes < 60, seconds < 60 else { return nil }

        var fraction = 0.0
        if pieces.count == 2 {
            let digits = String(pieces[1])
            guard !digits.isEmpty, digits.allSatisfy(\.isNumber), digits.count <= 3 else { return nil }
            guard let millis = Int(digits) else { return nil }
            // "5" means 500 ms in a 3-digit field only if we pad on the
            // right. Podcast timestamps use three digits; shorter fractions
            // are treated as the leading digits of that field.
            let scale = pow(10.0, Double(digits.count))
            fraction = Double(millis) / scale
        }

        let total = Double(hours * 3600 + minutes * 60 + seconds) + fraction
        guard total.isFinite else { return nil }
        return total
    }

    // MARK: - Text cleanup

    /// Joins wrapped cue lines, unescapes entities, and removes simple tags.
    static func cleanedCueText(_ raw: String) -> String {
        // Strip tags before unescaping. Otherwise `&lt;silence&gt;` becomes
        // `<silence>` and the tag stripper would delete the word.
        let stripped = stripTags(raw)
        let unescaped = unescapeEntities(stripped)
        return unescaped
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func plainText(from raw: String) -> String {
        unescapeEntities(stripBOM(raw))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Unescapes the entities podcast-box writes into cue text.
    static func unescapeEntities(_ raw: String) -> String {
        var text = raw
        // Replace `&amp;` last so `&amp;lt;` does not become `<`.
        let replacements = [
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&amp;", "&")
        ]
        for (entity, value) in replacements {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text
    }

    /// Removes simple tags such as `<v Speaker>`, `<i>`, and `</i>`.
    /// The text between tags is kept.
    static func stripTags(_ raw: String) -> String {
        var result = ""
        var insideTag = false
        for character in raw {
            if character == "<" {
                insideTag = true
                continue
            }
            if character == ">" && insideTag {
                insideTag = false
                continue
            }
            if !insideTag {
                result.append(character)
            }
        }
        return result
    }

    private static func stripBOM(_ raw: String) -> String {
        if raw.hasPrefix("\u{FEFF}") {
            return String(raw.dropFirst())
        }
        return raw
    }
}

/// Supported transcript formats, plus the unsupported types the app ignores.
enum TranscriptFormat: Equatable {
    case vtt
    case srt
    case plain
    case unsupported

    /// MIME types may include parameters, such as `text/vtt; charset=utf-8`.
    static func normalized(_ raw: String) -> TranscriptFormat {
        let mime = raw.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        switch mime {
        case "text/vtt":
            return .vtt
        case "application/x-subrip", "application/srt", "text/srt":
            return .srt
        case "text/plain":
            return .plain
        default:
            return .unsupported
        }
    }

    /// Lower rank is preferred: VTT, then SRT, then plain text.
    var rank: Int {
        switch self {
        case .vtt: return 0
        case .srt: return 1
        case .plain: return 2
        case .unsupported: return 3
        }
    }
}

/// Chooses which transcript links to try, and in what order.
enum TranscriptSelector {
    /// Supported transcripts, best format first. Within one format, an
    /// English link is preferred, then the order from the feed.
    ///
    /// `rel` is ignored. A plain-text file marked `captions` is still
    /// treated as plain text.
    static func ranked(_ transcripts: [EpisodeTranscript]) -> [EpisodeTranscript] {
        transcripts
            .filter { TranscriptFormat.normalized($0.type) != .unsupported }
            .sorted { left, right in
                let leftFormat = TranscriptFormat.normalized(left.type)
                let rightFormat = TranscriptFormat.normalized(right.type)
                if leftFormat.rank != rightFormat.rank {
                    return leftFormat.rank < rightFormat.rank
                }
                let leftEnglish = isEnglish(left.language)
                let rightEnglish = isEnglish(right.language)
                if leftEnglish != rightEnglish {
                    return leftEnglish && !rightEnglish
                }
                return false
            }
    }

    /// True when the episode has at least one transcript this app can show.
    static func hasSupportedTranscript(_ transcripts: [EpisodeTranscript]) -> Bool {
        transcripts.contains { TranscriptFormat.normalized($0.type) != .unsupported }
    }

    private static func isEnglish(_ language: String?) -> Bool {
        guard let language else { return false }
        let lowered = language.lowercased()
        return lowered == "en" || lowered.hasPrefix("en-")
    }
}
