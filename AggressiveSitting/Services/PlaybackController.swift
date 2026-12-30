// PlaybackController.swift
// Aggressive Sitting
//
// Streams one episode with AVFoundation, publishes lock-screen metadata,
// and keeps seeking inside that episode. Playback stops at the end and
// never advances to another item.

import AVFoundation
import Foundation
import MediaPlayer
import UIKit

/// Snapshot of the player for SwiftUI.
struct PlaybackSnapshot: Equatable {
    var feedID: UUID?
    var episodeID: String?
    var title: String
    var isPlaying: Bool
    var position: TimeInterval
    var duration: TimeInterval
    var artworkURL: URL?
    /// Identifies this playback session so late callbacks cannot update a
    /// newer episode. Similar to tagging work with a generation counter.
    var sessionID: UUID

    static let idle = PlaybackSnapshot(
        feedID: nil,
        episodeID: nil,
        title: "",
        isPlaying: false,
        position: 0,
        duration: 0,
        artworkURL: nil,
        sessionID: UUID()
    )

    init(
        feedID: UUID?,
        episodeID: String?,
        title: String,
        isPlaying: Bool,
        position: TimeInterval,
        duration: TimeInterval,
        artworkURL: URL?,
        sessionID: UUID = UUID()
    ) {
        self.feedID = feedID
        self.episodeID = episodeID
        self.title = title
        self.isPlaying = isPlaying
        self.position = position
        self.duration = duration
        self.artworkURL = artworkURL
        self.sessionID = sessionID
    }
}

/// Owns the single `AVPlayer` used by the app.
///
/// This type is a `class` because it has identity and long-lived observers.
/// Swift classes are reference types, like a C++ object used through a
/// pointer, while most of the model structs are values.
@MainActor
final class PlaybackController: NSObject {
    /// Called on the main actor whenever position, duration, or play state changes.
    var onChange: ((PlaybackSnapshot) -> Void)?

    /// Called when the playhead reaches or passes a time. Used for the 50% rule.
    /// The UUID is the playback session that produced the event.
    var onPosition: ((UUID, TimeInterval, TimeInterval) -> Void)?

    /// Called when the current item plays to its end.
    var onEnded: ((UUID) -> Void)?

    /// Called when the current item cannot be played.
    var onFailure: ((String) -> Void)?

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var audioResourceLoader: EpisodeAudioResourceLoader?
    private var snapshot = PlaybackSnapshot.idle
    private var feedURL: URL?
    private var credentials: FeedCredentials?
    /// Requested transport state, separate from buffering. The Play button
    /// follows this intent so a stall does not look like a pause.
    private var wantsToPlay = false
    private var didReachEnd = false
    private var sessionID = UUID()
    /// True while a seek or rewind is in flight. Ticks during that window
    /// must not report a stale playhead under a new session.
    private var suppressPositionReports = false
    /// Requested seek target, kept until the seek succeeds. The player
    /// can still report 0 or the previous playhead during that window.
    private var pendingSeekPosition: TimeInterval?
    /// Increments for every seek. A late completion from an earlier seek
    /// must not clear the newer pending target.
    private var seekGeneration: UInt64 = 0
    /// True after the current item fails. Play must reload the stream
    /// instead of calling `AVPlayer.play()` on a dead item.
    private var itemFailed = false
    /// Episode, feed, and credentials for the loaded item, kept so Play
    /// can rebuild the stream after a failure.
    private var currentEpisode: Episode?
    private var currentFeed: Feed?
    private var currentCredentials: FeedCredentials?
    /// Play intent from before an audio interruption. Resume after the
    /// interruption only if this was true and the user did not pause,
    /// finish, or fail in the meantime.
    private var resumeAfterInterruption = false

    override init() {
        super.init()
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
        observeInterruptions()
    }

    deinit {
        // URLSession retains its delegate until invalidation. Release the
        // loader's session even if the controller is destroyed while loaded.
        audioResourceLoader?.invalidate()
        // `deinit` is the destructor. Observers must be removed or the
        // player would call into a freed object.
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
        }
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    var currentSnapshot: PlaybackSnapshot { snapshot }

    /// Loads `episode` and starts at `startAt`. Replaces any current item.
    func play(
        episode: Episode,
        feed: Feed,
        credentials: FeedCredentials?,
        startAt: TimeInterval
    ) {
        guard
            CredentialPolicy.isAllowedFeedURL(feed.url),
            CredentialPolicy.isHTTPSURL(episode.audioURL)
        else {
            stopAndReset()
            onFailure?("Could not play this episode.")
            return
        }

        self.feedURL = feed.url
        self.credentials = credentials
        currentEpisode = episode
        currentFeed = feed
        currentCredentials = credentials
        sessionID = UUID()
        wantsToPlay = true
        didReachEnd = false
        itemFailed = false
        resumeAfterInterruption = false
        activateAudioSession()

        audioResourceLoader?.invalidate()
        audioResourceLoader = nil
        guard let asset = makeAsset(for: episode.audioURL, feedURL: feed.url, credentials: credentials) else {
            stopAndReset()
            onFailure?("Could not play this episode.")
            return
        }
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        observeItem(item)

        snapshot = PlaybackSnapshot(
            feedID: feed.id,
            episodeID: episode.id,
            title: episode.title,
            isPlaying: true,
            position: max(0, startAt),
            duration: episode.duration ?? 0,
            artworkURL: episode.artworkURL ?? feed.artworkURL,
            sessionID: sessionID
        )
        publish()

        performSeek(to: max(0, startAt), startPlaybackIfWanted: true)
        updateNowPlaying()
    }

    func pause() {
        wantsToPlay = false
        // A manual pause cancels any pending resume after an interruption.
        resumeAfterInterruption = false
        player.pause()
        snapshot.isPlaying = false
        // Pause during a seek must not replace the requested target with
        // the player's temporary zero or the previous playhead.
        snapshot.position = PlaybackCallbackPolicy.authoritativePosition(
            pendingSeekTarget: pendingSeekPosition,
            displayedPosition: snapshot.position,
            playerPosition: currentSeconds(),
            seekPending: suppressPositionReports
        )
        publish()
        updateNowPlaying()
    }

    func resume() {
        guard snapshot.episodeID != nil else { return }
        activateAudioSession()
        wantsToPlay = true
        resumeAfterInterruption = false
        // A failed item cannot be revived with `play()`. Reload the
        // stream from the saved position, which is the same path used
        // when the episode is first opened.
        if PlaybackCallbackPolicy.shouldReloadAfterFailure(itemFailed: itemFailed),
           let episode = currentEpisode,
           let feed = currentFeed {
            play(episode: episode, feed: feed, credentials: currentCredentials, startAt: snapshot.position)
            return
        }
        // After the item ends, AVPlayer stays parked at the duration.
        // Play must rewind or the completed episode cannot restart.
        // A new session lets AppStore treat this as a fresh listen and
        // retry a Health credit that failed earlier in the old session.
        if didReachEnd || isParkedAtEnd() {
            didReachEnd = false
            sessionID = UUID()
            snapshot.sessionID = sessionID
            if let item = player.currentItem {
                observeItem(item)
            }
            performSeek(to: 0, startPlaybackIfWanted: true)
            return
        }
        player.play()
        snapshot.isPlaying = true
        publish()
        updateNowPlaying()
    }

    func togglePlayPause() {
        if wantsToPlay {
            pause()
        } else {
            resume()
        }
    }

    /// Seeks inside the current episode only. Values are clamped.
    func seek(to seconds: TimeInterval) {
        guard snapshot.episodeID != nil else { return }
        let duration = resolvedDuration()
        let clamped: TimeInterval
        if duration > 0 {
            clamped = min(max(0, seconds), duration)
        } else {
            clamped = max(0, seconds)
        }
        performSeek(to: clamped, startPlaybackIfWanted: true)
    }

    /// One seek path for start, scrub, skip, rewind, and replay.
    ///
    /// A cancelled seek is ignored. A successful seek clears the ended
    /// flag when the playhead is no longer at the end, then starts
    /// playback if the user still wants to play.
    private func performSeek(to seconds: TimeInterval, startPlaybackIfWanted: Bool) {
        suppressPositionReports = true
        pendingSeekPosition = seconds
        // Show the requested target immediately. A later pause or failure
        // then keeps this value instead of a stale player time.
        snapshot.position = seconds
        seekGeneration += 1
        // Publish immediately so AppStore sees a replay's new session
        // before the seek finishes. Otherwise a Health write from the
        // previous session can still fail and show a stale alert.
        publish()
        updateNowPlaying()
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        let expectedItem = player.currentItem
        let expectedSession = sessionID
        let expectedGeneration = seekGeneration
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self else { return }
                guard finished,
                      self.player.currentItem === expectedItem,
                      self.sessionID == expectedSession,
                      PlaybackCallbackPolicy.acceptsSeekCompletion(
                        callbackGeneration: expectedGeneration,
                        currentGeneration: self.seekGeneration
                      )
                else {
                    return
                }
                self.suppressPositionReports = false
                self.pendingSeekPosition = nil
                self.snapshot.position = self.currentSeconds()
                if !self.isParkedAtEnd() {
                    self.didReachEnd = false
                }
                if startPlaybackIfWanted && self.wantsToPlay {
                    self.player.play()
                    self.snapshot.isPlaying = true
                }
                self.publish()
                self.updateNowPlaying()
                self.reportPosition()
            }
        }
    }

    func skip(by delta: TimeInterval) {
        seek(to: currentSeconds() + delta)
    }

    /// Stops playback and clears the current item.
    func stopAndReset() {
        wantsToPlay = false
        didReachEnd = false
        itemFailed = false
        resumeAfterInterruption = false
        sessionID = UUID()
        player.pause()
        player.replaceCurrentItem(with: nil)
        audioResourceLoader?.invalidate()
        audioResourceLoader = nil
        snapshot = .idle
        pendingSeekPosition = nil
        suppressPositionReports = false
        seekGeneration += 1
        feedURL = nil
        credentials = nil
        currentEpisode = nil
        currentFeed = nil
        currentCredentials = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        publish()
    }

    /// Stops and rewinds the current episode to the beginning without
    /// unloading it. Used when the playing episode is marked unplayed.
    func stopAndRewind() {
        wantsToPlay = false
        didReachEnd = false
        resumeAfterInterruption = false
        // Invalidate in-flight callbacks from before the rewind so a late
        // position or end event cannot re-credit the episode that was
        // just withdrawn.
        sessionID = UUID()
        snapshot.sessionID = sessionID
        suppressPositionReports = true
        player.pause()
        snapshot.isPlaying = false
        snapshot.position = 0
        if let item = player.currentItem {
            observeItem(item)
        }
        performSeek(to: 0, startPlaybackIfWanted: false)
        publish()
        updateNowPlaying()
    }

    // MARK: - Setup

    private func configureAudioSession() {
        // `.playback` keeps audio going when the screen locks and opts
        // the app into the background-audio behavior declared in Info.plist.
        // Activation waits until play or resume so merely opening the app
        // does not interrupt another app's audio.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [])
    }

    private func activateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(by: 15) }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skip(by: -15) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(to: event.positionTime) }
            return .success
        }
        // Explicitly disable next/previous track so the lock screen cannot
        // start another episode the way a playlist would.
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
    }

    private func observePlayer() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.handleTick()
            }
        }
    }

    private func observeItem(_ item: AVPlayerItem) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
        }
        // Capture both the item and the session. Mark Unplayed keeps the
        // same item but starts a new session, so an already queued end or
        // failure callback must not act on the withdrawn listen.
        let expectedSession = sessionID
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.acceptsCallback(item: item, session: expectedSession) else { return }
                self.handleEnded()
            }
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.acceptsCallback(item: item, session: expectedSession) else { return }
                self.handleFailure()
            }
        }
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.acceptsCallback(item: item, session: expectedSession) else { return }
                if item.status == .failed {
                    self.handleFailure()
                }
            }
        }
    }

    /// True when a callback still belongs to the loaded item and session.
    private func acceptsCallback(item: AVPlayerItem, session: UUID) -> Bool {
        PlaybackCallbackPolicy.accepts(
            callbackSession: session,
            currentSession: sessionID,
            callbackItemID: ObjectIdentifier(item),
            currentItemID: player.currentItem.map(ObjectIdentifier.init)
        )
    }

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.handleInterruption(notification)
            }
        }
    }

    private func handleInterruption(_ notification: Notification) {
        guard
            let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: raw)
        else {
            return
        }
        switch type {
        case .began:
            // Remember whether this episode was actually playing. A later
            // `.shouldResume` only means the system allows playback again.
            // Set the flag after `pause()`, because a user pause clears it.
            let shouldResume = wantsToPlay && !didReachEnd && !itemFailed
            pause()
            resumeAfterInterruption = shouldResume
        case .ended:
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            let shouldResume = PlaybackCallbackPolicy.shouldResumeAfterInterruption(
                wasPlayingBeforeInterruption: resumeAfterInterruption,
                systemAllowsResume: options.contains(.shouldResume),
                didReachEnd: didReachEnd,
                itemFailed: itemFailed,
                userCancelledResume: false
            )
            resumeAfterInterruption = false
            if shouldResume {
                resume()
            }
        @unknown default:
            resumeAfterInterruption = false
            pause()
        }
    }

    private func handleFailure() {
        wantsToPlay = false
        itemFailed = true
        resumeAfterInterruption = false
        snapshot.isPlaying = false
        // Until the seek finishes, keep the requested target. Pause or
        // replay rewind may already have changed the displayed playhead.
        snapshot.position = PlaybackCallbackPolicy.authoritativePosition(
            pendingSeekTarget: pendingSeekPosition,
            displayedPosition: snapshot.position,
            playerPosition: currentSeconds(),
            seekPending: suppressPositionReports
        )
        player.pause()
        publish()
        updateNowPlaying()
        onFailure?("Could not play this episode.")
    }

    private func handleTick() {
        guard snapshot.episodeID != nil else { return }
        if suppressPositionReports {
            return
        }
        snapshot.position = currentSeconds()
        let duration = resolvedDuration()
        if duration > 0 {
            snapshot.duration = duration
        }
        snapshot.isPlaying = wantsToPlay
        publish()
        updateNowPlaying()
        reportPosition()
    }

    private func handleEnded() {
        let duration = resolvedDuration()
        snapshot.position = duration > 0 ? duration : snapshot.position
        snapshot.isPlaying = false
        wantsToPlay = false
        didReachEnd = true
        resumeAfterInterruption = false
        player.pause()
        publish()
        updateNowPlaying()
        reportPosition()
        onEnded?(sessionID)
    }

    private func reportPosition() {
        guard !suppressPositionReports else { return }
        onPosition?(sessionID, snapshot.position, resolvedDuration())
    }

    private func publish() {
        onChange?(snapshot)
    }

    private func currentSeconds() -> TimeInterval {
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? seconds : snapshot.position
    }

    private func resolvedDuration() -> TimeInterval {
        if let itemDuration = player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
            return itemDuration
        }
        return snapshot.duration
    }

    private func isParkedAtEnd() -> Bool {
        let duration = resolvedDuration()
        guard duration > 0 else { return false }
        return currentSeconds() >= duration - 0.25
    }

    /// Only credentialed same-host audio needs the custom scheme. Public and
    /// off-host audio keep AVFoundation's normal networking and routing path.
    func makeAsset(
        for audioURL: URL,
        feedURL: URL,
        credentials: FeedCredentials?
    ) -> AVURLAsset? {
        guard
            CredentialPolicy.isAllowedFeedURL(feedURL),
            CredentialPolicy.isHTTPSURL(audioURL)
        else {
            return nil
        }
        guard CredentialPolicy.authorizationHeader(
            feedURL: feedURL, assetURL: audioURL, credentials: credentials
        ) != nil else {
            return AVURLAsset(url: audioURL)
        }
        guard var components = URLComponents(url: audioURL, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = EpisodeAudioResourceLoader.customScheme
        guard let customURL = components.url else { return nil }

        let loader = EpisodeAudioResourceLoader(feedURL: feedURL, credentials: credentials)
        let asset = AVURLAsset(url: customURL)
        loader.install(on: asset)
        // AVAssetResourceLoader's delegate is weak; retain it for the item.
        audioResourceLoader = loader
        return asset
    }

    private func updateNowPlaying() {
        guard snapshot.episodeID != nil else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: snapshot.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: snapshot.position,
            MPNowPlayingInfoPropertyPlaybackRate: snapshot.isPlaying ? 1.0 : 0.0
        ]
        if snapshot.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = snapshot.duration
        }
        if let image = UIImage(named: "TitleArt") {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
