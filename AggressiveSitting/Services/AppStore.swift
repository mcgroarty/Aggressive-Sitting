// AppStore.swift
// Aggressive Sitting
//
// Coordinates feeds, persistence, playback, and Health credits. SwiftUI
// views observe this object instead of talking to AVFoundation or
// HealthKit directly.

import Combine
import Foundation

/// User-visible error with a short message.
struct AppMessage: Identifiable, Equatable {
    var id = UUID()
    var text: String
}

/// Main app state. `@MainActor` means every method runs on the UI thread,
/// similar to requiring that a C++ GUI object is only touched from the
/// message loop thread.
@MainActor
final class AppStore: ObservableObject {
    /// `@Published` tells SwiftUI to redraw when the value changes.
    /// `ObservableObject` is the older Combine observation protocol;
    /// views hold this store with `@StateObject` or `@ObservedObject`.
    @Published private(set) var feeds: [Feed] = []
    @Published private(set) var playback: PlaybackSnapshot = .idle
    @Published var message: AppMessage?
    @Published var isAddingFeed = false

    private let persistence: PersistenceStore
    private let credentials: CredentialStoring
    private let client: FeedFetching
    private let health: HealthStoring
    let artworkCache: ArtworkCache
    let player: PlaybackController

    private var snapshot = AppSnapshot()
    private var healthAuthorizationRequested = false

    init(
        persistence: PersistenceStore,
        credentials: CredentialStoring,
        client: FeedFetching,
        health: HealthStoring,
        artworkCache: ArtworkCache,
        player: PlaybackController
    ) {
        self.persistence = persistence
        self.credentials = credentials
        self.client = client
        self.health = health
        self.artworkCache = artworkCache
        self.player = player

        player.onChange = { [weak self] snapshot in
            self?.playback = snapshot
        }
        player.onPosition = { [weak self] position, duration in
            Task { @MainActor in
                await self?.handlePlaybackPosition(position: position, duration: duration)
            }
        }
        player.onEnded = { [weak self] in
            Task { @MainActor in
                await self?.handlePlaybackEnded()
            }
        }
    }

    /// Production store wired to on-device services.
    static func live() -> AppStore {
        let persistence = (try? PersistenceStore.applicationSupport())
            ?? PersistenceStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("AggressiveSitting"))
        let artwork = (try? ArtworkCache.caches())
            ?? ArtworkCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent("AggressiveSittingArtwork"))
        return AppStore(
            persistence: persistence,
            credentials: KeychainCredentialStore(),
            client: FeedClient(),
            health: HealthKitMindfulStore(),
            artworkCache: artwork,
            player: PlaybackController()
        )
    }

    func load() {
        do {
            snapshot = try persistence.load()
            feeds = snapshot.feeds
        } catch {
            message = AppMessage(text: "Could not load saved feeds.")
            snapshot = AppSnapshot()
            feeds = []
        }
    }

    func progress(feedID: UUID, episodeID: String) -> EpisodeProgress {
        snapshot.progressByFeed[feedID.uuidString]?[episodeID] ?? EpisodeProgress()
    }

    func isPlayed(feedID: UUID, episodeID: String) -> Bool {
        progress(feedID: feedID, episodeID: episodeID).played
    }

    /// Adds a feed after validating HTTPS and fetching the RSS document.
    ///
    /// Returns `nil` on success, or an error string the Add Feed sheet can
    /// show without dismissing itself. A parent-level alert would close the
    /// sheet, which would force the user to retype the URL.
    func addFeed(urlString: String, username: String, password: String) async -> String? {
        isAddingFeed = true
        defer { isAddingFeed = false }

        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), CredentialPolicy.isAllowedFeedURL(url) else {
            return "Enter an HTTPS podcast feed URL."
        }
        if feeds.contains(where: { $0.url == url }) {
            return "That feed is already in the list."
        }

        let creds = FeedCredentials(
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )
        do {
            let parsed = try await client.fetchFeed(url: url, credentials: creds.isEmpty ? nil : creds)
            var feed = Feed(url: url, title: parsed.title, artworkURL: parsed.artworkURL, episodes: parsed.episodes)
            feed.lastRefreshFailed = false
            snapshot.feeds.append(feed)
            snapshot.progressByFeed[feed.id.uuidString] = [:]
            try credentials.setCredentials(creds.isEmpty ? nil : creds, for: feed.id)
            try persist()
            feeds = snapshot.feeds
            return nil
        } catch {
            return "Could not add that feed. Check the URL and credentials."
        }
    }

    /// Removes a feed, its local progress, and its Keychain credentials.
    /// Mindful minutes already written to Apple Health are left in place.
    func removeFeed(_ feed: Feed) {
        if playback.feedID == feed.id {
            player.stopAndReset()
        }
        snapshot.feeds.removeAll { $0.id == feed.id }
        snapshot.progressByFeed.removeValue(forKey: feed.id.uuidString)
        try? credentials.deleteCredentials(for: feed.id)
        try? persist()
        feeds = snapshot.feeds
    }

    /// Refreshes every feed. Failures keep the cached episode list.
    func refreshAll() async {
        for feed in snapshot.feeds {
            await refresh(feedID: feed.id)
        }
    }

    func refresh(feedID: UUID) async {
        guard let index = snapshot.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        let feed = snapshot.feeds[index]
        let creds = try? credentials.credentials(for: feed.id)
        do {
            let parsed = try await client.fetchFeed(url: feed.url, credentials: creds)
            snapshot.feeds[index].title = parsed.title
            snapshot.feeds[index].artworkURL = parsed.artworkURL
            snapshot.feeds[index].episodes = parsed.episodes
            snapshot.feeds[index].lastRefreshFailed = false
            snapshot.feeds[index].lastRefreshError = nil
            try persist()
            feeds = snapshot.feeds
        } catch {
            snapshot.feeds[index].lastRefreshFailed = true
            snapshot.feeds[index].lastRefreshError = "Could not refresh this feed."
            try? persist()
            feeds = snapshot.feeds
            message = AppMessage(text: "Could not refresh \(feed.title).")
        }
    }

    /// Opens an episode in the player, resuming or restarting as designed.
    func play(feed: Feed, episode: Episode) async {
        await requestHealthAccessIfNeeded()
        let progress = progress(feedID: feed.id, episodeID: episode.id)
        let duration = episode.duration ?? progress.discoveredDuration
        let start = ListenCreditPolicy.startPosition(
            played: progress.played,
            resumePosition: progress.resumePosition,
            duration: duration
        )
        let creds = try? credentials.credentials(for: feed.id)
        player.play(episode: episode, feed: feed, credentials: creds, startAt: start)
    }

    func togglePlayPause() {
        player.togglePlayPause()
        persistResumePosition()
    }

    func seek(to seconds: TimeInterval) {
        player.seek(to: seconds)
    }

    func skip(by delta: TimeInterval) {
        player.skip(by: delta)
    }

    /// Marks an episode unplayed, withdraws its Health credit, and if it
    /// is currently loaded, stops playback and rewinds to the beginning.
    func markUnplayed(feedID: UUID, episodeID: String) async {
        var progress = progress(feedID: feedID, episodeID: episodeID)
        if let healthID = progress.healthSampleID {
            do {
                try await health.deleteMindfulSession(id: healthID)
            } catch {
                message = AppMessage(text: "Could not remove mindful minutes from Apple Health.")
                return
            }
        }
        progress.played = false
        progress.resumePosition = 0
        progress.healthSampleID = nil
        progress.creditedDuration = nil
        setProgress(progress, feedID: feedID, episodeID: episodeID)
        try? persist()

        if playback.feedID == feedID && playback.episodeID == episodeID {
            player.stopAndRewind()
        }
    }

    func feed(id: UUID) -> Feed? {
        feeds.first { $0.id == id }
    }

    func currentEpisode() -> (Feed, Episode)? {
        guard let feedID = playback.feedID, let episodeID = playback.episodeID else { return nil }
        guard let feed = feed(id: feedID) else { return nil }
        guard let episode = feed.episodes.first(where: { $0.id == episodeID }) else { return nil }
        return (feed, episode)
    }

    // MARK: - Playback side effects

    /// Internal so unit tests can drive the 50% rule without streaming audio.
    func handlePlaybackPosition(position: TimeInterval, duration: TimeInterval) async {
        persistResumePosition()
        guard let feedID = playback.feedID, let episodeID = playback.episodeID else { return }
        if duration > 0 {
            var progress = progress(feedID: feedID, episodeID: episodeID)
            if progress.discoveredDuration == nil {
                progress.discoveredDuration = duration
                setProgress(progress, feedID: feedID, episodeID: episodeID)
            }
        }
        await creditIfNeeded(feedID: feedID, episodeID: episodeID, position: position, duration: duration)
    }

    func handlePlaybackEnded() async {
        persistResumePosition()
        guard let feedID = playback.feedID, let episodeID = playback.episodeID else { return }
        let duration = playback.duration
        await creditIfNeeded(
            feedID: feedID,
            episodeID: episodeID,
            position: duration > 0 ? duration : playback.position,
            duration: duration
        )
        player.pause()
    }

    /// Lets tests set the current episode without starting a network stream.
    func setPlaybackSnapshotForTesting(_ snapshot: PlaybackSnapshot) {
        playback = snapshot
    }

    private func creditIfNeeded(
        feedID: UUID,
        episodeID: String,
        position: TimeInterval,
        duration: TimeInterval
    ) async {
        var progress = progress(feedID: feedID, episodeID: episodeID)
        let resolvedDuration = duration > 0 ? duration : (progress.discoveredDuration ?? 0)
        guard ListenCreditPolicy.shouldCredit(
            position: position,
            duration: resolvedDuration,
            alreadyPlayed: progress.played
        ) else {
            return
        }

        await requestHealthAccessIfNeeded()
        let healthID = UUID()
        do {
            try await health.saveMindfulSession(id: healthID, duration: resolvedDuration, endedAt: Date())
            progress.played = true
            progress.resumePosition = 0
            progress.healthSampleID = healthID
            progress.creditedDuration = resolvedDuration
            setProgress(progress, feedID: feedID, episodeID: episodeID)
            try persist()
            objectWillChange.send()
        } catch {
            // Leave the episode unplayed so a later listen can credit
            // after Health permission is granted.
            message = AppMessage(text: "Could not record mindful minutes in Apple Health.")
        }
    }

    private func persistResumePosition() {
        guard let feedID = playback.feedID, let episodeID = playback.episodeID else { return }
        var progress = progress(feedID: feedID, episodeID: episodeID)
        guard !progress.played else { return }
        progress.resumePosition = playback.position
        setProgress(progress, feedID: feedID, episodeID: episodeID)
        try? persist()
    }

    private func requestHealthAccessIfNeeded() async {
        guard !healthAuthorizationRequested else { return }
        healthAuthorizationRequested = true
        try? await health.requestAuthorization()
    }

    private func setProgress(_ progress: EpisodeProgress, feedID: UUID, episodeID: String) {
        var byEpisode = snapshot.progressByFeed[feedID.uuidString] ?? [:]
        byEpisode[episodeID] = progress
        snapshot.progressByFeed[feedID.uuidString] = byEpisode
    }

    private func persist() throws {
        snapshot.feeds = feeds.isEmpty && snapshot.feeds.isEmpty ? snapshot.feeds : snapshot.feeds
        try persistence.save(snapshot)
        feeds = snapshot.feeds
    }
}
