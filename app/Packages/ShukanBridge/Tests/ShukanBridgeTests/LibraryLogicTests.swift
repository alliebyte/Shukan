// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

@Suite("M12 chapter progress and M13 library organization")
struct LibraryLogicTests {
    // MARK: - ChapterProgress

    @Test("resumePage starts at 0 when no resume page is saved, and resumes mid-reread")
    func resumePageDefaults() {
        #expect(ChapterProgress.resumePage(for: nil, pageCount: 10, startAtEnd: false) == 0)
        #expect(ChapterProgress.resumePage(for: ChapterProgress(isRead: true, lastPage: 0, pageCount: 10),
                                           pageCount: 10, startAtEnd: false) == 0)
        #expect(ChapterProgress.resumePage(for: ChapterProgress(isRead: true, lastPage: 5, pageCount: 10),
                                           pageCount: 10, startAtEnd: false) == 5)
        #expect(ChapterProgress.resumePage(for: ChapterProgress(isRead: false, lastPage: 0, pageCount: 10),
                                           pageCount: 10, startAtEnd: false) == 0)
    }

    @Test("resumePage restores saved page and clamps to pageCount")
    func resumePageRestoresAndClamps() {
        let mid = ChapterProgress(isRead: false, lastPage: 4, pageCount: 10)
        #expect(ChapterProgress.resumePage(for: mid, pageCount: 10, startAtEnd: false) == 4)
        #expect(ChapterProgress.resumePage(for: mid, pageCount: 3, startAtEnd: false) == 2)
    }

    @Test("resumePage honours startAtEnd over saved progress")
    func resumePageStartAtEnd() {
        let mid = ChapterProgress(isRead: false, lastPage: 2, pageCount: 10)
        #expect(ChapterProgress.resumePage(for: mid, pageCount: 10, startAtEnd: true) == 9)
        #expect(ChapterProgress.resumePage(for: nil, pageCount: 1, startAtEnd: true) == 0)
    }

    @Test("recording progress tracks mid-chapter pages and marks read at last page")
    func recordingProgress() {
        let first = ChapterProgress.recording(pageIndex: 0, pageCount: 5, existing: nil)
        #expect(!first.isRead)
        #expect(first.hasStarted)
        #expect(!first.isDefault)
        #expect(first.lastPage == 0)
        #expect(first.pageCount == 5)

        let mid = ChapterProgress.recording(pageIndex: 3, pageCount: 5,
                                            existing: ChapterProgress(isBookmarked: true))
        #expect(!mid.isRead)
        #expect(mid.isInProgress)
        #expect(mid.hasStarted)
        #expect(mid.isBookmarked)
        #expect(mid.lastPage == 3)

        let end = ChapterProgress.recording(pageIndex: 4, pageCount: 5, existing: mid)
        #expect(end.isRead)
        #expect(!end.isInProgress)
        #expect(end.isBookmarked)
        #expect(end.lastPage == 0)

        // Stopping partway through rereading a completed chapter keeps isRead and saves the resume page.
        let reread = ChapterProgress.recording(pageIndex: 2, pageCount: 5, existing: end)
        #expect(reread.isRead)
        #expect(reread.isInProgress)
        #expect(reread.isBookmarked)
        #expect(reread.lastPage == 2)

        // Finishing the reread clears the resume page again.
        let rereadEnd = ChapterProgress.recording(pageIndex: 4, pageCount: 5, existing: reread)
        #expect(rereadEnd.isRead)
        #expect(!rereadEnd.isInProgress)
        #expect(rereadEnd.lastPage == 0)

        // A 1-page chapter is read immediately upon viewing page 0.
        let onePage = ChapterProgress.recording(pageIndex: 0, pageCount: 1, existing: nil)
        #expect(onePage.isRead)
    }

    @Test("ChapterFilter matches all, unread, and bookmarked chapters")
    func chapterFilters() {
        let unread = ChapterProgress(isRead: false, isBookmarked: false)
        let read = ChapterProgress(isRead: true, isBookmarked: false)
        let bookmarkedRead = ChapterProgress(isRead: true, isBookmarked: true)
        let bookmarkedUnread = ChapterProgress(isRead: false, isBookmarked: true)

        #expect(ChapterFilter.all.matches(nil))
        #expect(ChapterFilter.all.matches(read))
        #expect(ChapterFilter.unread.matches(nil))
        #expect(ChapterFilter.unread.matches(unread))
        #expect(!ChapterFilter.unread.matches(read))
        #expect(!ChapterFilter.unread.matches(bookmarkedRead))
        #expect(ChapterFilter.unread.matches(bookmarkedUnread))
        #expect(!ChapterFilter.bookmarked.matches(nil))
        #expect(!ChapterFilter.bookmarked.matches(unread))
        #expect(ChapterFilter.bookmarked.matches(bookmarkedRead))
        #expect(ChapterFilter.bookmarked.matches(bookmarkedUnread))
    }

    @Test("ChapterBatch.previousChapterURLs returns older chapters below the row")
    func previousChapterURLs() {
        let rows = [
            ChapterRow(position: 0, chapter: Chapter(url: "/c/3", name: "Ch 3")),
            ChapterRow(position: 1, chapter: Chapter(url: "/c/2", name: "Ch 2")),
            ChapterRow(position: 2, chapter: Chapter(url: "/c/1", name: "Ch 1")),
        ]
        #expect(ChapterBatch.previousChapterURLs(from: rows[0], in: rows) == ["/c/2", "/c/1"])
        #expect(ChapterBatch.previousChapterURLs(from: rows[1], in: rows) == ["/c/1"])
        #expect(ChapterBatch.previousChapterURLs(from: rows[2], in: rows) == [])
    }

    @Test("ChapterBatch.Previous agrees with previousChapterURLs for every row")
    func previousStates() {
        let rows = (0..<5).map { ChapterRow(position: $0, chapter: Chapter(url: "/c/\($0)", name: "")) }
        for read in 0..<32 {
            let progress = Dictionary(uniqueKeysWithValues: (0..<5).filter { read >> $0 & 1 == 1 }.map {
                ("/c/\($0)", ChapterProgress(isRead: true))
            })
            let previous = ChapterBatch.Previous(in: rows, progressByURL: progress)
            for row in rows + [ChapterRow(position: 9, chapter: rows[0].chapter)] {
                let urls = ChapterBatch.previousChapterURLs(from: row, in: rows)
                let state = previous.state(of: row)
                #expect(state.exist == !urls.isEmpty)
                #expect(state.areRead == (!urls.isEmpty && urls.allSatisfy { progress[$0]?.isRead == true }))
            }
        }
    }

    @Test("ChapterBatch.primaryAction picks Start, Continue, and Finished accurately")
    func primaryActionStates() {
        let ch3 = ChapterRow(position: 0, chapter: Chapter(url: "/c/3", name: "Ch 3"))
        let ch2 = ChapterRow(position: 1, chapter: Chapter(url: "/c/2", name: "Ch 2"))
        let ch1 = ChapterRow(position: 2, chapter: Chapter(url: "/c/1", name: "Ch 1"))
        let rows = [ch3, ch2, ch1]

        // Empty list
        #expect(ChapterBatch.primaryAction(in: [], progressByURL: [:]) == nil)

        // Never read -> Start Reading (oldest chapter, Ch 1)
        #expect(ChapterBatch.primaryAction(in: rows, progressByURL: [:]) == .start(ch1))

        // Ch 1 read -> Continue Reading (next chapter, Ch 2)
        #expect(ChapterBatch.primaryAction(in: rows, progressByURL: [
            "/c/1": ChapterProgress(isRead: true),
        ]) == .continueReading(ch2))

        // Ch 1 read, Ch 2 in progress -> Continue Reading (Ch 2)
        #expect(ChapterBatch.primaryAction(in: rows, progressByURL: [
            "/c/1": ChapterProgress(isRead: true),
            "/c/2": ChapterProgress(isRead: false, lastPage: 4, pageCount: 10),
        ]) == .continueReading(ch2))

        // Ch 2 read, Ch 1 & Ch 3 unread -> Continue Reading picks next chapter after newest read (Ch 3)
        #expect(ChapterBatch.primaryAction(in: rows, progressByURL: [
            "/c/2": ChapterProgress(isRead: true),
        ]) == .continueReading(ch3))

        // Ch 3 read, Ch 1 unread -> falls back to oldest unread (Ch 1)
        #expect(ChapterBatch.primaryAction(in: rows, progressByURL: [
            "/c/3": ChapterProgress(isRead: true),
        ]) == .continueReading(ch1))

        // All read -> Finished
        #expect(ChapterBatch.primaryAction(in: rows, progressByURL: [
            "/c/1": ChapterProgress(isRead: true),
            "/c/2": ChapterProgress(isRead: true),
            "/c/3": ChapterProgress(isRead: true),
        ]) == .finished)
    }

    // MARK: - LibraryOrganization

    private func sampleItems() -> (items: [LibraryItemDescriptor], catA: UUID, catB: UUID) {
        let catA = UUID()
        let catB = UUID()
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_100_000)
        let t3 = Date(timeIntervalSince1970: 1_700_200_000)

        let items = [
            LibraryItemDescriptor(
                id: UUID(),
                title: "Beta Chronicle",
                author: "K. Tanaka",
                genres: ["Action", "Sci-Fi"],
                sourceName: "Demo Source",
                status: .ongoing,
                added: t1,
                lastReadAt: t3,
                chapterCount: 10,
                readChapterCount: 3,
                hasStartedChapter: true,
                hasBookmarkedChapter: true,
                categoryIDs: [catA],
                categoryNames: ["Favorites"]
            ),
            LibraryItemDescriptor(
                id: UUID(),
                title: "Alpha Café",
                author: "M. Sato",
                artist: "R. Mori",
                genres: ["Slice of Life"],
                sourceName: "Other Source",
                status: .completed,
                added: t3,
                lastReadAt: t2,
                chapterCount: 5,
                readChapterCount: 5,
                hasStartedChapter: false,
                hasBookmarkedChapter: false,
                categoryIDs: [catB],
                categoryNames: ["Finished"]
            ),
            LibraryItemDescriptor(
                id: UUID(),
                title: "Gamma Tales",
                author: "A. Writer",
                genres: ["Fantasy"],
                sourceName: "Demo Source",
                status: .ongoing,
                added: t2,
                lastReadAt: nil,
                chapterCount: -1,
                readChapterCount: 0,
                hasStartedChapter: false,
                hasBookmarkedChapter: false,
                categoryIDs: [],
                categoryNames: []
            ),
        ]
        return (items, catA, catB)
    }

    @Test("LibraryOrganization filters by reading state, bookmarked, status, and category")
    func libraryFilters() {
        let (items, catA, catB) = sampleItems()

        #expect(LibraryOrganization.filter(items, with: LibraryFilterState()).count == 3)

        let unread = LibraryOrganization.filter(items, with: LibraryFilterState(readingState: .unread))
        #expect(unread.map(\.title) == ["Beta Chronicle", "Gamma Tales"])

        let started = LibraryOrganization.filter(items, with: LibraryFilterState(readingState: .started))
        #expect(started.map(\.title) == ["Beta Chronicle", "Alpha Café"])

        let completed = LibraryOrganization.filter(items, with: LibraryFilterState(readingState: .completed))
        #expect(completed.map(\.title) == ["Alpha Café"])

        let bookmarked = LibraryOrganization.filter(items, with: LibraryFilterState(bookmarkedOnly: true))
        #expect(bookmarked.map(\.title) == ["Beta Chronicle"])

        let ongoing = LibraryOrganization.filter(items, with: LibraryFilterState(status: .ongoing))
        #expect(ongoing.map(\.title) == ["Beta Chronicle", "Gamma Tales"])

        let uncategorized = LibraryOrganization.filter(items, with: LibraryFilterState(category: .uncategorized))
        #expect(uncategorized.map(\.title) == ["Gamma Tales"])

        let inCatA = LibraryOrganization.filter(items, with: LibraryFilterState(category: .category(catA)))
        #expect(inCatA.map(\.title) == ["Beta Chronicle"])

        let combined = LibraryOrganization.filter(items, with: LibraryFilterState(
            readingState: .completed,
            status: .completed,
            category: .category(catB)
        ))
        #expect(combined.map(\.title) == ["Alpha Café"])
    }

    @Test("LibraryOrganization sorts by title, dateAdded, and lastRead")
    func librarySort() {
        let (items, _, _) = sampleItems()

        let byTitleAsc = LibraryOrganization.sort(items, by: .title, ascending: true)
        #expect(byTitleAsc.map(\.title) == ["Alpha Café", "Beta Chronicle", "Gamma Tales"])

        let byTitleDesc = LibraryOrganization.sort(items, by: .title, ascending: false)
        #expect(byTitleDesc.map(\.title) == ["Gamma Tales", "Beta Chronicle", "Alpha Café"])

        let byAddedDesc = LibraryOrganization.sort(items, by: .dateAdded, ascending: false)
        #expect(byAddedDesc.map(\.title) == ["Alpha Café", "Gamma Tales", "Beta Chronicle"])

        let byAddedAsc = LibraryOrganization.sort(items, by: .dateAdded, ascending: true)
        #expect(byAddedAsc.map(\.title) == ["Beta Chronicle", "Gamma Tales", "Alpha Café"])

        let byLastReadDesc = LibraryOrganization.sort(items, by: .lastRead, ascending: false)
        #expect(byLastReadDesc.map(\.title) == ["Beta Chronicle", "Alpha Café", "Gamma Tales"])

        let byLastReadAsc = LibraryOrganization.sort(items, by: .lastRead, ascending: true)
        #expect(byLastReadAsc.map(\.title) == ["Alpha Café", "Beta Chronicle", "Gamma Tales"])
    }

    @Test("LibraryOrganization searches across title, author, genre, source, and category with diacritic folding")
    func librarySearch() {
        let (items, _, _) = sampleItems()

        #expect(LibraryOrganization.search(items, query: "   ").isEmpty)
        #expect(LibraryOrganization.search(items, query: "cafe").map(\.title) == ["Alpha Café"])
        #expect(LibraryOrganization.search(items, query: "tanaka").map(\.title) == ["Beta Chronicle"])
        #expect(LibraryOrganization.search(items, query: "mori").map(\.title) == ["Alpha Café"])
        #expect(LibraryOrganization.search(items, query: "sci-fi").map(\.title) == ["Beta Chronicle"])
        #expect(LibraryOrganization.search(items, query: "favorites").map(\.title) == ["Beta Chronicle"])
        #expect(LibraryOrganization.search(items, query: "demo").map(\.title) == ["Beta Chronicle", "Gamma Tales"])
        #expect(LibraryOrganization.search(items, query: "beta action").map(\.title) == ["Beta Chronicle"])
        #expect(LibraryOrganization.search(items, query: "nonexistent").isEmpty)
    }
}
