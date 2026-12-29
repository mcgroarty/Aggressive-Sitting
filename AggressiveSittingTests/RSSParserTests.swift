// RSSParserTests.swift
// Aggressive Sitting
//
// Parses a fictional RSS fixture. No real podcast feeds are used.

import XCTest
@testable import AggressiveSitting

final class RSSParserTests: XCTestCase {
    func testParsesChannelTitleArtworkAndPlayableEpisodes() throws {
        let parsed = try parseFixture()
        XCTAssertEqual(parsed.title, "Example Meditation Podcast")
        XCTAssertEqual(parsed.artworkURL?.absoluteString, "https://feeds.example.com/artwork/channel.png")
        XCTAssertEqual(parsed.episodes.count, 3)
        XCTAssertFalse(parsed.episodes.contains(where: { $0.id == "episode-no-audio" }))
    }

    func testOrdersEpisodesNewestFirstAndPutsUndatedLast() throws {
        let parsed = try parseFixture()
        XCTAssertEqual(parsed.episodes.map(\.id), ["episode-newer", "episode-older", "episode-untitled"])
    }

    func testMissingTitleUsesFallback() throws {
        let parsed = try parseFixture()
        let untitled = try XCTUnwrap(parsed.episodes.first(where: { $0.id == "episode-untitled" }))
        XCTAssertEqual(untitled.title, EpisodeMetadata.untitled)
        XCTAssertNil(untitled.publishedAt)
        XCTAssertNil(untitled.duration)
    }

    func testParsesDurationFormats() {
        XCTAssertEqual(RSSParser.parseDuration("1800"), 1800)
        XCTAssertEqual(RSSParser.parseDuration("10:00"), 600)
        XCTAssertEqual(RSSParser.parseDuration("1:02:03"), 3723)
        XCTAssertNil(RSSParser.parseDuration(""))
    }

    func testInvalidXMLThrows() {
        let parser = RSSParser()
        XCTAssertThrowsError(try parser.parse(data: Data("<not-closed>".utf8)))
    }

    func testCDATATitlesAndGUIDsArePreserved() throws {
        // Apple's XMLParser forwards CDATA to foundCharacters when
        // foundCDATA is not implemented. This regression test checks that
        // CDATA titles and GUIDs survive without a separate callback.
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0">
          <channel>
            <title><![CDATA[CDATA Meditation Feed]]></title>
            <item>
              <title><![CDATA[CDATA Episode]]></title>
              <guid><![CDATA[cdata-guid-1]]></guid>
              <enclosure url="https://feeds.example.com/audio/cdata.mp3" type="audio/mpeg"/>
            </item>
          </channel>
        </rss>
        """
        let parsed = try RSSParser().parse(data: Data(xml.utf8))
        XCTAssertEqual(parsed.title, "CDATA Meditation Feed")
        XCTAssertEqual(parsed.episodes.first?.title, "CDATA Episode")
        XCTAssertEqual(parsed.episodes.first?.id, "cdata-guid-1")
    }

    func testRejectsNonHTTPSEnclosures() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0">
          <channel>
            <title>Example Meditation Podcast</title>
            <item>
              <title>HTTP Episode</title>
              <guid>http-episode</guid>
              <enclosure url="http://feeds.example.com/audio/http.mp3" type="audio/mpeg"/>
            </item>
            <item>
              <title>FTP Episode</title>
              <guid>ftp-episode</guid>
              <enclosure url="ftp://feeds.example.com/audio/ftp.mp3" type="audio/mpeg"/>
            </item>
            <item>
              <title>HTTPS Episode</title>
              <guid>https-episode</guid>
              <enclosure url="https://feeds.example.com/audio/https.mp3" type="audio/mpeg"/>
            </item>
          </channel>
        </rss>
        """
        let parsed = try RSSParser().parse(data: Data(xml.utf8))
        XCTAssertEqual(parsed.episodes.map(\.id), ["https-episode"])
    }

    func testRejectsAssetURLsWithEmbeddedCredentials() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0">
          <channel>
            <title>Example Meditation Podcast</title>
            <item>
              <title>Credentialed Episode</title>
              <guid>credentialed-episode</guid>
              <enclosure url="https://listener:secret@feeds.example.com/audio/one.mp3" type="audio/mpeg"/>
            </item>
            <item>
              <title>HTTPS Episode</title>
              <guid>https-episode</guid>
              <enclosure url="https://feeds.example.com/audio/https.mp3" type="audio/mpeg"/>
            </item>
          </channel>
        </rss>
        """
        let parsed = try RSSParser().parse(data: Data(xml.utf8))
        XCTAssertEqual(parsed.episodes.map(\.id), ["https-episode"])
    }

    func testOverflowingDurationsBecomeUnknown() {
        XCTAssertNil(RSSParser.parseDuration("9223372036854775807:00"))
        XCTAssertNil(RSSParser.parseDuration("1e20"))
        XCTAssertNil(RSSParser.parseDuration("-10"))
    }

    private func parseFixture() throws -> ParsedFeed {
        let bundle = Bundle(for: RSSParserTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "sample-feed", withExtension: "xml"))
        let data = try Data(contentsOf: url)
        return try RSSParser().parse(data: data)
    }
}
