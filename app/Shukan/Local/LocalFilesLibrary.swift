// SPDX-License-Identifier: MPL-2.0
//
//  LocalFilesLibrary.swift
//  Shukan
//
//  Keeps what is saved about a local series, its place in the library, reading progress, history
//  and settings, with its files when they are renamed or deleted in the app. Those are identified
//  by path, so a renamed file would otherwise start again as a new one.
//

import Foundation
import ShukanBridge
import SwiftData

extension LibraryStore {
    /// After files were renamed: moves everything saved under the old paths to the new ones.
    @discardableResult
    func follow(_ move: LocalMove, from old: String) -> Bool {
        let new = move.series
        guard new != old || !move.chapters.isEmpty else { return true }
        let source = LocalFiles.source.id.rawValue
        let title = LocalLibrary.displayName(of: new)
        let route = LocalFiles.route(Manga(url: new, title: title))
        func moved(_ url: String) -> String { move.chapters[url] ?? url }
        func renamed(_ chapter: Chapter) -> Chapter {
            guard let url = move.chapters[chapter.url] else { return chapter }
            var chapter = chapter
            chapter.url = url
            chapter.name = LocalLibrary.displayName(of: url)
            return chapter
        }
        var entryIDs: [UUID] = []
        let saved = write { context in
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let routeData = try encoder.encode(route)

            let entries = try context.fetch(FetchDescriptor<LibraryEntry>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == old }))
            // Left from files that had the new name before and are gone.
            if new != old, !entries.isEmpty {
                for stale in try context.fetch(FetchDescriptor<LibraryEntry>(
                    predicate: #Predicate { $0.sourceID == source && $0.seriesURL == new })) {
                    let id = stale.uuid
                    for link in try context.fetch(FetchDescriptor<CategoryMembership>(
                        predicate: #Predicate { $0.entryID == id })) { context.delete(link) }
                    context.delete(stale)
                }
            }
            for entry in entries {
                entryIDs.append(entry.uuid)
                entry.seriesURL = new
                entry.routeData = routeData
                entry.title = title
                if var snapshot = entry.snapshot {
                    snapshot.url = new
                    snapshot.title = title
                    entry.metadata = try encoder.encode(snapshot)
                }
                if let data = entry.chaptersData {
                    let chapters = try JSONDecoder().decode([Chapter].self, from: data)
                    entry.chaptersData = try encoder.encode(chapters.map(renamed))
                }
                if let urls = entry.knownChapterURLs { entry.chapterURLsData = try encoder.encode(urls.map(moved)) }
                if let urls = entry.seenChapterURLs { entry.seenChapterURLsData = try encoder.encode(urls.map(moved)) }
            }

            // Rows left under the new names give way to those that take their place.
            func isStale(_ url: String, movedTo targets: Set<String>) -> Bool {
                (new != old && !entries.isEmpty) || targets.contains(url)
            }

            let states = try context.fetch(FetchDescriptor<ChapterState>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == old }))
                .filter { new != old || move.chapters[$0.chapterURL] != nil }
            let stateTargets = Set(states.map { moved($0.chapterURL) })
            for stale in try context.fetch(FetchDescriptor<ChapterState>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == new }))
                where !states.contains(stale) && isStale(stale.chapterURL, movedTo: stateTargets) { context.delete(stale) }
            for state in states {
                state.seriesURL = new
                state.chapterURL = moved(state.chapterURL)
            }

            let history = try context.fetch(FetchDescriptor<ReadingHistoryEntry>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == old }))
            if new != old, !history.isEmpty || !entries.isEmpty {
                for stale in try context.fetch(FetchDescriptor<ReadingHistoryEntry>(
                    predicate: #Predicate { $0.sourceID == source && $0.seriesURL == new })) { context.delete(stale) }
            }
            for item in history {
                item.seriesURL = new
                item.seriesTitle = title
                item.routeData = routeData
                if let chapter = move.chapters.first(where: { LocalLibrary.displayName(of: $0.key) == item.chapterName }) {
                    item.chapterName = LocalLibrary.displayName(of: chapter.value)
                }
            }

            let updates = try context.fetch(FetchDescriptor<UpdateEntry>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == old }))
                .filter { new != old || move.chapters[$0.chapterURL] != nil }
            let updateTargets = Set(updates.map { moved($0.chapterURL) })
            for stale in try context.fetch(FetchDescriptor<UpdateEntry>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == new }))
                where !updates.contains(stale) && isStale(stale.chapterURL, movedTo: updateTargets) { context.delete(stale) }
            for update in updates {
                update.seriesURL = new
                update.seriesTitle = title
                update.routeData = routeData
                if let chapter = update.chapter.map(renamed) {
                    update.chapterURL = chapter.url
                    update.chapterName = chapter.name
                    update.chapterData = try encoder.encode(chapter)
                }
            }

            let choices = try context.fetch(FetchDescriptor<SeriesReaderChoice>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == old }))
            if new != old, !choices.isEmpty || !entries.isEmpty {
                for stale in try context.fetch(FetchDescriptor<SeriesReaderChoice>(
                    predicate: #Predicate { $0.sourceID == source && $0.seriesURL == new })) { context.delete(stale) }
            }
            for choice in choices { choice.seriesURL = new }
        }
        guard saved else { return false }
        // An update check that began before the move must not put the old paths back.
        for id in entryIDs { entryRevisions[id, default: 0] += 1 }
        for url in Set([old, new]) { progress.reload(SeriesKey(sourceID: source, seriesURL: url)) }
        return true
    }

    /// After a series' files were deleted: nothing saved about it is kept. Returns the library
    /// entry it had.
    @discardableResult
    func forgetLocal(series: String) -> [UUID] {
        let source = LocalFiles.source.id.rawValue
        var entryIDs: [UUID] = []
        for entry in contents.entries where entry.sourceID == source && entry.seriesURL == series {
            let id = entry.uuid
            if remove(entry) { entryIDs.append(id) }
        }
        write { context in
            try context.delete(model: ChapterState.self,
                               where: #Predicate { $0.sourceID == source && $0.seriesURL == series })
            for item in try context.fetch(FetchDescriptor<ReadingHistoryEntry>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == series })) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<UpdateEntry>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == series })) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<SeriesReaderChoice>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == series })) { context.delete(item) }
        }
        progress.reload(SeriesKey(sourceID: source, seriesURL: series))
        return entryIDs
    }

    /// After one chapter was deleted from a series that remains.
    func forgetLocal(chapter: String, series: String) {
        let source = LocalFiles.source.id.rawValue
        write { context in
            for item in try context.fetch(FetchDescriptor<ChapterState>(predicate: #Predicate {
                $0.sourceID == source && $0.seriesURL == series && $0.chapterURL == chapter
            })) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<UpdateEntry>(predicate: #Predicate {
                $0.sourceID == source && $0.seriesURL == series && $0.chapterURL == chapter
            })) { context.delete(item) }
            // Forgotten, so that a file put back under this name counts as new again.
            for entry in try context.fetch(FetchDescriptor<LibraryEntry>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == series })) {
                let encoder = JSONEncoder()
                if let urls = entry.knownChapterURLs {
                    entry.chapterURLsData = try encoder.encode(urls.filter { $0 != chapter })
                }
                if let urls = entry.seenChapterURLs {
                    entry.seenChapterURLsData = try encoder.encode(urls.filter { $0 != chapter })
                }
            }
        }
        progress.reload(SeriesKey(sourceID: source, seriesURL: series))
    }

    /// Reads a local series from its files again, after they or its details changed, for whatever
    /// is saved about it.
    func refreshLocal(series: String, from files: LocalLibrary = LocalFiles.library) async {
        let source = LocalFiles.source.id.rawValue
        let entry = contents.entries.first { $0.sourceID == source && $0.seriesURL == series }
        let route = entry?.route ?? LocalFiles.route(Manga(url: series, title: LocalLibrary.displayName(of: series)))
        let revision = entry.map { entryRevision(for: $0.uuid) }
        guard let update = try? await files.update(route.manga) else { return }
        // History and Updates keep a cover's address too, which a rename or a new cover changes.
        let cover = update.manga.thumbnailUrl
        write { context in
            for item in try context.fetch(FetchDescriptor<ReadingHistoryEntry>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == series })) { item.cover = cover }
            for item in try context.fetch(FetchDescriptor<UpdateEntry>(
                predicate: #Predicate { $0.sourceID == source && $0.seriesURL == series })) { item.cover = cover }
        }
        guard let entry else { return }
        applySeriesUpdate(entry: entry, route: route, details: SeriesDetails(initial: route.manga, update: update),
                          expectedRevision: revision)
    }
}
