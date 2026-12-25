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
    // Optional for upgrades. Store the small display image and full chapter payload
    // separately from fields used to sort, filter and count unread chapters.
    @Attribute(.externalStorage) var coverData: Data?
    var cachedCoverURL: String?
    @Attribute(.externalStorage) var chaptersData: Data?
    var status = ""
    /// Stored `UpdateStrategy.rawValue`, or `""` for legacy entries saved before M14 (falls back to `route`).
    var updateStrategy = ""
    /// Computed Smart Updates release cadence in days (`0` = not yet computed).
    var fetchIntervalDays = 0
    /// Earliest date Smart Updates should check this series again (`nil` = due immediately).
    var nextUpdate: Date?
    /// JSON-encoded chapter URLs from the latest `SeriesView` or update fetch, or `nil` before chapters load.
    var chapterURLsData: Data?
    /// JSON-encoded cumulative history of all chapter URLs ever seen for this series (for discovery diffing).
    var seenChapterURLsData: Data?
    // Keep the exact input (including opaque memo) apart from the display snapshot.
    var routeData = Data()
    var metadata = Data()

    init(
        route: SeriesRoute,
        details: SeriesDetails,
        chaptersLoaded: Bool,
        chapterURLs: [String]? = nil,
        seenChapterURLs: [String]? = nil
    ) throws {
        sourceID = route.source.id.rawValue
        seriesURL = route.manga.url
        sourceName = route.source.name
        package = route.package
        adult = route.adult
        routeData = try JSONEncoder().encode(route)
        try update(details, chaptersLoaded: chaptersLoaded, chapterURLs: chapterURLs, seenChapterURLs: seenChapterURLs ?? chapterURLs)
    }

    func update(
        _ details: SeriesDetails,
        chaptersLoaded: Bool = true,
        chapterURLs: [String]? = nil,
        seenChapterURLs: [String]? = nil
    ) throws {
        // Preserve a good list on a transient empty response, like ChapterDiff.
        // A first successful empty result is distinct from a still-loading series.
        if chaptersLoaded && (!details.chapters.isEmpty || chaptersData == nil) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let encoded = try encoder.encode(details.chapters.map(\.chapter))
            if encoded != chaptersData { chaptersData = encoded }
        }
        if let chapterURLs {
            let encoded = try JSONEncoder().encode(chapterURLs)
            if encoded != chapterURLsData { chapterURLsData = encoded }
        }
        if let seenChapterURLs {
            let encoded = try JSONEncoder().encode(seenChapterURLs)
            if encoded != seenChapterURLsData { seenChapterURLsData = encoded }
        }
        let snapshot = Manga(url: seriesURL, title: details.title, thumbnailUrl: details.thumbnailUrl,
                             artist: details.artist, author: details.author, description: details.description,
                             genres: details.genres, status: details.status ?? .unknown,
                             updateStrategy: details.updateStrategy)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(snapshot)
        if updateStrategy != snapshot.updateStrategy.rawValue {
            updateStrategy = snapshot.updateStrategy.rawValue
        }
        guard data != metadata else { return }
        metadata = data
        title = snapshot.title
        cover = snapshot.thumbnailUrl
        status = snapshot.status.rawValue
    }

    func applyFetchSchedule(_ schedule: FetchIntervalResult) {
        fetchIntervalDays = schedule.intervalDays
        nextUpdate = schedule.intervalDays > 0 ? schedule.nextUpdate : nil
    }

    var route: SeriesRoute? { try? JSONDecoder().decode(SeriesRoute.self, from: routeData) }
    var snapshot: Manga? { try? JSONDecoder().decode(Manga.self, from: metadata) }
    var cachedDetails: SeriesDetails? {
        guard let snapshot, let chaptersData,
              let chapters = try? JSONDecoder().decode([Chapter].self, from: chaptersData) else { return nil }
        return SeriesDetails(initial: snapshot, update: MangaUpdate(manga: snapshot, chapters: chapters))
    }

    func saveCover(_ data: Data, url: String) {
        cachedCoverURL = url
        coverData = data
    }

    var knownChapterURLs: [String]? {
        chapterURLsData.flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    }
    var seenChapterURLs: [String]? {
        seenChapterURLsData.flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    }
    var seriesKey: LibraryStore.SeriesKey { .init(sourceID: sourceID, seriesURL: seriesURL) }
    /// Uses explicitly stored strategy when present; falls back to the original route for legacy entries.
    var effectiveUpdateStrategy: UpdateStrategy {
        if let stored = UpdateStrategy(rawValue: updateStrategy) {
            return stored
        }
        return route?.manga.updateStrategy ?? .alwaysUpdate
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

    var seriesKey: LibraryStore.SeriesKey { .init(sourceID: sourceID, seriesURL: seriesURL) }
    var route: SeriesRoute? { try? JSONDecoder().decode(SeriesRoute.self, from: routeData) }
}

/// A newly discovered chapter recorded by a library update or series refresh.
/// Keyed logically by `(sourceID, seriesURL, chapterURL)` with no uniqueness constraints
/// so `Shared.store` stays CloudKit-compatible.
@Model final class UpdateEntry {
    var uuid = UUID()
    var sourceID = ""
    var seriesURL = ""
    var package = ""
    var adult = false
    var sourceName = ""
    var seriesTitle = ""
    var cover: String?
    var chapterURL = ""
    var chapterName = ""
    var chapterNumber = -1.0
    var discoveredAt = Date()
    /// Order within the same discovery batch (0 = newest in extension order).
    var batchPosition = 0
    /// JSON-encoded `Chapter` (including opaque `memo`) for opening directly in the reader.
    var chapterData = Data()
    /// JSON-encoded `SeriesRoute` (including opaque `Manga.memo`) for opening the series or reader.
    var routeData = Data()

    init(
        route: SeriesRoute,
        seriesTitle: String,
        cover: String?,
        chapter: Chapter,
        isAdult: Bool? = nil,
        discoveredAt: Date = Date(),
        batchPosition: Int = 0
    ) throws {
        self.sourceID = route.source.id.rawValue
        self.seriesURL = route.manga.url
        self.package = route.package
        self.adult = isAdult ?? route.adult
        self.sourceName = route.source.name
        self.seriesTitle = seriesTitle
        self.cover = cover
        self.chapterURL = chapter.url
        self.chapterName = chapter.name
        self.chapterNumber = chapter.chapterNumber
        self.discoveredAt = discoveredAt
        self.batchPosition = batchPosition
        self.chapterData = try JSONEncoder().encode(chapter)
        self.routeData = try JSONEncoder().encode(route)
    }

    var chapter: Chapter? { try? JSONDecoder().decode(Chapter.self, from: chapterData) }
    var route: SeriesRoute? { try? JSONDecoder().decode(SeriesRoute.self, from: routeData) }

    var chapterRow: ChapterRow? {
        guard let chapter else { return nil }
        return ChapterRow(position: batchPosition, chapter: chapter)
    }

    var seriesKey: LibraryStore.SeriesKey { .init(sourceID: sourceID, seriesURL: seriesURL) }

    var displayChapterName: String {
        let trimmed = chapterName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if chapterNumber >= 0 { return String(localized: "Chapter \(chapterNumber.formatted())") }
        return String(localized: "Untitled chapter")
    }
}

@MainActor @Observable final class LibraryStore {
    let database: ModelContainer
    let downloads: DownloadManager
    let extensions: ExtensionsModel
    let progress: ReadingProgress
    let contents: LibraryContents
    private let downloadSettings: () -> DownloadSettings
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
    /// Files another app asked Shūkan to open, until Local Files takes them.
    var incomingFiles: [URL] = []
    /// The import whose sheet is open. Files that arrive meanwhile wait in `incomingFiles`.
    var importing: ImportRequest?
    var saveFailed = false
    /// Per-entry monotonic revision counter preventing stale in-flight fetches from overwriting newer commits.
    @ObservationIgnored private var entryRevisions: [UUID: Int] = [:]

    func entryRevision(for id: UUID) -> Int {
        entryRevisions[id] ?? 0
    }

    init(folder: URL = .applicationSupportDirectory,
         downloadSettings: @escaping () -> DownloadSettings = { .current() }) throws {
        self.downloadSettings = downloadSettings
        database = try AppStores.open(
            in: folder,
            library: [
                LibraryEntry.self,
                SeriesReaderChoice.self,
                LibraryCategory.self,
                CategoryMembership.self,
                ChapterState.self,
                ReadingHistoryEntry.self,
                UpdateEntry.self,
            ], deviceOnly: [DownloadRecord.self]
        )
        progress = ReadingProgress(database: database)
        contents = LibraryContents(context: database.mainContext)
        extensions = .live(database: database)
        downloads = DownloadManager(database: database, folder: folder, settings: downloadSettings) { [extensions] series in
            try await extensions.libraryReaderBackend(package: series.package, source: series.source.id)
        }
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
            let changes = LibraryContents.Changes(in: context)
            try context.save()
            contents.saved(changes)
            return true
        } catch {
            context.rollback()
            saveFailed = true
            return false
        }
    }

    @discardableResult
    func remove(_ entry: LibraryEntry) -> Bool {
        let id = entry.uuid
        let saved = write { context in
            let sourceID = entry.sourceID
            let seriesURL = entry.seriesURL
            let pkg = entry.package
            let matches = FetchDescriptor<CategoryMembership>(predicate: #Predicate { $0.entryID == id })
            for link in try context.fetch(matches) { context.delete(link) }
            let updateMatches = FetchDescriptor<UpdateEntry>(
                predicate: #Predicate { $0.sourceID == sourceID && $0.seriesURL == seriesURL && $0.package == pkg }
            )
            for update in try context.fetch(updateMatches) { context.delete(update) }
            context.delete(entry)
        }
        if saved {
            entryRevisions.removeValue(forKey: id)
        }
        return saved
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

        var next = ChapterProgress()
        let saved = write { context in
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

            next = ChapterProgress.recording(pageIndex: pageIndex, pageCount: pageCount,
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
        if saved { progress.apply([chapterURL: next], to: SeriesKey(sourceID: sourceID, seriesURL: seriesURL)) }
        return saved
    }

    @discardableResult
    func setRead(_ isRead: Bool, sourceID: String, seriesURL: String, chapterURLs: [String]) -> Bool {
        guard !chapterURLs.isEmpty else { return true }
        let uniqueURLs = Set(chapterURLs)
        let now = Date()
        var changes: [String: ChapterProgress] = [:]
        let saved = write { context in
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
                changes[chapterURL] = updated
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
        if saved { progress.apply(changes, to: SeriesKey(sourceID: sourceID, seriesURL: seriesURL)) }
        return saved
    }

    @discardableResult
    func toggleBookmark(sourceID: String, seriesURL: String, chapterURL: String) -> Bool? {
        var newValue: Bool?
        var changes: [String: ChapterProgress] = [:]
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
            changes[chapterURL] = updated
        }
        if saved { progress.apply(changes, to: SeriesKey(sourceID: sourceID, seriesURL: seriesURL)) }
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

    // MARK: - M14: Updates & Smart Update Persistence

    struct DiscoveredChapter: Equatable, Sendable {
        let entryID: UUID
        let packageName: String
        let item: UpdateNotificationItem
    }

    enum SeriesUpdateCommit: Equatable, Sendable {
        case saved([DiscoveredChapter])
        case stale
        case failed
    }

    /// Applies fetched series details and chapters to a saved `LibraryEntry`: checks package identity
    /// and per-entry revision to reject superseded results, diffs against cumulative seen history
    /// (keeping `chapterURLsData` as the latest list for unread counts), persists newly discovered
    /// chapters as `UpdateEntry` rows with discovery-time adult classification, and updates the
    /// Smart Update schedule.
    @discardableResult
    func applySeriesUpdate(
        entry: LibraryEntry,
        route: SeriesRoute,
        details: SeriesDetails,
        expectedRevision: Int? = nil,
        reconcileStale: Bool = false,
        now: Date = Date()
    ) -> SeriesUpdateCommit {
        if !entry.package.isEmpty && !route.package.isEmpty && entry.package != route.package {
            return .stale
        }
        let isRevisionStale = expectedRevision.map { entryRevision(for: entry.uuid) != $0 } ?? false
        if isRevisionStale && !reconcileStale {
            return .stale
        }

        let fetchedChapters = details.chapters.map(\.chapter)
        let diff = ChapterDiff.diff(
            previousURLs: entry.knownChapterURLs,
            seenURLs: entry.seenChapterURLs,
            fetched: fetchedChapters
        )
        let schedule = FetchInterval.calculate(
            chapters: fetchedChapters,
            previousIntervalDays: entry.fetchIntervalDays,
            now: now
        )
        let adultPackages = Set(extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        let isAdult = entry.adult || adultPackages.contains(entry.package)
        let entryID = entry.uuid
        let entryPackage = entry.package

        var recorded: [DiscoveredChapter] = []
        var newChapters: [Chapter] = []
        let saved = write { context in
            if isRevisionStale {
                // Reconcile a manual refresh against a newer concurrent commit without overwriting
                // newer metadata/status or regressing the latest chapter list: merge any newly
                // discovered chapters into seen history and refresh the schedule if needed.
                if let seenURLs = diff.seenChapterURLs {
                    let encoded = try JSONEncoder().encode(seenURLs)
                    if encoded != entry.seenChapterURLsData {
                        entry.seenChapterURLsData = encoded
                    }
                }
                if !diff.newChapters.isEmpty || entry.fetchIntervalDays == 0 {
                    entry.applyFetchSchedule(schedule)
                }
            } else {
                try entry.update(
                    details,
                    chapterURLs: diff.knownChapterURLs,
                    seenChapterURLs: diff.seenChapterURLs
                )
                entry.applyFetchSchedule(schedule)
            }

            guard !diff.newChapters.isEmpty else { return }
            let sourceID = entry.sourceID
            let seriesURL = entry.seriesURL
            let existingFetch = FetchDescriptor<UpdateEntry>(
                predicate: #Predicate {
                    $0.sourceID == sourceID && $0.seriesURL == seriesURL && $0.package == entryPackage
                }
            )
            let existingURLs = Set((try context.fetch(existingFetch)).map(\.chapterURL))

            for (index, chapter) in diff.newChapters.enumerated() {
                guard !existingURLs.contains(chapter.url) else { continue }
                let updateEntry = try UpdateEntry(
                    route: route,
                    seriesTitle: entry.title,
                    cover: entry.cover,
                    chapter: chapter,
                    isAdult: isAdult,
                    discoveredAt: now,
                    batchPosition: index
                )
                context.insert(updateEntry)
                newChapters.append(chapter)
                recorded.append(DiscoveredChapter(
                    entryID: entryID,
                    packageName: entryPackage,
                    item: UpdateNotificationItem(
                        seriesKey: entryID.uuidString,
                        seriesTitle: entry.title,
                        chapterURL: chapter.url,
                        chapterName: updateEntry.displayChapterName,
                        isAdult: isAdult
                    )
                ))
            }
        }
        guard saved else { return .failed }
        entryRevisions[entryID, default: 0] += 1
        if downloadSettings().downloadNew {
            // Sources list the newest first; download in reading order.
            for chapter in newChapters.reversed() where chapterProgress(
                sourceID: entry.sourceID, seriesURL: entry.seriesURL, chapterURL: chapter.url
            )?.isRead != true {
                downloads.enqueue(series: route, title: entry.title, chapter: chapter, automatic: true)
            }
        }
        return .saved(recorded)
    }

    /// Called when the reader leaves a chapter that was read to its end: deletes its download if
    /// the user chose that, unless the chapter is bookmarked.
    func finishedReading(series: SeriesRoute, chapter: Chapter) {
        guard downloadSettings().deleteFinished,
              let item = downloads.item(series: series, chapter: chapter), case .complete = item.state,
              chapterProgress(sourceID: series.source.id.rawValue, seriesURL: series.manga.url,
                              chapterURL: chapter.url)?.isBookmarked != true else { return }
        downloads.delete(item)
    }

    func removeUpdateEntry(_ entry: UpdateEntry) {
        write { context in
            context.delete(entry)
        }
    }

    @discardableResult
    func clearUpdates() -> Bool {
        write { context in
            for entry in try context.fetch(FetchDescriptor<UpdateEntry>()) {
                context.delete(entry)
            }
        }
    }

    func pruneOldUpdates(olderThanDays days: Int = 90, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(max(days, 1)) * 86_400)
        write { context in
            let old = FetchDescriptor<UpdateEntry>(predicate: #Predicate { $0.discoveredAt < cutoff })
            for entry in try context.fetch(old) {
                context.delete(entry)
            }
        }
    }

    /// Builds `UpdateCandidate` snapshots for all saved library entries to feed `SmartUpdatePlanner`.
    /// Chapter lists and progress are only read for the rules that `settings` turns on.
    func updateCandidates(for settings: SmartUpdateSettings) -> [(entry: LibraryEntry, candidate: UpdateCandidate)] {
        let readsProgress = settings.skipNotStarted || settings.skipWithUnread
        if readsProgress { progress.loadAll() }
        let adultPackages = Set(extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))

        return contents.items.map { item in
            let entry = item.entry
            let strategy = entry.effectiveUpdateStrategy
            // The only strategy that asks whether chapters are known.
            let readsChapters = readsProgress || strategy == .onlyFetchOnce
            let latestByChapter = readsProgress ? progress.series(item.key).marked : [:]
            let knownSet = !readsChapters ? nil : contents.knownChapters(of: item).flatMap { $0.isEmpty ? nil : $0 }
            let nonEmptySeenURLs = !readsChapters ? nil : entry.seenChapterURLs.flatMap { $0.isEmpty ? nil : $0 }
            let relevantStates = latestByChapter.filter { knownSet?.contains($0.key) ?? true }.values

            let readCount = relevantStates.count { $0.isRead }
            let isStarted = readCount > 0 || relevantStates.contains { $0.hasStarted }
            let hasUnread: Bool
            if let knownSet {
                hasUnread = readCount < knownSet.count
            } else {
                hasUnread = false
            }

            // Release dates say nothing about when a local file is added, and looking is cheap.
            let isLocal = entry.package == LocalFiles.package
            let candidate = UpdateCandidate(
                id: entry.uuid,
                sourceID: entry.sourceID,
                packageName: entry.package,
                seriesURL: entry.seriesURL,
                title: entry.title,
                status: MangaStatus(rawValue: entry.status) ?? .unknown,
                updateStrategy: strategy,
                isAdult: entry.adult || adultPackages.contains(entry.package),
                hasKnownChapters: knownSet != nil || nonEmptySeenURLs != nil,
                hasUnreadChapters: hasUnread,
                isStarted: isStarted,
                fetchIntervalDays: isLocal ? 0 : entry.fetchIntervalDays,
                nextUpdate: isLocal ? nil : entry.nextUpdate
            )
            return (entry, candidate)
        }
    }

    // MARK: - M13: Descriptors for Sort, Filter & Search

    nonisolated struct SeriesKey: Hashable {
        let sourceID: String
        let seriesURL: String
    }

    /// - Parameters:
    ///   - readsProgress: Whether to fill the chapter fields, which needs every series' chapter list.
    ///   - includesDetails: Whether to read the author, artist and genres, which only search needs.
    func descriptors(
        for items: [LibraryContents.Item],
        readsProgress: Bool,
        lastRead: [SeriesKey: Date],
        includesDetails: Bool = true
    ) -> [LibraryItemDescriptor] {
        let categoryNamesByID = Dictionary(uniqueKeysWithValues: contents.categories.map { ($0.uuid, $0.name) })
        let membershipsByEntry = Dictionary(grouping: contents.memberships, by: \.entryID)
        if readsProgress { progress.load(items.map(\.key)) }

        return items.map { item in
            let latestByChapter = readsProgress ? progress.series(item.key).marked : [:]
            let knownURLs = readsProgress ? contents.knownChapters(of: item) : nil
            let relevantStates = latestByChapter.filter { knownURLs?.contains($0.key) ?? true }.values
            let readCount = relevantStates.count { $0.isRead }
            let hasStarted = relevantStates.contains { $0.hasStarted }
            let hasBookmarked = relevantStates.contains { $0.isBookmarked }
            let entryLinks = membershipsByEntry[item.id] ?? []
            let catIDs = Set(entryLinks.map(\.categoryID))
            let catNames = entryLinks.compactMap { categoryNamesByID[$0.categoryID] }
            let details = includesDetails ? contents.details(of: item) : .init()

            return LibraryItemDescriptor(
                id: item.id,
                title: item.title,
                author: details.author,
                artist: details.artist,
                genres: details.genres,
                sourceName: item.sourceName,
                status: MangaStatus(rawValue: item.status) ?? .unknown,
                added: item.added,
                lastReadAt: lastRead[item.key],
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
