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

/// What the player should show for the current episode's transcript.
enum TranscriptViewState: Equatable {
    case unavailable
    case loading
    case timed([TranscriptCue])
    case plain(String)
    case failed
}

/// Identifies one transcript load. The episode ID alone is not unique,
/// because two feeds can reuse the same GUID.
private struct TranscriptLoadKey: Equatable {
    var feedID: UUID
    var episodeID: String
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
    /// Transcript for the episode currently in the player. The player view
    /// reads this instead of downloading files itself.
    @Published private(set) var transcriptState: TranscriptViewState = .unavailable

    private let persistence: PersistenceStore
    private let credentials: CredentialStoring
    private let client: FeedFetching
    private let health: HealthStoring
    let artworkCache: ArtworkCache
    let player: PlaybackController
    private let transcriptLoader: TranscriptLoader
    /// Feed and episode whose transcript load is in flight or already shown.
    /// Episode IDs can repeat across feeds, so both values are required.
    /// A late download for a previous episode must not replace this one.
    private var transcriptLoadKey: TranscriptLoadKey?

    private var snapshot = AppSnapshot()
    private var healthAuthorizationRequested = false
    private var persistenceAvailable = true
    private var checkpointTask: Task<Void, Never>?
    /// Episodes whose Health withdrawal is already in flight.
    private var withdrawalsInFlight: Set<String> = []
    var addFeedTaskCancelled = false
    /// Episodes whose Health write is already in flight. A second tick
    /// must not start another sample for the same listen.
    private var creditsInFlight: Set<String> = []
    /// Episodes that already failed to credit during this listening
    /// session. Prevents an alert on every half-second tick.
    /// Keys are scoped to the playback session that started the write,
    /// so a delayed failure cannot suppress a later replay.
    private var creditFailuresThisSession: Set<String> = []

    init(
        persistence: PersistenceStore,
        credentials: CredentialStoring,
        client: FeedFetching,
        health: HealthStoring,
        artworkCache: ArtworkCache,
        player: PlaybackController,
        transcriptLoader: TranscriptLoader = TranscriptLoader(fetcher: TranscriptClient()),
        persistenceAvailable: Bool = true,
        startupMessage: String? = nil
    ) {
        self.persistence = persistence
        self.credentials = credentials
        self.client = client
        self.health = health
        self.artworkCache = artworkCache
        self.player = player
        self.transcriptLoader = transcriptLoader
        self.persistenceAvailable = persistenceAvailable
        if let startupMessage {
            self.message = AppMessage(text: startupMessage)
        }

        player.onChange = { [weak self] snapshot in
            self?.applyPlaybackSnapshot(snapshot)
        }
        player.onFailure = { [weak self] message in
            self?.message = AppMessage(text: message)
        }
        player.onPosition = { [weak self] sessionID, position, duration in
            Task { @MainActor in
                await self?.handlePlaybackPosition(sessionID: sessionID, position: position, duration: duration)
            }
        }
        player.onEnded = { [weak self] sessionID in
            Task { @MainActor in
                await self?.handlePlaybackEnded(sessionID: sessionID)
            }
        }
    }

    /// Production store wired to on-device services.
    ///
    /// Application Support is required for durable state. If that folder
    /// cannot be created, the store stays in memory and reports the
    /// failure instead of writing to a temporary directory iOS can purge.
    static func live() -> AppStore {
        let artwork = (try? ArtworkCache.caches())
            ?? ArtworkCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent("AggressiveSittingArtwork"))
        do {
            let persistence = try PersistenceStore.applicationSupport()
            return AppStore(
                persistence: persistence,
                credentials: KeychainCredentialStore(),
                client: FeedClient(),
                health: HealthKitMindfulStore(),
                artworkCache: artwork,
                player: PlaybackController()
            )
        } catch {
            return AppStore(
                persistence: .unavailable(),
                credentials: KeychainCredentialStore(),
                client: FeedClient(),
                health: HealthKitMindfulStore(),
                artworkCache: artwork,
                player: PlaybackController(),
                persistenceAvailable: false,
                startupMessage: "Could not open Application Support. Listening progress will not be saved."
            )
        }
    }

    func load() {
        guard persistenceAvailable else { return }
        do {
            snapshot = try persistence.load()
            feeds = snapshot.feeds
            reconcilePendingCredits()
        } catch {
            // Keep the unreadable file so a later save cannot destroy
            // progress or Health associations that might still be recovered.
            do {
                try persistence.quarantineUnreadableFile()
                message = AppMessage(text: "Could not load saved feeds. The unreadable file was set aside.")
            } catch {
                // If the bad file cannot be moved, later saves would
                // overwrite it. Disable persistence instead.
                persistenceAvailable = false
                message = AppMessage(text: "Could not load saved feeds. Saving is disabled so the unreadable file is not overwritten.")
            }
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
            if Task.isCancelled || addFeedTaskCancelled {
                return "Adding that feed was cancelled."
            }
            var feed = Feed(url: url, title: parsed.title, artworkURL: parsed.artworkURL, episodes: parsed.episodes)
            feed.lastRefreshFailed = false

            // Stage the new subscription and commit it only after Keychain
            // and disk writes succeed. A failed add must not linger in
            // memory where a later checkpoint could persist it.
            var staged = snapshot
            staged.feeds.append(feed)
            staged.progressByFeed[feed.id.uuidString] = [:]
            do {
                try credentials.setCredentials(creds.isEmpty ? nil : creds, for: feed.id)
                try persist(staged)
            } catch {
                try? credentials.deleteCredentials(for: feed.id)
                return "Could not save that feed."
            }
            return nil
        } catch {
            return "Could not add that feed. Check the URL and credentials."
        }
    }

    /// Removes a feed, its local progress, and its Keychain credentials.
    /// Mindful minutes already written to Apple Health are left in place.
    func removeFeed(_ feed: Feed) {
        let previousSnapshot = snapshot
        let previousCredentials = try? credentials.credentials(for: feed.id)

        do {
            try credentials.deleteCredentials(for: feed.id)
        } catch {
            message = AppMessage(text: "Could not remove saved credentials for that feed.")
            return
        }

        if playback.feedID == feed.id {
            player.stopAndReset()
        }
        // Drop this subscription's cached transcripts now. A download that
        // finishes later must not put the old script back in the cache.
        transcriptLoader.invalidate(feedID: feed.id)
        snapshot.feeds.removeAll { $0.id == feed.id }
        snapshot.progressByFeed.removeValue(forKey: feed.id.uuidString)
        do {
            try persist(snapshot)
        } catch {
            snapshot = previousSnapshot
            feeds = snapshot.feeds
            if let previousCredentials {
                try? credentials.setCredentials(previousCredentials, for: feed.id)
            }
            message = AppMessage(text: "Could not remove that feed.")
        }
    }

    /// Refreshes every feed. Failures keep the cached episode list.
    func refreshAll() async {
        let ids = snapshot.feeds.map(\.id)
        for id in ids {
            await refresh(feedID: id)
        }
    }

    func refresh(feedID: UUID) async {
        guard let feed = snapshot.feeds.first(where: { $0.id == feedID }) else { return }
        let creds = try? credentials.credentials(for: feed.id)
        do {
            let parsed = try await client.fetchFeed(url: feed.url, credentials: creds)
            // The feed may have been deleted while the fetch was suspended.
            // Re-find it by ID instead of reusing a stale array index.
            guard let index = snapshot.feeds.firstIndex(where: { $0.id == feedID }) else { return }
            snapshot.feeds[index].title = parsed.title
            snapshot.feeds[index].artworkURL = parsed.artworkURL
            snapshot.feeds[index].episodes = parsed.episodes
            snapshot.feeds[index].lastRefreshFailed = false
            snapshot.feeds[index].lastRefreshError = nil
            try persist(snapshot)
        } catch {
            if Self.isCancellation(error) {
                return
            }
            guard let index = snapshot.feeds.firstIndex(where: { $0.id == feedID }) else { return }
            snapshot.feeds[index].lastRefreshFailed = true
            snapshot.feeds[index].lastRefreshError = "Could not refresh this feed."
            try? persist(snapshot)
            message = AppMessage(text: "Could not refresh \(feed.title).")
        }
    }

    /// Opens an episode in the player, resuming or restarting as designed.
    func play(feed: Feed, episode: Episode) async {
        await requestHealthAccessIfNeeded()
        clearCreditFailures(feedID: feed.id, episodeID: episode.id)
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
        flushPersistence()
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
        let key = creditKey(feedID: feedID, episodeID: episodeID)
        guard !withdrawalsInFlight.contains(key) else { return }
        withdrawalsInFlight.insert(key)
        defer { withdrawalsInFlight.remove(key) }

        var progress = progress(feedID: feedID, episodeID: episodeID)
        let healthID = progress.healthSampleID ?? progress.pendingHealthSampleID
        if let healthID {
            do {
                try await health.deleteMindfulSession(id: healthID)
            } catch {
                // Permission failures and query errors are ambiguous, so
                // the association stays until a later successful withdrawal.
                message = AppMessage(text: "Could not remove mindful minutes from Apple Health.")
                return
            }
        }
        // A second withdrawal, or a new credit, may have changed the
        // association while this call was suspended. Only clear the
        // record this operation started with.
        progress = self.progress(feedID: feedID, episodeID: episodeID)
        let currentID = progress.healthSampleID ?? progress.pendingHealthSampleID
        if let healthID, currentID != healthID {
            return
        }
        progress.played = false
        progress.resumePosition = 0
        progress.healthSampleID = nil
        progress.pendingHealthSampleID = nil
        progress.creditedDuration = nil
        setProgress(progress, feedID: feedID, episodeID: episodeID)
        try? persist(snapshot)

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

    /// True when the current episode lists a transcript format the player
    /// can show. The button stays hidden for episodes with no such link.
    var currentEpisodeHasTranscript: Bool {
        guard let episode = currentEpisode()?.1 else { return false }
        return TranscriptSelector.hasSupportedTranscript(episode.transcripts)
    }

    /// Fetches the current episode's transcript on demand.
    ///
    /// The download uses the same host and HTTPS rules as artwork. A timed
    /// file is preferred; plain text is the fallback. The result is kept in
    /// memory only.
    func loadTranscriptForCurrentEpisode() async {
        guard let (feed, episode) = currentEpisode(),
              TranscriptSelector.hasSupportedTranscript(episode.transcripts)
        else {
            transcriptLoadKey = nil
            transcriptState = .unavailable
            return
        }
        let key = TranscriptLoadKey(feedID: feed.id, episodeID: episode.id)
        if transcriptLoadKey == key {
            switch transcriptState {
            case .timed, .plain, .loading:
                return
            case .unavailable, .failed:
                break
            }
        }
        transcriptLoadKey = key
        transcriptState = .loading
        let creds = try? credentials.credentials(for: feed.id)
        let parsed = await transcriptLoader.load(
            transcripts: episode.transcripts,
            feedID: feed.id,
            feedURL: feed.url,
            credentials: creds
        )
        guard transcriptLoadKey == key else { return }
        switch parsed {
        case .timed(let cues):
            transcriptState = .timed(cues)
        case .plain(let text):
            transcriptState = .plain(text)
        case nil:
            transcriptState = .failed
        }
    }

    /// Loads artwork through the credential-aware client and cache.
    func artworkData(for url: URL, feed: Feed) async -> Data? {
        if let cached = artworkCache.data(for: url) {
            return cached
        }
        let creds = try? credentials.credentials(for: feed.id)
        do {
            let data = try await client.fetchData(url: url, feedURL: feed.url, credentials: creds)
            artworkCache.store(data, for: url)
            return data
        } catch {
            return nil
        }
    }

    /// Writes any coalesced resume checkpoint immediately.
    func flushPersistence() {
        checkpointTask?.cancel()
        checkpointTask = nil
        try? persist(snapshot)
    }

    // MARK: - Playback side effects

    /// Internal so unit tests can drive the 50% rule without streaming audio.
    func handlePlaybackPosition(sessionID: UUID? = nil, position: TimeInterval, duration: TimeInterval) async {
        if let sessionID, sessionID != playback.sessionID {
            return
        }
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

    func handlePlaybackEnded(sessionID: UUID? = nil) async {
        if let sessionID, sessionID != playback.sessionID {
            return
        }
        persistResumePosition()
        flushPersistence()
        guard let feedID = playback.feedID, let episodeID = playback.episodeID else { return }
        let duration = playback.duration
        await creditIfNeeded(
            feedID: feedID,
            episodeID: episodeID,
            position: duration > 0 ? duration : playback.position,
            duration: duration
        )
        // PlaybackController already paused the ended item. Do not pause
        // here: a delayed Health write could otherwise stop a newer episode.
    }

    /// Lets tests set the current episode without starting a network stream.
    func setPlaybackSnapshotForTesting(_ snapshot: PlaybackSnapshot) {
        applyPlaybackSnapshot(snapshot)
    }

    /// Applies a player snapshot and clears a Health-failure marker when
    /// the playback session changes. Pause/resume keeps the same session.
    private func applyPlaybackSnapshot(_ snapshot: PlaybackSnapshot) {
        let wasPlaying = playback.isPlaying
        if snapshot.sessionID != playback.sessionID,
           let feedID = playback.feedID,
           let episodeID = playback.episodeID {
            creditFailuresThisSession.remove(
                creditFailureKey(feedID: feedID, episodeID: episodeID, sessionID: playback.sessionID)
            )
        }
        if snapshot.sessionID != playback.sessionID,
           let feedID = snapshot.feedID,
           let episodeID = snapshot.episodeID {
            creditFailuresThisSession.remove(
                creditFailureKey(feedID: feedID, episodeID: episodeID, sessionID: snapshot.sessionID)
            )
        }
        playback = snapshot
        if wasPlaying && !snapshot.isPlaying {
            persistResumePosition()
            flushPersistence()
        }
    }

    private func creditIfNeeded(
        feedID: UUID,
        episodeID: String,
        position: TimeInterval,
        duration: TimeInterval
    ) async {
        let key = creditKey(feedID: feedID, episodeID: episodeID)
        // Capture the session before any await. A replay can start while
        // this write is still in flight.
        let originatingSession = playback.sessionID
        let failureKey = creditFailureKey(
            feedID: feedID,
            episodeID: episodeID,
            sessionID: originatingSession
        )
        var progress = progress(feedID: feedID, episodeID: episodeID)
        let resolvedDuration = duration > 0 ? duration : (progress.discoveredDuration ?? 0)
        guard ListenCreditPolicy.shouldCredit(
            position: position,
            duration: resolvedDuration,
            alreadyPlayed: progress.played
        ) else {
            return
        }
        guard !creditsInFlight.contains(key), !creditFailuresThisSession.contains(failureKey) else {
            return
        }

        creditsInFlight.insert(key)
        defer { creditsInFlight.remove(key) }

        await requestHealthAccessIfNeeded()
        let healthID = progress.pendingHealthSampleID ?? UUID()
        progress.pendingHealthSampleID = healthID
        setProgress(progress, feedID: feedID, episodeID: episodeID)
        do {
            try persist(snapshot)
        } catch {
            recordCreditFailure(failureKey, originatingSession: originatingSession, message: "Could not save listening progress.")
            return
        }

        do {
            try await health.saveMindfulSession(id: healthID, duration: resolvedDuration, endedAt: Date())
            // Re-read progress: another callback may have finished first,
            // or the user may have marked the episode unplayed.
            progress = self.progress(feedID: feedID, episodeID: episodeID)
            if progress.played, progress.healthSampleID != nil {
                return
            }
            progress.played = true
            progress.resumePosition = 0
            progress.healthSampleID = healthID
            progress.pendingHealthSampleID = nil
            progress.creditedDuration = resolvedDuration
            setProgress(progress, feedID: feedID, episodeID: episodeID)
            do {
                try persist(snapshot)
            } catch {
                // Health already has the sample. Keep the pending ID so a
                // later retry reuses the same award instead of writing a
                // second session, and leave the episode unplayed until the
                // local commit succeeds.
                progress.played = false
                progress.healthSampleID = nil
                progress.pendingHealthSampleID = healthID
                progress.creditedDuration = nil
                setProgress(progress, feedID: feedID, episodeID: episodeID)
                throw error
            }
            objectWillChange.send()
        } catch {
            recordCreditFailure(
                failureKey,
                originatingSession: originatingSession,
                message: "Could not record mindful minutes in Apple Health."
            )
        }
    }

    /// Records a Health failure only for the session that started the write.
    /// A later replay must still be allowed to retry.
    private func recordCreditFailure(
        _ failureKey: String,
        originatingSession: UUID,
        message: String
    ) {
        guard playback.sessionID == originatingSession else { return }
        creditFailuresThisSession.insert(failureKey)
        self.message = AppMessage(text: message)
    }

    private func persistResumePosition() {
        guard let feedID = playback.feedID, let episodeID = playback.episodeID else { return }
        var progress = progress(feedID: feedID, episodeID: episodeID)
        guard !progress.played else { return }
        progress.resumePosition = playback.position
        setProgress(progress, feedID: feedID, episodeID: episodeID)
        scheduleCheckpoint()
    }

    /// Coalesces resume writes so a half-second tick does not rewrite the
    /// whole snapshot twice a second.
    private func scheduleCheckpoint() {
        // Keep one pending checkpoint. Restarting the delay on every
        // half-second tick would mean continuous playback never saves.
        guard checkpointTask == nil else { return }
        checkpointTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            checkpointTask = nil
            guard !Task.isCancelled else { return }
            try? persist(snapshot)
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return Task.isCancelled
    }

    private func requestHealthAccessIfNeeded() async {
        guard !healthAuthorizationRequested else { return }
        healthAuthorizationRequested = true
        try? await health.requestAuthorization()
    }

    /// After a crash, a pending Health UUID means a write may have
    /// succeeded without the played flag being saved. Keep the pending ID
    /// so the next credit reuses it instead of creating a second sample.
    private func reconcilePendingCredits() {
        // The pending identifier is already on disk. Credit reuse happens
        // in `creditIfNeeded`. Nothing else is required at launch.
    }

    private func creditKey(feedID: UUID, episodeID: String) -> String {
        "\(feedID.uuidString)|\(episodeID)"
    }

    /// Failure suppression is per listening session. The pending Health
    /// identifier stays episode-scoped so a retry reuses the same award.
    private func creditFailureKey(feedID: UUID, episodeID: String, sessionID: UUID) -> String {
        "\(creditKey(feedID: feedID, episodeID: episodeID))|\(sessionID.uuidString)"
    }

    private func clearCreditFailures(feedID: UUID, episodeID: String) {
        let prefix = creditKey(feedID: feedID, episodeID: episodeID) + "|"
        creditFailuresThisSession = creditFailuresThisSession.filter { !$0.hasPrefix(prefix) }
    }

    private func setProgress(_ progress: EpisodeProgress, feedID: UUID, episodeID: String) {
        var byEpisode = snapshot.progressByFeed[feedID.uuidString] ?? [:]
        byEpisode[episodeID] = progress
        snapshot.progressByFeed[feedID.uuidString] = byEpisode
    }

    private func persist(_ newSnapshot: AppSnapshot) throws {
        guard persistenceAvailable else {
            throw PersistenceStoreError.unavailable
        }
        // Write first, then publish. If the disk write fails, memory
        // stays at the last durable snapshot.
        try persistence.save(newSnapshot)
        snapshot = newSnapshot
        feeds = snapshot.feeds
    }
}
