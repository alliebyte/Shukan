// SPDX-License-Identifier: MPL-2.0

import Foundation
import Observation
import ShukanBridge
import SwiftData
import Synchronization

/// Reading progress by series. Each series is read from the store when a screen first needs it, then
/// kept current by `LibraryStore`'s writes, the only ones to `ChapterState`. Screens showing many
/// series observe those they show, not every chapter row, which the reader changes on each page turn.
@MainActor final class ReadingProgress {
    @Observable final class Series {
        @ObservationIgnored fileprivate var stored: [String: ChapterProgress] = [:]
        private var positions = 0
        private var marks = 0

        /// Progress by chapter URL.
        var chapters: [String: ChapterProgress] {
            _ = positions
            return stored
        }

        /// The same progress, observed only for chapters becoming started, read or bookmarked, or
        /// no longer so. Page positions can be out of date in views that read nothing else.
        var marked: [String: ChapterProgress] {
            _ = marks
            return stored
        }

        fileprivate func replace(with progress: [String: ChapterProgress]) {
            guard stored != progress else { return }
            stored = progress
            positions += 1
            marks += 1
        }

        fileprivate func apply(_ changes: [String: ChapterProgress]) {
            var marksChanged = false, changed = false
            for (url, next) in changes {
                let old = stored[url] ?? ChapterProgress()
                guard old != next else { continue }
                changed = true
                marksChanged = marksChanged || old.isRead != next.isRead
                    || old.isBookmarked != next.isBookmarked || old.hasStarted != next.hasStarted
                stored[url] = next.isDefault ? nil : next
            }
            if changed { positions += 1 }
            if marksChanged { marks += 1 }
        }
    }

    private let database: ModelContainer
    private var loaded: [LibraryStore.SeriesKey: Series] = [:]
    private var hasAll = false

    init(database: ModelContainer) {
        self.database = database
    }

    func series(_ key: LibraryStore.SeriesKey) -> Series {
        if let series = loaded[key] { return series }
        load([key])
        return loaded[key] ?? Series()
    }

    /// Reads the series not read before, together.
    func load(_ keys: some Sequence<LibraryStore.SeriesKey>) {
        let missing = Set(keys.filter { loaded[$0] == nil })
        guard !missing.isEmpty else { return }
        let urls = Set(missing.map(\.seriesURL))
        if hasAll {
            for key in missing { loaded[key] = Series() }
        } else if urls.count == 1, let url = urls.first {
            read(FetchDescriptor(predicate: #Predicate { $0.seriesURL == url }), for: missing)
        } else if urls.count <= 500 {
            read(FetchDescriptor(predicate: #Predicate { urls.contains($0.seriesURL) }), for: missing)
        } else {
            // A long list costs more to match than reading every row.
            loadAll()
            for key in missing where loaded[key] == nil { loaded[key] = Series() }
        }
    }

    func loadAll() {
        guard !hasAll else { return }
        // Every row of a long history takes a moment: read it in parts, each on its own core.
        let count = (try? ModelContext(database).fetchCount(FetchDescriptor<ChapterState>())) ?? 0
        let parts = count > 4000 ? min(4, ProcessInfo.processInfo.activeProcessorCount) : 1
        guard parts > 1 else {
            hasAll = read(FetchDescriptor(), for: nil)
            return
        }
        let size = (count + parts - 1) / parts
        let found = Mutex<[Rows]>([])
        // Nothing is written meanwhile: only the main thread writes these rows, and it waits here.
        DispatchQueue.concurrentPerform(iterations: parts) { [database] part in
            var descriptor = FetchDescriptor<ChapterState>(sortBy: [SortDescriptor(\.uuid)])
            descriptor.fetchOffset = part * size
            descriptor.fetchLimit = size
            if let rows = Self.rows(descriptor, of: nil, in: database) { found.withLock { $0.append(rows) } }
        }
        let all = found.withLock { $0 }
        guard all.count == parts, var latest = all.first else { return }
        for rows in all.dropFirst() {
            latest.merge(rows) { $0.merging($1) { $0.at >= $1.at ? $0 : $1 } }
        }
        keep(latest, for: Set(latest.keys))
        hasAll = true
    }

    @discardableResult
    private func read(_ descriptor: FetchDescriptor<ChapterState>, for wanted: Set<LibraryStore.SeriesKey>?) -> Bool {
        guard let latest = Self.rows(descriptor, of: wanted, in: database) else { return false }
        keep(latest, for: wanted ?? Set(latest.keys))
        return true
    }

    private typealias Rows = [LibraryStore.SeriesKey: [String: (progress: ChapterProgress, at: Date)]]

    nonisolated private static func rows(_ descriptor: FetchDescriptor<ChapterState>, of wanted: Set<LibraryStore.SeriesKey>?,
                                         in database: ModelContainer) -> Rows? {
        // Its own context, so that the rows do not stay in memory.
        guard let states = try? ModelContext(database).fetch(descriptor) else { return nil }
        var latest: Rows = [:]
        // Unlike a property's own getter, this records nothing for the view whose body is reading.
        let source = \ChapterState.sourceID, series = \ChapterState.seriesURL, chapter = \ChapterState.chapterURL
        let read = \ChapterState.isRead, bookmarked = \ChapterState.isBookmarked
        let page = \ChapterState.lastPage, count = \ChapterState.pageCount, updated = \ChapterState.updatedAt
        for state in states {
            let key = LibraryStore.SeriesKey(sourceID: state.getValue(forKey: source), seriesURL: state.getValue(forKey: series))
            if let wanted, !wanted.contains(key) { continue }
            let url = state.getValue(forKey: chapter), updatedAt = state.getValue(forKey: updated)
            if let existing = latest[key]?[url], existing.at >= updatedAt { continue }
            let progress = ChapterProgress(isRead: state.getValue(forKey: read),
                                           isBookmarked: state.getValue(forKey: bookmarked),
                                           lastPage: state.getValue(forKey: page), pageCount: state.getValue(forKey: count))
            latest[key, default: [:]][url] = (progress, updatedAt)
        }
        return latest
    }

    private func keep(_ latest: Rows, for keys: Set<LibraryStore.SeriesKey>) {
        for key in keys where loaded[key] == nil {
            let series = Series()
            series.stored = latest[key]?.mapValues(\.progress) ?? [:]
            loaded[key] = series
        }
    }

    /// Reads a series again after its rows were moved or deleted.
    func reload(_ key: LibraryStore.SeriesKey) {
        let url = key.seriesURL
        guard let rows = Self.rows(FetchDescriptor(predicate: #Predicate { $0.seriesURL == url }), of: [key],
                                   in: database) else { return }
        let series = loaded[key] ?? Series()
        loaded[key] = series
        series.replace(with: rows[key]?.mapValues(\.progress) ?? [:])
    }

    /// Records saved changes.
    func apply(_ changes: [String: ChapterProgress], to key: LibraryStore.SeriesKey) {
        loaded[key]?.apply(changes)
    }
}
