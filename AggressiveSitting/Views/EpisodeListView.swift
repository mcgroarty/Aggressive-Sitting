// EpisodeListView.swift
// Aggressive Sitting
//
// Episodes for one feed, newest first.

import SwiftUI

struct EpisodeListView: View {
    @EnvironmentObject private var store: AppStore
    let feedID: UUID
    @Binding var showingPlayer: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let feed = store.feed(id: feedID) {
                List {
                    if feed.lastRefreshFailed {
                        Text(feed.lastRefreshError ?? "Could not refresh this feed.")
                            .foregroundStyle(.red)
                    }
                    if feed.episodes.isEmpty {
                        Text(feed.lastRefreshFailed
                             ? "No cached episodes are available."
                             : "This feed has no playable episodes.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(feed.episodes) { episode in
                            Button {
                                Task {
                                    await store.play(feed: feed, episode: episode)
                                    showingPlayer = true
                                }
                            } label: {
                                EpisodeRow(
                                    episode: episode,
                                    progress: store.progress(feedID: feed.id, episodeID: episode.id)
                                )
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if store.isPlayed(feedID: feed.id, episodeID: episode.id) {
                                    Button("Mark Unplayed") {
                                        Task {
                                            await store.markUnplayed(feedID: feed.id, episodeID: episode.id)
                                        }
                                    }
                                    .tint(.orange)
                                }
                            }
                        }
                    }
                }
                .navigationTitle(feed.title)
                .refreshable {
                    await store.refresh(feedID: feedID)
                }
                .task {
                    await store.refresh(feedID: feedID)
                }
            } else {
                Text("This feed is no longer available.")
                    .foregroundStyle(.secondary)
                    .navigationTitle("Feed")
            }

            NowPlayingBar(showingPlayer: $showingPlayer)
        }
    }
}

private struct EpisodeRow: View {
    let episode: Episode
    let progress: EpisodeProgress

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(episode.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 8) {
                    Text(EpisodeFormatting.lengthText(episode.duration ?? progress.discoveredDuration))
                    Text("·")
                    Text(EpisodeFormatting.dateText(episode.publishedAt))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text(progress.played ? "Played" : "Unplayed")
                .font(.caption)
                .foregroundStyle(progress.played ? .secondary : Color.accentColor)
        }
        .padding(.vertical, 4)
    }
}
