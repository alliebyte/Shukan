// SPDX-License-Identifier: MPL-2.0

import Foundation

// MARK: - M12: Chapter Progress & Filtering

/// Pure snapshot of a single chapter's reading and bookmark state.
public struct ChapterProgress: Equatable, Hashable, Sendable {
    public var isRead: Bool
    public var isBookmarked: Bool
    public var lastPage: Int
    public var pageCount: Int

    public init(isRead: Bool = false, isBookmarked: Bool = false, lastPage: Int = 0, pageCount: Int = 0) {
        self.isRead = isRead
        self.isBookmarked = isBookmarked
        self.lastPage = max(lastPage, 0)
        self.pageCount = max(pageCount, 0)
    }

    /// True when the chapter has a saved mid-chapter resume position.
    public var isInProgress: Bool { lastPage > 0 }

    /// True when the user has opened or read this chapter.
    public var hasStarted: Bool { isRead || lastPage > 0 || pageCount > 0 }

    /// True when no read, bookmark, or reading state needs to be stored.
    public var isDefault: Bool { !isRead && !isBookmarked && lastPage == 0 && pageCount == 0 }

    /// The 0-based page index at which the reader should open this chapter.
    /// Going backward from the next chapter (`startAtEnd`) always lands on the last page.
    /// Otherwise a chapter with a saved resume position reopens where the user stopped,
    /// including partway through a reread of a completed chapter.
    public static func resumePage(for progress: ChapterProgress?, pageCount: Int, startAtEnd: Bool) -> Int {
        guard pageCount > 0 else { return 0 }
        if startAtEnd { return pageCount - 1 }
        guard let progress, progress.lastPage > 0 else { return 0 }
        return min(progress.lastPage, pageCount - 1)
    }

    /// Computes updated progress after viewing `pageIndex` in a chapter with `pageCount` pages.
    /// Reaching the final page marks the chapter read and clears the resume position when
    /// `canComplete` is true (e.g., once the final page has loaded or the user advances past it).
    /// Once read, rereading preserves `isRead` while still tracking the current page so
    /// stopping partway through a reread resumes where the user left off.
    public static func recording(pageIndex: Int, pageCount: Int, existing: ChapterProgress?,
                                 canComplete: Bool = true) -> ChapterProgress {
        guard pageCount > 0 else { return existing ?? ChapterProgress() }
        let clamped = min(max(pageIndex, 0), pageCount - 1)
        let reachedEnd = canComplete && clamped >= pageCount - 1
        let isRead = (existing?.isRead ?? false) || reachedEnd
        let lastPage = reachedEnd ? 0 : clamped
        return ChapterProgress(
            isRead: isRead,
            isBookmarked: existing?.isBookmarked ?? false,
            lastPage: lastPage,
            pageCount: pageCount
        )
    }
}

/// Filter applied to a series' chapter list.
public enum ChapterFilter: String, CaseIterable, Sendable, Hashable {
    case all
    case unread
    case bookmarked

    public func matches(_ progress: ChapterProgress?) -> Bool {
        switch self {
        case .all:
            return true
        case .unread:
            return !(progress?.isRead ?? false)
        case .bookmarked:
            return progress?.isBookmarked ?? false
        }
    }
}

/// Helpers for batch actions and primary reading target on a series' chapter list.
public enum ChapterBatch {
    /// Returns the URLs of chapters read *before* `row` in reading order.
    /// Because sources list chapters newest-first, older chapters sit at higher list indices.
    public static func previousChapterURLs(from row: ChapterRow, in chapters: [ChapterRow]) -> [String] {
        guard let index = chapters.firstIndex(where: { $0.position == row.position }),
              index + 1 < chapters.count else { return [] }
        return chapters[(index + 1)...].map(\.chapter.url)
    }

    /// What each row of a chapter list needs to know about `previousChapterURLs`, worked out once
    /// for the whole list.
    public struct Previous {
        private let indices: [Int: Int]
        private let count: Int
        private let lastUnread: Int

        public init(in chapters: [ChapterRow], progressByURL: [String: ChapterProgress]) {
            indices = Dictionary(chapters.enumerated().map { ($0.element.position, $0.offset) }, uniquingKeysWith: { first, _ in first })
            count = chapters.count
            lastUnread = chapters.lastIndex { progressByURL[$0.chapter.url]?.isRead != true } ?? -1
        }

        /// Whether chapters come before `row`, and whether all of them are read.
        public func state(of row: ChapterRow) -> (exist: Bool, areRead: Bool) {
            guard let index = indices[row.position], index + 1 < count else { return (false, false) }
            return (true, lastUnread <= index)
        }
    }

    /// The primary action shown above a series' chapter list.
    public enum PrimaryAction: Equatable, Sendable {
        /// Never read before: opens the first (oldest) chapter.
        case start(ChapterRow)
        /// Previously started with unread chapters remaining: picks up from the next chapter.
        case continueReading(ChapterRow)
        /// Every listed chapter is marked read.
        case finished
    }

    /// Determines the primary reading action for a newest-first chapter list.
    public static func primaryAction(in chapters: [ChapterRow],
                                     progressByURL: [String: ChapterProgress]) -> PrimaryAction? {
        guard let oldest = chapters.last else { return nil }

        let hasAnyReadingActivity = chapters.contains { row in
            progressByURL[row.chapter.url]?.hasStarted == true
        }
        if !hasAnyReadingActivity {
            return .start(oldest)
        }

        let allRead = chapters.allSatisfy { progressByURL[$0.chapter.url]?.isRead == true }
        if allRead {
            return .finished
        }

        // 1. Prefer an unread chapter that is already in progress (oldest in reading order).
        if let inProgress = chapters.reversed().first(where: { row in
            guard let p = progressByURL[row.chapter.url] else { return false }
            return !p.isRead && p.lastPage > 0
        }) {
            return .continueReading(inProgress)
        }

        // 2. Otherwise pick the next unread chapter after the newest read chapter.
        if let newestReadIndex = chapters.firstIndex(where: { progressByURL[$0.chapter.url]?.isRead == true }),
           newestReadIndex > 0,
           let nextUnread = chapters[0..<newestReadIndex].last(where: { progressByURL[$0.chapter.url]?.isRead != true }) {
            return .continueReading(nextUnread)
        }

        // 3. Fallback: oldest unread chapter in reading order.
        if let firstUnread = chapters.last(where: { progressByURL[$0.chapter.url]?.isRead != true }) {
            return .continueReading(firstUnread)
        }

        return .finished
    }
}

// MARK: - M13: Library Sort, Filter & Search

/// Sort orders available for the Library grid.
public enum LibrarySort: String, CaseIterable, Sendable, Hashable, Codable {
    case dateAdded
    case title
    case lastRead

    /// Default sort direction when selecting this sort order.
    public var defaultAscending: Bool {
        switch self {
        case .dateAdded: false
        case .title: true
        case .lastRead: false
        }
    }
}

/// Reading-state filter for the Library grid.
public enum ReadingStateFilter: String, CaseIterable, Sendable, Hashable, Codable {
    case all
    case unread
    case started
    case completed
}

/// Category filter for the Library grid.
public enum CategoryFilter: Equatable, Hashable, Sendable {
    case all
    case uncategorized
    case category(UUID)
}

/// Combined filter state for the Library grid.
public struct LibraryFilterState: Equatable, Hashable, Sendable {
    public var readingState: ReadingStateFilter
    public var bookmarkedOnly: Bool
    public var status: MangaStatus?
    public var category: CategoryFilter

    public init(
        readingState: ReadingStateFilter = .all,
        bookmarkedOnly: Bool = false,
        status: MangaStatus? = nil,
        category: CategoryFilter = .all
    ) {
        self.readingState = readingState
        self.bookmarkedOnly = bookmarkedOnly
        self.status = status
        self.category = category
    }

    public var isActive: Bool {
        readingState != .all || bookmarkedOnly || status != nil || category != .all
    }

    /// Whether matching a series needs its chapter list and reading progress.
    public var readsProgress: Bool { readingState != .all || bookmarkedOnly }

    public mutating func reset() {
        self = LibraryFilterState()
    }
}

/// Pure representation of a library series for sorting, filtering, and searching.
public struct LibraryItemDescriptor: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let author: String?
    public let artist: String?
    public let genres: [String]
    public let sourceName: String
    public let status: MangaStatus
    public let added: Date
    public let lastReadAt: Date?
    /// Total known chapters from the last `SeriesView` fetch, or `-1` if never fetched.
    public let chapterCount: Int
    public let readChapterCount: Int
    public let hasStartedChapter: Bool
    public let hasBookmarkedChapter: Bool
    public let categoryIDs: Set<UUID>
    public let categoryNames: [String]

    public init(
        id: UUID,
        title: String,
        author: String? = nil,
        artist: String? = nil,
        genres: [String] = [],
        sourceName: String = "",
        status: MangaStatus = .unknown,
        added: Date = Date(timeIntervalSince1970: 0),
        lastReadAt: Date? = nil,
        chapterCount: Int = -1,
        readChapterCount: Int = 0,
        hasStartedChapter: Bool = false,
        hasBookmarkedChapter: Bool = false,
        categoryIDs: Set<UUID> = [],
        categoryNames: [String] = []
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.artist = artist
        self.genres = genres
        self.sourceName = sourceName
        self.status = status
        self.added = added
        self.lastReadAt = lastReadAt
        self.chapterCount = chapterCount
        self.readChapterCount = max(readChapterCount, 0)
        self.hasStartedChapter = hasStartedChapter
        self.hasBookmarkedChapter = hasBookmarkedChapter
        self.categoryIDs = categoryIDs
        self.categoryNames = categoryNames
    }

    /// Whether the user has read or started at least one chapter.
    public var isStarted: Bool { readChapterCount > 0 || hasStartedChapter }

    /// Whether all known chapters have been read (requires at least one known chapter).
    public var isCompletedReading: Bool { chapterCount > 0 && readChapterCount >= chapterCount }

    /// Whether the series has unread chapters (or has never been opened to learn its chapter count).
    public var hasUnread: Bool {
        if chapterCount < 0 { return readChapterCount == 0 || hasStartedChapter }
        if chapterCount == 0 { return false }
        return readChapterCount < chapterCount
    }
}

/// Pure sorting, filtering, and search operations for the Library.
public enum LibraryOrganization {
    public static func filter(_ items: [LibraryItemDescriptor], with state: LibraryFilterState) -> [LibraryItemDescriptor] {
        guard state.isActive else { return items }
        return items.filter { item in
            switch state.readingState {
            case .all:
                break
            case .unread:
                guard item.hasUnread else { return false }
            case .started:
                guard item.isStarted else { return false }
            case .completed:
                guard item.isCompletedReading else { return false }
            }

            if state.bookmarkedOnly && !item.hasBookmarkedChapter {
                return false
            }

            if let status = state.status, item.status != status {
                return false
            }

            switch state.category {
            case .all:
                break
            case .uncategorized:
                guard item.categoryIDs.isEmpty else { return false }
            case .category(let id):
                guard item.categoryIDs.contains(id) else { return false }
            }

            return true
        }
    }

    public static func sort(_ items: [LibraryItemDescriptor], by sort: LibrarySort, ascending: Bool) -> [LibraryItemDescriptor] {
        items.sorted { lhs, rhs in
            switch sort {
            case .title:
                let cmp = lhs.title.localizedStandardCompare(rhs.title)
                if cmp != .orderedSame {
                    return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
                }
                return lhs.added > rhs.added

            case .dateAdded:
                if lhs.added != rhs.added {
                    return ascending ? (lhs.added < rhs.added) : (lhs.added > rhs.added)
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending

            case .lastRead:
                switch (lhs.lastReadAt, rhs.lastReadAt) {
                case let (l?, r?):
                    if l != r {
                        return ascending ? (l < r) : (l > r)
                    }
                case (_?, nil):
                    // Series with a reading date always precede never-read series.
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                if lhs.added != rhs.added { return lhs.added > rhs.added }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
    }

    /// Searches library items by whitespace-separated tokens (all tokens must match),
    /// folding case and diacritics across title, author, artist, genres, source, and categories.
    /// Title prefix matches rank first, then title contains matches, then metadata-only matches.
    public static func search(_ items: [LibraryItemDescriptor], query: String) -> [LibraryItemDescriptor] {
        let normalizedQuery = normalize(query)
        let tokens = normalizedQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }

        var scored: [(rank: Int, item: LibraryItemDescriptor)] = []
        scored.reserveCapacity(items.count)

        for item in items {
            let normTitle = normalize(item.title)
            var fields = [normTitle, normalize(item.sourceName)]
            if let author = item.author { fields.append(normalize(author)) }
            if let artist = item.artist { fields.append(normalize(artist)) }
            fields.append(contentsOf: item.genres.map(normalize))
            fields.append(contentsOf: item.categoryNames.map(normalize))

            let allMatch = tokens.allSatisfy { token in
                fields.contains { $0.contains(token) }
            }
            guard allMatch else { continue }

            let rank: Int
            if normTitle.hasPrefix(normalizedQuery) {
                rank = 0
            } else if tokens.allSatisfy({ normTitle.contains($0) }) {
                rank = 1
            } else {
                rank = 2
            }
            scored.append((rank, item))
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                return lhs.item.title.localizedStandardCompare(rhs.item.title) == .orderedAscending
            }
            .map(\.item)
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
