// RootView.swift
// Aggressive Sitting
//
// Top-level navigation: feed list, then episode list, then player.

import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var path = NavigationPath()
    @State private var showingPlayer = false

    var body: some View {
        NavigationStack(path: $path) {
            FeedListView(path: $path, showingPlayer: $showingPlayer)
                .navigationDestination(for: UUID.self) { feedID in
                    EpisodeListView(feedID: feedID, showingPlayer: $showingPlayer)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                store.flushPersistence()
            }
        }
        // Fallback behind the navigation stack. FeedListView also hides
        // the list's own scroll background so this color is visible.
        .background(Color("LaunchBackground").ignoresSafeArea())
        .sheet(isPresented: $showingPlayer) {
            PlayerView()
                .environmentObject(store)
        }
        .alert(
            "Aggressive Sitting",
            isPresented: Binding(
                get: { store.message != nil && !showingPlayer },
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

/// Compact bar that reopens the player while an episode is loaded.
struct NowPlayingBar: View {
    @EnvironmentObject private var store: AppStore
    @Binding var showingPlayer: Bool

    var body: some View {
        if store.playback.episodeID != nil {
            Button {
                showingPlayer = true
            } label: {
                HStack {
                    Image(systemName: store.playback.isPlaying ? "pause.fill" : "play.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Now Playing")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(store.playback.title)
                            .font(.subheadline)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.up")
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                .background(.bar)
            }
            .buttonStyle(.plain)
        }
    }
}
