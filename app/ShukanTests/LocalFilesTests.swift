// SPDX-License-Identifier: MPL-2.0

import Foundation
import ShukanBridge
import SwiftData
import Testing
@testable import Shukan

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LocalFilesTests {
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYGAAAAAEAAH2FzhVAAAAAElFTkSuQmCC")!

    /// A series folder with one chapter of `pages` images for each name.
    private func files(_ chapters: [String], pages: Int = 2) throws -> LocalLibrary {
        let root = folder.appending(path: "Files")
        for chapter in chapters {
            let path = root.appending(path: "Example/\(chapter)")
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            for page in 1...pages { try png.write(to: path.appending(path: "\(page).png")) }
        }
        return LocalLibrary { [root] }
    }

    @Test func savedLocalSeriesNeverNeedAnExtension() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        let service = try await library.extensions.libraryService(package: LocalFiles.package, source: LocalFiles.source.id)
        #expect(service is LocalSource)
        _ = try await library.extensions.libraryReaderBackend(package: LocalFiles.package, source: LocalFiles.source.id)
    }

    @Test func sourceServesSeriesChaptersPagesAndCovers() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try files(["Chapter 1", "Chapter 2"])
        let source = LocalSource(library: files)
        let id = LocalFiles.source.id
        let series = try #require(try await source.popular(id, page: 1).mangas.first)
        #expect(try await source.search(id, page: 1, query: "exam", filters: nil).mangas.count == 1)
        #expect(try await source.search(id, page: 1, query: "other", filters: nil).mangas.isEmpty)

        let update = try await source.mangaUpdate(id, manga: series, chapters: [], fetchDetails: true, fetchChapters: true)
        #expect(update.chapters.map(\.name) == ["Chapter 2", "Chapter 1"])
        let cover = await CoverCache.load(source: id, package: LocalFiles.package, urlString: series.thumbnailUrl) { source }
        #expect(cover != nil)

        let backend = LocalFiles.readerBackend(files, series: series)
        #expect(try await backend.chapters?().map(\.position) == [0, 1])
        let pages = try await backend.pages(id, update.chapters[0])
        #expect(pages.count == 2)
        let output = folder.appending(path: "pages/1.img")
        _ = try await backend.images.image(for: PageRef(source: id, chapterURL: update.chapters[0].url, page: pages[1]), saveTo: output)
        #expect(try Data(contentsOf: output) == png)
    }

    /// A library series with chapter 1 half read and chapter 2 finished.
    private func savedSeries(_ library: LibraryStore, _ files: LocalLibrary) async throws -> (LibraryEntry, [Chapter]) {
        let manga = try #require(await files.series().first)
        let route = LocalFiles.route(manga)
        let details = SeriesDetails(initial: manga, update: try await files.update(manga))
        let chapters = details.chapters.map(\.chapter)
        let entry = try LibraryEntry(route: route, details: details, chaptersLoaded: true, chapterURLs: chapters.map(\.url))
        #expect(library.write { context in
            context.insert(entry)
            for (url, progress) in [("Example/Chapter 1", ChapterProgress(lastPage: 1, pageCount: 2)),
                                    ("Example/Chapter 2", ChapterProgress(isRead: true))] {
                context.insert(ChapterState(sourceID: entry.sourceID, seriesURL: "Example", chapterURL: url, progress: progress))
            }
        })
        return (entry, chapters)
    }

    @Test func progressAndTheLibraryFollowRenamedFiles() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        let files = try files(["Chapter 1", "Chapter 2"])
        let (entry, _) = try await savedSeries(library, files)
        let source = LocalFiles.source.id.rawValue
        // A screen already showing the progress keeps being told about it.
        let shown = library.progress.series(.init(sourceID: source, seriesURL: "Example"))
        #expect(shown.chapters.count == 2)

        let series = try await files.rename(series: "Example", to: "Renamed")
        #expect(library.follow(series, from: "Example"))
        let chapter = try await files.rename(chapter: "Renamed/Chapter 1", series: "Renamed", to: "Opening")
        #expect(library.follow(chapter, from: "Renamed"))
        await library.refreshLocal(series: "Renamed", from: files)

        #expect(entry.seriesURL == "Renamed")
        #expect(entry.title == "Renamed")
        #expect(entry.route?.manga.url == "Renamed")
        #expect(entry.knownChapterURLs.map(Set.init) == ["Renamed/Opening", "Renamed/Chapter 2"])
        #expect(entry.cachedDetails?.chapters.map(\.chapter.name) == ["Opening", "Chapter 2"])
        #expect(library.contents.items.map(\.title) == ["Renamed"])
        let progress = library.progress.series(.init(sourceID: source, seriesURL: "Renamed")).chapters
        #expect(progress["Renamed/Opening"]?.lastPage == 1)
        #expect(progress["Renamed/Chapter 2"]?.isRead == true)
        #expect(shown.chapters.isEmpty)
        // Renaming is not a new chapter.
        #expect(try ModelContext(library.database).fetchCount(FetchDescriptor<UpdateEntry>()) == 0)
    }

    @Test func renamedFilesReplaceWhatWasLeftUnderTheirNewName() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        let files = try files(["Chapter 1", "Chapter 2"])
        _ = try await savedSeries(library, files)
        let source = LocalFiles.source.id.rawValue
        #expect(library.write { context in
            for (series, chapter) in [("Example", "Example/Opening"), ("Renamed", "Renamed/Opening"), ("Renamed", "Renamed/Chapter 2")] {
                let state = ChapterState(sourceID: source, seriesURL: series, chapterURL: chapter,
                                         progress: ChapterProgress(lastPage: 7, pageCount: 9))
                state.updatedAt = .now.addingTimeInterval(3600)
                context.insert(state)
            }
        })

        #expect(library.follow(try await files.rename(chapter: "Example/Chapter 1", series: "Example", to: "Opening"), from: "Example"))
        #expect(library.progress.series(.init(sourceID: source, seriesURL: "Example")).chapters["Example/Opening"]?.lastPage == 1)
        #expect(library.follow(try await files.rename(series: "Example", to: "Renamed"), from: "Example"))
        let progress = library.progress.series(.init(sourceID: source, seriesURL: "Renamed")).chapters
        #expect(progress["Renamed/Opening"]?.lastPage == 1)
        #expect(progress["Renamed/Chapter 2"]?.isRead == true)
        #expect(try ModelContext(library.database).fetchCount(FetchDescriptor<ChapterState>()) == 2)
    }

    @Test func aRenamedSeriesLeavesNoReadingDateUnderItsOldName() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        let files = try files(["Chapter 1"])
        let source = LocalFiles.source.id.rawValue
        let manga = try #require(await files.series().first)
        let chapter = try #require(try await files.update(manga).chapters.first)
        #expect(library.recordReadingProgress(route: LocalFiles.route(manga), seriesTitle: manga.title, cover: nil,
                                              chapter: ChapterRow(position: 0, chapter: chapter), pageIndex: 0, pageCount: 2))
        #expect(library.contents.lastRead.keys.map(\.seriesURL) == ["Example"])
        #expect(library.follow(try await files.rename(series: "Example", to: "Renamed"), from: "Example"))
        #expect(library.contents.lastRead.keys.map(\.seriesURL) == ["Renamed"])
        #expect(library.contents.lastRead.keys.allSatisfy { $0.sourceID == source })
    }

    @Test func anUnreadSeriesDoesNotTakeTheHistoryLeftUnderItsNewName() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        let files = try files(["Chapter 1"])
        _ = try await savedSeries(library, files)
        let gone = LocalFiles.route(Manga(url: "Renamed", title: "Renamed"))
        #expect(library.recordReadingProgress(route: gone, seriesTitle: "Renamed", cover: nil,
                                              chapter: ChapterRow(position: 0, chapter: Chapter(url: "Renamed/Gone", name: "Gone")),
                                              pageIndex: 0, pageCount: 2))
        #expect(library.follow(try await files.rename(series: "Example", to: "Renamed"), from: "Example"))
        #expect(library.contents.lastRead.isEmpty)
        #expect(try ModelContext(library.database).fetchCount(FetchDescriptor<ReadingHistoryEntry>()) == 0)
    }

    @Test func deletingFilesForgetsOnlyWhatWasDeleted() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder)
        let files = try files(["Chapter 1", "Chapter 2"])
        let (entry, _) = try await savedSeries(library, files)
        let key = LibraryStore.SeriesKey(sourceID: LocalFiles.source.id.rawValue, seriesURL: "Example")

        #expect(try await !files.delete(chapter: "Example/Chapter 1", series: "Example"))
        library.forgetLocal(chapter: "Example/Chapter 1", series: "Example")
        #expect(entry.knownChapterURLs == ["Example/Chapter 2"])
        #expect(Array(library.progress.series(key).chapters.keys) == ["Example/Chapter 2"])

        try await files.delete(series: "Example")
        #expect(library.forgetLocal(series: "Example").count == 1)
        #expect(library.contents.items.isEmpty)
        #expect(library.progress.series(key).chapters.isEmpty)
    }

    @Test func newFilesAreUpdatesButNotDownloads() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try LibraryStore(folder: folder) {
            var settings = DownloadSettings.current()
            settings.downloadNew = true
            return settings
        }
        let manga = try #require(await files(["Chapter 1"]).series().first)
        let route = LocalFiles.route(manga)
        func details(_ files: LocalLibrary) async throws -> SeriesDetails {
            SeriesDetails(initial: manga, update: try await files.update(manga))
        }
        let first = try await details(files(["Chapter 1"]))
        let entry = try LibraryEntry(route: route, details: first, chaptersLoaded: true, chapterURLs: first.chapters.map(\.chapter.url))
        #expect(library.write { $0.insert(entry) })

        guard case .saved(let added) = library.applySeriesUpdate(
            entry: entry, route: route, details: try await details(files(["Chapter 1", "Chapter 2"]))
        ) else { Issue.record("not saved"); return }
        #expect(added.map(\.item.chapterURL) == ["Example/Chapter 2"])
        #expect(library.downloads.items.isEmpty)
        // Always due: a file can be added at any time.
        #expect(library.updateCandidates(for: SmartUpdateSettings()).map(\.candidate.nextUpdate) == [nil])
    }

    @Test func endingAnImportRemovesOnlyItsOwnInboxCopies() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let inbox = folder.appending(path: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let sent = inbox.appending(path: "sent.cbz"), newer = inbox.appending(path: "newer.cbz")
        let elsewhere = folder.appending(path: "Inbox 2.cbz")
        for file in [sent, newer, elsewhere] { try png.write(to: file) }
        func names(_ url: URL) throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: url.path)) }

        await LocalFiles.discardInboxCopies([sent, elsewhere, inbox.appending(path: "../Inbox 2.cbz")], documents: folder)
        #expect(try names(inbox) == ["newer.cbz"])
        #expect(try names(folder) == ["Inbox", "Inbox 2.cbz"])
        await LocalFiles.discardInboxCopies([newer], documents: folder)
        #expect(try names(folder) == ["Inbox 2.cbz"])
    }

    @Test func aLaterRunRemovesTheCopiesOfAnImportThatNeverEnded() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: suite)
        }
        let inbox = folder.appending(path: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        func names() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: inbox.path)) }
        for name in ["left.cbz", "own.cbz"] { try png.write(to: inbox.appending(path: name)) }
        let first = InboxCopies(documents: folder, defaults: defaults)
        first.received(inbox.appending(path: "left.cbz"))
        await first.discard([])
        #expect(try names() == ["left.cbz", "own.cbz"])

        // The app was closed with the import still open; now it is opened with another file.
        let second = InboxCopies(documents: folder, defaults: defaults)
        try png.write(to: inbox.appending(path: "new.cbz"))
        second.received(inbox.appending(path: "new.cbz"))
        await second.discard([])
        #expect(try names() == ["new.cbz", "own.cbz"])
        await second.discard([inbox.appending(path: "new.cbz")])
        #expect(try names() == ["own.cbz"])
        #expect(defaults.stringArray(forKey: "localFiles.inboxCopies") == [])
    }

    @Test func everyFileProblemHasItsOwnMessage() {
        let general = SourceMessages.text(for: CocoaError(.fileReadUnknown))
        let problems: [any Error] = [
            LocalLibrary.Failure.missing, LocalLibrary.Failure.noPages, LocalLibrary.Failure.notDownloaded,
            ZipArchive.Failure.encrypted, ZipArchive.Failure.unsupported, ZipArchive.Failure.damaged,
        ]
        let messages = problems.map { SourceMessages.text(for: $0) }
        #expect(Set(messages).count == problems.count)
        #expect(!messages.contains(general))
    }
}
