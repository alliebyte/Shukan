//
//  BrowseModel.swift
//  Shukan
//
//  The sources Browse lists: every installed extension is asked, through the host, what sources
//  it has (`extension.load`). Loading is by extension, so one broken extension never blocks the
//  others: it gets its own row with what went wrong and a way to retry or open Extensions.
//  Extensions hidden by the adult-content setting are not loaded at all. The installed list is
//  the only input (the repository index may be gone), and `sync` runs again whenever it changes,
//  so installing, updating or removing an extension refreshes Browse by itself.
//

import Foundation
import Observation
import os
import ShukanBridge
import ShukanExtensions

/// The bridge calls of one source, behind a protocol so screens can be previewed and the
/// paging logic checked without a Java VM. `ExtensionService` already has these shapes.
protocol SourceServing: Sendable {
    func popular(_ source: SourceID, page: Int) async throws -> MangaPage
    func latest(_ source: SourceID, page: Int) async throws -> MangaPage
    func search(_ source: SourceID, page: Int, query: String, filters: [Filter]?) async throws -> MangaPage
    func filters(_ source: SourceID) async throws -> [Filter]
    func fetchFile(_ source: SourceID, url: URL, to destination: URL) async throws -> FetchedFile
    func mangaUpdate(_ source: SourceID, manga: Manga, chapters: [Chapter],
                     fetchDetails: Bool, fetchChapters: Bool) async throws -> MangaUpdate
    /// The series' page on the site (`source.mangaUrl`), to open in the in-app browser.
    func webURL(_ source: SourceID, manga: Manga) async throws -> URL
}

extension SourceServing {
    /// Services without a site (previews) have no page to open.
    func webURL(_ source: SourceID, manga: Manga) async throws -> URL {
        throw URLError(.unsupportedURL)
    }
}

extension ExtensionService: SourceServing {}

/// The app's wording for a failed source call, from the error code (docs/bridge-contract.md
/// section 6: the app writes its own user-facing wording from the code).
nonisolated enum SourceMessages {
    static func text(for error: any Error) -> String {
        #if DEBUG
        if case ExtensionServiceError.host(let host) = error {
            let text = describe(host)
            // One entry per line: the unified log cuts a long entry off at about 1 KB.
            for line in text.split(whereSeparator: \.isNewline) {
                logger.error("\(line, privacy: .public)")
            }
            // The unified log does not reach `devicectl ... --console`, which shows stderr.
            try? FileHandle.standardError.write(contentsOf: Data("[host] \(text)\n".utf8))
        }
        #endif
        if error is LibrarySourceUnavailable {
            return String(localized: "This source is unavailable. Check its extension in Browse and try again.")
        }
        return switch error {
        case LocalLibrary.Failure.missing:
            String(localized: "The file is no longer in Shūkan’s folder. Put it back in the Files app, then try again.")
        case LocalLibrary.Failure.nameTaken:
            String(localized: "There is already something with that name. Choose another.")
        case LocalLibrary.Failure.invalidName:
            String(localized: "That name can’t be used. Choose another.")
        case LocalLibrary.Failure.noPages:
            String(localized: "This file has no images Shūkan can read.")
        case LocalLibrary.Failure.notDownloaded:
            String(localized: "This file is in iCloud Drive and couldn’t be downloaded. Check your connection, then try again.")
        case ZipArchive.Failure.encrypted:
            String(localized: "This file is locked with a password, which Shūkan can’t open.")
        case ZipArchive.Failure.unsupported:
            String(localized: "This kind of ZIP file isn’t supported. Pack it again as a normal CBZ or ZIP file.")
        case ZipArchive.Failure.notAnArchive, ZipArchive.Failure.damaged:
            String(localized: "This file is damaged or isn’t a real CBZ or ZIP file.")
        case ExtensionServiceError.cancelled:
            String(localized: "Cancelled.")
        case ExtensionServiceError.host(let host):
            switch host.code {
            case .extensionFailed:
                String(localized: "This extension could not read the site. Check for an extension update in Extensions, then try again.")
            case .extensionInvalid:
                String(localized: "This extension file is damaged. Reinstall it from Extensions.")
            case .sourceNotFound:
                String(localized: "This source is no longer loaded. Go back to Browse and open it again.")
            case .http where host.status == 404:
                String(localized: "The site did not have that page (error 404). The site may have changed; check for an extension update.")
            case .http where host.status == 401:
                String(localized: "The site wants you to log in (error 401). Tap Open Website, log in there, then try again.")
            case .http where host.status == 403 || host.status == 503:
                String(localized: "The site refused the request or is down (error \(host.status ?? 0)). Try again later, or check for an extension update.")
            case .http:
                String(localized: "The site answered with an error (error \(host.status ?? 0)). Try again later.")
            case .network:
                String(localized: "No answer from the site. Check your connection, or the site may be down.")
            case .timeout, .cancelled:
                String(localized: "The source took too long to respond. Try again.")
            case .cloudflare:
                String(localized: "The site's protection check wasn't passed. Tap Open Website, complete the check there, then try again.")
            case .contractMismatch:
                String(localized: "The extension runtime does not match the app. Update the app.")
            case .unsupported:
                String(localized: "This source does not offer that.")
            default:
                String(localized: "Something went wrong. Try again; if it keeps happening, reinstall the extension from Extensions.")
            }
        case ExtensionServiceError.transport, ExtensionServiceError.decoding:
            String(localized: "Shūkan couldn't start its extension runtime. Restart the app and try again.")
        default:
            String(localized: "Something went wrong. Try again.")
        }
    }

    #if DEBUG
    /// Debug builds log every host error a screen shows, with the host's stack, so a failure on a
    /// device can be read from its console (stderr for `devicectl ... --console`, the unified log
    /// for Console.app).
    private static let logger = Logger(subsystem: "com.shukanreader.app", category: "host")

    private static func describe(_ host: HostError) -> String {
        var lines = ["host error \(host.code): \(host.message)"]
        if let exception = host.exception { lines.append("exception: \(exception)") }
        if let status = host.status { lines.append("status: \(status)") }
        lines += host.stack ?? []
        return lines.joined(separator: "\n")
    }
    #endif
}

/// One source row of Browse, with the extension it came from. The full identity a Source
/// screen needs; series themselves travel as full `Manga` values in `SourceModel`.
struct SourceRow: Hashable, Identifiable {
    let source: SourceInfo
    let extensionName: String
    let packageName: String
    let adult: Bool
    var id: SourceID { source.id }
}

@MainActor @Observable
final class BrowseModel {
    enum ExtensionState {
        case loading
        case loaded(LoadedExtension)
        /// The user-facing message; the row offers Retry and Extensions.
        case failed(String)
        /// The jar is not on the device; Extensions can reinstall it.
        case missingFile
    }

    private(set) var states: [String: ExtensionState] = [:]
    /// The installed extensions Browse may show, in install order.
    private(set) var visible: [InstalledExtension] = []
    /// The languages whose sources `sections` lists. Display only: every extension still loads,
    /// so a hidden source is one switch away rather than a reload. Browse keeps this in line
    /// with the stored setting; until it does, the source defaults apply.
    var shownLanguages: Set<String> = Languages.sourceDefaults()
    private var tasks: [String: Task<Void, Never>] = [:]
    /// What an extension's sources were loaded for: the whole installed record (version, jar
    /// file and checksum included), whether its jar is on the device, and whether the installer
    /// is busy with it. Any change makes the old state and any running load stale.
    private struct Identity: Equatable {
        var record: InstalledExtension
        var missing: Bool
        var busy: Bool
    }
    private var identities: [String: Identity] = [:]
    private let loader: @MainActor (InstalledExtension) async throws -> LoadedExtension

    init(loader: @escaping @MainActor (InstalledExtension) async throws -> LoadedExtension) {
        self.loader = loader
    }

    var isLoading: Bool { states.values.contains { if case .loading = $0 { true } else { false } } }

    /// Brings the loaded sources in line with the installed list, keyed by each extension's
    /// current identity, not only by its package name. So an update, a restored jar, hiding,
    /// removing, or the installer starting work on an extension cancels its old load, drops
    /// its old sources at once, and loads the current jar as soon as it may be loaded.
    func sync(installed: [InstalledExtension], missingJars: Set<String>, showAdult: Bool, busy: Set<String> = []) {
        let nowVisible = installed.filter { showAdult || !$0.contentWarning.isAdult }
        visible = nowVisible
        let wanted = Set(nowVisible.map(\.packageName))
        for package in Set(states.keys).union(identities.keys).filter({ !wanted.contains($0) }) {
            tasks[package]?.cancel()
            tasks[package] = nil
            states[package] = nil
            identities[package] = nil
        }
        for record in nowVisible {
            let identity = Identity(record: record, missing: missingJars.contains(record.packageName),
                                    busy: busy.contains(record.packageName))
            if identities[record.packageName] != identity {
                tasks[record.packageName]?.cancel()
                tasks[record.packageName] = nil
                states[record.packageName] = nil
                identities[record.packageName] = identity
            }
            if identity.missing {
                states[record.packageName] = .missingFile
            } else if identity.busy {
                // Installing, updating or removing: the old sources are already gone from the
                // host, so nothing is shown until the installer finishes and `sync` runs again.
                states[record.packageName] = .loading
            } else if states[record.packageName] == nil {
                load(record, identity: identity)
            }
        }
    }

    /// Loads one extension again (after a failure, or when its file came back).
    func retry(_ record: InstalledExtension) {
        guard let identity = identities[record.packageName], !identity.missing, !identity.busy else { return }
        tasks[record.packageName]?.cancel()
        load(record, identity: identity)
    }

    /// Pull to refresh: failures and never-loaded extensions are tried again. Sources already
    /// on screen stay (the host returns a loaded extension's sources without reloading it).
    func refresh(installed: [InstalledExtension], missingJars: Set<String>, showAdult: Bool, busy: Set<String> = []) {
        sync(installed: installed, missingJars: missingJars, showAdult: showAdult, busy: busy)
        for record in visible {
            guard let identity = identities[record.packageName], !identity.missing, !identity.busy else { continue }
            if case .failed = states[record.packageName] { load(record, identity: identity) }
        }
    }

    private func load(_ record: InstalledExtension, identity: Identity) {
        states[record.packageName] = .loading
        let loader = loader
        tasks[record.packageName] = Task { [weak self] in
            do {
                let loaded = try await loader(record)
                guard let self, !Task.isCancelled else { return }
                // A load that finishes after its extension was updated, hidden, removed or
                // taken over by the installer is stale: only the current identity may land.
                guard self.identities[record.packageName] == identity else { return }
                self.states[record.packageName] = .loaded(loaded)
            } catch {
                guard let self, !Task.isCancelled else { return }
                if error is CancellationError { return }
                if let serviceError = error as? ExtensionServiceError, case .cancelled = serviceError { return }
                guard self.identities[record.packageName] == identity else { return }
                self.states[record.packageName] = .failed(SourceMessages.text(for: error))
            }
        }
    }

    /// Every loaded source, once per source ID (its first extension wins), before the language
    /// filter: what the Languages page counts, so switched-off languages stay listed there.
    private func loadedSourceRows() -> [SourceRow] {
        var seen: Set<SourceID> = []
        var rows: [SourceRow] = []
        for record in visible {
            guard case .loaded(let loaded) = states[record.packageName] else { continue }
            for source in loaded.sources where seen.insert(source.id).inserted {
                rows.append(SourceRow(source: source, extensionName: record.name, packageName: record.packageName,
                                      adult: record.contentWarning.isAdult))
            }
        }
        return rows
    }

    /// Every language the loaded sources are in, with how many sources: for the Languages page.
    var sourceLanguages: [(code: String, count: Int)] {
        Languages.sourceLanguages(from: loadedSourceRows().map(\.source.lang))
    }

    /// How many loaded sources the language filter hides. Browse says so when that is all that
    /// is left, rather than claiming the extensions offer no sources.
    var hiddenByLanguageCount: Int {
        loadedSourceRows().count { !Languages.allowsSource(language: $0.source.lang, enabled: shownLanguages) }
    }

    /// Sources in switched-on languages grouped by canonical language (the code the toggles
    /// and counts use, so `all` and `multi` are one section), as the architecture describes:
    /// multi-language first, then by the language's name; sources by name inside a group.
    var sections: [(language: String, title: String, rows: [SourceRow])] {
        var byLanguage: [String: [SourceRow]] = [:]
        for row in loadedSourceRows() where Languages.allowsSource(language: row.source.lang, enabled: shownLanguages) {
            byLanguage[Languages.normalized(row.source.lang), default: []].append(row)
        }
        return byLanguage
            .map { language, rows in
                (language: language, title: Self.title(language),
                 rows: rows.sorted { $0.source.name.localizedStandardCompare($1.source.name) == .orderedAscending })
            }
            .sorted { Self.orderKey($0.language) < Self.orderKey($1.language) }
    }

    /// Installed extensions with no sources to list, each with its own way forward.
    var problems: [(record: InstalledExtension, state: ExtensionState)] {
        visible.compactMap { record in
            switch states[record.packageName] {
            case .failed, .missingFile: (record, states[record.packageName]!)
            default: nil
            }
        }
    }

    static func title(_ language: String) -> String {
        if Languages.isMultiple(language) { return String(localized: "Multiple languages") }
        return Languages.displayName(language) ?? language
    }

    private static func orderKey(_ language: String) -> String {
        guard let name = Languages.displayName(language) else { return "" }
        return name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}

/// One source's lists (Popular, Latest, search), their paging, and its filters.
///
/// Every new list cancels the request before it and ignores an answer that arrives late, so a
/// slow Popular answer can never overwrite a newer search. Rows are the full `Manga` values the
/// host sent, ready for the series screen without asking again.
@MainActor @Observable
final class SourceModel {
    enum Mode: Hashable {
        case popular
        case latest
        case search(query: String, filters: [Filter]?)
    }

    enum Phase: Equatable {
        case idle, loading, loaded, empty
        case failed(String)
    }

    let source: SourceInfo
    private(set) var mode: Mode = .popular
    private(set) var phase: Phase = .idle
    private(set) var paging = MangaPaging()
    private(set) var isPaging = false
    private(set) var pagingFailure: String?
    /// The filters as the extension offers them, and the copy being edited / last applied.
    private(set) var defaultFilters: [Filter]?
    var editedFilters: [Filter] = []
    private(set) var filtersPhase: Phase = .idle

    private let provider: @Sendable () async throws -> any SourceServing
    private var generation = 0
    private var filterGeneration = 0
    private var task: Task<Void, Never>?
    private var filterTask: Task<Void, Never>?

    init(source: SourceInfo, provider: @escaping @Sendable () async throws -> any SourceServing) {
        self.source = source
        self.provider = provider
    }

    var mangas: [Manga] { paging.mangas }
    var hasActiveFilters: Bool {
        guard case .search(_, let filters) = mode, let filters, let defaultFilters else { return false }
        return filters != defaultFilters
    }
    var query: String {
        if case .search(let query, _) = mode { return query }
        return ""
    }

    /// Starts the retained list: a fresh model asks for Popular, but a model returning from
    /// `cancelAll` resumes its own `mode` (a search keeps its query and applied filters).
    func start() {
        guard phase == .idle else { return }
        loadFirst(mode)
    }

    func select(_ newMode: Mode) {
        guard newMode != mode || phase == .idle else { return }
        loadFirst(newMode)
    }

    func search(query: String) {
        let filters: [Filter]? = if case .search(_, let current) = mode { current } else { nil }
        loadFirst(.search(query: query, filters: filters))
    }

    func applyFilters(_ filters: [Filter]) {
        editedFilters = filters
        loadFirst(.search(query: query, filters: filters))
    }

    /// Back to the extension's own filter states; the list follows (Popular, or the text
    /// search without filters when a query is in use).
    func clearFilters() {
        guard let defaultFilters else { return }
        editedFilters = defaultFilters
        if case .search(let query, _) = mode, !query.isEmpty {
            loadFirst(.search(query: query, filters: nil))
        } else {
            loadFirst(.popular)
        }
    }

    func retry() { loadFirst(mode) }

    func refresh() { loadFirst(mode) }

    /// Loads the next page when the list is on screen, has one, and is not already asking.
    func loadNextIfNeeded(current manga: Manga) {
        guard manga.url == paging.mangas.last?.url else { return }
        loadNext()
    }

    func loadNext() {
        guard phase == .loaded || phase == .empty, paging.hasNextPage, !isPaging, pagingFailure == nil else { return }
        isPaging = true
        let gen = generation
        let mode = mode
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let service = try await provider()
                try Task.checkCancellation()
                // A page of repeats adds no row, so the last visible row never appears again
                // to ask for more: follow such pages on, within the paging limit, and then
                // stop so the grid's Load More button is the way on.
                while true {
                    try Task.checkCancellation()
                    let result = try await Self.fetch(service, source: source.id, mode: mode, page: self.paging.nextPage)
                    guard gen == self.generation, !Task.isCancelled else { return }
                    let added = self.paging.append(result)
                    if added > 0 || !self.paging.canContinueAutomatically { break }
                }
                self.isPaging = false
                self.phase = self.paging.mangas.isEmpty ? .empty : .loaded
            } catch {
                guard gen == self.generation, !Task.isCancelled else { return }
                self.isPaging = false
                if Self.isCancelled(error) { return }
                self.pagingFailure = SourceMessages.text(for: error)
            }
        }
    }

    /// Stops every request this model has running (leaving the source). State returns to a
    /// restartable form: a list that was loading starts again from `start`, loaded rows stay.
    func cancelAll() {
        generation += 1
        task?.cancel()
        task = nil
        filterGeneration += 1
        filterTask?.cancel()
        filterTask = nil
        isPaging = false
        pagingFailure = nil
        if phase == .loading {
            paging.reset()
            phase = .idle
        }
        if filtersPhase == .loading {
            filtersPhase = defaultFilters == nil ? .idle : .loaded
        }
    }

    func retryPaging() {
        pagingFailure = nil
        loadNext()
    }

    /// Fetches the extension's filters once; the editor then works on a copy, and the tree is
    /// sent back with only its states changed (docs/bridge-contract.md section 4).
    func loadFilters() {
        guard defaultFilters == nil, filtersPhase != .loading else { return }
        filtersPhase = .loading
        filterGeneration += 1
        let gen = filterGeneration
        filterTask?.cancel()
        filterTask = Task { [weak self] in
            guard let self else { return }
            do {
                let service = try await provider()
                try Task.checkCancellation()
                let filters = try await service.filters(source.id)
                guard gen == self.filterGeneration, !Task.isCancelled else { return }
                defaultFilters = filters
                if case .search(_, let applied) = mode, let applied { editedFilters = applied } else { editedFilters = filters }
                filtersPhase = .loaded
            } catch {
                guard gen == self.filterGeneration, !Task.isCancelled else { return }
                if Self.isCancelled(error) { return }
                filtersPhase = .failed(SourceMessages.text(for: error))
            }
        }
    }

    private func loadFirst(_ newMode: Mode) {
        mode = newMode
        generation += 1
        task?.cancel()
        paging.reset()
        phase = .loading
        isPaging = false
        pagingFailure = nil
        let gen = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let service = try await provider()
                try Task.checkCancellation()
                let result = try await Self.fetch(service, source: source.id, mode: newMode, page: 1)
                guard gen == self.generation, !Task.isCancelled else { return }
                self.paging.append(result)
                self.phase = self.paging.mangas.isEmpty ? .empty : .loaded
            } catch {
                guard gen == self.generation, !Task.isCancelled else { return }
                if Self.isCancelled(error) { return }
                self.phase = .failed(SourceMessages.text(for: error))
            }
        }
    }

    static func isCancelled(_ error: any Error) -> Bool {
        if let serviceError = error as? ExtensionServiceError, case .cancelled = serviceError { return true }
        return error is CancellationError
    }

    private static func fetch(_ service: any SourceServing, source: SourceID, mode: Mode, page: Int) async throws -> MangaPage {
        switch mode {
        case .popular: return try await service.popular(source, page: page)
        case .latest: return try await service.latest(source, page: page)
        case .search(let query, let filters): return try await service.search(source, page: page, query: query, filters: filters)
        }
    }
}
