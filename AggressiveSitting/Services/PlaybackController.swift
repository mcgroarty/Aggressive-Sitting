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

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var snapshot = PlaybackSnapshot.idle
    private var feedURL: URL?
    private var credentials: FeedCredentials?
    /// Requested transport state, separate from buffering. The Play button
    /// follows this intent so a stall does not look like a pause.
    private var wantsToPlay = false
    private var didReachEnd = false
    private var sessionID = UUID()

    override init() {
        super.init()
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
    }

    deinit {
        // `deinit` is the destructor. Observers must be removed or the
        // player would call into a freed object.
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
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
        self.feedURL = feed.url
        self.credentials = credentials
        sessionID = UUID()
        wantsToPlay = true
        didReachEnd = false
        activateAudioSession()

        let asset = makeAsset(for: episode.audioURL, feedURL: feed.url, credentials: credentials)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        observeEnd(of: item)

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

        let start = CMTime(seconds: max(0, startAt), preferredTimescale: 600)
        let expectedItem = item
        let expectedSession = sessionID
        player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self else { return }
                // Ignore a cancelled seek or a completion that belongs to
                // an item the user already replaced.
                guard finished, self.player.currentItem === expectedItem, self.sessionID == expectedSession else {
                    return
                }
                guard self.wantsToPlay else { return }
                self.player.play()
                self.snapshot.isPlaying = true
                self.publish()
                self.updateNowPlaying()
            }
        }
        updateNowPlaying()
    }

    func pause() {
        wantsToPlay = false
        player.pause()
        snapshot.isPlaying = false
        snapshot.position = currentSeconds()
        publish()
        updateNowPlaying()
    }

    func resume() {
        guard snapshot.episodeID != nil else { return }
        activateAudioSession()
        wantsToPlay = true
        // After the item ends, AVPlayer stays parked at the duration.
        // Play must rewind or the completed episode cannot restart.
        if didReachEnd || isParkedAtEnd() {
            didReachEnd = false
            seek(to: 0)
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
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        let expectedItem = player.currentItem
        let expectedSession = sessionID
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self else { return }
                guard finished, self.player.currentItem === expectedItem, self.sessionID == expectedSession else {
                    return
                }
                // Report the actual playhead, not the requested time, so a
                // cancelled or incomplete seek cannot credit a position
                // that was never reached.
                self.snapshot.position = self.currentSeconds()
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
        sessionID = UUID()
        player.pause()
        player.replaceCurrentItem(with: nil)
        snapshot = .idle
        feedURL = nil
        credentials = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        publish()
    }

    /// Stops and rewinds the current episode to the beginning without
    /// unloading it. Used when the playing episode is marked unplayed.
    func stopAndRewind() {
        wantsToPlay = false
        didReachEnd = false
        // Invalidate in-flight callbacks from before the rewind so a late
        // position cannot re-credit the episode that was just withdrawn.
        sessionID = UUID()
        snapshot.sessionID = sessionID
        player.pause()
        snapshot.isPlaying = false
        snapshot.position = 0
        seek(to: 0)
        player.pause()
        snapshot.isPlaying = false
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

    private func observeEnd(of item: AVPlayerItem) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        let expectedSession = sessionID
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sessionID == expectedSession, self.player.currentItem === item else {
                    return
                }
                self.handleEnded()
            }
        }
    }

    private func handleTick() {
        guard snapshot.episodeID != nil else { return }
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
        player.pause()
        publish()
        updateNowPlaying()
        reportPosition()
        onEnded?(sessionID)
    }

    private func reportPosition() {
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

    /// Builds an asset, attaching credentials only for same-host HTTPS audio.
    private func makeAsset(for audioURL: URL, feedURL: URL, credentials: FeedCredentials?) -> AVURLAsset {
        var headers: [String: String] = [:]
        if
            let credentials,
            !credentials.isEmpty,
            CredentialPolicy.shouldSendCredentials(feedURL: feedURL, assetURL: audioURL),
            let header = CredentialPolicy.basicAuthorizationHeader(
                username: credentials.username,
                password: credentials.password
            )
        {
            headers["Authorization"] = header
        }
        if headers.isEmpty {
            return AVURLAsset(url: audioURL)
        }
        // `AVURLAssetHTTPHeaderFieldsKey` is the documented option for
        // custom HTTP headers on a streaming asset.
        return AVURLAsset(url: audioURL, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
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
