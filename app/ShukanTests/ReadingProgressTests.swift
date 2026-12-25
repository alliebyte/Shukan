// SPDX-License-Identifier: MPL-2.0

import Foundation
import Observation
import ShukanBridge
import SwiftData
import Synchronization
import Testing
@testable import Shukan

@MainActor struct ReadingProgressTests {
    private let folder = URL.temporaryDirectory.appending(path: "ReadingProgressTests-\(UUID().uuidString)")
    private let source = SourceInfo(id: SourceID("test"), name: "Test", lang: "en", supportsLatest: false,
                                    baseUrl: nil, isConfigurable: false)
    private let key = LibraryStore.SeriesKey(sourceID: "test", seriesURL: "/series")

    private func read(_ library: LibraryStore, page: Int, of url: String = "/1") {
        let route = SeriesRoute(source: source, manga: Manga(url: "/series", title: "Series"), package: "example")
        #expect(library.recordReadingProgress(route: route, seriesTitle: "Series", cover: nil,
                                              chapter: ChapterRow(position: 0, chapter: Chapter(url: url, name: "One")),
                                              pageIndex: page, pageCount: 10))
    }

    @Test func staysEqualToTheStoreThroughEveryKindOfWrite() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        read(library, page: 2)
        let series = library.progress.series(key)
        func expectCurrent(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(series.chapters == ReadingProgress(database: library.database).series(key).chapters,
                    sourceLocation: sourceLocation)
            #expect(series.chapters.count == count, sourceLocation: sourceLocation)
        }
        expectCurrent(1)
        read(library, page: 5)
        #expect(series.chapters["/1"]?.lastPage == 5)
        read(library, page: 9)
        #expect(series.chapters["/1"]?.isRead == true)
        library.toggleBookmark(sourceID: "test", seriesURL: "/series", chapterURL: "/2")
        expectCurrent(2)
        library.setRead(true, sourceID: "test", seriesURL: "/series", chapterURLs: ["/1", "/2", "/3"])
        expectCurrent(3)
        library.setRead(false, sourceID: "test", seriesURL: "/series", chapterURLs: ["/1", "/2", "/3"])
        #expect(series.chapters["/2"]?.isBookmarked == true)
        library.toggleBookmark(sourceID: "test", seriesURL: "/series", chapterURL: "/2")
        expectCurrent(0)
        // The same address at another source is another series.
        library.setRead(true, sourceID: "other", seriesURL: "/series", chapterURLs: ["/1"])
        expectCurrent(0)
    }

    @Test func pageTurnsLeaveViewsOfReadMarksAlone() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        read(library, page: 2)
        let series = library.progress.series(key)
        let changes = Mutex<[String]>([])
        withObservationTracking { _ = series.marked } onChange: { changes.withLock { $0.append("marked") } }
        withObservationTracking { _ = series.chapters } onChange: { changes.withLock { $0.append("chapters") } }
        read(library, page: 3)
        #expect(changes.withLock { $0 } == ["chapters"])
        read(library, page: 9)
        #expect(changes.withLock { $0 } == ["chapters", "marked"])
    }
}
