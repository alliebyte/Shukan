// SPDX-License-Identifier: MPL-2.0

import Foundation
import ShukanBridge
import SwiftData
import Testing
@testable import Shukan

private actor Images: PageImageProvider {
    private(set) var requests: [String] = []
    let started = AsyncStream<Void>.makeStream()
    private var pending: CheckedContinuation<Void, Never>?

    func finish() {
        pending?.resume()
        pending = nil
    }

    func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage {
        let key = page.chapterURL
        requests.append(key)
        if key == "/blocked" {
            // Simulate a provider that finishes after the user cancels.
            await withCheckedContinuation { continuation in
                pending = continuation
                started.continuation.yield()
            }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        }
        if key == "/retry", requests.filter({ $0 == key }).count == 1 {
            throw URLError(.notConnectedToInternet)
        }
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYGAAAAAEAAH2FzhVAAAAAElFTkSuQmCC")!
        try png.write(to: destination)
        return PageImage(file: destination, contentType: nil, cacheKey: page.cacheKey)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DownloadManagerTests {
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let images = Images()
    private let series = SeriesRoute(
        source: SourceInfo(id: "test", name: "Fixture", lang: "en", supportsLatest: false,
                           baseUrl: nil, isConfigurable: false),
        manga: Manga(url: "/series", title: "Fixture"), package: "org.example.fixture"
    )

    private func manager(_ database: ModelContainer) -> DownloadManager {
        DownloadManager(database: database, folder: folder) { [images] _ in
            ReaderBackend(pages: { _, _ in [Page(index: 0)] }, images: images)
        }
    }

    private func enqueue(_ key: String, in queue: DownloadManager) {
        queue.enqueue(series: series, title: "Fixture", chapter: Chapter(url: key, name: key))
    }

    @Test func cancellationDuringImageDoesNotReviveRemovedWork() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryStore(folder: folder).database
        let queue = manager(database)
        enqueue("/blocked", in: queue)
        enqueue("/next", in: queue)
        for await _ in images.started.stream { break }
        let blocked = try #require(queue.items.first)
        queue.cancel(blocked)
        await images.finish()
        while let worker = queue.worker { await worker.value }

        #expect(await images.requests == ["/blocked", "/next"])
        #expect(!FileManager.default.fileExists(atPath: blocked.files.folder.path))
        #expect(manager(database).items.map(\.chapter.url) == ["/next"])
    }

    @Test func failureContinuesAndRestoredQueueOnlyRunsPendingWork() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryStore(folder: folder).database
        let queue = manager(database)
        enqueue("/retry", in: queue)
        enqueue("/done", in: queue)
        enqueue("/done", in: queue)
        while let worker = queue.worker { await worker.value }
        #expect(await images.requests == ["/retry", "/done"])

        // Simulate termination after persisting a new request but before its worker runs.
        let context = ModelContext(database)
        let pending = DownloadItem.Snapshot(series: series, title: "Fixture",
                                            chapter: Chapter(url: "/pending", name: "Pending"))
        context.insert(DownloadRecord(payload: try JSONEncoder().encode(pending)))
        try context.save()
        let reopened = manager(try LibraryStore(folder: folder).database)
        #expect(reopened.items.map(\.chapter.url) == ["/retry", "/done", "/pending"])
        guard reopened.items.count == 3, case .failed = reopened.items[0].state,
              case .complete = reopened.items[1].state, case .queued = reopened.items[2].state else {
            Issue.record("Unexpected restored states")
            return
        }
        #expect(reopened.offlineBackend(series: series, chapter: reopened.items[1].chapter) != nil)
        reopened.start()
        while let worker = reopened.worker { await worker.value }
        #expect(await images.requests == ["/retry", "/done", "/pending"])
        reopened.retry(reopened.items[0])
        while let worker = reopened.worker { await worker.value }
        #expect(await images.requests == ["/retry", "/done", "/pending", "/retry"])
        #expect(reopened.offlineBackend(series: series, chapter: reopened.items[0].chapter) != nil)
    }

    @Test func singleDownloadedChapterStillLoadsNeighbours() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = manager(try LibraryStore(folder: folder).database)
        enqueue("/saved", in: queue)
        await queue.worker?.value
        let library = try LibraryStore(folder: folder)
        let route = try #require(library.downloads.items.first?.readerRoute)
        let rows = [ChapterRow(position: 0, chapter: Chapter(url: "/new", name: "New")),
                    ChapterRow(position: 1, chapter: route.row.chapter)]
        let reader = ReaderModel(route: route, backend: { [images] in
            ReaderBackend(pages: { _, _ in
                Issue.record("Downloaded chapter requested remote pages")
                return []
            }, images: images, chapters: { rows })
        }, store: library)
        defer { reader.close() }
        reader.start()
        let deadline = ContinuousClock.now + .seconds(5)
        while (!reader.hasNext || reader.pageCount == 0) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(reader.neighbour(.next)?.chapter.url == "/new")
        #expect(reader.pageCount == 1)
    }

    @Test func discardingASeriesRemovesOnlyItsDownloadsIncludingRunningWork() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryStore(folder: folder).database
        let queue = manager(database)
        let other = SeriesRoute(source: series.source, manga: Manga(url: "/other", title: "Other"),
                                package: series.package)
        queue.enqueue(series: other, title: "Other", chapter: Chapter(url: "/kept", name: "Kept"))
        while let worker = queue.worker { await worker.value }
        let kept = try #require(queue.items.first)
        #expect(StorageUsage.size(of: kept.files.folder) > 0)

        enqueue("/done", in: queue)
        while let worker = queue.worker { await worker.value }
        enqueue("/blocked", in: queue)
        enqueue("/waiting", in: queue)
        for await _ in images.started.stream { break }
        let removed = queue.items(series: series)
        #expect(removed.map(\.chapter.url) == ["/done", "/blocked", "/waiting"])

        queue.discardAll(series: series)
        await images.finish()
        while let worker = queue.worker { await worker.value }

        #expect(queue.items.map(\.chapter.url) == ["/kept"])
        #expect(removed.allSatisfy { !FileManager.default.fileExists(atPath: $0.files.folder.path) })
        #expect(FileManager.default.fileExists(atPath: kept.files.folder.path))
        #expect(await !images.requests.contains("/waiting"))
        #expect(manager(database).items.map(\.chapter.url) == ["/kept"])

        queue.discardAll()
        #expect(queue.items.isEmpty)
        #expect(manager(database).items.isEmpty)
        #expect(StorageUsage.size(of: queue.root) == 0)
    }

    // MARK: Automatic downloads

    private let wifi = DownloadManager.Conditions(isOnline: true, isMetered: false, isAppOpen: true)
    private let cellular = DownloadManager.Conditions(isOnline: true, isMetered: true, isAppOpen: true)

    private func finish(_ queue: DownloadManager) async {
        while let worker = queue.worker { await worker.value }
    }

    @Test func automaticDownloadsWaitForWiFiWithoutBlockingManualOnes() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryStore(folder: folder).database
        let queue = manager(database)
        queue.enqueue(series: series, title: "Fixture", chapter: Chapter(url: "/auto", name: "Auto"), automatic: true)
        enqueue("/manual", in: queue)
        await finish(queue)
        #expect(await images.requests == ["/manual"])

        queue.conditions = cellular
        await finish(queue)
        #expect(await images.requests == ["/manual"])
        #expect(queue.isHeld(queue.items[0]) && queue.waitsForWiFi)

        // The choice to wait survives a relaunch, and Wi-Fi starts the download.
        let reopened = manager(database)
        reopened.conditions = cellular
        #expect(reopened.worker == nil)
        reopened.conditions = wifi
        await finish(reopened)
        #expect(await images.requests == ["/manual", "/auto"])
    }

    @Test func downloadNowRunsAHeldDownloadOnCellular() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = manager(try LibraryStore(folder: folder).database)
        queue.conditions = cellular
        queue.enqueue(series: series, title: "Fixture", chapter: Chapter(url: "/auto", name: "Auto"), automatic: true)
        #expect(queue.worker == nil)
        queue.downloadNow(queue.items[0])
        await finish(queue)
        #expect(await images.requests == ["/auto"])
    }

    @Test func losingWiFiRequeuesARunningAutomaticDownload() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = manager(try LibraryStore(folder: folder).database)
        queue.conditions = wifi
        queue.enqueue(series: series, title: "Fixture", chapter: Chapter(url: "/blocked", name: "Blocked"),
                      automatic: true)
        var starts = images.started.stream.makeAsyncIterator()
        await starts.next()
        queue.conditions = cellular
        await images.finish()
        await finish(queue)
        let item = try #require(queue.items.first)
        #expect(queue.isHeld(item))
        #expect(!FileManager.default.fileExists(atPath: item.files.folder.path))

        queue.conditions = wifi
        await starts.next()
        await images.finish()
        await finish(queue)
        #expect(await images.requests == ["/blocked", "/blocked"])
        guard case .complete = item.state else {
            Issue.record("The requeued download did not finish")
            return
        }
    }

    private func details(_ urls: [String]) -> SeriesDetails {
        SeriesDetails(initial: series.manga, update: MangaUpdate(
            manga: series.manga, chapters: urls.map { Chapter(url: $0, name: $0) }))
    }

    @Test(arguments: [true, false])
    func updatesQueueOnlyNewUnreadChaptersInReadingOrder(enabled: Bool) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder) { DownloadSettings(downloadNew: enabled) }
        let entry = try LibraryEntry(route: series, details: details([]), chaptersLoaded: false)
        library.write { $0.insert(entry) }

        // The first list is the baseline, however long.
        _ = library.applySeriesUpdate(entry: entry, route: series, details: details(["/2", "/1"]))
        #expect(library.downloads.items.isEmpty)

        library.setRead(true, sourceID: "test", seriesURL: "/series", chapterURLs: ["/4"])
        _ = library.applySeriesUpdate(entry: entry, route: series, details: details(["/5", "/4", "/3", "/2", "/1"]))
        #expect(library.downloads.items.map(\.chapter.url) == (enabled ? ["/3", "/5"] : []))
        #expect(library.downloads.items.allSatisfy { $0.record.automatic })

        // A download the user removed does not come back with the next update.
        library.downloads.discardAll()
        _ = library.applySeriesUpdate(entry: entry, route: series, details: details(["/5", "/4", "/3", "/2", "/1"]))
        #expect(library.downloads.items.isEmpty)
    }

    // MARK: Delete After Reading

    @Test(arguments: [(true, false, true), (true, true, true), (false, false, true), (true, false, false)])
    func finishedChapterIsDeletedOnlyWhenChosenAndNotBookmarked(enabled: Bool, bookmarked: Bool,
                                                                lastPageShown: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = manager(try LibraryStore(folder: folder).database)
        enqueue("/1", in: queue)
        enqueue("/2", in: queue)
        await finish(queue)
        let library = try LibraryStore(folder: folder) { DownloadSettings(deleteFinished: enabled) }
        if bookmarked { library.toggleBookmark(sourceID: "test", seriesURL: "/series", chapterURL: "/1") }
        // Sources list the newest first.
        let rows = [ChapterRow(position: 0, chapter: Chapter(url: "/2", name: "2")),
                    ChapterRow(position: 1, chapter: Chapter(url: "/1", name: "1"))]
        let route = ReaderRoute(source: series.source, seriesTitle: "Fixture", row: rows[1], chapters: rows, series: series)
        let reader = ReaderModel(route: route, backend: { throw URLError(.notConnectedToInternet) }, store: library)
        reader.start()
        try await waitUntilReading(reader)
        // Skipping ahead marks the chapter read, but keeps a download whose last page was not shown.
        if lastPageShown { reader.pageDisplayed(0) }
        reader.open(.next)
        let deleted = enabled && !bookmarked && lastPageShown
        #expect(library.downloads.items.map(\.chapter.url) == (deleted ? ["/2"] : ["/1", "/2"]))
        #expect(library.chapterProgress(sourceID: "test", seriesURL: "/series", chapterURL: "/1")?.isRead == true)

        // Leaving the next chapter without reaching its end keeps it.
        try await waitUntilReading(reader)
        reader.close()
        #expect(library.downloads.items.contains { $0.chapter.url == "/2" })
    }

    private func waitUntilReading(_ reader: ReaderModel) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while reader.phase != .reading && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(reader.phase == .reading)
    }
}
