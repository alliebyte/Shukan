// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Builds one browsable list from successive `MangaPage` answers.
///
/// Search results can repeat a series (one row per matching chapter on some sites), and a
/// page can repeat a row of the page before it, so rows are kept once, by `url`, in the order
/// they first arrived (docs/bridge-contract.md section 5, "Details of `source.search`"). The
/// full `Manga` values are kept, so a later screen can open a series without asking again.
/// A page with no rows ends the list even when the host says there is a next page, so a
/// misbehaving extension cannot make the app ask for pages for ever.
public struct MangaPaging: Hashable, Sendable {
    public private(set) var mangas: [Manga] = []
    private var seen: Set<String> = []
    /// The page the next request should ask for (the first page is 1).
    public private(set) var nextPage = 1
    public private(set) var hasNextPage = true
    /// Pages in a row that brought no new row. A list whose visible last row is a repeat
    /// never scrolls further, so callers fetch on for a bounded number of these pages and
    /// then hand the choice to the user instead of asking for pages for ever.
    public private(set) var consecutiveDuplicatePages = 0

    /// How many duplicate-only pages a caller follows on its own before stopping.
    public static let automaticDuplicateLimit = 3

    public init() {}

    /// Whether one more page should be fetched without waiting for the user.
    public var canContinueAutomatically: Bool {
        hasNextPage && consecutiveDuplicatePages < Self.automaticDuplicateLimit
    }

    /// Adds one page and returns how many rows were new.
    @discardableResult
    public mutating func append(_ page: MangaPage) -> Int {
        var added = 0
        for manga in page.mangas where seen.insert(manga.url).inserted {
            mangas.append(manga)
            added += 1
        }
        nextPage += 1
        hasNextPage = page.hasNextPage && !page.mangas.isEmpty
        consecutiveDuplicatePages = added == 0 && !page.mangas.isEmpty ? consecutiveDuplicatePages + 1 : 0
        return added
    }

    public mutating func reset() {
        mangas = []
        seen = []
        nextPage = 1
        hasNextPage = true
        consecutiveDuplicatePages = 0
    }
}
