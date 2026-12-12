//
//  SeriesView.swift
//  Shukan
//
//  The series screen (M8), opened from a source's Popular, Latest or search grid. It shows at
//  once what the grid row already had (title and cover), then asks the extension for the rest
//  with one `source.mangaUpdate` call: details and chapter list together. The full `Manga` from
//  the grid, memo included, is what is sent, every time (docs/bridge-contract.md section 4).
//  Chapters are listed in the extension's order with its own text; blank fields are left out
//  rather than filled. Covers use the grid's bounded, memory-only path (`CoverCache`).
//  Tapping a chapter opens the reader (`ReaderView`, M9) over the whole app, with the whole
//  chapter list so the reader can move on to the next or previous chapter (M10).
//  Only saved series keep a metadata snapshot. Chapters are fetched on every open.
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

    /// Loads once; a model coming back after `cancelAll` mid-load starts again.
    func start() {
        guard phase == .idle else { return }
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
                self.details = SeriesDetails(initial: manga, update: update)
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

struct SeriesView: View {
    @Environment(LibraryStore.self) private var library
    @Query private var saved: [LibraryEntry]
    @State private var showingInfo: Bool
    @State private var showingAllGenres = false
    @State private var assigning = false
    @State private var removing = false
    private let route: SeriesRoute
    @State private var model: SeriesModel
    @State private var cover: UIImage?
    @State private var reading: ReaderRoute?
    @State private var website: WebsiteRoute?
    private let provider: @Sendable () async throws -> any SourceServing
    private let readerBackend: @Sendable () async throws -> ReaderBackend

    init(route: SeriesRoute, snapshot: Manga? = nil, fromLibrary: Bool = false,
         provider: @escaping @Sendable () async throws -> any SourceServing,
         readerBackend: @escaping @Sendable () async throws -> ReaderBackend = ReaderBackend.live) {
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

    var body: some View {
        List {
            Section {
                header
                if !details.genres.isEmpty || details.description != nil {
                    DisclosureGroup("More Info", isExpanded: $showingInfo) {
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
                        if let description = details.description {
                            info("Description", text: description).textSelection(.enabled)
                        }
                    }
                }
            }
            chapterSection
        }
        .navigationTitle(details.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { model.start() }
        .onChange(of: model.phase) {
            if model.phase == .loaded, let entry = saved.first {
                library.write { _ in try entry.update(details) }
            }
        }
        .onDisappear { model.cancelAll() }
        .fullScreenCover(item: $reading) { route in
            ReaderView(route: route, backend: readerBackend)
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let entry = saved.first {
                    Button("Categories", systemImage: "folder") { assigning = true }
                        .sheet(isPresented: $assigning) { CategoryEditor(entry: entry) }
                    Button("Remove from Library", systemImage: "bookmark.fill") {
                        removing = true
                    }
                    .confirmationDialog("Remove from Library?", isPresented: $removing) {
                        Button("Remove from Library", role: .destructive) { library.remove(entry) }
                    }
                } else {
                    Button("Add to Library", systemImage: "bookmark") {
                        library.write { context in
                            context.insert(try LibraryEntry(route: route, details: details))
                        }
                    }
                }
                Button("Open Website", systemImage: "globe") { openWebsite() }
            }
        }
        .sheet(item: $website) { route in
            // A login or a check passed there can change what the series shows: load it again.
            SiteBrowserView(url: route.url) { Task { await model.refresh() } }
        }
        .task(id: details.thumbnailUrl) {
            let preferredURL = details.thumbnailUrl
            let originalURL = model.initial.thumbnailUrl
            let source = model.source.id

            if let image = await CoverCache.load(source: source, urlString: preferredURL, provider: provider) {
                if !Task.isCancelled { cover = image }
            } else if !Task.isCancelled, cover == nil, originalURL != preferredURL,
                      let image = await CoverCache.load(source: source, urlString: originalURL, provider: provider),
                      !Task.isCancelled {
                // Details can arrive before the original cover finishes. Retry it if the
                // replacement fails and there is no cover on screen yet.
                cover = image
            }
        }
    }

    private func info(_ label: LocalizedStringKey, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.subheadline)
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
                    Label(Self.statusText(status), systemImage: Self.statusIcon(status))
                        .accessibilityLabel(Text("Status: \(Self.statusText(status))"))
                }
                Label(model.source.name, systemImage: "globe")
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
        Section {
            if case .failed(let message) = model.phase {
                ContentUnavailableView {
                    Label("Couldn't load this series", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { model.retry() }
                        .buttonStyle(.borderedProminent)
                    Button("Open Website") { openWebsite() }
                        .buttonStyle(.bordered)
                }
            }
            if model.hasLoaded {
                if details.chapters.isEmpty, model.phase == .loaded {
                    ContentUnavailableView {
                        Label("No chapters", systemImage: "list.bullet")
                    } description: {
                        Text("This source listed no chapters for this series. Pull down to try again.")
                    }
                }
                ForEach(details.chapters) { row in
                    Button {
                        reading = ReaderRoute(source: model.source, seriesTitle: details.title, row: row,
                                               chapters: details.chapters)
                    } label: {
                        ChapterRowView(row: row)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Opens the reader"))
                }
            } else if model.phase == .idle || model.phase == .loading {
                ProgressView("Loading chapters…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            }
        } header: {
            HStack {
                Text("Chapters")
                Spacer()
                if model.hasLoaded, !details.chapters.isEmpty {
                    Text(details.chapters.count, format: .number)
                        .accessibilityLabel(Text("\(details.chapters.count) chapters"))
                }
            }
        }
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

/// One chapter: the extension's name, and its group and upload date when it sent them.
/// Tapping it opens the chapter in the reader.
private struct ChapterRowView: View {
    let row: ChapterRow

    private var title: String {
        if let name = row.name { return name }
        if let number = row.number { return String(localized: "Chapter \(number.formatted())") }
        return String(localized: "Untitled chapter")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .foregroundStyle(row.name == nil ? .secondary : .primary)
            if row.scanlator != nil || row.uploaded != nil {
                HStack(spacing: 6) {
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
