// SPDX-License-Identifier: MPL-2.0

import ShukanBridge
import ShukanExtensions
import SwiftData
import SwiftUI

/// Device-local queue. No relationships to synced records: removing an extension
/// keeps a saved chapter, and removing a library entry deletes its downloads explicitly.
@Model final class DownloadRecord {
    var uuid = UUID()
    var added = Date()
    var payload = Data()
    var pageCount = 0
    var failed = false

    init(payload: Data) { self.payload = payload }
}

enum DownloadState {
    case queued, downloading(completed: Int, total: Int), failed(String), complete
}

@Observable final class DownloadItem: Identifiable {
    struct Snapshot: Codable {
        let series: SeriesRoute
        let title: String
        let chapter: Chapter
    }

    let id: UUID
    let record: DownloadRecord
    let snapshot: Snapshot
    let files: DownloadedPages
    var state: DownloadState
    var series: SeriesRoute { snapshot.series }
    var title: String { snapshot.title }
    var chapter: Chapter { snapshot.chapter }
    var readerRoute: ReaderRoute {
        let row = ChapterRow(position: 0, chapter: chapter)
        return ReaderRoute(source: series.source, seriesTitle: title, row: row,
                           chapters: [row], series: series, cover: series.manga.thumbnailUrl)
    }

    init(record: DownloadRecord, snapshot: Snapshot, root: URL) {
        id = record.uuid
        self.record = record
        self.snapshot = snapshot
        files = DownloadedPages(root: root, id: record.uuid)
        if record.pageCount > 0 {
            state = files.containsAll(record.pageCount) ? .complete :
                .failed(String(localized: "Some pages are missing. Try downloading again."))
        } else {
            state = record.failed ? .failed(String(localized: "Download failed")) : .queued
        }
    }
}

@MainActor @Observable final class DownloadManager {
    private let context: ModelContext
    private let backend: (SeriesRoute) async throws -> ReaderBackend
    /// The folder holding one subfolder per download.
    let root: URL
    private(set) var items: [DownloadItem] = []
    var errorMessage: String?
    private var active: DownloadItem?
    private(set) var worker: Task<Void, Never>?

    init(database: ModelContainer, folder: URL, backend: @escaping (SeriesRoute) async throws -> ReaderBackend) {
        self.backend = backend
        context = ModelContext(database)
        context.autosaveEnabled = false
        root = folder.appending(path: "Downloads", directoryHint: .isDirectory)
        do {
            let records = try context.fetch(FetchDescriptor<DownloadRecord>(sortBy: [SortDescriptor(\.added)]))
            for record in records {
                do {
                    let snapshot = try JSONDecoder().decode(DownloadItem.Snapshot.self, from: record.payload)
                    items.append(DownloadItem(record: record, snapshot: snapshot, root: root))
                } catch { reportError() }
            }
        } catch { reportError() }
    }

    func item(series: SeriesRoute, chapter: Chapter) -> DownloadItem? {
        items.first {
            $0.series.source.id == series.source.id && $0.series.package == series.package
                && $0.series.manga.url == series.manga.url && $0.chapter.url == chapter.url
        }
    }

    func offlineBackend(series: SeriesRoute?, chapter: Chapter) -> ReaderBackend? {
        guard let series, let item = item(series: series, chapter: chapter),
              case .complete = item.state else { return nil }
        let count = item.record.pageCount
        return ReaderBackend(pages: { _, _ in (0..<count).map { Page(index: $0) } }, images: item.files)
    }

    func enqueue(series: SeriesRoute, title: String, chapter: Chapter) {
        guard item(series: series, chapter: chapter) == nil else { return }
        do {
            let snapshot = DownloadItem.Snapshot(series: series, title: title, chapter: chapter)
            let record = DownloadRecord(payload: try JSONEncoder().encode(snapshot))
            context.insert(record)
            try context.save()
            items.append(DownloadItem(record: record, snapshot: snapshot, root: root))
            start()
        } catch { reportError() }
    }

    func retry(_ item: DownloadItem) {
        guard case .failed = item.state, items.contains(where: { $0 === item }) else { return }
        do {
            item.record.pageCount = 0
            item.record.failed = false
            try context.save()
            item.state = .queued
            start()
        } catch { reportError() }
    }

    func cancel(_ item: DownloadItem) {
        switch item.state {
        case .queued, .downloading: remove(item)
        default: break
        }
    }

    func delete(_ item: DownloadItem) {
        switch item.state {
        case .failed, .complete: remove(item)
        default: break
        }
    }

    /// Every download of one series, in queue order.
    func items(series: SeriesRoute) -> [DownloadItem] {
        items.filter {
            $0.series.source.id == series.source.id && $0.series.package == series.package
                && $0.series.manga.url == series.manga.url
        }
    }

    /// Removes a download whatever its state: a waiting or running one is cancelled first.
    func discard(_ item: DownloadItem) { remove(item) }

    /// Removes every download of one series (used when it leaves the library).
    func discardAll(series: SeriesRoute) {
        for item in items(series: series) { remove(item) }
    }

    /// Removes every download.
    func discardAll() {
        for item in items { remove(item) }
    }

    private func remove(_ item: DownloadItem) {
        guard items.contains(where: { $0 === item }) else { return }
        do {
            if active === item { worker?.cancel() }
            try item.files.remove()
            context.delete(item.record)
            try context.save()
            items.removeAll { $0 === item }
        } catch {
            reportError()
            item.state = .failed(String(localized: "Couldn’t remove download"))
        }
    }

    private func reportError() {
        context.rollback()
        errorMessage = String(localized: "Couldn’t update downloads. Check available storage and try again.")
    }

    /// Keep the worker until even a cancelled provider has returned. Each new
    /// enqueue gets a fresh folder, so a late response cannot overwrite it.
    func start() {
        guard worker == nil, let item = items.first(where: {
            if case .queued = $0.state { return true }
            return false
        }) else { return }
        active = item
        item.state = .downloading(completed: 0, total: 0)
        worker = Task {
            defer {
                active = nil
                worker = nil
                start()
            }
            do {
                var directory = root
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                let source = item.series.source.id
                let backend = try await backend(item.series)
                try Task.checkCancellation()
                let pages = try await backend.pages(source, item.chapter)
                try Task.checkCancellation()
                item.state = .downloading(completed: 0, total: pages.count)
                try await item.files.save(pages, source: source, chapterURL: item.chapter.url,
                                          using: backend.images) { completed in
                    await MainActor.run {
                        if !Task.isCancelled {
                            item.state = .downloading(completed: completed, total: pages.count)
                        }
                    }
                }
                try Task.checkCancellation()
                item.record.pageCount = pages.count
                try context.save()
                item.state = .complete
            } catch {
                try? item.files.remove()
                guard !Task.isCancelled else { return }
                item.record.pageCount = 0
                item.record.failed = true
                do { try context.save() } catch { reportError() }
                item.state = .failed(error is DownloadedPages.Failure
                    ? String(localized: "Couldn’t load readable pages.")
                    : SourceMessages.text(for: error))
            }
        }
    }
}
