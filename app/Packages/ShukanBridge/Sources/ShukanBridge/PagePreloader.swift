// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Fetches one chapter's page images to disk ahead of the reader, through a `PageImageProvider`.
///
/// The reader tells it which page is shown (`focus`). The shown page is fetched first, then the
/// next `ahead` pages, then the `behind` pages before it (`PreloadPlan`), at most
/// `maxConcurrent` at a time. A fetch for a page that has left that window is cancelled, so
/// flicking through a chapter never queues up the pages flicked past. Pages already on disk
/// stay there until `close`, which cancels everything, waits for every fetch to settle and then
/// deletes the folder: nothing the reader fetches outlives it (downloads are a later milestone).
///
/// Every fetch writes to a file name of its own, so a cancelled fetch that is still finishing
/// can never touch the file of a newer fetch of the same page; an abandoned fetch's file is
/// deleted when it settles.
///
/// Every change of a page's state is sent on `updates`, in order.
public actor PagePreloader {
    public enum State: Sendable, Equatable {
        /// Not fetched yet (or its fetch was cancelled when it left the window).
        case waiting
        case loading
        case ready(URL)
        /// The fetch failed; it is tried again only on `retry`.
        case failed(String)
    }

    public struct Update: Sendable, Equatable {
        public let index: Int
        public let state: State
    }

    public nonisolated let updates: AsyncStream<Update>
    public nonisolated let count: Int

    private let pages: [PageRef]
    private let provider: any PageImageProvider
    private let folder: URL
    private var ahead: Int
    private let behind: Int
    private let maxConcurrent: Int
    private let describe: @Sendable (any Error) -> String
    private let continuation: AsyncStream<Update>.Continuation

    private var states: [State]
    /// The fetch of each page that counts, by page.
    private var tasks: [Int: Task<Void, Never>] = [:]
    /// Every fetch not yet settled, abandoned ones included, by fetch number; `close` waits for them.
    private var unsettled: [Int: Task<Void, Never>] = [:]
    private var fetchCount = 0
    /// Bumped whenever a page's fetch is started or abandoned, so a late answer is ignored.
    private var generations: [Int]
    private var current = 0
    /// Pages also on screen with the shown one (the webtoon strip); always in the window.
    private var visible: ClosedRange<Int>?
    private var closed = false
    /// The cleanup `close` started; later callers wait for it too.
    private var closing: Task<Void, Never>?

    /// - Parameters:
    ///   - pages: the chapter's pages in reading order.
    ///   - folder: a folder this preloader owns; it is created if needed and deleted by `close`.
    ///   - describe: the text shown for a failed page.
    public init(pages: [PageRef], provider: any PageImageProvider, folder: URL,
                ahead: Int = 4, behind: Int = 1, maxConcurrent: Int = 2,
                describe: @escaping @Sendable (any Error) -> String = { String(describing: $0) }) {
        self.pages = pages
        self.count = pages.count
        self.provider = provider
        self.folder = folder
        self.ahead = ahead
        self.behind = behind
        self.maxConcurrent = max(maxConcurrent, 1)
        self.describe = describe
        states = Array(repeating: .waiting, count: pages.count)
        generations = Array(repeating: 0, count: pages.count)
        (updates, continuation) = AsyncStream.makeStream(of: Update.self, bufferingPolicy: .unbounded)
    }

    public func state(of index: Int) -> State {
        states.indices.contains(index) ? states[index] : .waiting
    }

    /// The reader now shows page `index` (and, in the webtoon strip, the pages of `visible` with
    /// it): fetch them and the pages around, and drop fetches that left the window.
    public func focus(_ index: Int, visible: ClosedRange<Int>? = nil, preload: ReaderPreload? = nil) {
        guard !closed, count > 0 else { return }
        current = min(max(index, 0), count - 1)
        self.visible = visible
        if let preload { ahead = preload.rawValue }
        let wanted = Set(plan)
        for (page, task) in tasks where !wanted.contains(page) {
            task.cancel()
            tasks[page] = nil
            generations[page] += 1
            set(page, .waiting)
        }
        pump()
    }

    /// Tries a failed page again (it is fetched once it is in the window).
    public func retry(_ index: Int) {
        guard !closed, states.indices.contains(index), case .failed = states[index] else { return }
        set(index, .waiting)
        pump()
    }

    /// The page's file arrived but could not be used (it is not an image the reader can read):
    /// deletes it and fetches the page again. Does nothing unless the page is `ready`.
    public func refetch(_ index: Int) {
        guard !closed, states.indices.contains(index), case .ready(let file) = states[index] else { return }
        try? FileManager.default.removeItem(at: file)
        set(index, .waiting)
        pump()
    }

    /// Cancels every fetch and ends `updates` at once; then waits until every fetch has settled
    /// (so none can still write) and deletes the folder with everything in it.
    public func close() async {
        if let closing {
            await closing.value
            return
        }
        closed = true
        let pending = Array(unsettled.values)
        for task in pending { task.cancel() }
        tasks.removeAll()
        continuation.finish()
        let folder = folder
        let closing = Task {
            for task in pending { await task.value }
            try? FileManager.default.removeItem(at: folder)
        }
        self.closing = closing
        await closing.value
    }

    private func pump() {
        guard !closed else { return }
        for page in plan {
            guard tasks.count < maxConcurrent else { return }
            if states[page] == .waiting { start(page) }
        }
    }

    private var plan: [Int] {
        PreloadPlan.order(current: current, count: count, ahead: ahead, behind: behind, visible: visible)
    }

    private func start(_ page: Int) {
        generations[page] += 1
        let generation = generations[page]
        fetchCount += 1
        let fetch = fetchCount
        let ref = pages[page]
        let provider = provider
        let destination = folder.appending(path: "\(ref.cacheKey)-\(fetch).img")
        let folder = folder
        set(page, .loading)
        let task = Task {
            let result: Result<PageImage, any Error>
            do {
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                result = .success(try await provider.image(for: ref, saveTo: destination))
            } catch {
                result = .failure(error)
            }
            self.finish(page, generation: generation, fetch: fetch, destination: destination, result: result)
        }
        tasks[page] = task
        unsettled[fetch] = task
    }

    private func finish(_ page: Int, generation: Int, fetch: Int, destination: URL,
                        result: Result<PageImage, any Error>) {
        unsettled[fetch] = nil
        guard !closed, generations[page] == generation else {
            // Abandoned (left the window, refetched or closed): nothing it wrote is shown.
            try? FileManager.default.removeItem(at: destination)
            if case .success(let image) = result, image.file != destination {
                try? FileManager.default.removeItem(at: image.file)
            }
            return
        }
        tasks[page] = nil
        switch result {
        case .success(let image): set(page, .ready(image.file))
        case .failure(let error): set(page, .failed(describe(error)))
        }
        pump()
    }

    private func set(_ page: Int, _ state: State) {
        guard states[page] != state else { return }
        states[page] = state
        continuation.yield(Update(index: page, state: state))
    }
}
