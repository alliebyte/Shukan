// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

@Suite("Paging a source list")
struct MangaPagingTests {
    private func manga(_ url: String) -> Manga { Manga(url: url, title: url) }

    @Test("repeated rows are kept once, in first-seen order, with their full values")
    func dedupes() {
        var paging = MangaPaging()
        let first = Manga(url: "/a", title: "A", author: "Someone", genres: ["Action"], memo: .object(["k": .int(1)]))
        #expect(paging.append(MangaPage(mangas: [first, manga("/b"), manga("/a")], hasNextPage: true)) == 2)
        #expect(paging.append(MangaPage(mangas: [manga("/b"), manga("/c")], hasNextPage: true)) == 1)
        #expect(paging.mangas.map(\.url) == ["/a", "/b", "/c"])
        #expect(paging.mangas.first == first)
        #expect(paging.nextPage == 3)
        #expect(paging.hasNextPage)
    }

    @Test("the last page and an empty page both end the list")
    func ends() {
        var paging = MangaPaging()
        paging.append(MangaPage(mangas: [manga("/a")], hasNextPage: false))
        #expect(!paging.hasNextPage)
        var empty = MangaPaging()
        empty.append(MangaPage(mangas: [], hasNextPage: true))
        #expect(!empty.hasNextPage)
        #expect(empty.mangas.isEmpty)
    }

    @Test("a duplicate-only page is followed, and a later new row is still reached")
    func duplicatePage() {
        var paging = MangaPaging()
        paging.append(MangaPage(mangas: [manga("/a"), manga("/b")], hasNextPage: true))
        #expect(paging.append(MangaPage(mangas: [manga("/a"), manga("/b")], hasNextPage: true)) == 0)
        #expect(paging.consecutiveDuplicatePages == 1)
        #expect(paging.canContinueAutomatically)
        #expect(paging.append(MangaPage(mangas: [manga("/c")], hasNextPage: false)) == 1)
        #expect(paging.mangas.map(\.url) == ["/a", "/b", "/c"])
        #expect(paging.consecutiveDuplicatePages == 0)
    }

    @Test("automatic following stops after the bounded number of duplicate pages")
    func duplicateCap() {
        var paging = MangaPaging()
        paging.append(MangaPage(mangas: [manga("/a")], hasNextPage: true))
        for _ in 0..<MangaPaging.automaticDuplicateLimit {
            paging.append(MangaPage(mangas: [manga("/a")], hasNextPage: true))
        }
        #expect(paging.hasNextPage)
        #expect(!paging.canContinueAutomatically)
    }

    @Test("reset asks for the first page again")
    func resets() {
        var paging = MangaPaging()
        paging.append(MangaPage(mangas: [manga("/a")], hasNextPage: false))
        paging.reset()
        #expect(paging.mangas.isEmpty && paging.nextPage == 1 && paging.hasNextPage)
        #expect(paging.append(MangaPage(mangas: [manga("/a")], hasNextPage: false)) == 1)
    }
}
