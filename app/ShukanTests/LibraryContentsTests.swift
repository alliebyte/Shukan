// SPDX-License-Identifier: MPL-2.0

import Foundation
import ShukanBridge
import SwiftData
import Testing
@testable import Shukan

@MainActor struct LibraryContentsTests {
    private let folder = URL.temporaryDirectory.appending(path: "LibraryContentsTests-\(UUID().uuidString)")

    private func route(_ name: String) -> SeriesRoute {
        SeriesRoute(source: SourceInfo(id: SourceID("test"), name: "Test", lang: "en", supportsLatest: false,
                                       baseUrl: nil, isConfigurable: false),
                    manga: Manga(url: "/\(name)", title: name), package: "example")
    }

    private func add(_ name: String, chapters: [String]? = nil, to library: LibraryStore) throws -> LibraryEntry {
        let entry = try LibraryEntry(route: route(name), details: SeriesDetails(initial: route(name).manga),
                                     chaptersLoaded: chapters != nil, chapterURLs: chapters)
        #expect(library.write { $0.insert(entry) })
        return entry
    }

    private func read(_ name: String, in library: LibraryStore) {
        #expect(library.recordReadingProgress(route: route(name), seriesTitle: name, cover: nil,
                                              chapter: ChapterRow(position: 0, chapter: Chapter(url: "/1", name: "One")),
                                              pageIndex: 1, pageCount: 10))
    }

    /// Compares every list with one read from the database now.
    private func expectCurrent(_ library: LibraryStore, sourceLocation: SourceLocation = #_sourceLocation) {
        let contents = library.contents, fresh = LibraryContents(context: library.database.mainContext)
        #expect(contents.items == fresh.items, sourceLocation: sourceLocation)
        #expect(contents.categories.map(\.uuid) == fresh.categories.map(\.uuid), sourceLocation: sourceLocation)
        #expect(Set(contents.memberships.map(\.persistentModelID)) == Set(fresh.memberships.map(\.persistentModelID)),
                sourceLocation: sourceLocation)
        #expect(contents.lastRead == fresh.lastRead, sourceLocation: sourceLocation)
        for item in fresh.items {
            #expect(contents.entry(item.id) === item.entry, sourceLocation: sourceLocation)
            #expect(contents.knownChapters(of: item) == fresh.knownChapters(of: item), sourceLocation: sourceLocation)
            #expect(contents.details(of: item) == fresh.details(of: item), sourceLocation: sourceLocation)
        }
    }

    @Test func staysEqualToTheStoreThroughEveryKindOfWrite() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        expectCurrent(library)
        let first = try add("first", to: library)
        expectCurrent(library)
        let second = try add("second", chapters: ["/1"], to: library)
        #expect(library.contents.entries.map(\.title) == ["second", "first"])
        expectCurrent(library)

        library.write { _ in first.title = "renamed"; first.chapterURLsData = try JSONEncoder().encode(["/1", "/2"]) }
        #expect(library.contents.items.last?.title == "renamed")
        #expect(library.contents.knownChapters(of: library.contents.items[1]) == ["/1", "/2"])
        expectCurrent(library)

        var manga = route("first").manga
        manga.author = "Someone"
        library.write { _ in try first.update(SeriesDetails(initial: manga), chaptersLoaded: false) }
        #expect(library.contents.details(of: library.contents.items[1]).author == "Someone")
        expectCurrent(library)

        let categories = ["A", "B"].map(LibraryCategory.init)
        library.write { context in categories.forEach(context.insert) }
        library.write { $0.insert(CategoryMembership(entry: first, category: categories[0])) }
        expectCurrent(library)
        library.write { _ in categories[0].position = 1 }
        #expect(library.contents.categories.map(\.name) == ["B", "A"])

        read("first", in: library)
        read("second", in: library)
        read("first", in: library)
        #expect(library.contents.lastRead.max { $0.value < $1.value }?.key == first.seriesKey)
        expectCurrent(library)

        library.remove(first)
        #expect(library.contents.entries.map(\.uuid) == [second.uuid])
        #expect(library.contents.memberships.isEmpty)
        library.clearHistory()
        #expect(library.contents.lastRead.isEmpty)
        expectCurrent(library)
    }

    @Test func aFailedWriteChangesNothing() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        let entry = try add("first", to: library)
        #expect(!library.write { context in
            entry.title = "lost"
            context.insert(LibraryCategory(name: "lost"))
            throw CancellationError()
        })
        #expect(library.contents.items.map(\.title) == ["first"])
        #expect(library.contents.categories.isEmpty)
        expectCurrent(library)
    }

    @Test func updateChecksReadWhatTheirRulesAskFor() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        _ = try add("started", chapters: ["/1", "/2"], to: library)
        read("started", in: library)
        let once = try add("once", chapters: ["/1"], to: library)
        library.write { _ in once.updateStrategy = UpdateStrategy.onlyFetchOnce.rawValue }
        for settings in [SmartUpdateSettings(skipNotStarted: true), SmartUpdateSettings(skipWithUnread: true)] {
            let found = library.updateCandidates(for: settings).map(\.candidate)
            #expect(found.map(\.title) == ["once", "started"])
            #expect(found.map(\.isStarted) == [false, true])
            #expect(found.allSatisfy { $0.hasUnreadChapters && $0.hasKnownChapters })
        }
        #expect(library.updateCandidates(for: SmartUpdateSettings()).first?.candidate.hasKnownChapters == true)
    }
}
