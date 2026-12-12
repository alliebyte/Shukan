// SPDX-License-Identifier: MPL-2.0

import ShukanBridge
import ShukanExtensions
import SwiftData
import SwiftUI

@Model final class LibraryEntry {
    var uuid = UUID()
    var added = Date()
    var sourceID = ""
    var seriesURL = ""
    var package = ""
    var adult = false
    var sourceName = ""
    var title = ""
    var cover: String?
    var status = ""
    /// JSON-encoded chapter URLs from the latest `SeriesView` fetch, or `nil` before chapters load.
    var chapterURLsData: Data?
    // Keep the exact input (including opaque memo) apart from the display snapshot.
    var routeData = Data()
    var metadata = Data()

    init(route: SeriesRoute, details: SeriesDetails, chapterURLs: [String]? = nil) throws {
        sourceID = route.source.id.rawValue
        seriesURL = route.manga.url
        sourceName = route.source.name
        package = route.package
        adult = route.adult
        routeData = try JSONEncoder().encode(route)
        try update(details, chapterURLs: chapterURLs)
    }

    func update(_ details: SeriesDetails, chapterURLs: [String]? = nil) throws {
        if let chapterURLs {
            let encoded = try JSONEncoder().encode(chapterURLs)
            if encoded != chapterURLsData { chapterURLsData = encoded }
        }
        let snapshot = Manga(url: seriesURL, title: details.title, thumbnailUrl: details.thumbnailUrl,
                             artist: details.artist, author: details.author, description: details.description,
                             genres: details.genres, status: details.status ?? .unknown)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(snapshot)
        guard data != metadata else { return }
        metadata = data
        title = snapshot.title
        cover = snapshot.thumbnailUrl
        status = snapshot.status.rawValue
    }

    var route: SeriesRoute? { try? JSONDecoder().decode(SeriesRoute.self, from: routeData) }
    var snapshot: Manga? { try? JSONDecoder().decode(Manga.self, from: metadata) }
    var knownChapterURLs: [String]? {
        chapterURLsData.flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    }
}

@Model final class LibraryCategory {
    var uuid = UUID()
    var name = ""
    var created = Date()
    var position = 0

    // Existing categories all start at zero. Preserve their creation order until the first move.
    static let displayOrder = [SortDescriptor(\LibraryCategory.position), SortDescriptor(\LibraryCategory.created)]

    init(name: String) { self.name = name }
}

@Model final class CategoryMembership {
    var entryID = UUID()
    var categoryID = UUID()

    init(entry: LibraryEntry, category: LibraryCategory) {
        entryID = entry.uuid
        categoryID = category.uuid
    }
}

/// Per-chapter reading progress, read/unread flag, and bookmark state.
/// Keyed logically by `(sourceID, seriesURL, chapterURL)` with no uniqueness constraints
/// so `Shared.store` stays CloudKit-compatible.
@Model final class ChapterState {
    var uuid = UUID()
    var sourceID = ""
    var seriesURL = ""
    var chapterURL = ""
    var isRead = false
    var isBookmarked = false
    var lastPage = 0
    var pageCount = 0
    var updatedAt = Date()

    init(sourceID: String, seriesURL: String, chapterURL: String, progress: ChapterProgress, updatedAt: Date = Date()) {
        self.sourceID = sourceID
        self.seriesURL = seriesURL
        self.chapterURL = chapterURL
        self.isRead = progress.isRead
        self.isBookmarked = progress.isBookmarked
        self.lastPage = progress.lastPage
        self.pageCount = progress.pageCount
        self.updatedAt = updatedAt
    }

    var progress: ChapterProgress {
        ChapterProgress(isRead: isRead, isBookmarked: isBookmarked, lastPage: lastPage, pageCount: pageCount)
    }

    func apply(_ progress: ChapterProgress, at date: Date = Date()) {
        isRead = progress.isRead
        isBookmarked = progress.isBookmarked
        lastPage = progress.lastPage
        pageCount = progress.pageCount
        updatedAt = date
    }
}

/// Most recent reading session for a series, shown in History and used by the Last Read sort.
/// Keyed logically by `(sourceID, seriesURL)`.
@Model final class ReadingHistoryEntry {
    var uuid = UUID()
    var sourceID = ""
    var seriesURL = ""
    var package = ""
    var adult = false
    var sourceName = ""
    var seriesTitle = ""
    var cover: String?
    var routeData = Data()
    var chapterName = ""
    var lastPage = 0
    var pageCount = 0
    var readAt = Date()

    init(route: SeriesRoute, seriesTitle: String, cover: String?, chapter: ChapterRow,
         lastPage: Int, pageCount: Int, readAt: Date = Date()) throws {
        self.sourceID = route.source.id.rawValue
        self.seriesURL = route.manga.url
        self.package = route.package
        self.adult = route.adult
        self.sourceName = route.source.name
        self.seriesTitle = seriesTitle
        self.cover = cover
        self.routeData = try JSONEncoder().encode(route)
        self.chapterName = ReaderRoute.title(of: chapter)
        self.lastPage = max(lastPage, 0)
        self.pageCount = max(pageCount, 0)
        self.readAt = readAt
    }

    func update(route: SeriesRoute, seriesTitle: String, cover: String?, chapter: ChapterRow,
                lastPage: Int, pageCount: Int, readAt: Date = Date()) throws {
        self.package = route.package
        self.adult = route.adult
        self.sourceName = route.source.name
        self.seriesTitle = seriesTitle
        if let cover { self.cover = cover }
        let encodedRoute = try JSONEncoder().encode(route)
        if encodedRoute != routeData { routeData = encodedRoute }
        self.chapterName = ReaderRoute.title(of: chapter)
        self.lastPage = max(lastPage, 0)
        self.pageCount = max(pageCount, 0)
        self.readAt = readAt
    }

    var route: SeriesRoute? { try? JSONDecoder().decode(SeriesRoute.self, from: routeData) }
}

@MainActor @Observable final class LibraryStore {
    let database: ModelContainer
    let extensions: ExtensionsModel
    var grouping: Grouping {
        didSet { UserDefaults.standard.set(grouping.rawValue, forKey: "library.lastGrouping") }
    }
    var sort: LibrarySort {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "library.sort") }
    }
    var sortAscending: Bool {
        didSet { UserDefaults.standard.set(sortAscending, forKey: "library.sortAscending") }
    }
    var filter = LibraryFilterState()
    var saveFailed = false

    init(folder: URL = .applicationSupportDirectory) throws {
        database = try AppStores.open(
            in: folder,
            library: [
                LibraryEntry.self,
                LibraryCategory.self,
                CategoryMembership.self,
                ChapterState.self,
                ReadingHistoryEntry.self,
            ]
        )
        extensions = .live(database: database)
        let defaults = UserDefaults.standard
        grouping = Grouping(rawValue: defaults.string(forKey: Grouping.launchKey) ?? "")
            ?? Grouping(rawValue: defaults.string(forKey: "library.lastGrouping") ?? "") ?? .none
        let savedSort = LibrarySort(rawValue: defaults.string(forKey: "library.sort") ?? "") ?? .dateAdded
        sort = savedSort
        if defaults.object(forKey: "library.sortAscending") != nil {
            sortAscending = defaults.bool(forKey: "library.sortAscending")
        } else {
            sortAscending = savedSort.defaultAscending
        }
    }

    func selectSort(_ newSort: LibrarySort) {
        if newSort == sort {
            sortAscending.toggle()
        } else {
            sort = newSort
            sortAscending = newSort.defaultAscending
        }
    }

    @discardableResult
    func write(_ action: (ModelContext) throws -> Void) -> Bool {
        let context = database.mainContext
        do {
            try action(context)
            try context.save()
            return true
        } catch {
            context.rollback()
            saveFailed = true
            return false
        }
    }

    func remove(_ entry: LibraryEntry) {
        write { context in
            let id = entry.uuid
            let matches = FetchDescriptor<CategoryMembership>(predicate: #Predicate { $0.entryID == id })
            for link in try context.fetch(matches) { context.delete(link) }
            context.delete(entry)
        }
    }

    // MARK: - M12: Chapter Progress, Bookmarks & History

    func chapterProgress(sourceID: String, seriesURL: String, chapterURL: String) -> ChapterProgress? {
        let context = database.mainContext
        let descriptor = FetchDescriptor<ChapterState>(
            predicate: #Predicate {
                $0.sourceID == sourceID && $0.seriesURL == seriesURL && $0.chapterURL == chapterURL
            },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        return (try? context.fetch(descriptor))?.first?.progress
    }

    @discardableResult
    func recordReadingProgress(
        route: SeriesRoute,
        seriesTitle: String,
        cover: String?,
        chapter: ChapterRow,
        pageIndex: Int,
        pageCount: Int,
        canComplete: Bool = true
    ) -> Bool {
        let sourceID = route.source.id.rawValue
        let seriesURL = route.manga.url
        let chapterURL = chapter.chapter.url
        let now = Date()

        return write { context in
            // 1. Upsert ChapterState
            let stateFetch = FetchDescriptor<ChapterState>(
                predicate: #Predicate {
                    $0.sourceID == sourceID && $0.seriesURL == seriesURL && $0.chapterURL == chapterURL
                },
                sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
            )
            let matches = try context.fetch(stateFetch)
            let existing = matches.first
            for duplicate in matches.dropFirst() { context.delete(duplicate) }

            let next = ChapterProgress.recording(pageIndex: pageIndex, pageCount: pageCount,
                                                 existing: existing?.progress, canComplete: canComplete)
            if let existing {
                if next.isDefault {
                    context.delete(existing)
                } else {
                    existing.apply(next, at: now)
                }
            } else if !next.isDefault {
                context.insert(ChapterState(sourceID: sourceID, seriesURL: seriesURL, chapterURL: chapterURL,
                                            progress: next, updatedAt: now))
            }

            // 2. Upsert ReadingHistoryEntry
            let historyFetch = FetchDescriptor<ReadingHistoryEntry>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.seriesURL == seriesURL },
                sortBy: [SortDescriptor(\.readAt, order: .reverse)]
            )
            let historyMatches = try context.fetch(historyFetch)
            let existingHistory = historyMatches.first
            for duplicate in historyMatches.dropFirst() { context.delete(duplicate) }

            if let existingHistory {
                try existingHistory.update(route: route, seriesTitle: seriesTitle, cover: cover,
                                           chapter: chapter, lastPage: pageIndex, pageCount: pageCount, readAt: now)
            } else {
                context.insert(try ReadingHistoryEntry(route: route, seriesTitle: seriesTitle, cover: cover,
                                                       chapter: chapter, lastPage: pageIndex, pageCount: pageCount,
                                                       readAt: now))
            }
        }
    }

    @discardableResult
    func setRead(_ isRead: Bool, sourceID: String, seriesURL: String, chapterURLs: [String]) -> Bool {
        guard !chapterURLs.isEmpty else { return true }
        let uniqueURLs = Set(chapterURLs)
        let now = Date()
        return write { context in
            let fetch = FetchDescriptor<ChapterState>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.seriesURL == seriesURL },
                sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
            )
            let existingByURL = Dictionary(grouping: try context.fetch(fetch), by: \.chapterURL)
            for chapterURL in uniqueURLs {
                let matches = existingByURL[chapterURL] ?? []
                let primary = matches.first
                for duplicate in matches.dropFirst() { context.delete(duplicate) }

                let current = primary?.progress ?? ChapterProgress()
                let updated = ChapterProgress(
                    isRead: isRead,
                    isBookmarked: current.isBookmarked,
                    lastPage: 0,
                    pageCount: isRead ? current.pageCount : 0
                )
                if let primary {
                    if updated.isDefault {
                        context.delete(primary)
                    } else {
                        primary.apply(updated, at: now)
                    }
                } else if !updated.isDefault {
                    context.insert(ChapterState(sourceID: sourceID, seriesURL: seriesURL, chapterURL: chapterURL,
                                                progress: updated, updatedAt: now))
                }
            }
        }
    }

    @discardableResult
    func toggleBookmark(sourceID: String, seriesURL: String, chapterURL: String) -> Bool? {
        var newValue: Bool?
        let now = Date()
        let saved = write { context in
            let fetch = FetchDescriptor<ChapterState>(
                predicate: #Predicate {
                    $0.sourceID == sourceID && $0.seriesURL == seriesURL && $0.chapterURL == chapterURL
                },
                sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
            )
            let matches = try context.fetch(fetch)
            let primary = matches.first
            for duplicate in matches.dropFirst() { context.delete(duplicate) }

            let current = primary?.progress ?? ChapterProgress()
            let toggled = !current.isBookmarked
            let updated = ChapterProgress(
                isRead: current.isRead,
                isBookmarked: toggled,
                lastPage: current.lastPage,
                pageCount: current.pageCount
            )
            if let primary {
                if updated.isDefault {
                    context.delete(primary)
                } else {
                    primary.apply(updated, at: now)
                }
            } else if !updated.isDefault {
                context.insert(ChapterState(sourceID: sourceID, seriesURL: seriesURL, chapterURL: chapterURL,
                                            progress: updated, updatedAt: now))
            }
            newValue = toggled
        }
        return saved ? newValue : nil
    }

    func removeHistoryEntry(_ entry: ReadingHistoryEntry) {
        write { context in
            context.delete(entry)
        }
    }

    func clearHistory() {
        write { context in
            for entry in try context.fetch(FetchDescriptor<ReadingHistoryEntry>()) {
                context.delete(entry)
            }
        }
    }

    // MARK: - M13: Descriptors for Sort, Filter & Search

    struct SeriesKey: Hashable {
        let sourceID: String
        let seriesURL: String
    }

    static func descriptors(
        for entries: [LibraryEntry],
        categories: [LibraryCategory],
        memberships: [CategoryMembership],
        chapterStates: [ChapterState],
        history: [ReadingHistoryEntry]
    ) -> [LibraryItemDescriptor] {
        let categoryNamesByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.uuid, $0.name) })
        let membershipsByEntry = Dictionary(grouping: memberships, by: \.entryID)
        let statesBySeries = Dictionary(grouping: chapterStates) {
            SeriesKey(sourceID: $0.sourceID, seriesURL: $0.seriesURL)
        }
        let lastReadBySeries: [SeriesKey: Date] = history.reduce(into: [:]) { result, item in
            let key = SeriesKey(sourceID: item.sourceID, seriesURL: item.seriesURL)
            if let existing = result[key], existing >= item.readAt { return }
            result[key] = item.readAt
        }

        return entries.map { entry in
            let key = SeriesKey(sourceID: entry.sourceID, seriesURL: entry.seriesURL)
            let states = statesBySeries[key] ?? []
            // Deduplicate by chapterURL keeping latest updatedAt
            var latestByChapter: [String: ChapterState] = [:]
            for state in states {
                if let existing = latestByChapter[state.chapterURL], existing.updatedAt >= state.updatedAt {
                    continue
                }
                latestByChapter[state.chapterURL] = state
            }
            let knownURLs = entry.knownChapterURLs.map(Set.init)
            let relevantStates: [ChapterState]
            if let knownURLs {
                relevantStates = latestByChapter.values.filter { knownURLs.contains($0.chapterURL) }
            } else {
                relevantStates = Array(latestByChapter.values)
            }
            let readCount = relevantStates.count { $0.isRead }
            let hasStarted = relevantStates.contains { $0.progress.hasStarted }
            let hasBookmarked = relevantStates.contains { $0.isBookmarked }
            let entryLinks = membershipsByEntry[entry.uuid] ?? []
            let catIDs = Set(entryLinks.map(\.categoryID))
            let catNames = entryLinks.compactMap { categoryNamesByID[$0.categoryID] }
            let snapshot = entry.snapshot

            return LibraryItemDescriptor(
                id: entry.uuid,
                title: entry.title,
                author: snapshot?.author,
                artist: snapshot?.artist,
                genres: snapshot?.genres ?? [],
                sourceName: entry.sourceName,
                status: MangaStatus(rawValue: entry.status) ?? .unknown,
                added: entry.added,
                lastReadAt: lastReadBySeries[key],
                chapterCount: knownURLs?.count ?? -1,
                readChapterCount: readCount,
                hasStartedChapter: hasStarted,
                hasBookmarkedChapter: hasBookmarked,
                categoryIDs: catIDs,
                categoryNames: catNames
            )
        }
    }
}

enum Grouping: String, CaseIterable {
    static let launchKey = "library.launchGrouping"
    case none, source, status, category

    var title: LocalizedStringKey {
        switch self {
        case .none: "No grouping"
        case .source: "Source"
        case .status: "Status"
        case .category: "Category"
        }
    }
}

extension LibrarySort {
    var title: LocalizedStringKey {
        switch self {
        case .dateAdded: "Date Added"
        case .title: "Title"
        case .lastRead: "Last Read"
        }
    }
}

extension ReadingStateFilter {
    var title: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .unread: "Unread"
        case .started: "Started"
        case .completed: "Completed"
        }
    }
}

extension ChapterFilter {
    var title: LocalizedStringKey {
        switch self {
        case .all: "All Chapters"
        case .unread: "Unread"
        case .bookmarked: "Bookmarked"
        }
    }
}
