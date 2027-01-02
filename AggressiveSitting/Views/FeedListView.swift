// FeedListView.swift
// Aggressive Sitting
//
// Home screen: title artwork, then the list of subscribed feeds.

import SwiftUI

struct FeedListView: View {
    @EnvironmentObject private var store: AppStore
    /// `scenePhase` changes when the app moves between foreground and
    /// background. The warning is recomputed on the way back to
    /// `.active`, so an app left open overnight can pick up a new age.
    @Environment(\.scenePhase) private var scenePhase
    @Binding var path: NavigationPath
    @Binding var showingPlayer: Bool
    @State private var showingAddFeed = false
    /// Current warning for this build. `.none` hides the text entirely.
    @State private var buildAgeWarning: BuildAgeWarning = .none

    /// Dark red used behind the urgent warning. White text on this color
    /// is above 4.5:1 contrast. The components are sRGB, the same scale
    /// CSS uses for `#B00020`.
    private static let urgentBannerRed = Color(red: 176 / 255, green: 0, blue: 32 / 255)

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
        .onAppear {
            refreshBuildAgeWarning()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshBuildAgeWarning()
            }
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
            if let message = BuildAgePolicy.message(for: buildAgeWarning) {
                buildAgeBanner(message: message)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    /// Non-blocking age notice under the title image. There is no alert.
    private func buildAgeBanner(message: String) -> some View {
        let urgent = buildAgeWarning.days.map { $0 >= BuildAgePolicy.urgentAgeDays } ?? false
        return Text(message)
            // `.footnote` follows Dynamic Type, including larger
            // accessibility sizes, instead of a fixed point size.
            .font(.footnote)
            .multilineTextAlignment(.center)
            // Urgent text stays white on a dark red in both appearances.
            // System red is too light for small white text: the contrast
            // is about 3.4:1, below the 4.5:1 needed for footnote-sized
            // text. This darker red keeps the warning obvious and readable.
            .foregroundStyle(urgent ? Color.white : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(urgent ? Self.urgentBannerRed : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityLabel(message)
    }

    /// Reads `ASBuildDate` from the built Info.plist and updates the banner.
    ///
    /// A missing or invalid key shows no warning. Debug builds log that
    /// case so a broken stamp is visible while developing.
    private func refreshBuildAgeWarning() {
        let raw = Bundle.main.object(forInfoDictionaryKey: BuildAgePolicy.infoPlistKey) as? String
        let warning = BuildAgePolicy.warning(buildDate: raw, today: Date())
        if warning == .none, BuildAgePolicy.ageInDays(buildDate: raw, today: Date()) == nil {
            #if DEBUG
            // `print` is enough here. The app has no logging framework,
            // and this path should be rare outside a broken build.
            print("Build age warning skipped: ASBuildDate is missing or invalid.")
            #endif
        }
        buildAgeWarning = warning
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
