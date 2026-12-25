// SPDX-License-Identifier: MPL-2.0

import Foundation
import Observation
import ShukanBridge
import SwiftData

/// The library's own lists. SwiftUI's queries read every row again after any save, and the reader
/// and update checks save all the time. `LibraryStore.write`, the only writer of these tables, says
/// what it changed instead, so a list is read again only when something joins, leaves or moves in it.
@MainActor @Observable final class LibraryContents {
    /// What the library is sorted, filtered and grouped by. Saving a series tells views that all of it
    /// changed, so views of the whole library read these copies, replaced only by different ones.
    struct Item: Equatable {
        let entry: LibraryEntry
        let id: UUID
        let key: LibraryStore.SeriesKey
        let package: String
        let adult: Bool
        let title: String
        let sourceName: String
        let status: String
        let added: Date

        init(_ entry: LibraryEntry) {
            self.entry = entry
            id = entry.uuid
            key = entry.seriesKey
            package = entry.package
            adult = entry.adult
            title = entry.title
            sourceName = entry.sourceName
            status = entry.status
            added = entry.added
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.entry === rhs.entry && lhs.id == rhs.id && lhs.key == rhs.key && lhs.package == rhs.package
                && lhs.adult == rhs.adult && lhs.title == rhs.title && lhs.sourceName == rhs.sourceName
                && lhs.status == rhs.status && lhs.added == rhs.added
        }
    }

    /// What search reads besides an item's own fields.
    struct Details: Equatable {
        var author: String?
        var artist: String?
        var genres: [String] = []
    }

    /// Newest first.
    private(set) var items: [Item] = []
    var entries: [LibraryEntry] { items.map(\.entry) }
    private(set) var categories: [LibraryCategory] = []
    private(set) var memberships: [CategoryMembership] = []
    @ObservationIgnored private var indexByID: [UUID: Int] = [:]
    @ObservationIgnored private var chaptersByID: [UUID: Set<String>?] = [:]
    private var chapterLists = 0
    @ObservationIgnored private var detailsByID: [UUID: Details] = [:]
    private var detailsRead = 0
    @ObservationIgnored private var lastReadBySeries: [LibraryStore.SeriesKey: Date]?
    private var lastReadOrder = 0
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
        readEntries()
        readCategories()
        readMemberships()
    }

    func entry(_ id: UUID) -> LibraryEntry? { indexByID[id].map { items[$0].entry } }

    /// The addresses of a series' chapters, or `nil` before they were first loaded.
    func knownChapters(of item: Item) -> Set<String>? {
        _ = chapterLists
        if let chapters = chaptersByID[item.id] { return chapters }
        let chapters = Self.chapters(of: item.entry)
        chaptersByID[item.id] = .some(chapters)
        return chapters
    }

    private static func chapters(of entry: LibraryEntry) -> Set<String>? {
        // Unlike the property itself, this records nothing for the view whose body is reading.
        entry.getValue(forKey: \.chapterURLsData).flatMap { try? JSONDecoder().decode([String].self, from: $0) }.map(Set.init)
    }

    func details(of item: Item) -> Details {
        _ = detailsRead
        if let details = detailsByID[item.id] { return details }
        let details = Self.details(of: item.entry)
        detailsByID[item.id] = details
        return details
    }

    private static func details(of entry: LibraryEntry) -> Details {
        guard let manga = try? JSONDecoder().decode(Manga.self, from: entry.getValue(forKey: \.metadata)) else { return Details() }
        return Details(author: manga.author, artist: manga.artist, genres: manga.genres)
    }

    /// When each series was last read. Observed for its order: reading on in the series read last
    /// changes nothing for a view.
    var lastRead: [LibraryStore.SeriesKey: Date] {
        _ = lastReadOrder
        if let lastReadBySeries { return lastReadBySeries }
        let history = (try? context.fetch(FetchDescriptor<ReadingHistoryEntry>())) ?? []
        let dates = Dictionary(history.map { ($0.seriesKey, $0.readAt) }, uniquingKeysWith: max)
        lastReadBySeries = dates
        return dates
    }

    /// What a write is about to save.
    struct Changes {
        fileprivate let moved: [any PersistentModel]
        fileprivate let edited: [any PersistentModel]

        init(in context: ModelContext) {
            moved = context.insertedModelsArray + context.deletedModelsArray
            edited = context.changedModelsArray
        }
    }

    func saved(_ changes: Changes) {
        if changes.moved.contains(where: { $0 is LibraryEntry }) {
            readEntries()
        } else {
            for case let entry as LibraryEntry in changes.edited { refresh(entry) }
        }
        if (changes.moved + changes.edited).contains(where: { $0 is LibraryCategory }) { readCategories() }
        if changes.moved.contains(where: { $0 is CategoryMembership }) { readMemberships() }
        // A renamed local series has a new key, and its old one must go.
        let isRenamed = changes.edited.contains {
            guard let item = $0 as? ReadingHistoryEntry, let lastReadBySeries else { return false }
            return lastReadBySeries[item.seriesKey] == nil
        }
        if isRenamed || changes.moved.contains(where: { $0 is ReadingHistoryEntry }) {
            lastReadBySeries = nil
            lastReadOrder += 1
        } else if let dates = lastReadBySeries {
            for case let item as ReadingHistoryEntry in changes.edited {
                if dates.max(by: { $0.value < $1.value })?.key != item.seriesKey { lastReadOrder += 1 }
                lastReadBySeries?[item.seriesKey] = item.readAt
            }
        }
    }

    private func readEntries() {
        items = read(FetchDescriptor(sortBy: [SortDescriptor(\LibraryEntry.added, order: .reverse)])).map(Item.init)
        indexByID = Dictionary(items.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        chaptersByID = [:]
        chapterLists += 1
        detailsByID = [:]
        detailsRead += 1
    }

    private func refresh(_ entry: LibraryEntry) {
        let item = Item(entry)
        guard let index = indexByID[item.id] else { return }
        if items[index] != item { items[index] = item }
        if let known = chaptersByID[item.id] {
            let chapters = Self.chapters(of: entry)
            if chapters != known {
                chaptersByID[item.id] = .some(chapters)
                chapterLists += 1
            }
        }
        if let known = detailsByID[item.id] {
            let details = Self.details(of: entry)
            if details != known {
                detailsByID[item.id] = details
                detailsRead += 1
            }
        }
    }

    private func readCategories() { categories = read(FetchDescriptor(sortBy: LibraryCategory.displayOrder)) }

    private func readMemberships() { memberships = read(FetchDescriptor()) }

    private func read<Model>(_ descriptor: FetchDescriptor<Model>) -> [Model] { (try? context.fetch(descriptor)) ?? [] }
}
