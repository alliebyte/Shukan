//
//  SourceView.swift
//  Shukan
//
//  One source from Browse: Popular and (when the source offers it) Latest as an endlessly
//  paging grid, a Search button for in-source search, and the extension's filters, edited
//  natively and sent back with only their states changed. Tapping a series opens its series
//  screen (`SeriesView`) with the full `Manga` value the grid already holds.
//  Covers come through the extension's own client (`source.fetchUrl`, contract section 5/D4),
//  because some sites need its headers or cookies; the file is decoded once, downsampled, held
//  only in a bounded memory cache, and the transient file is always removed. Nothing is saved.
//

import ImageIO
import ShukanBridge
import SwiftData
import SwiftUI
import UIKit

struct SourceView: View {
    @State private var model: SourceModel
    @State private var showingSearch = false
    @State private var showingFilters = false
    @State private var showingSettings = false
    @State private var showingWebsite = false
    private var package = ""
    private var adult = false
    private let coverProvider: @Sendable () async throws -> any SourceServing

    init(row: SourceRow) {
        package = row.packageName
        adult = row.adult
        let provider: @Sendable () async throws -> any SourceServing = {
            try await HostRuntime.shared.start().task.value.service
        }
        coverProvider = provider
        _model = State(initialValue: SourceModel(source: row.source, provider: provider))
    }

    /// For previews and checks, with a service that answers without a Java VM.
    init(source: SourceInfo, service: any SourceServing) {
        coverProvider = { service }
        _model = State(initialValue: SourceModel(source: source) { service })
    }

    private var isSearching: Bool {
        if case .search = model.mode { return true }
        return false
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Picker("List", selection: Binding(
                    get: { model.mode },
                    set: { model.select($0) }
                )) {
                    Text("Popular").tag(SourceModel.Mode.popular)
                    if model.source.supportsLatest {
                        Text("Latest").tag(SourceModel.Mode.latest)
                    }
                    if isSearching {
                        Text("Search").tag(model.mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .disabled(model.phase == .loading)

                content
            }
            .padding(.vertical, 8)
        }
        .navigationTitle(model.source.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if websiteURL != nil {
                    Button("Open Website", systemImage: "globe") { showingWebsite = true }
                }
                Button("Search", systemImage: "magnifyingglass") { showingSearch = true }
                Button("Filters", systemImage: model.hasActiveFilters
                       ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
                    model.loadFilters()
                    showingFilters = true
                }
                .accessibilityLabel(Text(model.hasActiveFilters ? "Filters, changed" : "Filters"))
                if model.source.isConfigurable {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
            }
        }
        .refreshable { model.refresh() }
        .task { model.start() }
        .onDisappear { model.cancelAll() }
        .sheet(isPresented: $showingSearch) {
            SourceSearchView(current: model.query) { query in model.search(query: query) }
        }
        .sheet(isPresented: $showingFilters) {
            FilterSheet(model: model)
        }
        .sheet(isPresented: $showingSettings) {
            SourceSettingsView(source: model.source) { changed in
                if changed { model.refresh() }
            }
        }
        .sheet(isPresented: $showingWebsite) {
            if let websiteURL {
                // A login or a check passed there changes what the list shows: load it again.
                SiteBrowserView(url: websiteURL) { model.refresh() }
            }
        }
        .navigationDestination(for: SeriesRoute.self) { route in
            SeriesView(route: route, provider: coverProvider)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .loading:
            ProgressView("Loading…")
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't load this list", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { model.retry() }
                    .buttonStyle(.borderedProminent)
                if model.source.isConfigurable {
                    // Many sources need a server address or a login set here first.
                    Button("Source Settings") { showingSettings = true }
                        .buttonStyle(.bordered)
                }
                if websiteURL != nil {
                    Button("Open Website") { showingWebsite = true }
                        .buttonStyle(.bordered)
                }
            }
            .padding(.top, 24)
        case .empty:
            ContentUnavailableView {
                Label(emptyTitle, systemImage: "magnifyingglass")
            } description: {
                Text(emptyDescription)
            } actions: {
                if model.hasActiveFilters {
                    Button("Clear Filters") { model.clearFilters() }
                        .buttonStyle(.bordered)
                }
            }
            .padding(.top, 24)
        case .loaded:
            grid
        }
    }

    /// The source's site, to log in or pass a check by hand; nil for sources without one.
    private var websiteURL: URL? {
        model.source.baseUrl.flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme) ? $0 : nil }
    }

    private var emptyTitle: String {
        switch model.mode {
        case .popular: String(localized: "No series yet")
        case .latest: String(localized: "No updates yet")
        case .search(let query, _): query.isEmpty ? String(localized: "No results") : String(localized: "No results for “\(query)”")
        }
    }

    private var emptyDescription: String {
        switch model.mode {
        case .search(_, let filters) where filters != nil && model.hasActiveFilters:
            String(localized: "Nothing matches. Try different filters.")
        case .search:
            String(localized: "Nothing matches. Try a different search.")
        default:
            String(localized: "This source listed nothing. Pull down to try again.")
        }
    }

    private var grid: some View {
        let columns = [GridItem(.adaptive(minimum: 110, maximum: 160), spacing: 12, alignment: .top)]
        return LazyVGrid(columns: columns, spacing: 16) {
            ForEach(model.mangas, id: \.url) { manga in
                NavigationLink(value: SeriesRoute(source: model.source, manga: manga, package: package, adult: adult)) {
                    MangaCell(manga: manga, source: model.source.id, package: package, provider: coverProvider)
                }
                .buttonStyle(.plain)
                .onAppear { model.loadNextIfNeeded(current: manga) }
            }
            if model.isPaging {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .gridCellColumns(columns.count)
            } else if model.paging.hasNextPage, model.pagingFailure == nil {
                Button("Load More") { model.loadNext() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                    .gridCellColumns(columns.count)
            }
            if let failure = model.pagingFailure {
                VStack(spacing: 8) {
                    Text(failure).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Try Again") { model.retryPaging() }
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .gridCellColumns(columns.count)
            }
        }
        .padding(.horizontal)
    }
}

/// Bounded memory cache. Only saved Library entries retain a downsampled image on disk.
/// The transient download file is removed as soon as the image is decoded (or the fetch fails
/// or is cancelled), so cover browsing leaves nothing on disk.
enum CoverCache {
    static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 120
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    /// Fetches one cover through the source's own client (contract D4), downsamples it for
    /// the grid, and always removes the transient file, including on cancellation.
    static func load(source: SourceID, package: String = "", urlString: String?,
                     provider: @Sendable () async throws -> any SourceServing) async -> UIImage? {
        guard let urlString, let url = URL(string: urlString),
              ["http", "https", LocalLibrary.coverScheme].contains(url.scheme) else { return nil }
        let key = "\(package)\n\(source.rawValue)\n\(urlString)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let folder = URL.cachesDirectory.appending(path: "shukan-covers", directoryHint: .isDirectory)
        let destination = folder.appending(path: UUID().uuidString + ".img")
        defer {
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: destination.path + ".tmp"))
        }
        do {
            let service = try await provider()
            try Task.checkCancellation()
            let fetched = try await service.fetchFile(source, url: url, to: destination)
            guard !Task.isCancelled else { return nil }
            let image = downsampled(fetched.url)
            if let image {
                // The cache cap is about decoded memory, so cost is the bitmap's size,
                // not the compressed bytes that arrived.
                let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? fetched.bytes
                cache.setObject(image, forKey: key, cost: cost)
            }
            return image
        } catch {
            return nil
        }
    }

    /// Decodes at grid size instead of full size, where the file allows it.
    private static func downsampled(_ file: URL) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 360,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

struct CoverArtwork: View {
    let image: UIImage?
    let placeholderFont: Font

    var body: some View {
        Rectangle()
            .fill(.fill.tertiary)
            .aspectRatio(3 / 4, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "book.closed")
                        .font(placeholderFont)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: 8))
    }
}

/// One series in the grid: its cover through the extension's client, or a placeholder, and
/// its title. The full `Manga` stays in the model and is handed to the series screen.
struct MangaCell: View {
    let manga: Manga
    let source: SourceID
    let package: String
    let provider: @Sendable () async throws -> any SourceServing
    let entry: LibraryEntry?
    @Environment(LibraryStore.self) private var library
    @State private var cover: UIImage?

    init(manga: Manga, source: SourceID, package: String = "", entry: LibraryEntry? = nil,
         provider: @escaping @Sendable () async throws -> any SourceServing) {
        self.entry = entry
        self.manga = manga
        self.source = source
        self.package = package
        self.provider = provider
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverArtwork(image: cover, placeholderFont: .title2)
            Text(manga.title)
                .font(.caption)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(manga.title))
        .task(id: manga.thumbnailUrl) {
            if let entry, let data = entry.coverData, let local = UIImage(data: data) {
                cover = local
                if entry.cachedCoverURL == manga.thumbnailUrl { return }
            }
            guard let url = manga.thumbnailUrl,
                  let image = await CoverCache.load(source: source, package: package,
                                                    urlString: url, provider: provider),
                  !Task.isCancelled else { return }
            cover = image
            if let entry, entry.modelContext != nil, entry.cover == url, let data = image.pngData() {
                library.write { _ in entry.saveCover(data, url: url) }
            }
        }
    }
}

/// Asks for the words to look for in this one source; the list only changes on Search.
private struct SourceSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    let submit: (String) -> Void

    init(current: String, submit: @escaping (String) -> Void) {
        _text = State(initialValue: current)
        self.submit = submit
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $text)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit(search)
            }
            .navigationTitle("Search this source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Search", action: search)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func search() {
        submit(text.trimmingCharacters(in: .whitespaces))
        dismiss()
    }
}

// MARK: - Filters

/// The extension's filters, edited on a copy. Apply searches with them; Clear puts the
/// extension's own states back. The tree, its order and its names are never changed here:
/// only `state` values move (docs/bridge-contract.md section 4).
private struct FilterSheet: View {
    @Bindable var model: SourceModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [Filter] = []
    /// Text typed in this sheet's own search field. It only decides which rows are shown;
    /// `draft` (and so the tree sent back on Apply) is never filtered or reordered by it.
    @State private var filterSearchText = ""

    private var foldedFilterQuery: String { Filter.foldedFilterSearchText(filterSearchText) }

    private var hasVisibleFilterMatches: Bool {
        draft.contains { $0.matchesFilterSearch(foldedFilterQuery) }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch model.filtersPhase {
                case .idle, .loading:
                    ProgressView("Loading filters…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn't load filters", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { model.loadFilters() }
                            .buttonStyle(.borderedProminent)
                    }
                case .empty:
                    ContentUnavailableView("No filters", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("This source offers no filters."))
                case .loaded:
                    Form {
                        if !foldedFilterQuery.isEmpty && !hasVisibleFilterMatches {
                            ContentUnavailableView {
                                Label("No matching filters", systemImage: "magnifyingglass")
                            } description: {
                                Text("No filters match “\(filterSearchText.trimmingCharacters(in: .whitespacesAndNewlines))”")
                            }
                        } else {
                            FilterListEditor(filters: $draft, foldedQuery: foldedFilterQuery)
                        }
                    }
                    .searchable(text: $filterSearchText, placement: .navigationBarDrawer(displayMode: .always),
                                prompt: Text("Search filters"))
                }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear") {
                        if let defaults = model.defaultFilters { draft = defaults }
                    }
                    .disabled(model.defaultFilters == nil || draft == model.defaultFilters)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        model.applyFilters(draft)
                        dismiss()
                    }
                    .disabled(model.defaultFilters == nil)
                }
            }
        }
        .onAppear {
            model.loadFilters()
            draft = model.editedFilters
        }
        .onChange(of: model.defaultFilters) {
            if draft.isEmpty { draft = model.editedFilters }
        }
    }
}

/// Edits a list of filters in place, recursing into groups. Every contract shape has a
/// native control; a shape the app cannot describe is shown but cannot be changed.
///
/// Rows are the filters at their original indexes, in their original order: while a search
/// query is active, rows that do not match are simply not drawn, and group headings (and
/// everything below a matching heading) stay on screen for context. Nothing here removes,
/// moves or renames a filter, so clearing the search or applying shows exactly the draft
/// that was edited, hidden rows included.
struct FilterListEditor: View {
    @Binding var filters: [Filter]
    /// The sheet's search text, already folded for case- and diacritic-insensitive matching;
    /// empty while no search is active.
    var foldedQuery: String = ""
    /// Whether a heading above this list already matches the search, so every row below it
    /// stays on screen.
    var ancestorMatches: Bool = false

    var body: some View {
        ForEach(filters.indices, id: \.self) { index in
            if isVisible(filters[index]) {
                FilterRow(filter: $filters[index], foldedQuery: foldedQuery,
                          ancestorMatches: ancestorMatches || matchesSelf(filters[index]))
            }
        }
    }

    private func isVisible(_ filter: Filter) -> Bool {
        guard !foldedQuery.isEmpty else { return true }
        if ancestorMatches { return true }
        return filter.matchesFilterSearch(foldedQuery)
    }

    /// Only a group heading can make the rows below it match.
    private func matchesSelf(_ filter: Filter) -> Bool {
        guard !foldedQuery.isEmpty,
              case .group(let name, _) = filter else { return false }
        return Filter.foldedFilterSearchText(name).contains(foldedQuery)
    }
}

private struct FilterRow: View {
    @Binding var filter: Filter
    var foldedQuery: String = ""
    var ancestorMatches: Bool = false

    var body: some View {
        switch filter {
        case .header(let name):
            Text(name)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
                .accessibilityAddTraits(.isHeader)
        case .separator:
            Divider()
        case .select(let name, let values, _):
            Picker(name, selection: selectBinding(values: values)) {
                ForEach(values.indices, id: \.self) { index in
                    Text(values[index]).tag(index)
                }
            }
        case .text(let name, _):
            LabeledContent {
                TextField(name, text: textBinding)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
            } label: {
                Text(name).fixedSize(horizontal: false, vertical: true)
            }
        case .checkbox(let name, _):
            Toggle(name, isOn: checkboxBinding)
        case .tristate(let name, let state):
            // One compact row, like a Toggle row: the name on the left (wrapping instead of
            // truncating at large text sizes) and the current state on the right. Tapping
            // cycles Ignore -> Include -> Exclude; VoiceOver also offers each state directly.
            Button(action: cycleTristate) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(name)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 4) {
                        Image(systemName: tristateIcon(state))
                            .foregroundStyle(tristateIconColor(state))
                            .accessibilityHidden(true)
                        Text(tristateText(state))
                    }
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(name))
            .accessibilityValue(Text(tristateText(state)))
            .accessibilityHint(Text("Tap to cycle between Ignore, Include and Exclude"))
            .accessibilityAction(named: Text("Ignore")) { setTristate(.ignore) }
            .accessibilityAction(named: Text("Include")) { setTristate(.include) }
            .accessibilityAction(named: Text("Exclude")) { setTristate(.exclude) }
        case .group(let name, _):
            // A heading row plus its children, with no Section: a Section made inside the
            // editor's ForEach is not a Form section, so its rows gave up their native row
            // layout (each tag row ballooned with blank space). A Group flattens into the
            // Form, so every child stays an individual native row.
            Group {
                if !name.isEmpty {
                    Text(name)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                        .accessibilityAddTraits(.isHeader)
                }
                FilterListEditor(filters: groupBinding, foldedQuery: foldedQuery,
                                 ancestorMatches: ancestorMatches)
            }
        case .sort(let name, let values, _):
            Group {
                Picker(name, selection: sortBinding(values: values)) {
                    Text("Default").tag(Optional<Int>.none)
                    ForEach(values.indices, id: \.self) { index in
                        Text(values[index]).tag(Optional(index))
                    }
                }
                if case .sort(_, _, let state?) = filter {
                    Toggle("Ascending", isOn: sortAscendingBinding(state: state))
                }
            }
        case .unknown(let name):
            LabeledContent {
                Text(String(localized: "Not supported"))
            } label: {
                Text(name).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.secondary)
        }
    }

    private func tristateText(_ state: TriState) -> String {
        switch state {
        case .ignore: return String(localized: "Ignore")
        case .include: return String(localized: "Include")
        case .exclude: return String(localized: "Exclude")
        }
    }

    private func tristateIcon(_ state: TriState) -> String {
        switch state {
        case .ignore: return "circle"
        case .include: return "plus.circle.fill"
        case .exclude: return "minus.circle.fill"
        }
    }

    /// The icon echoes the state's word, so it never carries meaning on its own; the colour
    /// is a hint on top of that, not the only signal.
    private func tristateIconColor(_ state: TriState) -> Color {
        switch state {
        case .ignore: return .secondary
        case .include: return .green
        case .exclude: return .red
        }
    }

    private func setTristate(_ state: TriState) {
        guard case .tristate(let name, _) = filter else { return }
        filter = .tristate(name: name, state: state)
    }

    private func cycleTristate() {
        guard case .tristate(_, let state) = filter else { return }
        let next: TriState = switch state { case .ignore: .include; case .include: .exclude; case .exclude: .ignore }
        setTristate(next)
    }

    private func selectBinding(values: [String]) -> Binding<Int> {
        Binding(
            get: { if case .select(_, _, let state) = filter { min(max(state, 0), max(values.count - 1, 0)) } else { 0 } },
            set: { if case .select(let name, let values, _) = filter { filter = .select(name: name, values: values, state: $0) } }
        )
    }

    private var textBinding: Binding<String> {
        Binding(
            get: { if case .text(_, let state) = filter { state } else { "" } },
            set: { if case .text(let name, _) = filter { filter = .text(name: name, state: $0) } }
        )
    }

    private var checkboxBinding: Binding<Bool> {
        Binding(
            get: { if case .checkbox(_, let state) = filter { state } else { false } },
            set: { if case .checkbox(let name, _) = filter { filter = .checkbox(name: name, state: $0) } }
        )
    }

    private var groupBinding: Binding<[Filter]> {
        Binding(
            get: { if case .group(_, let children) = filter { children } else { [] } },
            set: { if case .group(let name, _) = filter { filter = .group(name: name, children: $0) } }
        )
    }

    private func sortBinding(values: [String]) -> Binding<Int?> {
        Binding(
            get: { if case .sort(_, _, let state) = filter { state?.index } else { nil } },
            set: { newIndex in
                guard case .sort(let name, let values, let state) = filter else { return }
                filter = .sort(name: name, values: values,
                               state: newIndex.map { SortSelection(index: $0, ascending: state?.ascending ?? true) })
            }
        )
    }

    private func sortAscendingBinding(state: SortSelection) -> Binding<Bool> {
        Binding(
            get: { if case .sort(_, _, let current?) = filter { current.ascending } else { state.ascending } },
            set: { ascending in
                guard case .sort(let name, let values, let current?) = filter else { return }
                filter = .sort(name: name, values: values, state: SortSelection(index: current.index, ascending: ascending))
            }
        )
    }
}
