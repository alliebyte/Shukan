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
}
