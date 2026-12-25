// SPDX-License-Identifier: MPL-2.0
//
//  LocalFiles.swift
//  Shukan
//
//  The built-in Local Files source: manga the user keeps in Shūkan's folder in the Files app, on
//  the device or in iCloud Drive. It answers the same calls as an extension's source, so the
//  library, history, updates and the reader treat both alike, and it never starts the Java VM.
//

import Foundation
import ShukanBridge

nonisolated enum LocalFiles {
    /// Stands where an extension's package name goes in saved series.
    static let package = "shukan.local-files"
    static let source = SourceInfo(id: "shukan-local-files", name: String(localized: "Local Files"), lang: "all",
                                   supportsLatest: false, baseUrl: nil, isConfigurable: false)
    static let library = LocalLibrary { await folders() }

    static func route(_ manga: Manga) -> SeriesRoute {
        SeriesRoute(source: source, manga: manga, package: package)
    }

    static func readerBackend(_ library: LocalLibrary = library, series: Manga? = nil) -> ReaderBackend {
        let chapters: (@Sendable () async throws -> [ChapterRow])? = if let series {
            { SeriesDetails(initial: series, update: try await library.update(series)).chapters }
        } else {
            nil
        }
        return ReaderBackend(pages: { _, chapter in try await library.pages(chapter: chapter.url) },
                             images: LocalPageImageProvider(library: library), chapters: chapters)
    }

    /// The iCloud Drive folder when iCloud is on for the app, then the folder on this device.
    /// Asking for the iCloud folder can take a while the first time, so never on the main actor.
    @concurrent static func folders() async -> [URL] {
        var folders = [URL.documentsDirectory]
        let files = FileManager.default
        if files.ubiquityIdentityToken != nil,
           let cloud = files.url(forUbiquityContainerIdentifier: nil)?.appending(path: "Documents", directoryHint: .isDirectory),
           (try? files.createDirectory(at: cloud, withIntermediateDirectories: true)) != nil {
            folders.insert(cloud, at: 0)
        }
        return folders
    }

    /// Yields when files in the iCloud Drive folder arrive, change or go, until the caller stops
    /// listening. Asking also makes iCloud look for files other devices added.
    @MainActor static func cloudChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let query = NSMetadataQuery()
            query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
            query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
            query.notificationBatchingInterval = 1
            let listening = Task { @MainActor in
                await withTaskGroup { group in
                    for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
                        group.addTask { @MainActor in
                            for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) {
                                continuation.yield()
                            }
                        }
                    }
                    query.start()
                }
                query.stop()
            }
            continuation.onTermination = { _ in listening.cancel() }
        }
    }

    /// Removes the copies iOS made of `files` sent from other apps, once they are imported or refused.
    /// Files opened where they are, and anything else in the inbox, stay.
    @concurrent static func discardInboxCopies(_ files: [URL], documents: URL = .documentsDirectory) async {
        let inbox = documents.appending(path: LocalLibrary.inbox).resolvingSymlinksInPath().path
        for file in files.map({ $0.resolvingSymlinksInPath() }) where file.path.hasPrefix(inbox + "/") {
            try? FileManager.default.removeItem(at: file)
        }
        rmdir(inbox) // Only succeeds once it is empty.
    }
}

/// The copies iOS made of files sent from other apps whose import has not ended. Remembered across
/// launches, so that what an import the app was closed during left behind can be removed.
@MainActor final class InboxCopies {
    static let shared = InboxCopies()

    private static let key = "localFiles.inboxCopies"
    private let documents: URL
    private let defaults: UserDefaults
    private var abandoned: [String]
    private var waiting: [String] = []

    init(documents: URL = .documentsDirectory, defaults: UserDefaults = .standard) {
        self.documents = documents
        self.defaults = defaults
        abandoned = defaults.stringArray(forKey: Self.key) ?? []
    }

    private var inbox: URL { documents.appending(path: LocalLibrary.inbox).resolvingSymlinksInPath() }

    private func save() { defaults.set(abandoned + waiting, forKey: Self.key) }

    func received(_ file: URL) {
        let file = file.resolvingSymlinksInPath()
        guard file.deletingLastPathComponent().path == inbox.path else { return }
        abandoned.removeAll { $0 == file.lastPathComponent }
        waiting.append(file.lastPathComponent)
        save()
    }

    /// Removes the copies among `files`, whose import ended, and those an earlier run left behind.
    func discard(_ files: [URL]) async {
        let left = abandoned.map { inbox.appending(path: $0) }
        let ended = Set(files.map(\.lastPathComponent))
        waiting.removeAll(where: ended.contains)
        abandoned = []
        await LocalFiles.discardInboxCopies(files + left, documents: documents)
        save()
    }
}

extension SeriesRoute {
    nonisolated var isLocal: Bool { package == LocalFiles.package }
}

/// Local Files as a source. The list is every series, so it has one page and no filters.
nonisolated struct LocalSource: SourceServing {
    var library = LocalFiles.library

    func popular(_ source: SourceID, page: Int) async throws -> MangaPage {
        MangaPage(mangas: await library.series(), hasNextPage: false)
    }

    func latest(_ source: SourceID, page: Int) async throws -> MangaPage {
        try await popular(source, page: page)
    }

    func search(_ source: SourceID, page: Int, query: String, filters: [Filter]?) async throws -> MangaPage {
        MangaPage(mangas: await library.series().filter { $0.title.localizedStandardContains(query) }, hasNextPage: false)
    }

    func filters(_ source: SourceID) async throws -> [Filter] { [] }

    /// Only covers are asked for this way.
    func fetchFile(_ source: SourceID, url: URL, to destination: URL) async throws -> FetchedFile {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await library.writeCover(url, to: destination)
        let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return FetchedFile(path: destination.path, bytes: size, contentType: nil, imageUrl: nil)
    }

    func mangaUpdate(_ source: SourceID, manga: Manga, chapters: [Chapter],
                     fetchDetails: Bool, fetchChapters: Bool) async throws -> MangaUpdate {
        try await library.update(manga)
    }
}

nonisolated struct LocalPageImageProvider: PageImageProvider {
    let library: LocalLibrary

    func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await library.writePage(page.page, chapter: page.chapterURL, to: destination)
        return PageImage(file: destination, contentType: nil, cacheKey: page.cacheKey)
    }
}
