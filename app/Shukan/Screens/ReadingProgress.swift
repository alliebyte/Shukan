// SPDX-License-Identifier: MPL-2.0

import Foundation
import Observation
import ShukanBridge
import SwiftData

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
        // A long list costs more to match than reading every row.
        let descriptor: FetchDescriptor<ChapterState> = if urls.count == 1, let url = urls.first {
            FetchDescriptor(predicate: #Predicate { $0.seriesURL == url })
        } else if urls.count <= 50 {
            FetchDescriptor(predicate: #Predicate { urls.contains($0.seriesURL) })
        } else {
            FetchDescriptor()
        }
        // Its own context, so that the rows do not stay in memory.
        guard let states = try? ModelContext(database).fetch(descriptor) else { return }
        var latest: [LibraryStore.SeriesKey: [String: (progress: ChapterProgress, at: Date)]] = [:]
        for state in states {
            let key = LibraryStore.SeriesKey(sourceID: state.sourceID, seriesURL: state.seriesURL)
            guard missing.contains(key) else { continue }
            let url = state.chapterURL, updatedAt = state.updatedAt
            if let existing = latest[key]?[url], existing.at >= updatedAt { continue }
            latest[key, default: [:]][url] = (state.progress, updatedAt)
        }
        for key in missing {
            let series = Series()
            series.stored = latest[key]?.mapValues(\.progress) ?? [:]
            loaded[key] = series
        }
    }

    /// Records saved changes.
    func apply(_ changes: [String: ChapterProgress], to key: LibraryStore.SeriesKey) {
        loaded[key]?.apply(changes)
    }
}
