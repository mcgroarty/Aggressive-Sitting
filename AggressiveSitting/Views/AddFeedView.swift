// AddFeedView.swift
// Aggressive Sitting
//
// Sheet for entering a feed URL and optional credentials.

import SwiftUI

struct AddFeedView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var urlString = ""
    @State private var username = ""
    @State private var password = ""
    @State private var errorText: String?
    @State private var addTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section("Feed") {
                    TextField("https://example.com/podcast.xml", text: $urlString)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                }
                Section("Optional credentials") {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                }
                Section {
                    Text("Credentials are stored in iCloud Keychain and sent only over HTTPS to this feed’s host.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let errorText {
                    Section {
                        Text(errorText)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Add Feed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        addTask?.cancel()
                        store.addFeedTaskCancelled = true
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        store.addFeedTaskCancelled = false
                        addTask = Task {
                            errorText = await store.addFeed(
                                urlString: urlString,
                                username: username,
                                password: password
                            )
                            if Task.isCancelled || store.addFeedTaskCancelled {
                                return
                            }
                            if errorText == nil {
                                dismiss()
                            }
                        }
                    }
                    .disabled(store.isAddingFeed || urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onDisappear {
                addTask?.cancel()
                store.addFeedTaskCancelled = true
            }
            .overlay {
                if store.isAddingFeed {
                    ProgressView("Adding feed…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
}
