//
//  ReaderModel.swift
//  Shukan
//
//  The reader's state: one chapter at a time, in one of four reading modes (M10): right to left
//  (the default), left to right, vertical paging, or webtoon (one continuous vertical scroll).
//  Resolved preferences apply without reopening the chapter.
//
//  Saved chapters use a local provider before resolving the host. The preloader owns
//  only temporary files in Caches, including links to the persistent download.
//
//  Past either end of a chapter the paged modes show a transition screen naming the chapter
//  further on; going on past it (or its button) opens that chapter, at its first page going
//  forward or its last page going back. The chapter order is the source's list read bottom-up
//  (`ChapterNeighbours`).
//

import ShukanBridge
import SwiftUI

/// What the reader needs from the extension host, so previews and checks can run without Java.
struct ReaderBackend: Sendable {
    let pages: @Sendable (SourceID, Chapter) async throws -> [Page]
    let images: any PageImageProvider
    /// Optional asynchronous loader for the series' full chapter list when opened from a single
    /// chapter (e.g., UpdatesView) so page loading starts immediately without blocking on neighbours.
    var chapters: (@Sendable () async throws -> [ChapterRow])? = nil

    /// The running host: page lists from the extension, images through the Java provider.
    static let live: @Sendable () async throws -> ReaderBackend = {
        let service = try await HostRuntime.shared.start().task.value.service
        return ReaderBackend(pages: { try await service.pages($0, chapter: $1) },
                             images: JavaPageImageProvider(service: service))
    }
}

/// A chapter to open in the reader, with the series' whole chapter list (in the source's order)
/// so the reader can move on to the chapters either side.
struct ReaderRoute: Identifiable, Hashable {
    let source: SourceInfo
    let seriesTitle: String
    let row: ChapterRow
    var chapters: [ChapterRow] = []
    /// Full series route for persisting reading progress, bookmarks, and history.
    var series: SeriesRoute? = nil
    var cover: String? = nil

    var id: Int { row.position }

    static func title(of row: ChapterRow) -> String {
        if let name = row.name { return name }
        if let number = row.number { return String(localized: "Chapter \(number.formatted())") }
        return String(localized: "Untitled chapter")
    }
}

@MainActor @Observable
final class ReaderModel {
    enum Phase: Equatable {
        case loading
        case failed(String)
        case empty
        case reading
    }

    let route: ReaderRoute
    /// The open chapter (the route's at first; another one after a chapter change).
    private(set) var chapter: ChapterRow
    /// The series' chapter list in source order (populated from `route.chapters`, or loaded
    /// asynchronously via `ReaderBackend.chapters` when opened from a single chapter).
    private(set) var chapters: [ChapterRow]
    /// Bumped when `chapters` updates asynchronously so the pager/strip refreshes neighbours.
    private(set) var chaptersRevision = 0
    private(set) var settings = ReaderSettings()
    var mode: ReadingMode { settings.mode }
    private(set) var phase: Phase = .loading
    private(set) var pageCount = 0
    /// What the reader shows: a page, or (paged modes) a transition past either end.
    private(set) var position: ReaderItem = .page(0)
    private(set) var states: [PagePreloader.State] = []
    /// Pages of the open chapter known to be wide (landscape) images: one image that is
    /// already a whole spread, so it is shown alone and pairing starts fresh after it.
    /// Learned from each fetched page's header (and, failing that, its decoded size);
    /// pages not yet fetched count as portrait.
    private(set) var widePages: Set<Int> = []
    /// Bumped when `widePages` changes how the chapter groups into spreads, so the pager
    /// can rebuild the shown spread around the page being read.
    private(set) var spreadsRevision = 0
    /// Bumped whenever another chapter is opened; the page views of the old one are rebuilt.
    private(set) var chapterGeneration = 0
    private(set) var isBookmarked = false
    var chromeVisible = false

    /// Decoded images of the pages next to the shown one, so a page turn rarely waits.
    @ObservationIgnored let decoder = PageDecoder()
    /// Told whenever a page's state changes; the UIKit pager or strip refreshes that page. Owned by
    /// the view showing the pages, so a view torn down after its replacement took over (a mode
    /// switch) cannot remove the replacement's callback.
    @ObservationIgnored let onPageStateChange = OwnedCallback<Int>()

    private let backend: @Sendable () async throws -> ReaderBackend
    @ObservationIgnored private let store: LibraryStore?
    @ObservationIgnored private var lastRecorded: (chapterURL: String, page: Int, count: Int, canComplete: Bool)?
    /// True once the open chapter's last page has been shown during this visit; skipping ahead does not count.
    @ObservationIgnored private var finishedChapter = false
    /// True when the latest progress save failed and must be retried on the next flush or move.
    @ObservationIgnored private var saveFailed = false
    /// True after navigating backward to an older chapter until the user actually turns a page,
    /// independent of `startAtEnd` (which mode switches clear for layout).
    @ObservationIgnored private var suppressProgressUntilMoved = false
    /// Pages whose decoded image has been successfully displayed in the current chapter.
    @ObservationIgnored private var displayedPages: Set<Int> = []
    /// Pages currently intersecting the viewport in webtoon mode (`nil` when only a card is visible).
    @ObservationIgnored private var onScreenPages: ClosedRange<Int>?
    @ObservationIgnored private var preloader: PagePreloader?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var chaptersTask: Task<Void, Never>?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var focusTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var closed = false
    /// The chapter opened at its last page (it was reached by going back from the next one)
    /// and the reader has not moved since; the webtoon strip then shows that page's end.
    @ObservationIgnored private(set) var startAtEnd = false
    /// Pages the webtoon strip has on screen; they are fetched first and kept decoded (with the
    /// ones either side).
    @ObservationIgnored private var visiblePages: ClosedRange<Int>?

    init(route: ReaderRoute, backend: @escaping @Sendable () async throws -> ReaderBackend,
         store: LibraryStore? = nil) {
        self.route = route
        self.chapter = route.row
        self.chapters = route.chapters
        self.backend = backend
        self.store = store
        self.isBookmarked = Self.savedProgress(store: store, route: route, chapter: route.row)?.isBookmarked ?? false
    }

    var canPersist: Bool { store != nil && route.series != nil }

    func toggleBookmark() {
        guard let store, let series = route.series else { return }
        if let updated = store.toggleBookmark(sourceID: series.source.id.rawValue,
                                              seriesURL: series.manga.url,
                                              chapterURL: chapter.chapter.url) {
            isBookmarked = updated
        }
    }

    @discardableResult
    func flushProgress() -> Bool {
        guard !closed, phase == .reading, pageCount > 0, !suppressProgressUntilMoved else { return true }
        switch position {
        case .page(let index):
            // If final-page completion was already committed (e.g. a short final webtoon page
            // became visible while the midpoint remained on an earlier page), do not overwrite
            // that completion with an earlier resume position during a no-movement flush—unless
            // a subsequent move failed to save and needs retrying.
            if !saveFailed,
               let lastRecorded,
               lastRecorded.chapterURL == chapter.chapter.url,
               lastRecorded.page == pageCount - 1,
               lastRecorded.canComplete {
                return true
            }
            return recordProgress(page: index)
        case .transition(.next):
            // Retry completion if the write failed when arriving at the next-chapter transition.
            if saveFailed {
                return recordProgress(page: pageCount - 1, forceComplete: true)
            }
            return true
        case .transition(.previous), .chapter:
            return true
        }
    }

    /// Called by the pager or webtoon view once a page's image has been decoded and displayed.
    /// The decoded size is a fallback for learning a page is wide when its header could not
    /// be read as it arrived.
    func pageDisplayed(_ index: Int, width: Double = 0, height: Double = 0) {
        guard !closed, phase == .reading, index >= 0, index < pageCount else { return }
        displayedPages.insert(index)
        if width > 0, height > 0, width.isFinite, height.isFinite {
            notePageSize(index, width: Int(width.rounded()), height: Int(height.rounded()))
        }
        let last = pageCount - 1
        if !suppressProgressUntilMoved, isPageVisible(index), spread(at: index).contains(last),
           spread(at: index).allSatisfy({ displayedPages.contains($0) }) {
            recordProgress(page: last)
        }
    }

    /// Called when a page view releases or clears its displayed image.
    func pageCleared(_ index: Int) {
        displayedPages.remove(index)
    }

    private func isPageVisible(_ index: Int) -> Bool {
        if mode.isPaged {
            return position.page != nil && spread(at: currentIndex).contains(index)
        }
        return onScreenPages?.contains(index) ?? false
    }

    var chapterTitle: String { ReaderRoute.title(of: chapter) }

    /// The shown page in reading order (0 is the chapter's first page); on a transition, the
    /// page next to it.
    var currentIndex: Int {
        switch position {
        case .page(let index): index
        case .transition(.previous), .chapter(.previous): 0
        case .transition(.next), .chapter(.next): max(pageCount - 1, 0)
        }
    }

    /// The chapter in `direction` from the open one, if the series has one there.
    func neighbour(_ direction: ChapterDirection) -> ChapterRow? {
        let rows = chapters
        guard let here = rows.firstIndex(where: { $0.position == chapter.position }),
              let target = ChapterNeighbours.position(direction, from: here, count: rows.count) else { return nil }
        return rows[target]
    }

    var hasNext: Bool { neighbour(.next) != nil }
    var hasPrevious: Bool { neighbour(.previous) != nil }

    func start() {
        guard !closed, loadTask == nil, phase != .reading else { return }
        if chapters.count <= 1 && chaptersTask == nil {
            loadChaptersInBackground()
        }
        load()
    }

    private func loadChaptersInBackground() {
        let backend = self.backend
        chaptersTask = Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await backend()
                guard let loader = resolved.chapters else { return }
                let fetched = try await loader()
                guard !self.closed, !Task.isCancelled, !fetched.isEmpty else { return }
                guard let matched = fetched.first(where: { $0.chapter.url == self.chapter.chapter.url }) else { return }
                self.chapters = fetched
                self.chapter = matched
                self.chaptersRevision += 1
            } catch {
                // Neighbour list is best-effort; keep reading the opened chapter cleanly.
            }
        }
    }

    func retry() {
        guard !closed else { return }
        load()
    }

    private var landscape = false
    var pairing: PagePairing {
        guard settings.usesSpreads(landscape: landscape) else { return .single }
        return settings.firstPageAlone ? .firstAlone : .fromFirst
    }
    private var paired: Bool { pairing != .single }

    func setLandscape(_ value: Bool) {
        let wasPaired = paired
        landscape = value
        if paired != wasPaired, phase == .reading {
            focus(currentIndex)
            predecodeNeighbours()
        }
    }

    func spread(at index: Int) -> ClosedRange<Int> {
        pairing.range(index, count: pageCount, widePages: widePages)
    }

    /// Records a page's pixel size. A wide page stands alone as a spread from then on, so
    /// when learning one regroups the chapter, the pager is told (via `spreadsRevision`)
    /// to rebuild around the current page — which keeps its exact index — and fetching and
    /// decoding refocus on the new spread. In single-page layouts the size is only
    /// remembered, for if spreads are turned on.
    private func notePageSize(_ index: Int, width: Int, height: Int) {
        guard phase == .reading, index >= 0, index < pageCount,
              PagePairing.isWidePage(width: width, height: height),
              !widePages.contains(index) else { return }
        let before = paired ? pairing.spreads(count: pageCount, widePages: widePages) : nil
        widePages.insert(index)
        guard paired, pairing.spreads(count: pageCount, widePages: widePages) != before else { return }
        spreadsRevision += 1
        focus(currentIndex)
        predecodeNeighbours()
    }

    func apply(_ settings: ReaderSettings) {
        let previousPairing = pairing
        let previous = self.settings
        self.settings = settings
        guard previous.mode != mode else {
            if phase == .reading, previous.preload != settings.preload || previousPairing != pairing {
                focus(currentIndex)
                predecodeNeighbours()
            }
            return
        }
        startAtEnd = false
        visiblePages = nil
        onScreenPages = nil
        // The strip has no transition screens; it shows the page next to one.
        if !mode.isPaged, position.page == nil { position = .page(currentIndex) }
        // Back to the paged window (the strip reports what it shows once laid out).
        if phase == .reading { focus(currentIndex) }
        predecodeNeighbours()
    }

    /// Shows page `index` and fetches around it (the slider, or a page turn).
    func show(_ index: Int) {
        guard pageCount > 0 else { return }
        arrive(at: .page(min(max(index, 0), pageCount - 1)))
    }

    /// The pager arrived at `item`. Arriving at the next or previous chapter opens it.
    func arrive(at item: ReaderItem) {
        guard !closed, phase == .reading, item != position else { return }
        startAtEnd = false
        suppressProgressUntilMoved = false
        switch item {
        case .chapter(let direction):
            open(direction)
        case .transition(let direction):
            if direction == .next, pageCount > 0 { recordProgress(page: pageCount - 1, forceComplete: true) }
            position = item
        case .page(let index):
            guard index >= 0, index < pageCount else { return }
            let moved = index != currentIndex
            position = item
            if moved {
                focus(index)
                recordProgress(page: index)
            }
            predecodeNeighbours()
        }
    }

    /// The webtoon strip scrolled: `current` is the page in the middle of the screen and
    /// `visible` the pages on screen. `userInitiated` is `false` during automatic layout
    /// adjustments (such as initial layout or pinning to the end on backward chapter navigation).
    /// `onScreen` is the range of pages actually intersecting the viewport (`nil` when only a card is visible).
    func scrolled(current: Int, visible: ClosedRange<Int>, userInitiated: Bool = true,
                  onScreen: ClosedRange<Int>? = nil) {
        guard !closed, phase == .reading, pageCount > 0 else { return }
        let range = visible.clamped(to: 0...(pageCount - 1))
        let rangeChanged = range != visiblePages
        let previousOnScreen = onScreenPages
        visiblePages = range
        onScreenPages = onScreen?.clamped(to: 0...(pageCount - 1))
        let current = min(max(current, 0), pageCount - 1)
        let positionChanged = position != .page(current)
        if positionChanged {
            position = .page(current)
            if userInitiated {
                startAtEnd = false
                suppressProgressUntilMoved = false
            }
            if !suppressProgressUntilMoved {
                recordProgress(page: current)
            }
        }
        let finalPage = pageCount - 1
        if !suppressProgressUntilMoved,
           (positionChanged || onScreenPages != previousOnScreen),
           isPageVisible(finalPage),
           displayedPages.contains(finalPage) {
            recordProgress(page: finalPage)
        }
        // Every page on screen is fetched, not only those near the middle one.
        if rangeChanged || focusedIndex != current { focus(current) }
        predecodeNeighbours()
    }

    /// Opens the chapter in `direction`: the next one at its first page, the previous one at its
    /// last. The open chapter's fetches are cancelled and its images deleted.
    func open(_ direction: ChapterDirection) {
        guard !closed, let target = neighbour(direction) else { return }
        if direction == .next {
            if phase == .reading, pageCount > 0 {
                guard recordProgress(page: pageCount - 1, forceComplete: true) else { return }
            } else if phase == .empty, let store, let series = route.series {
                guard store.setRead(true, sourceID: series.source.id.rawValue,
                                    seriesURL: series.manga.url,
                                    chapterURLs: [chapter.chapter.url]) else { return }
            }
        } else {
            guard flushProgress() else { return }
        }
        leaveChapter()
        chapter = target
        isBookmarked = Self.savedProgress(store: store, route: route, chapter: target)?.isBookmarked ?? false
        startAtEnd = direction == .previous
        suppressProgressUntilMoved = direction == .previous
        chapterGeneration += 1
        load()
    }

    /// Try Again on a page: fetches a failed page again, or deletes and fetches again a page whose
    /// file arrived but could not be read as an image.
    func retryPage(_ index: Int) {
        guard let preloader else { return }
        if case .ready = state(of: index) {
            Task { await preloader.refetch(index) }
        } else {
            Task { await preloader.retry(index) }
        }
    }

    func state(of index: Int) -> PagePreloader.State {
        states.indices.contains(index) ? states[index] : .waiting
    }

    /// Leaving the reader: cancels every call and deletes the fetched images.
    func close() {
        guard !closed else { return }
        flushProgress()
        closed = true
        generation += 1
        loadTask?.cancel()
        chaptersTask?.cancel()
        chaptersTask = nil
        updatesTask?.cancel()
        decoder.close()
        if let preloader { Task { await preloader.close() } }
        preloader = nil
        reportFinished()
    }

    /// Tells the library about a finished chapter once nothing here needs its pages any more.
    private func reportFinished() {
        guard finishedChapter else { return }
        finishedChapter = false
        if let store, let series = route.series { store.finishedReading(series: series, chapter: chapter.chapter) }
    }

    /// Ends the open chapter's fetches and forgets its pages, before another chapter opens.
    private func leaveChapter() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        updatesTask?.cancel()
        updatesTask = nil
        if let preloader { Task { await preloader.close() } }
        preloader = nil
        focusTask = nil
        decoder.reset()
        visiblePages = nil
        onScreenPages = nil
        focusedIndex = nil
        displayedPages.removeAll()
        saveFailed = false
        pageCount = 0
        states = []
        widePages.removeAll()
        position = .page(0)
        reportFinished()
    }

    private var offlineBackend: ReaderBackend? {
        store?.downloads.offlineBackend(series: route.series, chapter: chapter.chapter)
    }

    private func load() {
        generation += 1
        let gen = generation
        loadTask?.cancel()
        phase = .loading
        let source = route.source.id
        let chapter = chapter.chapter
        let backend = backend
        let offline = offlineBackend
        loadTask = Task { [weak self] in
            do {
                let resolved: ReaderBackend
                if let offline { resolved = offline } else { resolved = try await backend() }
                try Task.checkCancellation()
                let pages = try await resolved.pages(source, chapter)
                guard let self, gen == self.generation, !Task.isCancelled else { return }
                self.loadTask = nil
                self.begin(pages: pages, images: resolved.images)
            } catch {
                guard let self, gen == self.generation, !Task.isCancelled else { return }
                self.loadTask = nil
                if SourceModel.isCancelled(error) { return }
                self.phase = .failed(SourceMessages.text(for: error))
            }
        }
    }

    private func begin(pages: [Page], images: any PageImageProvider) {
        guard !pages.isEmpty else {
            phase = .empty
            return
        }
        Self.removeLeftoversOnce()
        let refs = pages.map { PageRef(source: route.source.id, chapterURL: chapter.chapter.url, page: $0) }
        let folder = Self.root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        var provider = images
        #if DEBUG
        decoder.timings = nil
        if UserDefaults.standard.bool(forKey: ReaderTimings.key) {
            let timings = ReaderTimings()
            ReaderTimings.latest = timings
            decoder.timings = timings
            provider = TimedImages(provider: images, timings: timings)
        }
        #endif
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      describe: { SourceMessages.text(for: $0) })
        self.preloader = preloader
        pageCount = refs.count
        states = Array(repeating: .waiting, count: refs.count)
        widePages.removeAll()
        displayedPages.removeAll()
        let saved = Self.savedProgress(store: store, route: route, chapter: chapter)
        isBookmarked = saved?.isBookmarked ?? false
        let first = ChapterProgress.resumePage(for: saved, pageCount: refs.count, startAtEnd: startAtEnd)
        position = .page(first)
        phase = .reading
        lastRecorded = nil
        saveFailed = false
        // Landing at the end of an older chapter via backward navigation must not mark it read
        // or wipe its saved progress until the user actually navigates within it.
        if !suppressProgressUntilMoved {
            recordProgress(page: first)
        }
        let gen = generation
        updatesTask = Task { [weak self] in
            for await update in preloader.updates {
                guard let self, gen == self.generation else { return }
                self.states[update.index] = update.state
                // An immediately available file can reach the view before the
                // header probe returns. Register it before the view asks to decode.
                if self.decodeWindow.contains(update.index) { self.predecodeNeighbours() }
                self.onPageStateChange(update.index)
                // A fetched page's header says whether it is a wide spread, before it is
                // decoded or shown, so grouping can still change around the current page.
                if case .ready(let file) = update.state,
                   let size = await Task.detached(priority: .utility, operation: { PageDecoder.dimensions(of: file) }).value,
                   gen == self.generation, !self.closed {
                    self.notePageSize(update.index, width: size.width, height: size.height)
                }
            }
        }
        focus(first)
        predecodeNeighbours()
    }

    @ObservationIgnored private var focusedIndex: Int?

    /// Hands focus changes to the preloader one after another, so a quick run of page turns can
    /// never arrive out of order and leave it fetching around a page no longer shown. In the
    /// webtoon strip the pages on screen go with it.
    private func focus(_ index: Int) {
        guard let preloader else { return }
        focusedIndex = index
        let visible = paired ? spread(at: index) : (mode.isPaged ? nil : visiblePages)
        let preload = settings.preload
        let previous = focusTask
        focusTask = Task {
            await previous?.value
            await preloader.focus(index, visible: visible, preload: preload)
        }
    }

    /// The pages kept decoded: the shown one and the ones either side, or in the webtoon strip
    /// the ones on screen and either side of them.
    private var decodeWindow: ClosedRange<Int> {
        guard pageCount > 0 else { return 0...0 }
        if !mode.isPaged, let visiblePages {
            return max(visiblePages.lowerBound - 1, 0)...min(visiblePages.upperBound + 1, pageCount - 1)
        }
        let range = spread(at: currentIndex)
        return max(range.lowerBound - 1, 0)...min(range.upperBound + 1, pageCount - 1)
    }

    /// Limits decoding to the decode window and starts decoding it, shown page first.
    private func predecodeNeighbours() {
        guard pageCount > 0 else { return }
        var files: [URL] = []
        let window = decodeWindow
        let order = [currentIndex] + window.filter { $0 != currentIndex }
        for index in order where states.indices.contains(index) {
            if case .ready(let file) = states[index] { files.append(file) }
        }
        decoder.wanted = Set(files)
        files.forEach(decoder.prefetch)
    }

    private static func savedProgress(store: LibraryStore?, route: ReaderRoute, chapter: ChapterRow) -> ChapterProgress? {
        guard let store, let series = route.series else { return nil }
        return store.chapterProgress(sourceID: series.source.id.rawValue,
                                     seriesURL: series.manga.url,
                                     chapterURL: chapter.chapter.url)
    }

    @discardableResult
    private func recordProgress(page: Int, forceComplete: Bool = false) -> Bool {
        guard let store, let series = route.series, pageCount > 0 else { return true }
        let last = pageCount - 1
        let completedSpread = paired && spread(at: page).contains(last) && isPageVisible(last)
            && spread(at: page).allSatisfy { displayedPages.contains($0) }
        let clamped = completedSpread ? last : min(max(page, 0), last)
        let chapterURL = chapter.chapter.url
        let canComplete = forceComplete || clamped < last ||
            (paired ? completedSpread : displayedPages.contains(clamped) && isPageVisible(clamped))
        if let lastRecorded, lastRecorded.chapterURL == chapterURL,
           lastRecorded.page == clamped, lastRecorded.count == pageCount,
           lastRecorded.canComplete == canComplete {
            if !forceComplete, canComplete, clamped == last { finishedChapter = true }
            return true
        }
        if store.recordReadingProgress(route: series,
                                       seriesTitle: route.seriesTitle,
                                       cover: route.cover ?? series.manga.thumbnailUrl,
                                       chapter: chapter,
                                       pageIndex: clamped,
                                       pageCount: pageCount,
                                       canComplete: canComplete) {
            lastRecorded = (chapterURL, clamped, pageCount, canComplete)
            if !forceComplete, canComplete, clamped == last { finishedChapter = true }
            saveFailed = false
            return true
        }
        saveFailed = true
        return false
    }

    // MARK: The images folder

    /// Every reader's images live under this folder in the caches directory.
    static let root = URL.cachesDirectory.appending(path: "shukan-reader", directoryHint: .isDirectory)
    private static var removedLeftovers = false

    /// The first reader of an app run deletes what an earlier run left behind (it was killed
    /// before its reader could clean up, or a cancelled fetch finished writing afterwards).
    private static func removeLeftoversOnce() {
        guard !removedLeftovers else { return }
        removedLeftovers = true
        try? FileManager.default.removeItem(at: root)
    }
}
