// AggressiveSittingApp.swift
// Aggressive Sitting
//
// SwiftUI app entry point. `@main` is the Swift equivalent of `main()`:
// the runtime starts here instead of looking for a C `main` function.

import SwiftUI

@main
struct AggressiveSittingApp: App {
    /// `@StateObject` creates the store once and keeps it alive for the
    /// lifetime of the app, similar to a process-wide singleton owned by
    /// the UI layer.
    @StateObject private var store = AppStore.live()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                // Paint the launch background behind the first window so
                // the handoff from UILaunchScreen does not flash white.
                .background(Color("LaunchBackground"))
                .onAppear {
                    store.load()
                }
        }
    }
}
