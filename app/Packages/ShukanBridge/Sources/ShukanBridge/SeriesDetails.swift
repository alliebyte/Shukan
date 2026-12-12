// SPDX-License-Identifier: MPL-2.0

import Foundation

/// What the series screen shows, built from the `Manga` a list row carried and, once it
/// arrives, the `source.mangaUpdate` answer.
///
/// Nothing is invented: a blank or missing field is `nil` (or empty) so the screen leaves it
/// out instead of showing filler. The host already fills a blank `url`, `title` or
/// `thumbnailUrl` from the series it was given (docs/bridge-contract.md section 5); the same
/// fallback is applied here as well, so the screen never loses the title or cover it opened
/// with. Chapters keep the extension's order and text exactly; nothing is sorted, merged or
/// renumbered.
public struct SeriesDetails: Hashable, Sendable {
    public let title: String
    public let thumbnailUrl: String?
    public let author: String?
    public let artist: String?
    /// `nil` when the extension does not know it.
    public let status: MangaStatus?
    public let updateStrategy: UpdateStrategy
    public let genres: [String]
    public let description: String?
    public let chapters: [ChapterRow]

    /// Before the details arrive: only what the list row had.
    public init(initial manga: Manga) {
        self.init(manga: manga, fallback: manga, chapters: [])
    }

    /// After `source.mangaUpdate`: its answer, falling back to the list row for a blank title
    /// or cover.
    public init(initial: Manga, update: MangaUpdate) {
        self.init(manga: update.manga, fallback: initial, chapters: update.chapters)
    }

    private init(manga: Manga, fallback: Manga, chapters: [Chapter]) {
        title = Self.text(manga.title) ?? Self.text(fallback.title) ?? ""
        thumbnailUrl = Self.text(manga.thumbnailUrl) ?? Self.text(fallback.thumbnailUrl)
        author = Self.text(manga.author)
        artist = Self.text(manga.artist)
        status = manga.status == .unknown ? nil : manga.status
        updateStrategy = manga.updateStrategy
        genres = manga.genres.compactMap(Self.text)
        description = Self.text(manga.description)
        self.chapters = chapters.enumerated().map { ChapterRow(position: $0.offset, chapter: $0.element) }
    }

    /// The artist only when it says something the author line does not.
    public var distinctArtist: String? {
        guard let artist, artist != author else { return nil }
        return artist
    }

    /// Trimmed text, or `nil` when there is none.
    static func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// One chapter as the list shows it. `position` is its place in the extension's list and is the
/// row's identity, because a source may list two chapters with the same `url`.
public struct ChapterRow: Hashable, Sendable, Identifiable {
    public let position: Int
    /// The full value, unchanged (memo included), for later screens.
    public let chapter: Chapter

    public init(position: Int, chapter: Chapter) {
        self.position = position
        self.chapter = chapter
    }

    public var id: Int { position }

    /// The extension's chapter name, or `nil` when it sent a blank one.
    public var name: String? { SeriesDetails.text(chapter.name) }
    /// The number the extension gave, or `nil` when it does not know (`-1` or below).
    public var number: Double? { chapter.chapterNumber >= 0 ? chapter.chapterNumber : nil }
    public var scanlator: String? { SeriesDetails.text(chapter.scanlator) }
    /// The upload date, or `nil` when the extension sent none (`0`) or a nonsensical one.
    public var uploaded: Date? {
        chapter.dateUpload > 0 ? Date(timeIntervalSince1970: Double(chapter.dateUpload) / 1000) : nil
    }
}
