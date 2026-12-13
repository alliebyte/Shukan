//
//  SearchView.swift
//  Shukan
//
//  Library search, opened from the Library toolbar. Searches as you type across title, author,
//  artist, genres, source, and category.
//
//  The search bar sits at the bottom (the default) or the top, set in Settings › Search. The
//  bottom bar is built by hand because on iOS 27 the stock bottom search field draws under the tab
//  bar; the top one is the stock search field.
//

import ShukanBridge
import ShukanExtensions
import SwiftData
import SwiftUI
import UIKit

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
    @FocusState private var fieldFocused: Bool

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
        let results = libraryResults
        searchBar(
            List {
                ForEach(results) { entry in
                    if let route = entry.route {
                        NavigationLink(value: route) {
                            LibrarySearchRow(entry: entry, provider: provider(for: route))
                        }
                    }
                }
            }
            .overlay {
                emptyState(hasResults: !results.isEmpty)
            }
            .scrollDismissesKeyboard(.immediately)
        )
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Text("Search")
                    .font(.title2.bold())
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityAddTraits(.isHeader)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .principal) {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
        }
        .navigationDestination(for: SeriesRoute.self) { route in
            let snapshot = entries.first {
                $0.sourceID == route.source.id.rawValue && $0.seriesURL == route.manga.url
            }?.snapshot
            SeriesView(route: route, snapshot: snapshot, fromLibrary: true, provider: provider(for: route))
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
        }
    }

    /// The search field above the tab bar (and above the keyboard while typing), with a close
    /// button while the field is in use. Centered and at most 600 points wide, so it does not
    /// stretch across an iPad.
    private var bottomSearchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search library", text: $query)
                    .focused($fieldFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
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
        .frame(maxWidth: 600)
        .padding(.horizontal)
        .padding(.bottom, 8)
        .animation(.default, value: fieldFocused)
    }

    @ViewBuilder
    private func emptyState(hasResults: Bool) -> some View {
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
    return NavigationStack { SearchView() }
        .environment(library)
        .modelContainer(library.database)
}
