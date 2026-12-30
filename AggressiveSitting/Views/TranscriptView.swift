// TranscriptView.swift
// Aggressive Sitting
//
// Shows the current episode's transcript. Timed transcripts highlight the
// sentence that matches the player's position. Plain text is selectable
// and is not highlighted.

import SwiftUI

struct TranscriptView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    /// When true, the list scrolls to keep the current sentence visible.
    /// A manual drag turns this off until the user taps Follow.
    @State private var isFollowing = true

    /// Feed and episode together. Episode IDs can repeat across feeds.
    private var transcriptTaskID: String {
        let feed = store.playback.feedID?.uuidString ?? ""
        let episode = store.playback.episodeID ?? ""
        return feed + "|" + episode
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Transcript")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                    if case .timed = store.transcriptState, !isFollowing {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Follow") {
                                isFollowing = true
                            }
                            .accessibilityHint("Scrolls to the sentence now playing")
                        }
                    }
                }
        }
        .task(id: transcriptTaskID) {
            isFollowing = true
            await store.loadTranscriptForCurrentEpisode()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.transcriptState {
        case .unavailable:
            Text("No transcript is available for this episode.")
                .foregroundStyle(.secondary)
                .padding()
        case .loading:
            ProgressView("Loading transcript")
        case .failed:
            Text("Could not load the transcript.")
                .foregroundStyle(.secondary)
                .padding()
        case .plain(let text):
            // Plain scripts have no timestamps, so there is nothing to
            // highlight or seek to. Selection lets the owner copy a line.
            ScrollView {
                Text(text)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding()
            }
        case .timed(let cues):
            timedList(cues)
        }
    }

    private func timedList(_ cues: [TranscriptCue]) -> some View {
        let current = TranscriptParser.cueIndex(at: store.playback.position, in: cues)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(cues) { cue in
                        let isCurrent = cue.id == current
                        Button {
                            // Same seek path as the player slider, so the
                            // 50% credit rule still sees the new position.
                            store.seek(to: cue.start)
                            isFollowing = true
                        } label: {
                            Text(cue.text)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(isCurrent ? Color.accentColor.opacity(0.22) : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .id(cue.id)
                        .accessibilityLabel(isCurrent ? "Current sentence, \(cue.text)" : cue.text)
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        .accessibilityHint("Seeks playback to this sentence")
                    }
                }
                .padding()
            }
            // A drag means the owner is reading ahead. Stop chasing the
            // playhead until they tap Follow.
            .simultaneousGesture(
                DragGesture(minimumDistance: 8).onChanged { _ in
                    if isFollowing {
                        isFollowing = false
                    }
                }
            )
            .onChange(of: current) { _, newValue in
                guard isFollowing, let newValue else { return }
                withAnimation {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
            .onChange(of: isFollowing) { _, following in
                guard following, let current else { return }
                withAnimation {
                    proxy.scrollTo(current, anchor: .center)
                }
            }
            .onAppear {
                if let current {
                    proxy.scrollTo(current, anchor: .center)
                }
            }
        }
    }
}
