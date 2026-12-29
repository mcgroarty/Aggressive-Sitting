// FeedListView.swift
// Aggressive Sitting
//
// Home screen: title artwork, then the list of subscribed feeds.

import SwiftUI

struct FeedListView: View {
    @EnvironmentObject private var store: AppStore
    @Binding var path: NavigationPath
    @Binding var showingPlayer: Bool
    @State private var showingAddFeed = false

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    titleHeader
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section("Feeds") {
                    if store.feeds.isEmpty {
                        Text("No feeds yet. Add a podcast RSS feed to begin.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.feeds) { feed in
                            NavigationLink(value: feed.id) {
                                FeedRow(feed: feed)
                            }
                        }
                        .onDelete(perform: deleteFeeds)
                    }
                }
            }
            .listStyle(.insetGrouped)
            // The inset-grouped list paints its own scroll background.
            // Hide that so LaunchBackground shows through and the first
            // screen matches the launch screen instead of flashing to
            // the system grouped color.
            .scrollContentBackground(.hidden)

            NowPlayingBar(showingPlayer: $showingPlayer)
        }
        .background(Color("LaunchBackground").ignoresSafeArea())
        // LaunchBackground stays dark in both appearances. Prefer the
        // dark color scheme on this screen so the navigation title,
        // section headers, and secondary labels stay light enough to
        // read on that background.
        .preferredColorScheme(.dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(Color("LaunchBackground"), for: .navigationBar)
        .navigationTitle("Aggressive Sitting")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingAddFeed = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Feed")
            }
        }
        .sheet(isPresented: $showingAddFeed) {
            AddFeedView()
                .environmentObject(store)
        }
        .refreshable {
            await store.refreshAll()
        }
        .task {
            await store.refreshAll()
        }
    }

    private var titleHeader: some View {
        VStack(spacing: 12) {
            Image("TitleArt")
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 220)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .accessibilityLabel("Aggressive Sitting title image")
            Text("Podcast episodes as meditation sessions")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    private func deleteFeeds(at offsets: IndexSet) {
        for index in offsets {
            store.removeFeed(store.feeds[index])
        }
    }
}

private struct FeedRow: View {
    let feed: Feed

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(feed.title)
                .font(.headline)
            Text(feed.url.host ?? feed.url.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
            if feed.lastRefreshFailed {
                Text(feed.lastRefreshError ?? "Could not refresh this feed.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }
}
