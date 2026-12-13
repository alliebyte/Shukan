//
//  RepositoriesView.swift
//  Shukan
//
//  The repositories the user added, from the Extensions toolbar: add one (by its index address,
//  after seeing its name and signing key) or remove one. Removing one that installed extensions
//  came from asks whether to remove them too or keep them (without updates).
//

import ShukanExtensions
import SwiftUI

struct RepositoriesView: View {
    @Environment(ExtensionsModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var addingRepo = false
    @State private var removing: Repo?
    @State private var removeFailure: String?

    private var isPadRegular: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }

    var body: some View {
        List {
            ForEach(model.repos) { repo in
                RepositoryRow(repo: repo, count: model.indexes[repo.url]?.extensions.count,
                              problem: model.problems[repo.url])
                    .swipeActions {
                        Button("Remove", role: .destructive) { removing = repo }
                    }
            }
        }
        .listSectionSpacing(.compact)
        .contentMargins(.top, 4, for: .scrollContent)
        .safeAreaInset(edge: .top, spacing: 0) {
            // At the top, directly under the + toolbar button, until the user adds one of their
            // own. (With none at all the empty state covers the same workflow.)
            if !model.repos.isEmpty, !model.hasUserRepository, !model.isPreparingBundled {
                AddRepositoryGuide()
                    .padding(.horizontal, horizontalSizeClass == .regular ? 20 : 16)
                    .padding(.top, isPadRegular ? -48 : 4)
                    .padding(.bottom, 8)
                    .background(Color(uiColor: .systemGroupedBackground))
            }
        }
        .overlay {
            if model.repos.isEmpty {
                NoRepositoriesView { addingRepo = true }
            }
        }
        .navigationTitle("Repositories")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Text("Repositories")
                    .font(.title2.bold())
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityAddTraits(.isHeader)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .principal) {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add Repository", systemImage: "plus") { addingRepo = true }
            }
        }
        .sheet(isPresented: $addingRepo) {
            AddRepositoryView()
        }
        .confirmationDialog("Remove this repository?", isPresented: .init(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing
        ) { repo in
            let count = installedCount(repo)
            if count == 0 {
                Button("Remove \(repo.name)", role: .destructive) { remove(repo, removingExtensions: false) }
            } else {
                Button("Remove Repository and \(count) Extensions", role: .destructive) {
                    remove(repo, removingExtensions: true)
                }
                Button("Remove Repository, Keep Extensions") { remove(repo, removingExtensions: false) }
            }
        } message: { repo in
            let count = installedCount(repo)
            if count == 0 {
                Text("Its extensions will no longer be listed. You can add it again later.")
            } else {
                Text("Its extensions will no longer be listed. You installed \(count) extensions from it: remove them too, or keep them without updates. You can add the repository again later.")
            }
        }
        .alert("Couldn't remove the repository", isPresented: .init(
            get: { removeFailure != nil }, set: { if !$0 { removeFailure = nil } })
        ) {
        } message: {
            Text(removeFailure ?? "")
        }
        .task {
            await model.start()
        }
    }

    private func installedCount(_ repo: Repo) -> Int {
        model.installed.count { $0.repo == repo.url }
    }

    private func remove(_ repo: Repo, removingExtensions: Bool) {
        Task {
            do {
                try await model.remove(repo, removingExtensions: removingExtensions)
            } catch let error as ExtensionActionError {
                removeFailure = String(localized: "The repository was kept.") + " " + ExtensionMessages.text(error)
            } catch {
                removeFailure = String(describing: error)
            }
        }
    }
}

private struct RepositoryRow: View {
    let repo: Repo
    let count: Int?
    let problem: RepoProblem?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(repo.name.isEmpty ? repo.url.host() ?? "" : repo.name)
                .font(.headline)
            Text(repo.url.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if let count {
                Text("\(count) extensions")
                    .font(.subheadline)
            }
            if let problem {
                Label(ExtensionMessages.text(problem), systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }
}

/// The signing key as 16 groups of 4 hex digits, as people compare fingerprints.
struct SigningKeyText: View {
    let key: String

    var body: some View {
        let groups = stride(from: 0, to: key.count, by: 4).map { start -> String in
            let from = key.index(key.startIndex, offsetBy: start)
            let to = key.index(from, offsetBy: 4, limitedBy: key.endIndex) ?? key.endIndex
            return key[from..<to].uppercased()
        }
        Text(groups.joined(separator: " "))
            .font(.caption.monospaced())
            .textSelection(.enabled)
    }
}

#Preview {
    NavigationStack { RepositoriesView() }
        .environment(ExtensionsModel.live())
}
