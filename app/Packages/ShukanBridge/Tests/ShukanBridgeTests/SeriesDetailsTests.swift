// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

@Suite("What the series screen shows")
struct SeriesDetailsTests {
    private let initial = Manga(url: "/series/a", title: "Listed Title", thumbnailUrl: "https://example.org/list.jpg",
                                memo: .object(["token": .string("t-a")]))

    @Test("before the answer, only the list row's title and cover, nothing invented")
    func initialOnly() {
        let details = SeriesDetails(initial: initial)
        #expect(details.title == "Listed Title")
        #expect(details.thumbnailUrl == "https://example.org/list.jpg")
        #expect(details.author == nil && details.artist == nil && details.description == nil)
        #expect(details.status == nil)
        #expect(details.genres.isEmpty && details.chapters.isEmpty)
    }

    @Test("the answer's details replace the row's, and blank title or cover fall back to the row")
    func updateWins() {
        var answered = Manga(url: "/series/a", title: "Full Title", thumbnailUrl: "https://example.org/big.jpg",
                             artist: "Drawer", author: "Writer", description: "  About it.\n",
                             genres: ["Action", " ", "Drama "], status: .ongoing)
        var details = SeriesDetails(initial: initial, update: MangaUpdate(manga: answered, chapters: []))
        #expect(details.title == "Full Title")
        #expect(details.thumbnailUrl == "https://example.org/big.jpg")
        #expect(details.author == "Writer" && details.distinctArtist == "Drawer")
        #expect(details.description == "About it.")
        #expect(details.genres == ["Action", "Drama"])
        #expect(details.status == .ongoing)

        answered.title = "  "
        answered.thumbnailUrl = ""
        details = SeriesDetails(initial: initial, update: MangaUpdate(manga: answered, chapters: []))
        #expect(details.title == "Listed Title")
        #expect(details.thumbnailUrl == "https://example.org/list.jpg")
    }

    @Test("blank or unknown fields are left out, and an artist equal to the author is shown once")
    func blanks() {
        let answered = Manga(url: "/series/a", title: "T", artist: "Same", author: "Same", description: " ",
                             genres: [""], status: .unknown)
        let details = SeriesDetails(initial: initial, update: MangaUpdate(manga: answered, chapters: []))
        #expect(details.description == nil)
        #expect(details.genres.isEmpty)
        #expect(details.status == nil)
        #expect(details.author == "Same" && details.distinctArtist == nil)
    }

    @Test("chapters keep the extension's order, text and full values, repeats included")
    func chapters() {
        let chapters = [
            Chapter(url: "/c/3", name: "Third: the end", chapterNumber: 3, scanlator: "Group", dateUpload: 1_760_000_000_000,
                    memo: .object(["k": .int(3)])),
            Chapter(url: "/c/1", name: "  ", chapterNumber: -1, scanlator: " ", dateUpload: 0),
            Chapter(url: "/c/3", name: "Third again", chapterNumber: 3),
        ]
        let details = SeriesDetails(initial: initial, update: MangaUpdate(manga: initial, chapters: chapters))
        #expect(details.chapters.map(\.chapter) == chapters)
        #expect(details.chapters.map(\.id) == [0, 1, 2])
        #expect(details.chapters[0].name == "Third: the end")
        #expect(details.chapters[0].scanlator == "Group")
        #expect(details.chapters[0].number == 3)
        #expect(details.chapters[0].uploaded == Date(timeIntervalSince1970: 1_760_000_000))
        #expect(details.chapters[1].name == nil && details.chapters[1].number == nil)
        #expect(details.chapters[1].scanlator == nil && details.chapters[1].uploaded == nil)
    }
}
