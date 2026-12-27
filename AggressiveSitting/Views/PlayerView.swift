// PlayerView.swift
// Aggressive Sitting
//
// Transport controls for the current episode. Seeking stays inside this
// episode; playback stops at the end.

import SwiftUI

struct PlayerView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var sliderValue: Double = 0
    @State private var isScrubbing = false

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

                    HStack {
                        Text(EpisodeFormatting.lengthText(store.playback.position))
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
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let url = store.playback.artworkURL {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                default:
                    fallbackArtwork
                }
            }
            .frame(maxWidth: 280, maxHeight: 280)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            fallbackArtwork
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
