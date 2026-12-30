// RSSParser.swift
// Aggressive Sitting
//
// Parses a standard podcast RSS 2.0 document. Foundation's `XMLParser` is
// a SAX-style parser: it calls delegate methods as it walks the file,
// closer to a callback-driven C parser than to loading a DOM tree.

import Foundation

/// Channel-level result of parsing one RSS document.
struct ParsedFeed: Equatable {
    var title: String
    var artworkURL: URL?
    var episodes: [Episode]
}

enum RSSParserError: Error, Equatable {
    case invalidXML
    case notAFeed
}

/// Turns RSS bytes into a `ParsedFeed`.
///
/// Items without an audio enclosure are skipped, because they cannot be
/// streamed. Missing titles, dates, and durations are kept and displayed
/// with the fallbacks in `EpisodeMetadata`.
final class RSSParser: NSObject, XMLParserDelegate {
    private var channelTitle = ""
    private var channelArtworkURL: URL?
    private var episodes: [Episode] = []

    private var insideChannel = false
    private var insideItem = false
    private var insideChannelImage = false
    private var currentText = ""

    private var itemTitle = ""
    private var itemGUID = ""
    private var itemPubDate = ""
    private var itemDuration = ""
    private var itemEnclosureURL: URL?
    private var itemArtworkURL: URL?
    private var itemTranscripts: [EpisodeTranscript] = []

    private var parseFailed = false

    /// Parses `data` as UTF-8 RSS. Throws if the XML is broken or has no
    /// `<channel>` / playable structure we can recognize as a feed.
    func parse(data: Data) throws -> ParsedFeed {
        reset()
        let parser = XMLParser(data: data)
        parser.delegate = self
        // Keep prefixes such as `itunes:duration` so podcast tags stay
        // easy to recognize. Namespace processing would strip the prefix.
        parser.shouldProcessNamespaces = false
        let ok = parser.parse()
        if !ok || parseFailed {
            throw RSSParserError.invalidXML
        }
        if !insideChannel && channelTitle.isEmpty && episodes.isEmpty {
            throw RSSParserError.notAFeed
        }
        let title = channelTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedFeed(
            title: title.isEmpty ? "Untitled feed" : title,
            artworkURL: channelArtworkURL,
            episodes: EpisodeFormatting.sortedNewestFirst(episodes)
        )
    }

    // MARK: - XMLParserDelegate
    //
    // These methods are Objective-C callbacks. Swift exposes them because
    // this class inherits `NSObject` and adopts `XMLParserDelegate`.

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentText = ""
        switch elementName {
        case "channel":
            insideChannel = true
        case "item":
            insideItem = true
            resetItem()
        case "image":
            if !insideItem {
                insideChannelImage = true
            }
        case "enclosure":
            if insideItem, let url = Self.makeURL(attributeDict["url"]) {
                // Prefer audio enclosures. If the type is missing, still
                // accept the URL; many feeds omit `type`.
                let type = attributeDict["type"]?.lowercased() ?? ""
                if type.isEmpty || type.hasPrefix("audio/") || type == "application/octet-stream" {
                    itemEnclosureURL = url
                }
            }
        case "podcast:transcript":
            // The transcript tag is empty: url, type, language, and rel
            // are attributes, not child text. Collect every entry. Format
            // choice happens later and uses `type`, not `rel`.
            if insideItem, let transcript = Self.makeTranscript(attributeDict) {
                itemTranscripts.append(transcript)
            }
        case "itunes:image":
            if let href = attributeDict["href"], let url = Self.makeURL(href) {
                if insideItem {
                    itemArtworkURL = url
                } else if insideChannel {
                    channelArtworkURL = url
                }
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "title":
            if insideItem {
                itemTitle = text
            } else if insideChannel && !insideChannelImage && channelTitle.isEmpty {
                channelTitle = text
            }
        case "guid":
            if insideItem {
                itemGUID = text
            }
        case "pubDate":
            if insideItem {
                itemPubDate = text
            }
        case "itunes:duration":
            if insideItem {
                itemDuration = text
            }
        case "url":
            if insideChannelImage, channelArtworkURL == nil, let url = Self.makeURL(text) {
                channelArtworkURL = url
            }
        case "image":
            insideChannelImage = false
        case "item":
            finishItem()
            insideItem = false
        case "channel":
            insideChannel = false
        default:
            break
        }
        currentText = ""
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        parseFailed = true
    }

    // MARK: - Item assembly

    private func finishItem() {
        guard let audioURL = itemEnclosureURL else {
            return
        }
        let guid = itemGUID.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = guid.isEmpty ? audioURL.absoluteString : guid
        let title = itemTitle.isEmpty ? EpisodeMetadata.untitled : itemTitle
        let artwork = itemArtworkURL ?? channelArtworkURL
        let episode = Episode(
            id: id,
            title: title,
            publishedAt: Self.parsePubDate(itemPubDate),
            duration: Self.parseDuration(itemDuration),
            audioURL: audioURL,
            artworkURL: artwork,
            transcripts: itemTranscripts
        )
        episodes.append(episode)
    }

    private func resetItem() {
        itemTitle = ""
        itemGUID = ""
        itemPubDate = ""
        itemDuration = ""
        itemEnclosureURL = nil
        itemArtworkURL = nil
        itemTranscripts = []
    }

    private func reset() {
        channelTitle = ""
        channelArtworkURL = nil
        episodes = []
        insideChannel = false
        insideItem = false
        insideChannelImage = false
        currentText = ""
        parseFailed = false
        resetItem()
    }

    // MARK: - Field parsers

    /// Builds a transcript link when the tag has an HTTPS URL and a type.
    ///
    /// A missing URL or type is skipped. The rest of the episode is still
    /// playable. Non-HTTPS URLs are dropped for the same reason audio
    /// enclosures are: the app does not fetch HTTP assets.
    static func makeTranscript(_ attributes: [String: String]) -> EpisodeTranscript? {
        guard let url = makeURL(attributes["url"]) else { return nil }
        let type = attributes["type"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !type.isEmpty else { return nil }
        let language = attributes["language"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rel = attributes["rel"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return EpisodeTranscript(
            url: url,
            type: type,
            language: (language?.isEmpty == false) ? language : nil,
            rel: (rel?.isEmpty == false) ? rel : nil
        )
    }

    /// Accepts HTTPS URLs with a host. HTTP, FTP, file, and other schemes
    /// are rejected so the player never receives an asset App Transport
    /// Security will block, and so credentials stay on HTTPS.
    static func makeURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), CredentialPolicy.isHTTPSURL(url) else {
            return nil
        }
        // `isHTTPSURL` also rejects embedded usernames and passwords so
        // RSS-provided credentials cannot land in `state.json`.
        return url
    }

    /// Parses `itunes:duration`, which may be seconds, `MM:SS`, or `HH:MM:SS`.
    /// Overflowing, negative, or non-finite values become unknown rather
    /// than trapping.
    static func parseDuration(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let seconds = TimeInterval(trimmed), seconds.isFinite, seconds > 0, seconds < TimeInterval(Int.max) {
            return seconds
        }
        let parts = trimmed.split(separator: ":").map(String.init)
        guard (2...3).contains(parts.count) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }

        // `multipliedReportingOverflow` is Swift's checked arithmetic,
        // similar to testing a C multiply before it wraps.
        let seconds: Int
        if numbers.count == 3 {
            let hours = numbers[0].multipliedReportingOverflow(by: 3600)
            let minutes = numbers[1].multipliedReportingOverflow(by: 60)
            if hours.overflow || minutes.overflow { return nil }
            let hourPlusMinute = hours.partialValue.addingReportingOverflow(minutes.partialValue)
            if hourPlusMinute.overflow { return nil }
            let total = hourPlusMinute.partialValue.addingReportingOverflow(numbers[2])
            if total.overflow { return nil }
            seconds = total.partialValue
        } else {
            let minutes = numbers[0].multipliedReportingOverflow(by: 60)
            if minutes.overflow { return nil }
            let total = minutes.partialValue.addingReportingOverflow(numbers[1])
            if total.overflow { return nil }
            seconds = total.partialValue
        }
        return seconds > 0 ? TimeInterval(seconds) : nil
    }

    /// Parses common RSS `pubDate` formats. RSS 2.0 uses RFC 822 dates.
    static func parsePubDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let rfc822 = DateFormatter()
        rfc822.locale = Locale(identifier: "en_US_POSIX")
        rfc822.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "dd MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm Z"
        ] {
            rfc822.dateFormat = format
            if let date = rfc822.date(from: trimmed) {
                return date
            }
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: trimmed) {
            return date
        }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: trimmed)
    }
}
