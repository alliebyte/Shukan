//
//  SearchView.swift
//  Shukan
//
//  The Search tab. A Library | Sources switch picks what is searched; it starts on Library every
//  time. Library searches as you type across title, author, artist, genres, source, and category;
//  Sources only when the Search key is pressed (global source search is a later milestone).
//
//  The search bar sits at the bottom (the default) or the top, set in Settings › Search. The
//  bottom bar is built by hand because on iOS 27 the stock bottom search field draws under the tab
//  bar; the top one is the stock search field with its own scope switch.
//

import ShukanBridge
import ShukanExtensions
import SwiftData
import SwiftUI
import UIKit

enum SearchScope: Hashable {
    case library, sources
}

enum SearchBarPosition: String {
    case bottom, top

    static let storageKey = "searchBarPosition"
}

struct SearchView: View {
    @Environment(LibraryStore.self) private var library
    @AppStorage(SearchBarPosition.storageKey) private var position = SearchBarPosition.bottom
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @Query(sort: \LibraryEntry.added, order: .reverse) private var entries: [LibraryEntry]
    @Query(sort: LibraryCategory.displayOrder) private var categories: [LibraryCategory]
    @Query private var memberships: [CategoryMembership]
    @State private var query = ""
    @State private var scope = SearchScope.library
    /// The text last submitted with the Search key, for the Sources scope.
    @State private var submitted = ""
    @FocusState private var fieldFocused: Bool

    /// Global source search is not implemented yet.
    private let hasSources = false

    private var visibleEntries: [LibraryEntry] {
        let hidden = Set(library.extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        return entries.filter { showAdult || (!$0.adult && !hidden.contains($0.package)) }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var libraryResults: [LibraryEntry] {
        guard !trimmedQuery.isEmpty else { return [] }
        let visible = visibleEntries
        guard !visible.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: visible.map { ($0.uuid, $0) })
        let descriptors = LibraryStore.descriptors(
            for: visible,
            categories: categories,
            memberships: memberships,
            chapterStates: [],
            history: []
        )
        return LibraryOrganization.search(descriptors, query: trimmedQuery).compactMap { byID[$0.id] }
    }

    var body: some View {
        NavigationStack {
            let results = scope == .library ? libraryResults : []
            searchBar(
                List {
                    if scope == .library {
                        ForEach(results) { entry in
                            if let route = entry.route {
                                NavigationLink(value: route) {
                                    LibrarySearchRow(entry: entry, provider: provider(for: route))
                                }
                            }
                        }
                    }
                }
                .overlay {
                    emptyState(hasResults: !results.isEmpty)
                }
                .mainScreen("Search")
                .scrollDismissesKeyboard(.immediately)
            )
            .onChange(of: query) {
                if query.isEmpty { submitted = "" }
            }
            .navigationDestination(for: SeriesRoute.self) { route in
                let snapshot = entries.first {
                    $0.sourceID == route.source.id.rawValue && $0.seriesURL == route.manga.url
                }?.snapshot
                SeriesView(route: route, snapshot: snapshot, fromLibrary: true, provider: provider(for: route))
            }
        }
    }

    private func provider(for route: SeriesRoute) -> @Sendable () async throws -> any SourceServing {
        let extensions = library.extensions
        return { try await extensions.libraryService(package: route.package, source: route.source.id) }
    }

    @ViewBuilder
    private func searchBar(_ content: some View) -> some View {
        switch position {
        case .bottom:
            content
                .safeAreaBar(edge: .bottom) {
                    bottomSearchBar
                }
        case .top:
            content
                .searchable(text: $query)
                .searchScopes($scope, activation: .onSearchPresentation) {
                    Text("Library").tag(SearchScope.library)
                    Text("Sources").tag(SearchScope.sources)
                }
                .onSubmit(of: .search) {
                    submitted = query
                }
        }
    }

    /// The search field above the tab bar (and above the keyboard while typing), with the scope
    /// switch over it and a close button while the field is in use. Centered and at most 600
    /// points wide, so it does not stretch across an iPad.
    private var bottomSearchBar: some View {
        VStack(spacing: 10) {
            Picker("Search in", selection: $scope) {
                Text("Library").tag(SearchScope.library)
                Text("Sources").tag(SearchScope.sources)
            }
            .pickerStyle(.segmented)

            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search", text: $query)
                        .focused($fieldFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onSubmit { submitted = query }
                    if !query.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
                .glassEffect(.regular.interactive(), in: .capsule)

                if fieldFocused {
                    Button("Close", systemImage: "xmark") {
                        query = ""
                        fieldFocused = false
                    }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .frame(width: 48, height: 48)
                    .glassEffect(.regular.interactive(), in: .circle)
                }
            }
        }
        .frame(maxWidth: 600)
        .padding(.horizontal)
        .padding(.bottom, 8)
        .animation(.default, value: fieldFocused)
    }

    @ViewBuilder
    private func emptyState(hasResults: Bool) -> some View {
        switch scope {
        case .library:
            if trimmedQuery.isEmpty {
                if visibleEntries.isEmpty {
                    ContentUnavailableView("Your library is empty", systemImage: "books.vertical",
                                           description: Text("Series you add from Browse can be searched here."))
                } else {
                    ContentUnavailableView("Search your library", systemImage: "books.vertical",
                                           description: Text("Find series by title, author, genre, source, or category."))
                }
            } else if !hasResults {
                ContentUnavailableView.search(text: trimmedQuery)
            }
        case .sources:
            if !hasSources {
                ContentUnavailableView("No sources installed", systemImage: "puzzlepiece.extension",
                                       description: Text("Install extensions from Browse first."))
            } else if submitted.isEmpty {
                ContentUnavailableView("Search sources", systemImage: "globe",
                                       description: Text("Type a title and press Search to look in every installed source."))
            } else {
                ContentUnavailableView.search(text: submitted)
            }
        }
    }
}

private struct LibrarySearchRow: View {
    @Environment(LibraryStore.self) private var library
    let entry: LibraryEntry
    let provider: @Sendable () async throws -> any SourceServing
    @State private var cover: UIImage?

    private var subtitle: String {
        let snapshot = entry.snapshot
        let parts = [snapshot?.author, entry.sourceName].compactMap { value -> String? in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CoverArtwork(image: cover, placeholderFont: .body)
                .frame(width: 44)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(.headline)
                    .lineLimit(2)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .task(id: [entry.cover, entry.cachedCoverURL]) {
            if let data = entry.coverData, let image = UIImage(data: data) {
                cover = image
                if entry.cachedCoverURL == entry.cover { return }
            }
            guard let route = entry.route, let url = entry.cover,
                  let image = await CoverCache.load(source: route.source.id, package: route.package,
                                                    urlString: url, provider: provider),
                  !Task.isCancelled, entry.modelContext != nil, entry.cover == url else { return }
            cover = image
            if let data = image.pngData() {
                library.write { _ in entry.saveCover(data, url: url) }
            }
        }
    }
}

#Preview {
    let library = try! LibraryStore(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
    return SearchView()
        .environment(library)
        .modelContainer(library.database)
}
