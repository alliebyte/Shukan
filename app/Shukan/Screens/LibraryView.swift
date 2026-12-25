// SPDX-License-Identifier: MPL-2.0

import ShukanBridge
import ShukanExtensions
import SwiftData
import SwiftUI

struct LibrarySourceUnavailable: Error {}

extension ExtensionsModel {
    /// What answers for a saved series: Local Files, or the extension it came from.
    func libraryService(package: String, source: SourceID) async throws -> any SourceServing {
        if package == LocalFiles.package { return LocalSource() }
        return try await extensionService(package: package, source: source)
    }

    /// A cold launch can open a series before Browse has loaded any sources.
    private func extensionService(package: String, source: SourceID) async throws -> ExtensionService {
        await loadSaved()
        func currentVisibleItem() throws -> InstalledExtension {
            guard let item = installed.first(where: { $0.packageName == package }),
                  !item.contentWarning.isAdult || UserDefaults.standard.bool(forKey: ExtensionSettings.showAdultKey),
                  !missingJars.contains(package), !working.contains(package) else {
                throw LibrarySourceUnavailable()
            }
            return item
        }
        let item = try currentVisibleItem()
        let service = try await HostRuntime.shared.start().task.value.service
        try Task.checkCancellation()
        guard try currentVisibleItem() == item else { throw LibrarySourceUnavailable() }
        let loaded = try await service.load(jar: jar(of: item), sha256: item.convertedFromAPK == true ? item.sha256 : nil)
        try Task.checkCancellation()
        guard try currentVisibleItem() == item,
              loaded.sources.contains(where: { $0.id == source }) else { throw LibrarySourceUnavailable() }
        return service
    }

    /// Binds reader page and deferred image requests to the same package, adult-visibility, and source checks.
    func libraryReaderBackend(
        package: String,
        source: SourceID,
        chaptersRequest: (manga: Manga, fallback: Manga)? = nil
    ) async throws -> ReaderBackend {
        if package == LocalFiles.package {
            return LocalFiles.readerBackend(series: chaptersRequest?.manga)
        }
        _ = try await extensionService(package: package, source: source)
        let authorize: @Sendable () async throws -> ExtensionService = { [weak self] in
            guard let self else { throw LibrarySourceUnavailable() }
            return try await self.extensionService(package: package, source: source)
        }
        let chaptersLoader: (@Sendable () async throws -> [ChapterRow])? = if let chaptersRequest {
            {
                let authorized = try await authorize()
                let update = try await authorized.mangaUpdate(
                    source,
                    manga: chaptersRequest.manga,
                    chapters: [],
                    fetchDetails: false,
                    fetchChapters: true
                )
                return SeriesDetails(initial: chaptersRequest.fallback, update: update).chapters
            }
        } else {
            nil
        }
        return ReaderBackend(
            pages: { sourceID, chapter in
                let authorized = try await authorize()
                return try await authorized.pages(sourceID, chapter: chapter)
            },
            images: AuthorizedPageImageProvider(authorize: authorize),
            chapters: chaptersLoader
        )
    }
}

private struct AuthorizedPageImageProvider: PageImageProvider {
    let authorize: @Sendable () async throws -> ExtensionService

    func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage {
        let service = try await authorize()
        return try await JavaPageImageProvider(service: service).image(for: page, saveTo: destination)
    }
}

struct LibraryView: View {
    @Environment(LibraryStore.self) private var library

    var body: some View {
        LibraryContent(readsHistory: library.sort == .lastRead)
    }
}

/// The series themselves. Every save anywhere refreshes the queries in `LibraryContent`, so this compares what
/// they return: sorting and filtering run again only for a change to what is shown here.
private struct LibraryGrid: View, Equatable {
    @Environment(LibraryStore.self) private var library
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @State private var collapsed: Set<String> = []
    let entries: [LibraryEntry]
    let categories: [LibraryCategory]
    let memberships: [CategoryMembership]
    let history: [ReadingHistoryEntry]
    let provider: (SeriesRoute) -> @Sendable () async throws -> any SourceServing

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entries.elementsEqual(rhs.entries, by: ===) && lhs.categories.elementsEqual(rhs.categories, by: ===)
            && lhs.memberships.elementsEqual(rhs.memberships, by: ===) && lhs.history.elementsEqual(rhs.history, by: ===)
    }

    private struct Group: Identifiable {
        let id: String
        let title: String
        let items: [LibraryEntry]
    }

    private var visibleEntries: [LibraryEntry] {
        let hidden = Set(library.extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        return entries.filter { showAdult || (!$0.adult && !hidden.contains($0.package)) }
    }

    private var filteredAndSorted: [LibraryEntry] {
        let visible = visibleEntries
        guard !visible.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: visible.map { ($0.uuid, $0) })
        let descriptors = LibraryStore.descriptors(
            for: visible,
            categories: categories,
            memberships: memberships,
            progress: library.filter.readsProgress ? library.progress : nil,
            history: history,
            includesDetails: false
        )
        let filtered = LibraryOrganization.filter(descriptors, with: library.filter)
        let sorted = LibraryOrganization.sort(filtered, by: library.sort, ascending: library.sortAscending)
        return sorted.compactMap { byID[$0.id] }
    }

    private var groups: [Group] {
        let items = filteredAndSorted
        guard !items.isEmpty else { return [] }
        switch library.grouping {
        case .none:
            return [Group(id: "", title: "", items: items)]
        case .source, .status:
            let source = library.grouping == .source
            return Dictionary(grouping: items, by: { source ? $0.sourceID : $0.status }).map { key, groupItems in
                let title = source ? groupItems[0].sourceName : SeriesView.statusText(MangaStatus(rawValue: key) ?? .unknown)
                return Group(id: key, title: title, items: groupItems)
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .category:
            let links = Dictionary(grouping: memberships, by: \.categoryID)
            var assigned = Set<UUID>()
            var result: [Group] = []
            for category in categories {
                if case .category(let selectedID) = library.filter.category, category.uuid != selectedID {
                    continue
                }
                let ids = Set(links[category.uuid, default: []].map(\.entryID))
                assigned.formUnion(ids)
                let groupItems = items.filter { ids.contains($0.uuid) }
                if !groupItems.isEmpty {
                    result.append(Group(id: category.uuid.uuidString, title: category.name, items: groupItems))
                }
            }
            if case .category = library.filter.category {
                return result
            }
            let rest = items.filter { !assigned.contains($0.uuid) }
            if !rest.isEmpty {
                result.append(Group(id: "", title: String(localized: "Uncategorized"), items: rest))
            }
            return result
        }
    }

    private var activeFilterSummary: String {
        var parts: [String] = []
        switch library.filter.readingState {
        case .all: break
        case .unread: parts.append(String(localized: "Unread"))
        case .started: parts.append(String(localized: "Started"))
        case .completed: parts.append(String(localized: "Completed"))
        }
        if library.filter.bookmarkedOnly {
            parts.append(String(localized: "Bookmarked"))
        }
        if let status = library.filter.status {
            parts.append(SeriesView.statusText(status))
        }
        switch library.filter.category {
        case .all: break
        case .uncategorized: parts.append(String(localized: "Uncategorized"))
        case .category(let id):
            if let name = categories.first(where: { $0.uuid == id })?.name {
                parts.append(name)
            }
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let hasAnyEntries = !visibleEntries.isEmpty
        let sections = groups
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if library.filter.isActive, !sections.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            .foregroundStyle(.tint)
                        Text(activeFilterSummary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button("Clear") {
                            library.filter.reset()
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.fill.quaternary, in: .rect(cornerRadius: 10))
                }
                ForEach(sections) { group in
                    VStack(alignment: .leading, spacing: 12) {
                        if library.grouping != .none {
                            Button {
                                withAnimation {
                                    if !collapsed.insert(group.id).inserted { collapsed.remove(group.id) }
                                }
                            } label: {
                                HStack {
                                    Image(systemName: collapsed.contains(group.id) ? "chevron.right" : "chevron.down")
                                        .font(.caption.bold())
                                    Text(group.title).font(.headline)
                                    Text(group.items.count, format: .number).foregroundStyle(.secondary)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        if !collapsed.contains(group.id) || library.grouping == .none {
                            grid(group.items)
                        }
                    }
                }
            }
            .padding([.horizontal, .bottom])
            // Covers start where the lists of the other tabs do; a group's title, like theirs, lower.
            .padding(.top, library.grouping == .none || library.filter.isActive ? 0 : 10)
        }
        .overlay {
            if !hasAnyEntries {
                ContentUnavailableView("Your library is empty", systemImage: "books.vertical",
                                       description: Text("Series you add from Browse appear here."))
            } else if sections.isEmpty {
                ContentUnavailableView {
                    Label("No matching series", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No series in your library match the current filters.")
                } actions: {
                    Button("Clear Filters") { library.filter.reset() }
                        .buttonStyle(.bordered)
                }
            }
        }
        .onChange(of: library.grouping) { collapsed.removeAll() }
    }

    private func grid(_ items: [LibraryEntry]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110, maximum: 160), spacing: 12, alignment: .top)], spacing: 16) {
            ForEach(items) { entry in
                if let route = entry.route {
                    NavigationLink(value: route) {
                        MangaCell(manga: Manga(url: entry.seriesURL, title: entry.title, thumbnailUrl: entry.cover),
                                  source: route.source.id, package: route.package, entry: entry,
                                  provider: provider(route))
                    }
                    .buttonStyle(.plain)
                } else {
                    ContentUnavailableView(entry.title, systemImage: "exclamationmark.triangle")
                }
            }
        }
    }
}

/// The reader saves history on every page turn, so it is only observed while the sort order needs it.
private struct LibraryContent: View {
    @Environment(LibraryStore.self) private var library
    @Query(sort: \LibraryEntry.added, order: .reverse) private var entries: [LibraryEntry]
    @Query(sort: LibraryCategory.displayOrder) private var categories: [LibraryCategory]
    @Query private var memberships: [CategoryMembership]
    @Query private var history: [ReadingHistoryEntry]
    @State private var managing = false
    @State private var showingSearch = false
    @State private var showingHistory = false

    init(readsHistory: Bool) {
        _history = Query(filter: readsHistory ? nil : #Predicate { _ in false })
    }

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            LibraryGrid(entries: entries, categories: categories, memberships: memberships, history: history,
                        provider: provider(for:))
            .equatable()
            .mainScreen("Library")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Search", systemImage: "magnifyingglass") {
                        showingSearch = true
                    }
                    organizeMenu
                    Button("History", systemImage: "clock.arrow.circlepath") {
                        showingHistory = true
                    }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            .onChange(of: categories) {
                if case .category(let id) = library.filter.category,
                   !categories.contains(where: { $0.uuid == id }) {
                    library.filter.category = .all
                }
            }
            .sheet(isPresented: $managing) { CategoryEditor(entry: nil) }
            .navigationDestination(isPresented: $showingSearch) {
                SearchView()
            }
            .navigationDestination(isPresented: $showingHistory) {
                HistoryView()
            }
            .navigationDestination(for: SeriesRoute.self) { route in
                let entry = entries.first {
                    $0.sourceID == route.source.id.rawValue && $0.seriesURL == route.manga.url
                }
                SeriesView(route: route, snapshot: entry?.snapshot, fromLibrary: entry != nil, provider: provider(for: route))
            }
        }
    }

    private var organizeMenu: some View {
        @Bindable var library = library
        return Menu {
            Menu("Group by", systemImage: "rectangle.3.group") {
                Picker("Group by", selection: $library.grouping) {
                    ForEach(Grouping.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }

            Menu("Sort by", systemImage: "arrow.up.arrow.down") {
                ForEach(LibrarySort.allCases, id: \.self) { option in
                    Button {
                        library.selectSort(option)
                    } label: {
                        if library.sort == option {
                            Label(option.title, systemImage: library.sortAscending ? "chevron.up" : "chevron.down")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            }

            Menu("Filter", systemImage: library.filter.isActive
                 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
                Picker("Reading State", selection: $library.filter.readingState) {
                    ForEach(ReadingStateFilter.allCases, id: \.self) { state in
                        Text(state.title).tag(state)
                    }
                }
                Toggle("Bookmarked", systemImage: "bookmark", isOn: $library.filter.bookmarkedOnly)

                Menu("Status") {
                    Picker("Status", selection: $library.filter.status) {
                        Text("All Statuses").tag(Optional<MangaStatus>.none)
                        ForEach(Self.filterStatuses, id: \.self) { status in
                            Text(SeriesView.statusText(status)).tag(Optional(status))
                        }
                    }
                }

                if !categories.isEmpty {
                    Menu("Category") {
                        Picker("Category", selection: $library.filter.category) {
                            Text("All Categories").tag(CategoryFilter.all)
                            Text("Uncategorized").tag(CategoryFilter.uncategorized)
                            ForEach(categories) { category in
                                Text(category.name).tag(CategoryFilter.category(category.uuid))
                            }
                        }
                    }
                }

                if library.filter.isActive {
                    Divider()
                    Button("Clear Filters", systemImage: "xmark.circle", role: .destructive) {
                        library.filter.reset()
                    }
                }
            }

            Divider()
            Button("Manage Categories", systemImage: "folder") { managing = true }
        } label: {
            Label("Organize", systemImage: library.filter.isActive
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
    }

    private static let filterStatuses: [MangaStatus] = [
        .ongoing, .completed, .onHiatus, .publishingFinished, .cancelled, .licensed, .unknown
    ]

    private func provider(for route: SeriesRoute) -> @Sendable () async throws -> any SourceServing {
        let extensions = library.extensions
        return { try await extensions.libraryService(package: route.package, source: route.source.id) }
    }
}
