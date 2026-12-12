//
//  AddRepositoryView.swift
//  Shukan
//
//  Adding a repository, in two steps: type (or paste) its address and fetch its index, then see
//  its name, size and signing key and confirm. The key is trusted from then on: jars must be
//  signed with it, and an index that later names another key is refused.
//

import ShukanExtensions
import SwiftUI

struct AddRepositoryView: View {
    @Environment(ExtensionsModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false

    @State private var address = ""
    @State private var signingKey = ""
    @State private var needsSigningKey = false
    @State private var candidate: RepoCandidate?
    @State private var failure: String?
    @State private var working = false
    @FocusState private var addressFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                if let candidate {
                    confirmation(candidate)
                } else {
                    entry
                }
            }
            .navigationTitle("Add Repository")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else if let candidate {
                        Button("Add") { Task { await add(candidate) } }
                    } else {
                        Button("Next") { Task { await fetch() } }
                            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .onAppear { addressFocused = true }
            .onChange(of: address) {
                needsSigningKey = false
                signingKey = ""
                failure = nil
            }
        }
        .interactiveDismissDisabled(working)
    }

    @ViewBuilder
    private var entry: some View {
        Section {
            TextField("Repository address", text: $address, prompt: Text(verbatim: "https://…/index.pb"))
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($addressFocused)
                .onSubmit { Task { await fetch() } }
                .disabled(working)
        } footer: {
            Text("Paste the repository's address. Shūkan only adds repositories whose extensions are signed.")
        }
        if needsSigningKey {
            Section {
                TextField("Signing key fingerprint", text: $signingKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(working)
            } footer: {
                Text("Enter the SHA-256 certificate fingerprint from the repository publisher.")
            }
        }
        if let failure {
            Section {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private func confirmation(_ candidate: RepoCandidate) -> some View {
        let index = candidate.index
        let safe = index.extensions.filter { !$0.contentWarning.isAdult }.count
        Section("Repository") {
            LabeledContent("Name", value: index.name.isEmpty ? (candidate.url.host() ?? "") : index.name)
            LabeledContent("Address") {
                Text(candidate.url.absoluteString).font(.caption).multilineTextAlignment(.trailing)
            }
            if let website = index.website {
                LabeledContent("Website") {
                    Text(website.absoluteString).font(.caption)
                }
            }
            LabeledContent("Extensions") {
                if showAdult {
                    Text("\(index.extensions.count)")
                } else {
                    Text("\(safe) of \(index.extensions.count) (adult content hidden)")
                }
            }
        }
        Section {
            SigningKeyText(key: index.signingKey)
        } header: {
            Text("Signing key")
        } footer: {
            Text("Extensions from this repository will be accepted only if they're signed with this key. Add it only if you trust the people who run it.")
        }
        if let failure {
            Section {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        }
    }

    private func fetch() async {
        guard !working else { return }
        working = true
        failure = nil
        defer { working = false }
        do {
            candidate = try await model.preview(address, legacySigningKey: needsSigningKey ? signingKey : nil)
        } catch .fetch(.index(.legacyNeedsSigningKey)) {
            if needsSigningKey { failure = ExtensionMessages.text(.index(.legacyNeedsSigningKey)) }
            needsSigningKey = true
        } catch {
            failure = ExtensionMessages.text(error)
        }
    }

    private func add(_ candidate: RepoCandidate) async {
        working = true
        failure = nil
        defer { working = false }
        do {
            try await model.add(candidate)
            dismiss()
        } catch let error as AddRepoError {
            failure = ExtensionMessages.text(error)
        } catch {
            failure = String(describing: error)
        }
    }
}

#Preview {
    AddRepositoryView()
        .environment(ExtensionsModel.live())
}
