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

    func testOverflowingTimestampsAreRejectedWithoutCrashing() throws {
        // `Int.max` hours cannot be multiplied by 3600. The parser must
        // return nil instead of trapping, and a later good cue must remain.
        XCTAssertNil(
            TranscriptParser.parseTimestamp("9223372036854775807:00:00.000", decimalSeparator: ".")
        )
        let vtt = """
        WEBVTT

        9223372036854775807:00:00.000 --> 9223372036854775807:00:01.000
        Overflow cue.

        00:00:01.000 --> 00:00:02.000
        Safe cue.
        """
        let cues = try XCTUnwrap(TranscriptParser.parseVTT(vtt))
        XCTAssertEqual(cues.map(\.text), ["Safe cue."])
    }

    func testSRTTreatsWhitespaceOnlyLinesAsCueSeparators() throws {
        // The blank line between cues contains spaces and a tab. Splitting
        // only on "\n\n" would merge these into one cue.
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nFirst sentence.\n   \t\n2\n00:00:02,000 --> 00:00:03,000\nSecond sentence.\n"
        let cues = try XCTUnwrap(TranscriptParser.parseSRT(srt))
        XCTAssertEqual(cues.map(\.text), ["First sentence.", "Second sentence."])
    }

    func testVTTHeaderLinesDoNotHideTheFirstCue() throws {
        let vtt = """
        WEBVTT
        Kind: captions
        Language: en

        00:00:01.000 --> 00:00:02.000
        First sentence.
        """
        let cues = try XCTUnwrap(TranscriptParser.parseVTT(vtt))
        XCTAssertEqual(cues.map(\.text), ["First sentence."])
    }

    func testVTTIdentifierOnlyBlockDoesNotHideTheNextCue() throws {
        let vtt = """
        WEBVTT

        unused-id

        00:00:01.000 --> 00:00:02.000
        Kept sentence.
        """
        let cues = try XCTUnwrap(TranscriptParser.parseVTT(vtt))
        XCTAssertEqual(cues.map(\.text), ["Kept sentence."])
    }

    func testVTTEntitiesDecodeInOnePass() {
        XCTAssertEqual(TranscriptParser.unescapeEntities("Sit&nbsp;quietly"), "Sit\u{00A0}quietly")
        XCTAssertEqual(TranscriptParser.unescapeEntities("&lrm;left&rlm;"), "\u{200E}left\u{200F}")
        // One pass leaves the escaped less-than sign. A second pass would
        // turn it into `<`.
        XCTAssertEqual(TranscriptParser.unescapeEntities("&amp;lt;"), "&lt;")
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

    func testOverlappingCuesHighlightTheMostRecentlyStartedActiveCue() {
        // The long cue stays active after the short cue ends. At 4 seconds
        // the short cue is over, but the long cue must still be highlighted.
        let cues = [
            TranscriptCue(id: 0, start: 0, end: 10, text: "Long"),
            TranscriptCue(id: 1, start: 2, end: 3, text: "Short")
        ]
        XCTAssertEqual(TranscriptParser.cueIndex(at: 1, in: cues), 0)
        XCTAssertEqual(TranscriptParser.cueIndex(at: 2.5, in: cues), 1)
        XCTAssertEqual(TranscriptParser.cueIndex(at: 4, in: cues), 0)
        XCTAssertNil(TranscriptParser.cueIndex(at: 10, in: cues))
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
            feedID: UUID(),
            feedURL: URL(string: "https://feeds.example.com/show.xml")!,
            credentials: nil
        )
        XCTAssertEqual(parsed, .plain("A quiet script."))
        XCTAssertEqual(fetcher.requested, [vtt.url, plain.url])
    }

    func testLoaderTriesEveryPlainTextCandidateAfterEarlierFailures() async {
        let firstPlain = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/first.txt")!,
            type: "text/plain",
            language: "en",
            rel: nil
        )
        let secondPlain = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/second.txt")!,
            type: "text/plain",
            language: "en",
            rel: nil
        )
        let fetcher = FakeTranscriptFetcher(payloads: [
            secondPlain.url: Data("Second script.".utf8)
        ])
        let loader = TranscriptLoader(fetcher: fetcher)
        let parsed = await loader.load(
            transcripts: [firstPlain, secondPlain],
            feedID: UUID(),
            feedURL: URL(string: "https://feeds.example.com/show.xml")!,
            credentials: nil
        )
        XCTAssertEqual(parsed, .plain("Second script."))
        XCTAssertEqual(fetcher.requested, [firstPlain.url, secondPlain.url])
    }

    func testLoaderTriesEveryTimedCandidateBeforeFallingBack() async {
        let firstVTT = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/first.vtt")!,
            type: "text/vtt",
            language: "en",
            rel: nil
        )
        let secondVTT = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/second.vtt")!,
            type: "text/vtt",
            language: "en",
            rel: nil
        )
        let plain = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/ep.txt")!,
            type: "text/plain",
            language: "en",
            rel: nil
        )
        let vtt = """
        WEBVTT

        00:00:00.000 --> 00:00:01.000
        Second timed file.
        """
        let fetcher = FakeTranscriptFetcher(payloads: [
            secondVTT.url: Data(vtt.utf8),
            plain.url: Data("Plain fallback.".utf8)
        ])
        let loader = TranscriptLoader(fetcher: fetcher)
        let parsed = await loader.load(
            transcripts: [firstVTT, secondVTT, plain],
            feedID: UUID(),
            feedURL: URL(string: "https://feeds.example.com/show.xml")!,
            credentials: nil
        )
        guard case .timed(let cues) = parsed else {
            return XCTFail("Expected the second VTT file")
        }
        XCTAssertEqual(cues.map(\.text), ["Second timed file."])
        XCTAssertEqual(fetcher.requested, [firstVTT.url, secondVTT.url])
    }

    func testLoaderCacheEvictsTheLeastRecentlyUsedTranscript() async {
        let feedURL = URL(string: "https://feeds.example.com/show.xml")!
        let feedID = UUID()
        var transcripts: [EpisodeTranscript] = []
        var payloads: [URL: Data] = [:]
        // One more transcript than the cache can hold.
        for index in 0...TranscriptLoader.cacheLimit {
            let url = URL(string: "https://feeds.example.com/ep-\(index).txt")!
            transcripts.append(
                EpisodeTranscript(url: url, type: "text/plain", language: "en", rel: nil)
            )
            payloads[url] = Data("Script \(index).".utf8)
        }
        let fetcher = FakeTranscriptFetcher(payloads: payloads)
        let loader = TranscriptLoader(fetcher: fetcher)
        for transcript in transcripts {
            _ = await loader.load(transcripts: [transcript], feedID: feedID, feedURL: feedURL, credentials: nil)
        }
        // The first file was pushed out, so loading it again fetches again.
        _ = await loader.load(transcripts: [transcripts[0]], feedID: feedID, feedURL: feedURL, credentials: nil)
        XCTAssertEqual(fetcher.requested.filter { $0 == transcripts[0].url }.count, 2)
        // The newest file is still cached.
        _ = await loader.load(
            transcripts: [transcripts[TranscriptLoader.cacheLimit]],
            feedID: feedID,
            feedURL: feedURL,
            credentials: nil
        )
        XCTAssertEqual(
            fetcher.requested.filter { $0 == transcripts[TranscriptLoader.cacheLimit].url }.count,
            1
        )
    }

    func testLoaderKeepsSeparateCacheEntriesForDifferentFeeds() async {
        let transcript = EpisodeTranscript(
            url: URL(string: "https://cdn.example.com/shared.txt")!,
            type: "text/plain",
            language: "en",
            rel: nil
        )
        let fetcher = FakeTranscriptFetcher(payloads: [
            transcript.url: Data("Shared path.".utf8)
        ])
        let loader = TranscriptLoader(fetcher: fetcher)
        _ = await loader.load(
            transcripts: [transcript],
            feedID: UUID(),
            feedURL: URL(string: "https://feeds.example.com/one.xml")!,
            credentials: nil
        )
        _ = await loader.load(
            transcripts: [transcript],
            feedID: UUID(),
            feedURL: URL(string: "https://feeds.example.com/two.xml")!,
            credentials: nil
        )
        // Same transcript URL, different feeds: the second feed must fetch.
        XCTAssertEqual(fetcher.requested, [transcript.url, transcript.url])
    }

    func testInvalidatingAFeedDropsCacheAndIgnoresALateDownload() async {
        let transcript = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/ep.txt")!,
            type: "text/plain",
            language: "en",
            rel: nil
        )
        let feedID = UUID()
        let feedURL = URL(string: "https://feeds.example.com/show.xml")!
        let fetcher = HoldingTranscriptFetcher(payload: Data("Old script.".utf8))
        let loader = TranscriptLoader(fetcher: fetcher)

        let loadTask = Task {
            await loader.load(
                transcripts: [transcript],
                feedID: feedID,
                feedURL: feedURL,
                credentials: nil
            )
        }
        await fetcher.waitUntilStarted()
        loader.invalidate(feedID: feedID)
        fetcher.release()
        let late = await loadTask.value
        XCTAssertNil(late)

        fetcher.payload = Data("New script.".utf8)
        let reloaded = await loader.load(
            transcripts: [transcript],
            feedID: UUID(),
            feedURL: feedURL,
            credentials: nil
        )
        XCTAssertEqual(reloaded, .plain("New script."))
        XCTAssertEqual(fetcher.requestCount, 2)
    }

    func testRemovingAFeedStopsFallbackToTheNextTranscript() async {
        let first = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/first.vtt")!,
            type: "text/vtt",
            language: "en",
            rel: nil
        )
        let second = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/second.txt")!,
            type: "text/plain",
            language: "en",
            rel: nil
        )
        let feedID = UUID()
        let fetcher = HoldingTranscriptFetcher(payload: Data("Old script.".utf8))
        let loader = TranscriptLoader(fetcher: fetcher)
        let loadTask = Task {
            await loader.load(
                transcripts: [first, second],
                feedID: feedID,
                feedURL: URL(string: "https://feeds.example.com/show.xml")!,
                credentials: FeedCredentials(username: "listener", password: "secret")
            )
        }
        await fetcher.waitUntilStarted()
        loader.invalidate(feedID: feedID)
        fetcher.release()
        let late = await loadTask.value
        XCTAssertNil(late)
        // The plain-text fallback must not start after the feed is gone.
        XCTAssertEqual(fetcher.requestCount, 1)
    }

    func testOversizedTranscriptDownloadIsCancelled() async throws {
        OversizedTranscriptProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OversizedTranscriptProtocol.self]
        let client = TranscriptClient(configuration: configuration)
        do {
            _ = try await client.fetchTranscriptData(
                url: URL(string: "https://feeds.example.com/big.txt")!,
                feedURL: URL(string: "https://feeds.example.com/show.xml")!,
                credentials: nil
            )
            XCTFail("Expected the size cap to reject the download")
        } catch let error as TranscriptLoadError {
            XCTAssertEqual(error, .tooLarge)
        }
        // The stub records cancellation. Give the session a moment to
        // deliver stopLoading after invalidateAndCancel.
        let deadline = Date().addingTimeInterval(2)
        while !OversizedTranscriptProtocol.wasStopped && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(OversizedTranscriptProtocol.wasStopped)
    }

    func testStreamingTranscriptWithoutContentLengthIsCancelledAtTheSizeCap() async throws {
        StreamingOversizedTranscriptProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamingOversizedTranscriptProtocol.self]
        let client = TranscriptClient(configuration: configuration)
        do {
            _ = try await client.fetchTranscriptData(
                url: URL(string: "https://feeds.example.com/stream.txt")!,
                feedURL: URL(string: "https://feeds.example.com/show.xml")!,
                credentials: nil
            )
            XCTFail("Expected the streaming size cap to reject the download")
        } catch let error as TranscriptLoadError {
            XCTAssertEqual(error, .tooLarge)
        }
        let deadline = Date().addingTimeInterval(2)
        while !StreamingOversizedTranscriptProtocol.wasStopped && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(StreamingOversizedTranscriptProtocol.wasStopped)
        XCTAssertGreaterThan(StreamingOversizedTranscriptProtocol.deliveredByteCount, TranscriptParser.maximumByteCount)
    }
}

/// Loads transcripts for two feeds that reuse one episode GUID.
@MainActor
final class TranscriptIdentityTests: XCTestCase {
    func testReusedEpisodeIDDoesNotReuseAnotherFeedsTranscript() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AggressiveSittingTranscriptTests-\(UUID().uuidString)", isDirectory: true)
        let firstTranscript = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/one.txt")!,
            type: "text/plain",
            language: "en",
            rel: nil
        )
        let secondTranscript = EpisodeTranscript(
            url: URL(string: "https://other.example.com/two.txt")!,
            type: "text/plain",
            language: "en",
            rel: nil
        )
        let client = FeedClientByURL(feeds: [
            URL(string: "https://feeds.example.com/one.xml")!: ParsedFeed(
                title: "First Podcast",
                artworkURL: nil,
                episodes: [
                    Episode(
                        id: "shared-guid",
                        title: "First Episode",
                        audioURL: URL(string: "https://feeds.example.com/one.mp3")!,
                        transcripts: [firstTranscript]
                    )
                ]
            ),
            URL(string: "https://other.example.com/two.xml")!: ParsedFeed(
                title: "Second Podcast",
                artworkURL: nil,
                episodes: [
                    Episode(
                        id: "shared-guid",
                        title: "Second Episode",
                        audioURL: URL(string: "https://other.example.com/two.mp3")!,
                        transcripts: [secondTranscript]
                    )
                ]
            )
        ])
        let fetcher = FakeTranscriptFetcher(payloads: [
            firstTranscript.url: Data("First feed script.".utf8),
            secondTranscript.url: Data("Second feed script.".utf8)
        ])
        let store = AppStore(
            persistence: PersistenceStore(directory: directory),
            credentials: MemoryCredentialStore(),
            client: client,
            health: MemoryHealthStore(),
            artworkCache: ArtworkCache(directory: directory.appendingPathComponent("art", isDirectory: true)),
            player: PlaybackController(),
            transcriptLoader: TranscriptLoader(fetcher: fetcher)
        )
        store.load()
        _ = await store.addFeed(urlString: "https://feeds.example.com/one.xml", username: "", password: "")
        _ = await store.addFeed(urlString: "https://other.example.com/two.xml", username: "", password: "")
        let firstFeed = try XCTUnwrap(store.feeds.first { $0.url.host == "feeds.example.com" })
        let secondFeed = try XCTUnwrap(store.feeds.first { $0.url.host == "other.example.com" })

        store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: firstFeed.id,
                episodeID: "shared-guid",
                title: "First Episode",
                isPlaying: true,
                position: 0,
                duration: 10,
                artworkURL: nil
            )
        )
        await store.loadTranscriptForCurrentEpisode()
        XCTAssertEqual(store.transcriptState, .plain("First feed script."))

        store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: secondFeed.id,
                episodeID: "shared-guid",
                title: "Second Episode",
                isPlaying: true,
                position: 0,
                duration: 10,
                artworkURL: nil
            )
        )
        await store.loadTranscriptForCurrentEpisode()
        XCTAssertEqual(store.transcriptState, .plain("Second feed script."))
    }

    func testRemovingAndReaddingTheSameFeedDoesNotReuseTheOldTranscript() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AggressiveSittingTranscriptReadd-\(UUID().uuidString)", isDirectory: true)
        let transcript = EpisodeTranscript(
            url: URL(string: "https://feeds.example.com/ep.txt")!,
            type: "text/plain",
            language: "en",
            rel: nil
        )
        let feedURL = URL(string: "https://feeds.example.com/show.xml")!
        let client = FeedClientByURL(feeds: [
            feedURL: ParsedFeed(
                title: "Example Podcast",
                artworkURL: nil,
                episodes: [
                    Episode(
                        id: "episode-1",
                        title: "Sitting",
                        audioURL: URL(string: "https://feeds.example.com/ep.mp3")!,
                        transcripts: [transcript]
                    )
                ]
            )
        ])
        let fetcher = HoldingTranscriptFetcher(payload: Data("Old script.".utf8))
        let loader = TranscriptLoader(fetcher: fetcher)
        let store = AppStore(
            persistence: PersistenceStore(directory: directory),
            credentials: MemoryCredentialStore(),
            client: client,
            health: MemoryHealthStore(),
            artworkCache: ArtworkCache(directory: directory.appendingPathComponent("art", isDirectory: true)),
            player: PlaybackController(),
            transcriptLoader: loader
        )
        store.load()
        _ = await store.addFeed(urlString: feedURL.absoluteString, username: "listener", password: "old-secret")
        let firstFeed = try XCTUnwrap(store.feeds.first)
        store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: firstFeed.id,
                episodeID: "episode-1",
                title: "Sitting",
                isPlaying: true,
                position: 0,
                duration: 10,
                artworkURL: nil
            )
        )

        let loadTask = Task { await store.loadTranscriptForCurrentEpisode() }
        await fetcher.waitUntilStarted()
        store.removeFeed(firstFeed)
        fetcher.release()
        await loadTask.value

        fetcher.payload = Data("New script.".utf8)
        _ = await store.addFeed(urlString: feedURL.absoluteString, username: "listener", password: "new-secret")
        let secondFeed = try XCTUnwrap(store.feeds.first)
        XCTAssertNotEqual(secondFeed.id, firstFeed.id)
        store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: secondFeed.id,
                episodeID: "episode-1",
                title: "Sitting",
                isPlaying: true,
                position: 0,
                duration: 10,
                artworkURL: nil
            )
        )
        await store.loadTranscriptForCurrentEpisode()
        XCTAssertEqual(store.transcriptState, .plain("New script."))
        XCTAssertEqual(fetcher.requestCount, 2)
    }
}

/// Returns a different parsed feed for each subscribed URL.
private final class FeedClientByURL: FeedFetching {
    var feeds: [URL: ParsedFeed]

    init(feeds: [URL: ParsedFeed]) {
        self.feeds = feeds
    }

    func fetchFeed(url: URL, credentials: FeedCredentials?) async throws -> ParsedFeed {
        guard let feed = feeds[url] else { throw TranscriptLoadError.unavailable }
        return feed
    }

    func fetchData(url: URL, feedURL: URL, credentials: FeedCredentials?) async throws -> Data {
        Data()
    }
}

/// Holds the first download until the test releases it, so removal can
/// happen while the load is still in flight.
private final class HoldingTranscriptFetcher: TranscriptFetching, @unchecked Sendable {
    var payload: Data
    private(set) var requestCount = 0
    private var started = false
    private var released = false
    private let lock = NSLock()

    init(payload: Data) {
        self.payload = payload
    }

    func fetchTranscriptData(
        url: URL,
        feedURL: URL,
        credentials: FeedCredentials?
    ) async throws -> Data {
        lock.lock()
        requestCount += 1
        let shouldHold = requestCount == 1
        if shouldHold { started = true }
        lock.unlock()
        if shouldHold {
            while true {
                lock.lock()
                let done = released
                lock.unlock()
                if done { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        try Task.checkCancellation()
        return payload
    }

    func waitUntilStarted() async {
        while true {
            lock.lock()
            let ready = started
            lock.unlock()
            if ready { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func release() {
        lock.lock()
        released = true
        lock.unlock()
    }
}

/// Serves more than 1 MiB with no Content-Length, so the streaming cap
/// has to stop the transfer.
private final class StreamingOversizedTranscriptProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var stopped = false
    private static var delivered = 0
    private var cancelled = false

    static var wasStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    static var deliveredByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return delivered
    }

    static func reset() {
        lock.lock()
        stopped = false
        delivered = 0
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/plain"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let chunk = Data(repeating: 0x61, count: 64 * 1024)
        // Deliver past the cap, then keep the connection open until cancel.
        while !cancelled && Self.deliveredByteCount <= TranscriptParser.maximumByteCount {
            client?.urlProtocol(self, didLoad: chunk)
            Self.lock.lock()
            Self.delivered += chunk.count
            Self.lock.unlock()
        }
    }

    override func stopLoading() {
        cancelled = true
        Self.lock.lock()
        Self.stopped = true
        Self.lock.unlock()
    }
}

/// Serves a transcript larger than the 1 MiB cap and records cancellation.
private final class OversizedTranscriptProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var stopped = false

    static var wasStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    static func reset() {
        lock.lock()
        stopped = false
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "text/plain",
                "Content-Length": "\(TranscriptParser.maximumByteCount + 64)"
            ]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // Keep sending until the client cancels. A completed oversized body
        // would hide a missing cancel.
        client?.urlProtocol(self, didLoad: Data(repeating: 0x61, count: 1024))
    }

    override func stopLoading() {
        Self.lock.lock()
        Self.stopped = true
        Self.lock.unlock()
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
