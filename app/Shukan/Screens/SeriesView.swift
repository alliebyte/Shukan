//
//  SeriesView.swift
//  Shukan
//
//  Saved series open from the local display snapshot. Refreshes and cache misses
//  send the original Manga (including memo) to the extension, never the snapshot.
//

import ShukanBridge
import SwiftUI
import SwiftData
import UIKit

/// A series to open from a source's grid: the source and the full row value.
nonisolated struct SeriesRoute: Hashable, Codable {
    let source: SourceInfo
    let manga: Manga
    var package = ""
    var adult = false
}

/// One series' details and chapters, loaded with a single `source.mangaUpdate` call.
///
/// Each load cancels the one before it and ignores an answer that arrives late, so a retry or
/// a pull to refresh can never be overwritten by an older answer, and leaving the screen
/// cancels the call at the host.
@MainActor @Observable
final class SeriesModel {
    enum Phase: Equatable {
        case idle, loading, loaded
        case failed(String)
    }

    let source: SourceInfo
    /// The grid's value, sent unchanged (memo included) with every call.
    let initial: Manga
    private(set) var details: SeriesDetails
    private(set) var fetchedDetails: SeriesDetails?
    private(set) var phase: Phase = .idle
    /// Whether an answer has arrived, so a failed refresh keeps the chapters already shown.
    private(set) var hasLoaded = false

    private let provider: @Sendable () async throws -> any SourceServing
    private var generation = 0
    private var task: Task<Void, Never>?

    init(source: SourceInfo, manga: Manga, snapshot: Manga? = nil, provider: @escaping @Sendable () async throws -> any SourceServing) {
        self.source = source
        self.initial = manga
        self.provider = provider
        details = SeriesDetails(initial: snapshot ?? manga)
    }

    /// Loads once; a model coming back after `cancelAll` mid-load starts again. A saved copy is
    /// shown at once, and is enough unless `refreshing`.
    func start(cached: SeriesDetails?, refreshing: Bool = false) {
        guard phase == .idle else { return }
        if let cached {
            details = cached
            hasLoaded = true
            guard refreshing else {
                phase = .loaded
                return
            }
        }
        load()
    }

    func retry() { load() }

    func refresh() async {
        load()
        await task?.value
    }

    /// Stops the running call (leaving the screen). What is on screen stays.
    func cancelAll() {
        generation += 1
        task?.cancel()
        task = nil
        if phase == .loading { phase = .idle }
    }

    private func load() {
        generation += 1
        task?.cancel()
        phase = .loading
        let gen = generation
        let manga = initial
        let sourceID = source.id
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let service = try await provider()
                try Task.checkCancellation()
                let update = try await service.mangaUpdate(sourceID, manga: manga, chapters: [],
                                                           fetchDetails: true, fetchChapters: true)
                guard gen == self.generation, !Task.isCancelled else { return }
                // A transient empty list must not hide a previously usable chapter list.
                let fetched = SeriesDetails(initial: manga, update: update)
                self.fetchedDetails = fetched
                if update.chapters.isEmpty, !details.chapters.isEmpty {
                    let display = MangaUpdate(manga: update.manga, chapters: details.chapters.map(\.chapter))
                    self.details = SeriesDetails(initial: manga, update: display)
                } else {
                    self.details = fetched
                }
                self.hasLoaded = true
                self.phase = .loaded
            } catch {
                guard gen == self.generation, !Task.isCancelled else { return }
                if SourceModel.isCancelled(error) { return }
                self.phase = .failed(SourceMessages.text(for: error))
            }
        }
    }
}

/// Keep chapters within reach even when the source supplies a long synopsis.
private struct SeriesSynopsis: View {
    let text: String
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Description").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text)
                .lineLimit(expanded ? nil : 5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                .background {
                    Text(text).fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if expanded || fullHeight > shownHeight + 1 {
                Button(expanded ? "Show Less" : "Show More") { withAnimation { expanded.toggle() } }
                    .buttonStyle(.borderless)
            }
        }
        .font(.subheadline)
    }
}

/// One series. A local one whose files are renamed or edited here is shown afresh under its new path.
struct SeriesView: View {
    private let route: SeriesRoute
    private let snapshot: Manga?
    private let fromLibrary: Bool
    private let provider: @Sendable () async throws -> any SourceServing
    private let readerBackend: (@Sendable () async throws -> ReaderBackend)?
    @State private var moved: SeriesRoute?
    @State private var changes = 0
    @State private var editing = false
    @State private var renaming: Chapter?
    @State private var deleting: Chapter?

    init(route: SeriesRoute, snapshot: Manga? = nil, fromLibrary: Bool = false,
         provider: @escaping @Sendable () async throws -> any SourceServing,
         readerBackend: (@Sendable () async throws -> ReaderBackend)? = nil) {
        self.route = route
        self.snapshot = snapshot
        self.fromLibrary = fromLibrary
        self.provider = provider
        self.readerBackend = readerBackend
    }

    var body: some View {
        let shown = moved ?? route
        SeriesScreen(route: shown, snapshot: changes == 0 ? snapshot : nil, fromLibrary: fromLibrary,
                     provider: provider, readerBackend: changes == 0 ? readerBackend : nil,
                     editing: $editing, renaming: $renaming, deleting: $deleting)
            .id(changes)
            .modifier(LocalSeriesEditing(route: shown, editing: $editing, renaming: $renaming,
                                         removing: $deleting) { outcome in
                guard case .changed(let path) = outcome else { return }
                moved = LocalFiles.route(Manga(url: path, title: LocalLibrary.displayName(of: path)))
                changes += 1
            })
    }

    static func statusText(_ status: MangaStatus) -> String {
        switch status {
        case .unknown: String(localized: "Unknown")
        case .ongoing: String(localized: "Ongoing")
        case .completed: String(localized: "Completed")
        case .licensed: String(localized: "Licensed")
        case .publishingFinished: String(localized: "Publishing finished")
        case .cancelled: String(localized: "Cancelled")
        case .onHiatus: String(localized: "On hiatus")
        }
    }
}

private struct SeriesScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(LibraryUpdateManager.self) private var updater: LibraryUpdateManager?
    @Query private var saved: [LibraryEntry]
    @State private var showingInfo: Bool
    @State private var showingAllGenres = false
    @State private var readerSettings = false
    @State private var assigning = false
    @State private var removing = false
    @State private var sortOldestFirst = false
    @State private var hideRead = false
    @State private var bookmarkedOnly = false
    private let route: SeriesRoute
    @State private var model: SeriesModel
    @State private var cover: UIImage?
    @State private var displayedCoverURL: String?
    @State private var reading: ReaderRoute?
    @State private var website: WebsiteRoute?
    @State private var pendingCommitTarget: (entryID: UUID?, revision: Int)?
    private let provider: @Sendable () async throws -> any SourceServing
    private let readerBackend: (@Sendable () async throws -> ReaderBackend)?
    @Binding private var editing: Bool
    @Binding private var renaming: Chapter?
    @Binding private var deleting: Chapter?

    init(route: SeriesRoute, snapshot: Manga?, fromLibrary: Bool,
         provider: @escaping @Sendable () async throws -> any SourceServing,
         readerBackend: (@Sendable () async throws -> ReaderBackend)?,
         editing: Binding<Bool>, renaming: Binding<Chapter?>, deleting: Binding<Chapter?>) {
        _editing = editing
        _renaming = renaming
        _deleting = deleting
        self.provider = provider
        self.readerBackend = readerBackend
        self.route = route
        _showingInfo = State(initialValue: !fromLibrary)
        let source = route.source.id.rawValue
        let url = route.manga.url
        _saved = Query(filter: #Predicate { $0.sourceID == source && $0.seriesURL == url })
        _model = State(initialValue: SeriesModel(source: route.source, manga: route.manga, snapshot: snapshot, provider: provider))
    }

    private var details: SeriesDetails { model.details }

    /// The saved entry belonging to this series and package (never another colliding package).
    private var matchingSavedEntry: LibraryEntry? {
        if route.package.isEmpty {
            return saved.first
        }
        return saved.first { $0.package == route.package || $0.package.isEmpty }
    }

    private var progressByURL: [String: ChapterProgress] {
        library.progress.series(.init(sourceID: route.source.id.rawValue, seriesURL: route.manga.url)).chapters
    }

    /// The series' page on the site from the extension, or the source's site if it has none.
    private func openWebsite() {
        let source = model.source
        let manga = model.initial
        Task {
            var url = try? await provider().webURL(source.id, manga: manga)
            if url == nil { url = source.baseUrl.flatMap(URL.init(string:)) }
            if let url, ["http", "https"].contains(url.scheme) { website = WebsiteRoute(url: url) }
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { geometry in
            let wide = UIDevice.current.userInterfaceIdiom == .pad
                && geometry.size.width >= 720 && !typeSize.isAccessibilitySize
            List {
                Section {
                    if wide && hasInfo {
                        HStack(alignment: .top, spacing: 24) {
                            header.frame(width: min(430, geometry.size.width * 0.43))
                            Divider()
                            VStack(alignment: .leading, spacing: 14) {
                                genres
                                if let description = details.description {
                                    SeriesSynopsis(text: description)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                        }
                    } else {
                        header
                        if hasInfo {
                            DisclosureGroup("More Info", isExpanded: $showingInfo) {
                                genres
                                if let description = details.description {
                                    info("Description", text: description).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
                chapterSection
            }
        }
        .navigationTitle(details.title)
        .navigationBarTitleDisplayMode(.inline)
        .contentMargins(.top, 4, for: .scrollContent)
        .listSectionSpacing(12)
        .refreshable {
            captureCommitTarget()
            await model.refresh()
        }
        .task {
            if model.phase == .idle {
                let cached = matchingSavedEntry?.cachedDetails
                // Local files may have changed since, and reading them again takes no network.
                if cached == nil || route.isLocal { captureCommitTarget() }
                model.start(cached: cached, refreshing: route.isLocal)
            }
        }
        .onChange(of: model.phase) { _, newPhase in
            switch newPhase {
            case .loaded:
                let target = pendingCommitTarget
                pendingCommitTarget = nil
                if let fetched = model.fetchedDetails, let targetID = target?.entryID,
                   let entry = saved.first(where: { $0.uuid == targetID }) {
                    let outcome = library.applySeriesUpdate(
                        entry: entry,
                        route: route,
                        details: fetched,
                        expectedRevision: target?.revision,
                        reconcileStale: true
                    )
                    if case .saved(let added) = outcome, !added.isEmpty {
                        updater?.recordExternalDiscoveries(added)
                    }
                }
            case .idle, .failed:
                pendingCommitTarget = nil
            case .loading:
                break
            }
        }
        .onDisappear { model.cancelAll() }
        .fullScreenCover(item: $reading) { readerRoute in
            let backend: @Sendable () async throws -> ReaderBackend = if let readerBackend {
                readerBackend
            } else if !route.package.isEmpty {
                { [extensions = library.extensions, package = route.package, source = route.source.id] in
                    try await extensions.libraryReaderBackend(package: package, source: source)
                }
            } else {
                ReaderBackend.live
            }
            ReaderView(route: readerRoute, backend: backend, store: library)
        }
        .sheet(isPresented: $readerSettings) { SeriesReaderSettings(route) }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Reader Settings", systemImage: "book.pages") { readerSettings = true }
                if let entry = matchingSavedEntry {
                    Button("Categories", systemImage: "folder") { assigning = true }
                        .sheet(isPresented: $assigning) { CategoryEditor(entry: entry) }
                    Button("Remove from Library", systemImage: "bookmark.fill") {
                        removing = true
                    }
                    .confirmationDialog("Remove from Library?", isPresented: $removing) {
                        Button("Remove from Library", role: .destructive) {
                            let removedID = entry.uuid
                            if library.remove(entry) {
                                updater?.removeUnseenDiscoveries(forEntryID: removedID)
                                downloads.discardAll(series: route)
                            }
                        }
                    } message: {
                        let count = downloads.items(series: route).count
                        if count > 0 {
                            Text("^[\(count) downloaded chapter](inflect: true) will also be deleted.")
                        }
                    }
                } else if saved.isEmpty {
                    Button("Add to Library", systemImage: "bookmark") {
                        var insertedID: UUID?
                        let added = library.write { context in
                            let chapters = model.hasLoaded ? details.chapters.map(\.chapter) : []
                            let entry = try LibraryEntry(
                                route: route,
                                details: details,
                                chaptersLoaded: model.hasLoaded,
                                chapterURLs: chapters.isEmpty ? nil : chapters.map(\.url)
                            )
                            if !chapters.isEmpty {
                                let now = Date()
                                let schedule = FetchInterval.calculate(chapters: chapters, now: now)
                                entry.applyFetchSchedule(schedule)
                            }
                            if let url = displayedCoverURL, let data = cover?.pngData() {
                                entry.saveCover(data, url: url)
                            }
                            context.insert(entry)
                            insertedID = entry.uuid
                        }
                        // Bind an in-flight load explicitly to the membership just created.
                        if added, model.phase == .loading, let insertedID {
                            pendingCommitTarget = (entryID: insertedID, revision: 0)
                        }
                    }
                }
                if route.isLocal {
                    Button("Edit Series", systemImage: "pencil") { editing = true }
                } else {
                    Button("Open Website", systemImage: "globe") { openWebsite() }
                }
            }
        }
        .sheet(item: $website) { route in
            // A login or a check passed there can change what the series shows: load it again.
            SiteBrowserView(url: route.url) {
                Task {
                    captureCommitTarget()
                    await model.refresh()
                }
            }
        }
        .task(id: details.thumbnailUrl) {
            let preferredURL = details.thumbnailUrl
            let originalURL = model.initial.thumbnailUrl
            let source = model.source.id
            let package = route.package

            if let entry = matchingSavedEntry, let local = await LibraryCovers.image(of: entry) {
                cover = local.image
                displayedCoverURL = local.url
                if displayedCoverURL == preferredURL { return }
            }
            guard !Task.isCancelled else { return }
            if let image = await CoverCache.load(source: source, package: package,
                                                 urlString: preferredURL, provider: provider) {
                guard !Task.isCancelled, let url = preferredURL else { return }
                cover = image
                displayedCoverURL = url
                if let entry = matchingSavedEntry {
                    await LibraryCovers.save(image, url: url, of: entry, in: library)
                }
            } else if !Task.isCancelled, cover == nil, originalURL != preferredURL,
                      let image = await CoverCache.load(source: source, package: package,
                                                        urlString: originalURL, provider: provider),
                      !Task.isCancelled {
                // Details can arrive before the original cover finishes. Retry it if the
                // replacement fails and there is no cover on screen yet.
                // The updater may have saved the preferred image during the fallback request.
                if let entry = matchingSavedEntry, entry.cachedCoverURL == preferredURL,
                   let current = await LibraryCovers.image(of: entry) {
                    cover = current.image
                    displayedCoverURL = preferredURL
                    return
                }
                cover = image
                displayedCoverURL = originalURL
                if let entry = matchingSavedEntry, entry.cover == preferredURL,
                   let url = originalURL {
                    await LibraryCovers.save(image, url: url, of: entry, in: library)
                }
            }
        }
    }

    private func info(_ label: LocalizedStringKey, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.subheadline)
        }
    }

    private var hasInfo: Bool { !details.genres.isEmpty || details.description != nil }

    @ViewBuilder private var genres: some View {
        if !details.genres.isEmpty {
            Button {
                withAnimation { showingAllGenres.toggle() }
            } label: {
                info("Genres", text: details.genres.joined(separator: ", "))
                    .lineLimit(showingAllGenres ? nil : 1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showingAllGenres ? Text("Expanded") : Text("Collapsed"))
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            CoverArtwork(image: cover, placeholderFont: .title)
                .frame(width: 110)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text(details.title)
                    .font(.title3.bold())
                    .foregroundStyle(Color.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let author = details.author {
                    Label(author, systemImage: "person")
                        .accessibilityLabel(Text("Author: \(author)"))
                }
                if let artist = details.distinctArtist {
                    Label(artist, systemImage: "paintbrush.pointed")
                        .accessibilityLabel(Text("Artist: \(artist)"))
                }
                if let status = details.status {
                    Label(SeriesView.statusText(status), systemImage: Self.statusIcon(status))
                        .accessibilityLabel(Text("Status: \(SeriesView.statusText(status))"))
                }
                Label(model.source.name, systemImage: route.isLocal ? "folder" : "globe")
                    .accessibilityLabel(Text("Source: \(model.source.name)"))
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var chapterSection: some View {
        let progressMap = progressByURL
        let orderedChapters = sortOldestFirst ? Array(details.chapters.reversed()) : details.chapters
        let displayedChapters = orderedChapters.filter { row in
            let progress = progressMap[row.chapter.url]
            if hideRead, progress?.isRead == true { return false }
            if bookmarkedOnly, progress?.isBookmarked != true { return false }
            return true
        }
        let sourceID = route.source.id.rawValue
        let seriesURL = route.manga.url
        let previous = ChapterBatch.Previous(in: details.chapters, progressByURL: progressMap)
        let primaryAction = ChapterBatch.primaryAction(in: details.chapters, progressByURL: progressMap)

        Section {
            if case .failed(let message) = model.phase {
                ContentUnavailableView {
                    Label("Couldn't load this series", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        captureCommitTarget()
                        model.retry()
                    }
                        .buttonStyle(.borderedProminent)
                    if !route.isLocal {
                        Button("Open Website") { openWebsite() }
                            .buttonStyle(.bordered)
                    }
                }
            }
            if model.hasLoaded {
                if details.chapters.isEmpty, model.phase == .loaded {
                    ContentUnavailableView {
                        Label("No chapters", systemImage: "list.bullet")
                    } description: {
                        Text("This source listed no chapters for this series. Pull down to try again.")
                    }
                } else if displayedChapters.isEmpty {
                    ContentUnavailableView {
                        Label(hideRead ? "All chapters are hidden" : "No bookmarked chapters",
                              systemImage: hideRead ? "eye.slash" : "bookmark")
                    } description: {
                        if hideRead && bookmarkedOnly {
                            Text("No unread bookmarked chapters.")
                        } else if hideRead {
                            Text("Every chapter is marked as read.")
                        } else {
                            Text("Bookmark chapters from their menu or swipe actions.")
                        }
                    } actions: {
                        Button(hideRead && !bookmarkedOnly ? "Show Read Chapters" : "Show All Chapters") {
                            hideRead = false
                            bookmarkedOnly = false
                        }
                        .buttonStyle(.bordered)
                    }
                }
                ForEach(displayedChapters) { row in
                    let progress = progressMap[row.chapter.url]
                    let isRead = progress?.isRead ?? false
                    let isBookmarked = progress?.isBookmarked ?? false
                    let (hasPrevious, allPreviousRead) = previous.state(of: row)

                    let download = downloads.item(series: route, chapter: row.chapter)

                    HStack(spacing: 8) {
                        Button {
                            openChapter(row)
                        } label: {
                            ChapterRowView(row: row, progress: progress)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(Text("Opens the reader"))
                        if download != nil || canDownload {
                            ChapterDownloadButton(item: download) { enqueueDownload(row) }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button {
                            library.setRead(!isRead, sourceID: sourceID, seriesURL: seriesURL,
                                            chapterURLs: [row.chapter.url])
                        } label: {
                            Label(isRead ? "Mark as Unread" : "Mark as Read",
                                  systemImage: isRead ? "circle" : "checkmark.circle")
                        }
                        .tint(isRead ? .secondary : .blue)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            library.toggleBookmark(sourceID: sourceID, seriesURL: seriesURL,
                                                   chapterURL: row.chapter.url)
                        } label: {
                            Label(isBookmarked ? "Remove Bookmark" : "Bookmark",
                                  systemImage: isBookmarked ? "bookmark.slash" : "bookmark.fill")
                        }
                        .tint(.orange)
                    }
                    .contextMenu {
                        Button {
                            library.setRead(!isRead, sourceID: sourceID, seriesURL: seriesURL,
                                            chapterURLs: [row.chapter.url])
                        } label: {
                            Label(isRead ? "Mark as Unread" : "Mark as Read",
                                  systemImage: isRead ? "circle" : "checkmark.circle")
                        }
                        Button {
                            library.toggleBookmark(sourceID: sourceID, seriesURL: seriesURL,
                                                   chapterURL: row.chapter.url)
                        } label: {
                            Label(isBookmarked ? "Remove Bookmark" : "Bookmark",
                                  systemImage: isBookmarked ? "bookmark.slash" : "bookmark")
                        }
                        if route.isLocal {
                            Divider()
                            // The images straight in a folder are named with their series.
                            if row.chapter.url != seriesURL {
                                Button("Rename", systemImage: "pencil") { renaming = row.chapter }
                            }
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = row.chapter }
                        }
                        Divider()
                        downloadMenuItems(row: row, item: download)
                        if hasPrevious {
                            Divider()
                            Button {
                                library.setRead(!allPreviousRead, sourceID: sourceID, seriesURL: seriesURL,
                                                chapterURLs: ChapterBatch.previousChapterURLs(from: row, in: details.chapters))
                            } label: {
                                Label(allPreviousRead ? "Mark Previous as Unread" : "Mark Previous as Read",
                                      systemImage: allPreviousRead ? "circle" : "checkmark.circle.badge.plus")
                            }
                        }
                    }
                }
            } else if model.phase == .idle || model.phase == .loading {
                ProgressView("Loading chapters…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            }
        } header: {
            if model.hasLoaded, let primaryAction {
                chapterControlsBar(primaryAction: primaryAction)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))
            }
        }
    }

    private func captureCommitTarget() {
        let currentEntry = matchingSavedEntry
        pendingCommitTarget = (
            entryID: currentEntry?.uuid,
            revision: currentEntry.map { library.entryRevision(for: $0.uuid) } ?? 0
        )
    }

    private var downloads: DownloadManager { library.downloads }

    /// Downloads are offered only for series saved in the library, and never for local files.
    private var canDownload: Bool { matchingSavedEntry != nil && !route.isLocal }

    private func enqueueDownload(_ row: ChapterRow) {
        guard canDownload else { return }
        downloads.enqueue(series: route, title: details.title, chapter: row.chapter)
    }

    /// Download actions for a chapter's menu, matching its download state.
    @ViewBuilder
    private func downloadMenuItems(row: ChapterRow, item: DownloadItem?) -> some View {
        if let item {
            switch item.state {
            case .queued, .downloading:
                Button("Cancel Download", systemImage: "xmark.circle", role: .destructive) {
                    downloads.cancel(item)
                }
            case .failed:
                Button("Try Download Again", systemImage: "arrow.clockwise") { downloads.retry(item) }
                Button("Delete Download", systemImage: "trash", role: .destructive) {
                    downloads.delete(item)
                }
            case .complete:
                Button("Delete Download", systemImage: "trash", role: .destructive) {
                    downloads.delete(item)
                }
            }
        } else if canDownload {
            Button("Download", systemImage: "arrow.down.circle") { enqueueDownload(row) }
        }
    }

    private func openChapter(_ row: ChapterRow) {
        reading = ReaderRoute(source: model.source, seriesTitle: details.title, row: row,
                              chapters: details.chapters, series: route, cover: details.thumbnailUrl)
    }

    private func chapterControlsBar(primaryAction: ChapterBatch.PrimaryAction) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Group {
                    switch primaryAction {
                    case .start(let row):
                        Button {
                            openChapter(row)
                        } label: {
                            Label("Start Reading", systemImage: "play.fill")
                                .frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .buttonStyle(.glassProminent)
                    case .continueReading(let row):
                        Button {
                            openChapter(row)
                        } label: {
                            Label("Continue Reading", systemImage: "play.fill")
                                .frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .buttonStyle(.glassProminent)
                    case .finished:
                        Button {} label: {
                            Label("Finished", systemImage: "checkmark")
                                .frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .buttonStyle(.glass)
                        .disabled(true)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .buttonBorderShape(.capsule)
                .frame(maxWidth: .infinity)

                HStack(spacing: 8) {
                    Button {
                        sortOldestFirst.toggle()
                    } label: {
                        Image(systemName: sortOldestFirst ? "arrow.up" : "arrow.down")
                            .frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .accessibilityLabel(Text(sortOldestFirst ? "Sort newest first" : "Sort oldest first"))
                    .accessibilityValue(Text(sortOldestFirst ? "Oldest first" : "Newest first"))

                    if hideRead {
                        Button {
                            hideRead = false
                        } label: {
                            Image(systemName: "eye.slash.fill")
                                .frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .accessibilityLabel(Text("Show read chapters"))
                        .accessibilityValue(Text("Read chapters hidden"))
                    } else {
                        Button {
                            hideRead = true
                        } label: {
                            Image(systemName: "eye")
                                .frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .accessibilityLabel(Text("Hide read chapters"))
                        .accessibilityValue(Text("Read chapters shown"))
                    }

                    if bookmarkedOnly {
                        Button {
                            bookmarkedOnly = false
                        } label: {
                            Image(systemName: "bookmark.fill")
                                .frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .accessibilityLabel(Text("Show all chapters"))
                        .accessibilityValue(Text("Bookmarked only"))
                    } else {
                        Button {
                            bookmarkedOnly = true
                        } label: {
                            Image(systemName: "bookmark")
                                .frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .accessibilityLabel(Text("Show bookmarked chapters"))
                        .accessibilityValue(Text("All chapters"))
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .font(.subheadline.weight(.medium))
        .textCase(nil)
    }

    private static func statusIcon(_ status: MangaStatus) -> String {
        switch status {
        case .ongoing: "clock"
        case .completed, .publishingFinished: "checkmark.circle"
        case .cancelled: "xmark.circle"
        case .onHiatus: "pause.circle"
        case .licensed, .unknown: "info.circle"
        }
    }
}

/// One chapter: the extension's name, its read/progress/bookmark state, and its group and upload
/// date when it sent them. Tapping it opens the chapter in the reader.
private struct ChapterRowView: View {
    let row: ChapterRow
    let progress: ChapterProgress?

    private var title: String {
        if let name = row.name { return name }
        if let number = row.number { return String(localized: "Chapter \(number.formatted())") }
        return String(localized: "Untitled chapter")
    }

    private var isRead: Bool { progress?.isRead ?? false }
    private var isBookmarked: Bool { progress?.isBookmarked ?? false }

    private var progressLabel: String? {
        guard let progress, progress.isInProgress else { return nil }
        if progress.pageCount > 0 {
            return String(localized: "Page \(progress.lastPage + 1) of \(progress.pageCount)")
        }
        return String(localized: "Page \(progress.lastPage + 1)")
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(isRead ? Color.clear : Color.accentColor)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isBookmarked {
                        Image(systemName: "bookmark.fill")
                            .font(.caption)
                            .foregroundStyle(.tint)
                            .accessibilityLabel(Text("Bookmarked"))
                    }
                    Text(title)
                        .fontWeight(isRead ? .regular : .medium)
                        .foregroundStyle(isRead || row.name == nil ? .secondary : .primary)
                }
                if row.scanlator != nil || row.uploaded != nil || progressLabel != nil {
                    HStack(spacing: 6) {
                        if let progressLabel {
                            Text(progressLabel)
                                .foregroundStyle(.tint)
                        }
                        if progressLabel != nil && (row.uploaded != nil || row.scanlator != nil) {
                            Text(verbatim: "·").accessibilityHidden(true)
                        }
                        if let uploaded = row.uploaded {
                            Text(uploaded, format: .dateTime.year().month(.abbreviated).day())
                        }
                        if row.scanlator != nil, row.uploaded != nil {
                            Text(verbatim: "·").accessibilityHidden(true)
                        }
                        if let scanlator = row.scanlator {
                            Text(scanlator)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            .opacity(isRead ? 0.65 : 1)

            Spacer(minLength: 0)
            if isRead {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Read"))
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    struct PreviewService: SourceServing {
        func popular(_ source: SourceID, page: Int) async throws -> MangaPage { MangaPage(mangas: [], hasNextPage: false) }
        func latest(_ source: SourceID, page: Int) async throws -> MangaPage { MangaPage(mangas: [], hasNextPage: false) }
        func search(_ source: SourceID, page: Int, query: String, filters: [Filter]?) async throws -> MangaPage {
            MangaPage(mangas: [], hasNextPage: false)
        }
        func filters(_ source: SourceID) async throws -> [Filter] { [] }
        func fetchFile(_ source: SourceID, url: URL, to destination: URL) async throws -> FetchedFile {
            throw CancellationError()
        }
        func mangaUpdate(_ source: SourceID, manga: Manga, chapters: [Chapter], fetchDetails: Bool,
                         fetchChapters: Bool) async throws -> MangaUpdate {
            var full = manga
            full.author = "A. Writer"
            full.artist = "B. Artist"
            full.status = .ongoing
            full.genres = ["Action", "Drama"]
            full.description = "A sample series for previews."
            return MangaUpdate(manga: full, chapters: [
                Chapter(url: "/c/2", name: "Chapter 2", chapterNumber: 2, scanlator: "Group", dateUpload: 1_760_000_000_000),
                Chapter(url: "/c/1", name: "Chapter 1", chapterNumber: 1),
            ])
        }
    }
    let source = SourceInfo(id: "1", name: "Example Source", lang: "en", supportsLatest: true,
                            baseUrl: nil, isConfigurable: false)
    let service = PreviewService()
    let library = try! LibraryStore(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
    return NavigationStack {
        SeriesView(route: SeriesRoute(source: source, manga: Manga(url: "/s", title: "Example Series")),
                   provider: { service })
    }
    .environment(library)
    .modelContainer(library.database)
}

/// The page the in-app browser sheet shows.
struct WebsiteRoute: Identifiable {
    let url: URL
    var id: URL { url }
}
