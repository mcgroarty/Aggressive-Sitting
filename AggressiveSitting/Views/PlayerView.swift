// PlayerView.swift
// Aggressive Sitting
//
// Transport controls for the current episode. Seeking stays inside this
// episode; playback stops at the end.

import SwiftUI
import UIKit

struct PlayerView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var sliderValue: Double = 0
    @State private var isScrubbing = false
    @State private var artworkImage: UIImage?
    @State private var showingTranscript = false

    /// Feed and episode together. Episode IDs can repeat across feeds.
    private var transcriptTaskID: String {
        let feed = store.playback.feedID?.uuidString ?? ""
        let episode = store.playback.episodeID ?? ""
        return feed + "|" + episode
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                artwork
                    .padding(.top, 12)

                Text(store.playback.title.isEmpty ? "Nothing playing" : store.playback.title)
                    .font(.title2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                VStack(spacing: 8) {
                    Slider(
                        value: $sliderValue,
                        in: 0...max(store.playback.duration, 1),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing {
                                store.seek(to: sliderValue)
                            }
                        }
                    )
                    .disabled(store.playback.episodeID == nil)
                    .accessibilityLabel("Playback position")

                    HStack {
                        Text(EpisodeFormatting.elapsedText(store.playback.position))
                        Spacer()
                        Text(EpisodeFormatting.lengthText(store.playback.duration))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal)

                HStack(spacing: 36) {
                    Button {
                        store.skip(by: -15)
                    } label: {
                        Image(systemName: "gobackward.15")
                            .font(.title)
                    }
                    .disabled(store.playback.episodeID == nil)

                    Button {
                        store.togglePlayPause()
                    } label: {
                        Image(systemName: store.playback.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 64))
                    }
                    .disabled(store.playback.episodeID == nil)

                    Button {
                        store.skip(by: 15)
                    } label: {
                        Image(systemName: "goforward.15")
                            .font(.title)
                    }
                    .disabled(store.playback.episodeID == nil)
                }

                if let current = store.currentEpisode(),
                   store.isPlayed(feedID: current.0.id, episodeID: current.1.id) {
                    Button("Mark Unplayed") {
                        Task {
                            await store.markUnplayed(feedID: current.0.id, episodeID: current.1.id)
                        }
                    }
                }

                // Hide the control when the feed listed no transcript this
                // app can show. A disabled button would still take space
                // and imply a transcript exists.
                if store.currentEpisodeHasTranscript {
                    Button("Transcript") {
                        showingTranscript = true
                    }
                    .accessibilityHint("Shows the episode transcript")
                }

                Spacer()
            }
            .padding()
            .navigationTitle("Player")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onChange(of: store.playback.position) { _, newValue in
                if !isScrubbing {
                    sliderValue = newValue
                }
            }
            .onAppear {
                sliderValue = store.playback.position
            }
            .task(id: store.playback.artworkURL) {
                await loadArtwork()
            }
            .task(id: transcriptTaskID) {
                await store.loadTranscriptForCurrentEpisode()
            }
            .sheet(isPresented: $showingTranscript) {
                TranscriptView()
                    .environmentObject(store)
            }
            .alert(
                "Aggressive Sitting",
                isPresented: Binding(
                    get: { store.message != nil },
                    set: { if !$0 { store.message = nil } }
                )
            ) {
                Button("OK", role: .cancel) {
                    store.message = nil
                }
            } message: {
                Text(store.message?.text ?? "")
            }
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let artworkImage {
            Image(uiImage: artworkImage)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 280, maxHeight: 280)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            fallbackArtwork
        }
    }

    /// Loads artwork through `FeedClient` so same-host credentials and the
    /// artwork cache are used. `AsyncImage` would fetch without either.
    private func loadArtwork() async {
        artworkImage = nil
        guard
            let url = store.playback.artworkURL,
            let feedID = store.playback.feedID,
            let feed = store.feed(id: feedID)
        else {
            return
        }
        if let data = await store.artworkData(for: url, feed: feed) {
            artworkImage = UIImage(data: data)
        }
    }

    private var fallbackArtwork: some View {
        Image("TitleArt")
            .resizable()
            .scaledToFit()
            .frame(maxWidth: 280, maxHeight: 280)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityLabel("Title artwork")
    }
}
