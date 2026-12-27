// AppStoreTests.swift
// Aggressive Sitting
//
// Exercises feed add/remove, the 50% credit path, and unplayed withdrawal
// with in-memory fakes and fictional feed data.

import XCTest
@testable import AggressiveSitting

@MainActor
final class AppStoreTests: XCTestCase {
    func testAddFeedStoresParsedEpisodesAndCredentials() async throws {
        let env = try makeEnvironment()
        env.client.result = sampleParsedFeed()

        _ = await env.store.addFeed(
            urlString: "https://feeds.example.com/show.xml",
            username: "listener",
            password: "secret"
        )

        XCTAssertEqual(env.store.feeds.count, 1)
        XCTAssertEqual(env.store.feeds[0].title, "Example Meditation Podcast")
        let saved = try env.credentials.credentials(for: env.store.feeds[0].id)
        XCTAssertEqual(saved?.username, "listener")
        XCTAssertEqual(saved?.password, "secret")
    }

    func testRejectsHTTPFeedURL() async throws {
        let env = try makeEnvironment()
        let error = await env.store.addFeed(urlString: "http://feeds.example.com/show.xml", username: "", password: "")
        XCTAssertTrue(env.store.feeds.isEmpty)
        XCTAssertEqual(error, "Enter an HTTPS podcast feed URL.")
    }

    func testHalfwayPlaybackCreditsFullEpisodeLength() async throws {
        let env = try makeEnvironment()
        env.client.result = sampleParsedFeed()
        _ = await env.store.addFeed(urlString: "https://feeds.example.com/show.xml", username: "", password: "")
        let feed = try XCTUnwrap(env.store.feeds.first)
        let episode = try XCTUnwrap(feed.episodes.first)

        env.store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: feed.id,
                episodeID: episode.id,
                title: episode.title,
                isPlaying: true,
                position: 60,
                duration: 100,
                artworkURL: nil
            )
        )
        await env.store.handlePlaybackPosition(position: 60, duration: 100)

        XCTAssertTrue(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
        XCTAssertEqual(env.health.sessions.count, 1)
        XCTAssertEqual(env.health.sessions.values.first, 100)
    }

    func testReplayDoesNotCreditAgain() async throws {
        let env = try makeEnvironment()
        env.client.result = sampleParsedFeed()
        _ = await env.store.addFeed(urlString: "https://feeds.example.com/show.xml", username: "", password: "")
        let feed = try XCTUnwrap(env.store.feeds.first)
        let episode = try XCTUnwrap(feed.episodes.first)

        env.store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: feed.id,
                episodeID: episode.id,
                title: episode.title,
                isPlaying: true,
                position: 60,
                duration: 100,
                artworkURL: nil
            )
        )
        await env.store.handlePlaybackPosition(position: 60, duration: 100)
        await env.store.handlePlaybackPosition(position: 90, duration: 100)

        XCTAssertEqual(env.health.sessions.count, 1)
    }

    func testRemoveFeedDeletesLocalStateAndCredentialsButNotHealth() async throws {
        let env = try makeEnvironment()
        env.client.result = sampleParsedFeed()
        _ = await env.store.addFeed(urlString: "https://feeds.example.com/show.xml", username: "listener", password: "secret")
        let feed = try XCTUnwrap(env.store.feeds.first)
        let episode = try XCTUnwrap(feed.episodes.first)

        env.store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: feed.id,
                episodeID: episode.id,
                title: episode.title,
                isPlaying: true,
                position: 60,
                duration: 100,
                artworkURL: nil
            )
        )
        await env.store.handlePlaybackPosition(position: 60, duration: 100)
        XCTAssertEqual(env.health.sessions.count, 1)

        env.store.removeFeed(feed)
        XCTAssertTrue(env.store.feeds.isEmpty)
        XCTAssertNil(try env.credentials.credentials(for: feed.id))
        XCTAssertEqual(env.health.sessions.count, 1, "Removing a feed must not delete Health credits.")
    }

    func testMarkUnplayedWithdrawsHealthCredit() async throws {
        let env = try makeEnvironment()
        env.client.result = sampleParsedFeed()
        _ = await env.store.addFeed(urlString: "https://feeds.example.com/show.xml", username: "", password: "")
        let feed = try XCTUnwrap(env.store.feeds.first)
        let episode = try XCTUnwrap(feed.episodes.first)

        env.store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: feed.id,
                episodeID: episode.id,
                title: episode.title,
                isPlaying: true,
                position: 60,
                duration: 100,
                artworkURL: nil
            )
        )
        await env.store.handlePlaybackPosition(position: 60, duration: 100)
        XCTAssertTrue(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))

        await env.store.markUnplayed(feedID: feed.id, episodeID: episode.id)
        XCTAssertFalse(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
        XCTAssertTrue(env.health.sessions.isEmpty)
    }

    private func sampleParsedFeed() -> ParsedFeed {
        ParsedFeed(
            title: "Example Meditation Podcast",
            artworkURL: nil,
            episodes: [
                Episode(
                    id: "episode-newer",
                    title: "Newer Sitting",
                    duration: 100,
                    audioURL: URL(string: "https://feeds.example.com/audio/newer.mp3")!
                )
            ]
        )
    }

    private func makeEnvironment() throws -> TestEnvironment {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AggressiveSittingStoreTests-\(UUID().uuidString)", isDirectory: true)
        let persistence = PersistenceStore(directory: directory)
        let credentials = MemoryCredentialStore()
        let client = FakeFeedClient()
        let health = MemoryHealthStore()
        let artwork = ArtworkCache(directory: directory.appendingPathComponent("art", isDirectory: true))
        let player = PlaybackController()
        let store = AppStore(
            persistence: persistence,
            credentials: credentials,
            client: client,
            health: health,
            artworkCache: artwork,
            player: player
        )
        store.load()
        return TestEnvironment(
            store: store,
            credentials: credentials,
            client: client,
            health: health
        )
    }
}

@MainActor
private struct TestEnvironment {
    let store: AppStore
    let credentials: MemoryCredentialStore
    let client: FakeFeedClient
    let health: MemoryHealthStore
}

private final class FakeFeedClient: FeedFetching {
    var result = ParsedFeed(title: "Example Meditation Podcast", artworkURL: nil, episodes: [])
    var error: Error?

    func fetchFeed(url: URL, credentials: FeedCredentials?) async throws -> ParsedFeed {
        if let error { throw error }
        return result
    }

    func fetchData(url: URL, feedURL: URL, credentials: FeedCredentials?) async throws -> Data {
        Data()
    }
}
