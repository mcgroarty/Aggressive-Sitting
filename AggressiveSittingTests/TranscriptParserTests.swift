// TranscriptParserTests.swift
// Aggressive Sitting
//
// Transcript fixtures are fictional. No real podcast files are used.

import XCTest
@testable import AggressiveSitting

final class TranscriptParserTests: XCTestCase {
    func testParsesPodcastBoxStyleVTTWithWrappedLinesAndEntities() throws {
        // One cue per sentence, wrapped near 80 characters, with escaped
        // entities. This matches the shape of the owner's feed generator.
        let vtt = """
        WEBVTT

        00:00:00.000 --> 00:00:02.500
        Sit quietly &amp; notice the breath.

        00:00:02.500 --> 00:00:06.000
        This sentence is wrapped because the generator breaks lines near eighty
        characters, and it mentions &lt;silence&gt;.
        """
        let cues = try XCTUnwrap(TranscriptParser.parseVTT(vtt))
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].start, 0, accuracy: 0.0001)
        XCTAssertEqual(cues[0].end, 2.5, accuracy: 0.0001)
        XCTAssertEqual(cues[0].text, "Sit quietly & notice the breath.")
        XCTAssertEqual(
            cues[1].text,
            "This sentence is wrapped because the generator breaks lines near eighty characters, and it mentions <silence>."
        )
    }

    func testParsesHoursLessVTTTimesCueSettingsAndTags() throws {
        let vtt = """
        WEBVTT

        NOTE this block is ignored

        STYLE
        ::cue { color: white }

        intro
        00:01.000 --> 00:03.250 align:start
        <v Guide><i>Begin</i> here.</v>
        """
        let cues = try XCTUnwrap(TranscriptParser.parseVTT(vtt))
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues[0].start, 1, accuracy: 0.0001)
        XCTAssertEqual(cues[0].end, 3.25, accuracy: 0.0001)
        XCTAssertEqual(cues[0].text, "Begin here.")
    }

    func testParsesSRTWithCommaTimestamps() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:02,250
        First sentence.

        2
        00:00:02,250 --> 00:00:04,000
        Second &amp; last.
        """
        let cues = try XCTUnwrap(TranscriptParser.parseSRT(srt))
        XCTAssertEqual(cues.map(\.text), ["First sentence.", "Second & last."])
        XCTAssertEqual(cues[1].start, 2.25, accuracy: 0.0001)
    }

    func testMalformedTimestampsAreSkippedWithoutDroppingGoodCues() throws {
        let vtt = """
        WEBVTT

        not-a-time --> 00:00:02.000
        Broken cue.

        00:00:02.000 --> 00:00:03.000
        Good cue.
        """
        let cues = try XCTUnwrap(TranscriptParser.parseVTT(vtt))
        XCTAssertEqual(cues.map(\.text), ["Good cue."])
        XCTAssertNil(TranscriptParser.parseTimestamp("aa:bb", decimalSeparator: "."))
        XCTAssertNil(TranscriptParser.parseTimestamp("00:99:00.000", decimalSeparator: "."))
        XCTAssertNil(TranscriptParser.parseVTT("WEBVTT\n\nno cues here"))
    }

    func testCueLookupUsesStartInclusiveAndEndExclusiveBoundaries() {
        let cues = [
            TranscriptCue(id: 0, start: 0, end: 2, text: "One"),
            TranscriptCue(id: 1, start: 2, end: 4, text: "Two"),
            TranscriptCue(id: 2, start: 5, end: 6, text: "Three")
        ]
        XCTAssertEqual(TranscriptParser.cueIndex(at: 0, in: cues), 0)
        XCTAssertEqual(TranscriptParser.cueIndex(at: 1.999, in: cues), 0)
        // The end of one cue is the start of the next, so the next cue wins.
        XCTAssertEqual(TranscriptParser.cueIndex(at: 2, in: cues), 1)
        XCTAssertEqual(TranscriptParser.cueIndex(at: 4, in: cues), nil)
        XCTAssertEqual(TranscriptParser.cueIndex(at: 5, in: cues), 2)
        XCTAssertNil(TranscriptParser.cueIndex(at: 6, in: cues))
    }

    func testFormatSelectionPrefersVTTThenSRTThenPlainAndIgnoresRel() {
        let plain = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/ep.txt")!,
            type: "text/plain",
            language: "en",
            rel: "captions"
        )
        let srt = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/ep.srt")!,
            type: "application/x-subrip",
            language: "en",
            rel: "captions"
        )
        let vtt = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/ep.vtt")!,
            type: "text/vtt; charset=utf-8",
            language: "en",
            rel: nil
        )
        let html = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/ep.html")!,
            type: "text/html",
            language: "en",
            rel: nil
        )
        let ranked = TranscriptSelector.ranked([plain, html, srt, vtt])
        XCTAssertEqual(ranked.map(\.url.absoluteString), [
            "https://feeds.example.com/ep.vtt",
            "https://feeds.example.com/ep.srt",
            "https://feeds.example.com/ep.txt"
        ])
        XCTAssertTrue(TranscriptSelector.hasSupportedTranscript([plain]))
        XCTAssertFalse(TranscriptSelector.hasSupportedTranscript([html]))
    }

    func testLoaderFallsBackToPlainTextWhenTimedFileFails() async {
        let vtt = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/ep.vtt")!,
            type: "text/vtt",
            language: "en",
            rel: "captions"
        )
        let plain = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/ep.txt")!,
            type: "text/plain",
            language: "en",
            rel: "captions"
        )
        let fetcher = FakeTranscriptFetcher(payloads: [
            plain.url: Data("A quiet script.".utf8)
        ])
        let loader = TranscriptLoader(fetcher: fetcher)
        let parsed = await loader.load(
            transcripts: [vtt, plain],
            feedURL: URL(string: "https://feeds.example.com/show.xml")!,
            credentials: nil
        )
        XCTAssertEqual(parsed, .plain("A quiet script."))
        XCTAssertEqual(fetcher.requested, [vtt.url, plain.url])
    }
}

/// Returns canned transcript bytes and records the URLs that were asked for.
private final class FakeTranscriptFetcher: TranscriptFetching {
    var payloads: [URL: Data]
    var requested: [URL] = []

    init(payloads: [URL: Data]) {
        self.payloads = payloads
    }

    func fetchTranscriptData(
        url: URL,
        feedURL: URL,
        credentials: FeedCredentials?
    ) async throws -> Data {
        requested.append(url)
        guard let data = payloads[url] else {
            throw TranscriptLoadError.unavailable
        }
        return data
    }
}
