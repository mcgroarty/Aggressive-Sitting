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
            artworkURL: artwork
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

    /// Accepts absolute http or https URLs. Feed subscription itself still
    /// requires HTTPS; episode assets may be http on older podcast hosts,
    /// but credentials are never attached to a non-HTTPS request.
    static func makeURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme != nil else {
            return nil
        }
        return url
    }

    /// Parses `itunes:duration`, which may be seconds, `MM:SS`, or `HH:MM:SS`.
    static func parseDuration(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let seconds = TimeInterval(trimmed), seconds > 0 {
            return seconds
        }
        let parts = trimmed.split(separator: ":").map(String.init)
        guard (2...3).contains(parts.count) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count else { return nil }
        let seconds: Int
        if numbers.count == 3 {
            seconds = numbers[0] * 3600 + numbers[1] * 60 + numbers[2]
        } else {
            seconds = numbers[0] * 60 + numbers[1]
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
