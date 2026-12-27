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

    private func parseFixture() throws -> ParsedFeed {
        let bundle = Bundle(for: RSSParserTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "sample-feed", withExtension: "xml"))
        let data = try Data(contentsOf: url)
        return try RSSParser().parse(data: data)
    }
}
