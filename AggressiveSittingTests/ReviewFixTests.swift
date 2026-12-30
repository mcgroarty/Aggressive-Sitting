// ReviewFixTests.swift
// Aggressive Sitting
//
// Regression tests for the review fixes. All feeds, hosts, and credentials
// are fictional.

import AVFoundation
import UIKit
import XCTest
@testable import AggressiveSitting

@MainActor
final class ReviewFixTests: XCTestCase {
    func testOnlyCredentialedSameHostAudioUsesResourceLoader() throws {
        let feedURL = URL(string: "https://feeds.example.com/show.xml")!
        let audioURL = URL(string: "https://feeds.example.com/one.mp3")!
        let credentials = FeedCredentials(username: "listener", password: "secret")
        let controller = PlaybackController()
        defer { controller.stopAndReset() }

        let protectedAsset = try XCTUnwrap(controller.makeAsset(
            for: audioURL, feedURL: feedURL, credentials: credentials
        ))
        XCTAssertEqual(protectedAsset.url.scheme, EpisodeAudioResourceLoader.customScheme)
        XCTAssertNotNil(protectedAsset.resourceLoader.delegate)

        // Fresh controllers ensure no previous delegate affects each case.
        for credentials in [nil, FeedCredentials(username: "", password: "")] as [FeedCredentials?] {
            let publicController = PlaybackController()
            let publicAsset = try XCTUnwrap(publicController.makeAsset(
                for: audioURL, feedURL: feedURL, credentials: credentials
            ))
            XCTAssertEqual(publicAsset.url, audioURL)
            XCTAssertNil(publicAsset.resourceLoader.delegate)
            publicController.stopAndReset()
        }
        let offHostController = PlaybackController()
        let offHostURL = URL(string: "https://cdn.example.net/one.mp3")!
        let offHostAsset = try XCTUnwrap(offHostController.makeAsset(
            for: offHostURL, feedURL: feedURL, credentials: credentials
        ))
        XCTAssertEqual(offHostAsset.url, offHostURL)
        XCTAssertNil(offHostAsset.resourceLoader.delegate)
        offHostController.stopAndReset()
    }

    func testRejectedPlaybackClearsPreviousEpisodeBeforeReportingFailure() {
        let controller = PlaybackController()
        let feed = Feed(url: URL(string: "https://feeds.example.com/show.xml")!, title: "Example")
        let episode = Episode(
            id: "one", title: "One", audioURL: URL(string: "https://feeds.example.com/one.mp3")!
        )
        controller.play(episode: episode, feed: feed, credentials: nil, startAt: 0)
        XCTAssertNotNil(controller.currentSnapshot.episodeID)

        var failureCount = 0
        controller.onFailure = { _ in
            failureCount += 1
            XCTAssertNil(controller.currentSnapshot.episodeID)
            XCTAssertFalse(controller.currentSnapshot.isPlaying)
        }
        var rejectedEpisode = episode
        rejectedEpisode.audioURL = URL(string: "http://feeds.example.com/one.mp3")!
        controller.play(episode: rejectedEpisode, feed: feed, credentials: nil, startAt: 0)
        XCTAssertEqual(failureCount, 1)
        controller.onFailure = nil
        controller.stopAndReset()
    }

    func testLaunchScreenUsesTitleArtAndMatchingBackground() throws {
        // TEST_HOST loads the app bundle, so Bundle.main is the app.
        let launch = try XCTUnwrap(Bundle.main.infoDictionary?["UILaunchScreen"] as? [String: Any])
        XCTAssertEqual(launch["UIImageName"] as? String, "LaunchArt")
        XCTAssertEqual(launch["UIColorName"] as? String, "LaunchBackground")
        XCTAssertEqual(launch["UIImageRespectsSafeAreaInsets"] as? Bool, true)

        let image = try XCTUnwrap(UIImage(named: "LaunchArt"))
        // The launch image is drawn at its native point size.
        XCTAssertEqual(image.size.width, 220, accuracy: 0.5)
        XCTAssertEqual(image.size.height, 220, accuracy: 0.5)
        XCTAssertNotNil(UIColor(named: "LaunchBackground"))
    }

    func testInfoPlistDeclaresExemptEncryption() throws {
        // TEST_HOST loads the app bundle, so this reads the built
        // Info.plist rather than the source file. The key is a Boolean:
        // false means the app uses only exempt, OS-provided encryption.
        let value = try XCTUnwrap(
            Bundle.main.infoDictionary?["ITSAppUsesNonExemptEncryption"] as? Bool
        )
        XCTAssertFalse(value)
    }

    func testLoadFailureQuarantinesUnreadableState() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AggressiveSittingReview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stateURL = directory.appendingPathComponent("state.json")
        try Data("not-json".utf8).write(to: stateURL)

        let store = makeStore(directory: directory)
        store.load()

        XCTAssertTrue(store.feeds.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(leftovers.contains(where: { $0.hasPrefix("state.unreadable-") }))
    }

    func testUnavailablePersistenceDoesNotUseTemporaryFallback() {
        let store = AppStore(
            persistence: .unavailable(),
            credentials: MemoryCredentialStore(),
            client: FakeReviewFeedClient(),
            health: MemoryHealthStore(),
            artworkCache: ArtworkCache(
                directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            ),
            player: PlaybackController(),
            persistenceAvailable: false,
            startupMessage: "Could not open Application Support. Listening progress will not be saved."
        )
        store.load()
        XCTAssertEqual(
            store.message?.text,
            "Could not open Application Support. Listening progress will not be saved."
        )
    }

    func testAddFeedRollsBackWhenCredentialSaveFails() async throws {
        let env = try makeEnvironment()
        env.client.result = sampleParsedFeed()
        env.credentials.setError = CredentialStoreError.invalidData

        let error = await env.store.addFeed(
            urlString: "https://feeds.example.com/show.xml",
            username: "listener",
            password: "secret"
        )

        XCTAssertEqual(error, "Could not save that feed.")
        XCTAssertTrue(env.store.feeds.isEmpty)
    }

    func testRejectsFeedURLWithEmbeddedCredentials() async throws {
        let env = try makeEnvironment()
        let error = await env.store.addFeed(
            urlString: "https://listener:secret@feeds.example.com/show.xml",
            username: "",
            password: ""
        )
        XCTAssertEqual(error, "Enter an HTTPS podcast feed URL.")
        XCTAssertTrue(env.store.feeds.isEmpty)
    }

    func testStalePlaybackSessionDoesNotCreditAnotherEpisode() async throws {
        let env = try makeEnvironment()
        env.client.result = sampleParsedFeed()
        _ = await env.store.addFeed(urlString: "https://feeds.example.com/show.xml", username: "", password: "")
        let feed = try XCTUnwrap(env.store.feeds.first)
        let episode = try XCTUnwrap(feed.episodes.first)
        let staleSession = UUID()
        let currentSession = UUID()

        env.store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: feed.id,
                episodeID: episode.id,
                title: episode.title,
                isPlaying: true,
                position: 60,
                duration: 100,
                artworkURL: nil,
                sessionID: currentSession
            )
        )
        await env.store.handlePlaybackPosition(sessionID: staleSession, position: 60, duration: 100)

        XCTAssertFalse(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
        XCTAssertTrue(env.health.samples.isEmpty)
    }

    func testConcurrentCreditsWriteOneHealthSample() async throws {
        let env = try makeEnvironment()
        env.health.saveDelayNanoseconds = 80_000_000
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

        async let first: Void = env.store.handlePlaybackPosition(position: 60, duration: 100)
        async let second: Void = env.store.handlePlaybackPosition(position: 61, duration: 100)
        _ = await (first, second)

        XCTAssertEqual(env.health.samples.count, 1)
        XCTAssertTrue(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
    }

    func testHealthFailureIsReportedOncePerListen() async throws {
        let env = try makeEnvironment()
        env.health.saveError = HealthStoreError.notAuthorized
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
        let firstMessage = env.store.message?.id
        env.store.message = nil
        await env.store.handlePlaybackPosition(position: 70, duration: 100)

        XCTAssertNotNil(firstMessage)
        XCTAssertNil(env.store.message)
        XCTAssertFalse(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
    }

    func testMarkUnplayedKeepsAssociationWhenHealthDeleteFails() async throws {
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
        env.health.deleteError = HealthStoreError.notAuthorized

        await env.store.markUnplayed(feedID: feed.id, episodeID: episode.id)

        XCTAssertTrue(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
        XCTAssertEqual(env.health.samples.count, 1)
    }

    func testMarkUnplayedClearsStateWhenHealthSampleIsAlreadyGone() async throws {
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
        env.health.removeAllSamples()

        await env.store.markUnplayed(feedID: feed.id, episodeID: episode.id)

        XCTAssertFalse(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
    }

    func testRetryAfterHealthSaveWithoutLocalCommitKeepsOneSample() async throws {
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

        // addFeed already saved once. Allow the pending-ID checkpoint, then
        // fail the later commit that would mark the episode played.
        env.persistence.successfulSaveLimit = 2
        await env.store.handlePlaybackPosition(position: 60, duration: 100)

        XCTAssertEqual(env.health.samples.count, 1)
        XCTAssertFalse(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
        XCTAssertEqual(
            env.store.progress(feedID: feed.id, episodeID: episode.id).pendingHealthSampleID,
            env.health.samples.first?.externalUUID
        )

        // Simulate relaunch: memory is gone, but the pending ID is on disk
        // and the Health sample already exists.
        env.persistence.successfulSaveLimit = nil
        env.store.load()
        await env.store.play(feed: feed, episode: episode)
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

        XCTAssertEqual(env.health.samples.count, 1, "Retrying the same award must not write a second Health sample.")
        XCTAssertTrue(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
    }

    func testFailedHealthCreditRetriesOnlyAfterANewSession() async throws {
        let env = try makeEnvironment()
        env.health.saveError = HealthStoreError.notAuthorized
        env.client.result = sampleParsedFeed()
        _ = await env.store.addFeed(urlString: "https://feeds.example.com/show.xml", username: "", password: "")
        let feed = try XCTUnwrap(env.store.feeds.first)
        let episode = try XCTUnwrap(feed.episodes.first)
        let firstSession = UUID()

        env.store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: feed.id,
                episodeID: episode.id,
                title: episode.title,
                isPlaying: true,
                position: 60,
                duration: 100,
                artworkURL: nil,
                sessionID: firstSession
            )
        )
        await env.store.handlePlaybackPosition(sessionID: firstSession, position: 60, duration: 100)
        XCTAssertTrue(env.health.samples.isEmpty)

        env.health.saveError = nil
        await env.store.handlePlaybackPosition(sessionID: firstSession, position: 70, duration: 100)
        XCTAssertTrue(env.health.samples.isEmpty, "The same failed session must not retry.")

        let replaySession = UUID()
        env.store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: feed.id,
                episodeID: episode.id,
                title: episode.title,
                isPlaying: true,
                position: 60,
                duration: 100,
                artworkURL: nil,
                sessionID: replaySession
            )
        )
        await env.store.handlePlaybackPosition(sessionID: replaySession, position: 60, duration: 100)

        XCTAssertEqual(env.health.samples.count, 1)
        XCTAssertTrue(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
    }

    func testDelayedHealthFailureDoesNotSuppressNewReplaySession() async throws {
        let env = try makeEnvironment()
        env.health.saveError = HealthStoreError.notAuthorized
        env.health.saveDelayNanoseconds = 80_000_000
        env.client.result = sampleParsedFeed()
        _ = await env.store.addFeed(urlString: "https://feeds.example.com/show.xml", username: "", password: "")
        let feed = try XCTUnwrap(env.store.feeds.first)
        let episode = try XCTUnwrap(feed.episodes.first)
        let firstSession = UUID()

        env.store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: feed.id,
                episodeID: episode.id,
                title: episode.title,
                isPlaying: true,
                position: 60,
                duration: 100,
                artworkURL: nil,
                sessionID: firstSession
            )
        )

        async let firstWrite: Void = env.store.handlePlaybackPosition(
            sessionID: firstSession,
            position: 60,
            duration: 100
        )
        try await Task.sleep(nanoseconds: 20_000_000)

        let replaySession = UUID()
        env.store.setPlaybackSnapshotForTesting(
            PlaybackSnapshot(
                feedID: feed.id,
                episodeID: episode.id,
                title: episode.title,
                isPlaying: true,
                position: 60,
                duration: 100,
                artworkURL: nil,
                sessionID: replaySession
            )
        )
        await firstWrite
        XCTAssertTrue(env.health.samples.isEmpty)

        env.health.saveError = nil
        env.health.saveDelayNanoseconds = 0
        await env.store.handlePlaybackPosition(sessionID: replaySession, position: 60, duration: 100)

        XCTAssertEqual(env.health.samples.count, 1)
        XCTAssertTrue(env.store.isPlayed(feedID: feed.id, episodeID: episode.id))
    }

    func testFailedFeedSaveDoesNotLeaveFeedInMemory() async throws {
        let env = try makeEnvironment()
        env.client.result = sampleParsedFeed()
        env.persistence.successfulSaveLimit = 0

        let error = await env.store.addFeed(
            urlString: "https://feeds.example.com/show.xml",
            username: "",
            password: ""
        )

        XCTAssertEqual(error, "Could not save that feed.")
        XCTAssertTrue(env.store.feeds.isEmpty)
    }

    func testCancelledRefreshDoesNotMarkFeedFailed() async throws {
        let env = try makeEnvironment()
        env.client.result = sampleParsedFeed()
        _ = await env.store.addFeed(urlString: "https://feeds.example.com/show.xml", username: "", password: "")
        let feed = try XCTUnwrap(env.store.feeds.first)
        env.client.error = URLError(.cancelled)

        await env.store.refresh(feedID: feed.id)

        XCTAssertFalse(env.store.feeds[0].lastRefreshFailed)
        XCTAssertNil(env.store.message)
    }

    func testRefreshIgnoresDeletedFeed() async throws {
        let env = try makeEnvironment()
        env.client.result = sampleParsedFeed()
        env.client.delayNanoseconds = 50_000_000
        _ = await env.store.addFeed(urlString: "https://feeds.example.com/show.xml", username: "", password: "")
        let feed = try XCTUnwrap(env.store.feeds.first)

        async let refresh: Void = env.store.refresh(feedID: feed.id)
        env.store.removeFeed(feed)
        await refresh

        XCTAssertTrue(env.store.feeds.isEmpty)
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

    private func makeStore(directory: URL) -> AppStore {
        AppStore(
            persistence: PersistenceStore(directory: directory),
            credentials: MemoryCredentialStore(),
            client: FakeReviewFeedClient(),
            health: MemoryHealthStore(),
            artworkCache: ArtworkCache(directory: directory.appendingPathComponent("art", isDirectory: true)),
            player: PlaybackController()
        )
    }

    private func makeEnvironment() throws -> ReviewEnvironment {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AggressiveSittingReview-\(UUID().uuidString)", isDirectory: true)
        let credentials = MemoryCredentialStore()
        let client = FakeReviewFeedClient()
        let health = MemoryHealthStore()
        let persistence = PersistenceStore(directory: directory)
        let store = AppStore(
            persistence: persistence,
            credentials: credentials,
            client: client,
            health: health,
            artworkCache: ArtworkCache(directory: directory.appendingPathComponent("art", isDirectory: true)),
            player: PlaybackController()
        )
        store.load()
        return ReviewEnvironment(
            store: store,
            credentials: credentials,
            client: client,
            health: health,
            persistence: persistence
        )
    }
}

@MainActor
private struct ReviewEnvironment {
    let store: AppStore
    let credentials: MemoryCredentialStore
    let client: FakeReviewFeedClient
    let health: MemoryHealthStore
    let persistence: PersistenceStore
}

private final class FakeReviewFeedClient: FeedFetching {
    var result = ParsedFeed(title: "Example Meditation Podcast", artworkURL: nil, episodes: [])
    var delayNanoseconds: UInt64 = 0
    var error: Error?

    func fetchFeed(url: URL, credentials: FeedCredentials?) async throws -> ParsedFeed {
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        if let error {
            throw error
        }
        return result
    }

    func fetchData(url: URL, feedURL: URL, credentials: FeedCredentials?) async throws -> Data {
        Data()
    }
}
