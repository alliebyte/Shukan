// SPDX-License-Identifier: MPL-2.0

import Foundation
import Synchronization
import Testing
@testable import ShukanBridge

/// A `PageImageProvider` whose fetches complete only when the test says so, so the preloader's
/// scheduling can be watched step by step without sleeping. Cancelling a fetch is recorded but
/// does not resume it: the test can still complete it late, exactly as a provider that ignores
/// cancellation would. That means a test that calls `close()` (which now waits for every fetch
/// to settle) must complete the pending fetches concurrently — see `closeAndSettle`.
///
/// Several fetches of the same page can be in flight at once (an abandoned fetch and its
/// replacement), so pending fetches are kept in request order rather than one per page:
/// `complete(_:)` finishes the oldest pending fetch of a page, and
/// `complete(destination:)` finishes a specific fetch by the file it was told to write.
private final class FakePageProvider: PageImageProvider, @unchecked Sendable {
    private enum Outcome {
        case success
        case failure
    }

    private struct Pending {
        let ref: PageRef
        let destination: URL
        let continuation: CheckedContinuation<PageImage, Error>
    }

    private struct FakeFailure: Error {}

    private struct Storage {
        var requested: [Int] = []
        var destinations: [URL] = []
        var cancelled: [Int] = []
        var finished: [Int] = []
        var running = 0
        var peakRunning = 0
        /// Fetches still being held, in the order they were requested.
        var pending: [Pending] = []
        /// Outcomes decided before the matching continuation was registered.
        var earlyOutcomes: [Int: [Outcome]] = [:]
        var earlyOutcomesByDestination: [URL: [Outcome]] = [:]
    }

    private let storage = Mutex<Storage>(Storage())

    var requested: [Int] { storage.withLock { $0.requested } }

    /// Every destination a fetch was told to write to, in request order.
    var requestedDestinations: [URL] { storage.withLock { $0.destinations } }

    /// The destinations fetches of `page` were told to write to, in request order.
    func destinations(for page: Int) -> [URL] {
        storage.withLock { state in
            zip(state.requested, state.destinations)
                .filter { $0.0 == page }
                .map { $0.1 }
        }
    }

    var cancelledPages: [Int] { storage.withLock { $0.cancelled } }

    /// Pages whose fetch was given an outcome (success or failure), in that order.
    var finishedPages: [Int] { storage.withLock { $0.finished } }

    var peakConcurrent: Int { storage.withLock { $0.peakRunning } }

    /// Pages with a fetch still being held, in request order (abandoned ones included).
    var pendingPages: [Int] { storage.withLock { $0.pending.map { $0.ref.page.index } } }

    func image(for ref: PageRef, saveTo destination: URL) async throws -> PageImage {
        let page = ref.page.index
        storage.withLock { state in
            state.requested.append(page)
            state.destinations.append(destination)
            state.running += 1
            state.peakRunning = max(state.peakRunning, state.running)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PageImage, Error>) in
                var earlyOutcome: Outcome?
                storage.withLock { state in
                    if var outcomes = state.earlyOutcomesByDestination[destination], !outcomes.isEmpty {
                        earlyOutcome = outcomes.removeFirst()
                        state.earlyOutcomesByDestination[destination] = outcomes.isEmpty ? nil : outcomes
                        state.running -= 1
                        state.finished.append(page)
                    } else if var outcomes = state.earlyOutcomes[page], !outcomes.isEmpty {
                        earlyOutcome = outcomes.removeFirst()
                        state.earlyOutcomes[page] = outcomes.isEmpty ? nil : outcomes
                        state.running -= 1
                        state.finished.append(page)
                    } else {
                        state.pending.append(Pending(ref: ref, destination: destination, continuation: continuation))
                    }
                }
                if let earlyOutcome {
                    continuation.resume(with: result(for: ref, destination: destination, outcome: earlyOutcome))
                }
            }
        } onCancel: {
            // Recorded, but deliberately not resumed: cancellation alone must not finish
            // the fetch, so a late `complete` can still be delivered to the preloader.
            storage.withLock { $0.cancelled.append(page) }
        }
    }

    /// Finishes the oldest fetch of `page` still being held; if none has registered yet, the
    /// outcome is held for the next fetch of that page.
    func complete(_ page: Int, fail: Bool = false) {
        let outcome: Outcome = fail ? .failure : .success
        let pendingPage = storage.withLock { state -> Pending? in
            if let index = state.pending.firstIndex(where: { $0.ref.page.index == page }) {
                let pending = state.pending.remove(at: index)
                state.running -= 1
                state.finished.append(page)
                return pending
            }
            state.earlyOutcomes[page, default: []].append(outcome)
            return nil
        }
        if let pendingPage {
            pendingPage.continuation.resume(with: result(for: pendingPage.ref, destination: pendingPage.destination, outcome: outcome))
        }
    }

    /// Finishes the fetch that was told to write to `destination`; if it has not registered
    /// yet, the outcome is held for that destination.
    func complete(destination: URL, fail: Bool = false) {
        let outcome: Outcome = fail ? .failure : .success
        let pendingPage = storage.withLock { state -> Pending? in
            if let index = state.pending.firstIndex(where: { $0.destination == destination }) {
                let pending = state.pending.remove(at: index)
                state.running -= 1
                state.finished.append(pending.ref.page.index)
                return pending
            }
            state.earlyOutcomesByDestination[destination, default: []].append(outcome)
            return nil
        }
        if let pendingPage {
            pendingPage.continuation.resume(with: result(for: pendingPage.ref, destination: pendingPage.destination, outcome: outcome))
        }
    }

    func completeAllPending() {
        let destinations = storage.withLock { $0.pending.map(\.destination) }
        for destination in destinations { complete(destination: destination) }
    }

    private func result(for ref: PageRef, destination: URL, outcome: Outcome) -> Result<PageImage, Error> {
        switch outcome {
        case .failure:
            return .failure(FakeFailure())
        case .success:
            // Saving to a path may well (re)create its folder, as a real provider could:
            // a fetch finishing after `close` started must not be able to leave the
            // folder behind, because `close` waits for it and then deletes the folder.
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? Data("page image".utf8).write(to: destination)
            return .success(PageImage(file: destination, contentType: "image/png", cacheKey: ref.cacheKey))
        }
    }
}

/// Collects everything a preloader publishes, from a task the test controls.
private final class UpdateLog: @unchecked Sendable {
    private struct Storage {
        var updates: [PagePreloader.Update] = []
        var finished = false
    }

    private let storage = Mutex<Storage>(Storage())

    func append(_ update: PagePreloader.Update) {
        storage.withLock { $0.updates.append(update) }
    }

    func markFinished() {
        storage.withLock { $0.finished = true }
    }

    var snapshot: [PagePreloader.Update] {
        storage.withLock { $0.updates }
    }

    var isFinished: Bool {
        storage.withLock { $0.finished }
    }

    func states(for page: Int) -> [PagePreloader.State] {
        snapshot.filter { $0.index == page }.map(\.state)
    }
}

private func makePages(_ count: Int) -> [PageRef] {
    (0..<count).map { index in
        PageRef(source: "example-source", chapterURL: "https://example.org/chapter",
                page: Page(index: index, url: "https://example.org/page-\(index).jpg"))
    }
}

private func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
}

/// The file the `fetch`-th fetch the preloader started (counting from 1, across all pages)
/// writes a page to: `"<cacheKey>-<fetch>.img"` inside the preloader's folder.
private func expectedFile(_ refs: [PageRef], folder: URL, page: Int, fetch: Int) -> URL {
    folder.appending(path: "\(refs[page].cacheKey)-\(fetch).img")
}

/// Whether `url` is inside `folder` and named like a file the preloader writes for `ref`.
private func isPreloaderFile(_ url: URL, for ref: PageRef, in folder: URL) -> Bool {
    guard url.deletingLastPathComponent().path == folder.path else { return false }
    let name = url.lastPathComponent
    guard name.hasPrefix("\(ref.cacheKey)-"), name.hasSuffix(".img") else { return false }
    let number = name.dropFirst(ref.cacheKey.count + 1).dropLast(4)
    return !number.isEmpty && number.allSatisfy { $0.isNumber }
}

private func readyURL(_ state: PagePreloader.State) -> URL? {
    if case .ready(let url) = state { return url }
    return nil
}

/// Whether the provider was asked for these batches of pages in this order, in any order within
/// a batch: fetches started together run as separate tasks and may reach the provider either way.
private func requested(_ provider: FakePageProvider, inBatches batches: [[Int]]) -> Bool {
    var rest = provider.requested[...]
    for batch in batches {
        guard rest.count >= batch.count, Set(rest.prefix(batch.count)) == Set(batch) else { return false }
        rest = rest.dropFirst(batch.count)
    }
    return rest.isEmpty
}

/// Polls an async condition with a short sleep, giving up after about two seconds.
private func waitUntil(_ condition: @escaping @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<200 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// Watches a condition that must stay true for about 200 ms (used for "nothing happens" checks).
private func staysTrue(_ condition: @escaping @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<20 {
        if await condition() == false { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

private func collectUpdates(of preloader: PagePreloader, into log: UpdateLog) -> Task<Void, Never> {
    Task {
        for await update in preloader.updates {
            log.append(update)
        }
        log.markFinished()
    }
}

/// Closes a preloader whose provider holds fetches open until the test completes them:
/// starts `close()` (which cancels every fetch, ends `updates`, then waits for each fetch
/// to settle), waits until those cancellations are recorded, and keeps completing pending
/// fetches until `close()` returns. Completing only starts once the cancellations are
/// recorded so a fetch cannot finish normally — and pump a new one — before `close` has
/// marked the preloader closed; the drain loop also catches a fetch that registers with
/// the provider late.
private func closeAndSettle(_ preloader: PagePreloader, _ provider: FakePageProvider) async {
    let pendingBefore = provider.pendingPages
    let finished = Mutex<Bool>(false)
    let closeTask = Task {
        await preloader.close()
        finished.withLock { $0 = true }
    }
    if !pendingBefore.isEmpty {
        _ = await waitUntil {
            let cancelled = provider.cancelledPages
            return pendingBefore.allSatisfy { cancelled.contains($0) }
        }
    }
    for _ in 0..<200 {
        if finished.withLock({ $0 }) { break }
        provider.completeAllPending()
        try? await Task.sleep(for: .milliseconds(10))
    }
    await closeTask.value
}

@Suite("The reader core")
struct ReaderCoreTests {
    // MARK: - ReaderTapZone

    @Test("in right-to-left reading the left third goes to the next page, the right third back, and the middle opens the menu")
    func tapZonesRightToLeft() {
        #expect(ReaderTapZone.zone(atX: 0, width: 90, rightToLeft: true) == .next)
        #expect(ReaderTapZone.zone(atX: 29, width: 90, rightToLeft: true) == .next)
        #expect(ReaderTapZone.zone(atX: 45, width: 90, rightToLeft: true) == .menu)
        #expect(ReaderTapZone.zone(atX: 89, width: 90, rightToLeft: true) == .previous)
        #expect(ReaderTapZone.zone(atX: 90, width: 90, rightToLeft: true) == .previous)
        // Right-to-left is the default.
        #expect(ReaderTapZone.zone(atX: 0, width: 90) == .next)
        #expect(ReaderTapZone.zone(atX: 89, width: 90) == .previous)
    }

    @Test("a tap exactly at the left third is the menu, and exactly at the right boundary goes back")
    func tapZoneBoundaries() {
        #expect(ReaderTapZone.zone(atX: 30, width: 90, rightToLeft: true) == .menu)
        #expect(ReaderTapZone.zone(atX: 60, width: 90, rightToLeft: true) == .previous)
        #expect(ReaderTapZone.zone(atX: 59, width: 90, rightToLeft: true) == .menu)
        #expect(ReaderTapZone.zone(atX: 30, width: 90, rightToLeft: false) == .menu)
        #expect(ReaderTapZone.zone(atX: 60, width: 90, rightToLeft: false) == .next)
    }

    @Test("left-to-right reading mirrors the tap zones")
    func tapZonesLeftToRight() {
        #expect(ReaderTapZone.zone(atX: 0, width: 90, rightToLeft: false) == .previous)
        #expect(ReaderTapZone.zone(atX: 29, width: 90, rightToLeft: false) == .previous)
        #expect(ReaderTapZone.zone(atX: 45, width: 90, rightToLeft: false) == .menu)
        #expect(ReaderTapZone.zone(atX: 89, width: 90, rightToLeft: false) == .next)
    }

    @Test("a zero or negative width and a non-finite tap position open the menu")
    func tapZoneDegenerate() {
        #expect(ReaderTapZone.zone(atX: 0, width: 0) == .menu)
        #expect(ReaderTapZone.zone(atX: 10, width: 0, rightToLeft: false) == .menu)
        #expect(ReaderTapZone.zone(atX: 10, width: -90) == .menu)
        #expect(ReaderTapZone.zone(atX: .nan, width: 90) == .menu)
        #expect(ReaderTapZone.zone(atX: .infinity, width: 90) == .menu)
        #expect(ReaderTapZone.zone(atX: -.infinity, width: 90, rightToLeft: false) == .menu)
        #expect(ReaderTapZone.zone(atX: 10, width: .nan) == .menu)
    }

    // MARK: - PreloadPlan

    @Test("preload order puts the current page first, then the pages ahead, then the ones behind nearest first")
    func preloadOrderMiddle() {
        #expect(PreloadPlan.order(current: 5, count: 20, ahead: 4, behind: 1) == [5, 6, 7, 8, 9, 4])
        #expect(PreloadPlan.order(current: 5, count: 20, ahead: 2, behind: 3) == [5, 6, 7, 4, 3, 2])
        #expect(PreloadPlan.order(current: 5, count: 20, ahead: 0, behind: 0) == [5])
    }

    @Test("preload order clips at the first page, the last page, and near the end")
    func preloadOrderEdges() {
        #expect(PreloadPlan.order(current: 0, count: 20, ahead: 4, behind: 1) == [0, 1, 2, 3, 4])
        #expect(PreloadPlan.order(current: 19, count: 20, ahead: 4, behind: 1) == [19, 18])
        #expect(PreloadPlan.order(current: 18, count: 20, ahead: 4, behind: 1) == [18, 19, 17])
        #expect(PreloadPlan.order(current: 1, count: 20, ahead: 4, behind: 1) == [1, 2, 3, 4, 5, 0])
        #expect(PreloadPlan.order(current: 0, count: 1, ahead: 4, behind: 1) == [0])
    }

    @Test("preload order is empty for no pages, clamps an out-of-range current page, and treats negative ahead and behind as zero")
    func preloadOrderClamps() {
        #expect(PreloadPlan.order(current: 0, count: 0, ahead: 4, behind: 1) == [])
        #expect(PreloadPlan.order(current: 5, count: 0, ahead: 4, behind: 1) == [])
        #expect(PreloadPlan.order(current: -3, count: 10, ahead: 2, behind: 2) == [0, 1, 2])
        #expect(PreloadPlan.order(current: 5, count: 20, ahead: -2, behind: -1) == [5])
        #expect(PreloadPlan.order(current: 5, count: 20, ahead: -2, behind: 1) == [5, 4])
    }

    // MARK: - PageIndicator

    @Test("the page indicator is one-based, clamps its index, and is empty when there are no pages")
    func pageIndicator() {
        #expect(PageIndicator.text(index: 0, count: 24) == "1 / 24")
        #expect(PageIndicator.text(index: 2, count: 24) == "3 / 24")
        #expect(PageIndicator.text(index: 23, count: 24) == "24 / 24")
        #expect(PageIndicator.text(index: 99, count: 24) == "24 / 24")
        #expect(PageIndicator.text(index: -5, count: 24) == "1 / 24")
        #expect(PageIndicator.text(index: 0, count: 1) == "1 / 1")
        #expect(PageIndicator.text(index: 0, count: 0) == "")
        #expect(PageIndicator.text(index: 3, count: 0) == "")
        #expect(PageIndicator.text(index: 0, count: -4) == "")
    }

    // MARK: - PagePreloader

    @Test("changing preload distance at the same page replans without restarting visible fetches")
    func livePreloadDistance() async {
        let provider = FakePageProvider()
        let preloader = PagePreloader(pages: makePages(6), provider: provider, folder: temporaryFolder(),
                                      maxConcurrent: 5)
        await preloader.focus(0, preload: .minimal)
        #expect(await preloader.state(of: 1) == .loading)
        #expect(await preloader.state(of: 2) == .waiting)
        await preloader.focus(0, preload: .standard)
        #expect(await preloader.state(of: 4) == .loading)
        await preloader.focus(0, visible: 0...2, preload: .minimal)
        #expect(await preloader.state(of: 2) == .loading)
        #expect(await preloader.state(of: 4) == .waiting)
        await closeAndSettle(preloader, provider)
    }

    @Test("the preloader runs at most maxConcurrent fetches at once and stops at the preload window")
    func preloaderConcurrencyAndWindow() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refs = makePages(10)
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      ahead: 4, behind: 1, maxConcurrent: 2,
                                      describe: { _ in "could not load page" })

        await preloader.focus(0)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1]]) })
        #expect(provider.peakConcurrent == 2)

        provider.complete(0)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2]]) })
        provider.complete(1)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2], [3]]) })
        provider.complete(2)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2], [3], [4]]) })

        provider.complete(3)
        #expect(await waitUntil { await preloader.state(of: 3) == .ready(expectedFile(refs, folder: folder, page: 3, fetch: 4)) })
        #expect(requested(provider, inBatches: [[0, 1], [2], [3], [4]]))

        provider.complete(4)
        #expect(await waitUntil { await preloader.state(of: 4) == .ready(expectedFile(refs, folder: folder, page: 4, fetch: 5)) })
        for page in 0...4 {
            // Fetches start in preload order, so page `p` of the window is fetch `p + 1`.
            let state = await preloader.state(of: page)
            #expect(state == .ready(expectedFile(refs, folder: folder, page: page, fetch: page + 1)))
            if let url = readyURL(state) {
                #expect(isPreloaderFile(url, for: refs[page], in: folder))
                #expect(FileManager.default.fileExists(atPath: url.path))
            }
        }
        for page in 5...9 {
            #expect(await preloader.state(of: page) == .waiting)
        }
        #expect(requested(provider, inBatches: [[0, 1], [2], [3], [4]]))
        #expect(provider.peakConcurrent == 2)

        await closeAndSettle(preloader, provider)
    }

    @Test("each page reports loading then ready on updates, and state(of:) agrees")
    func preloaderStatesAndUpdates() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refs = makePages(10)
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      ahead: 4, behind: 1, maxConcurrent: 2,
                                      describe: { _ in "could not load page" })
        let log = UpdateLog()
        let collector = collectUpdates(of: preloader, into: log)
        _ = collector

        await preloader.focus(0)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1]]) })
        #expect(await waitUntil { log.states(for: 0) == [.loading] })
        #expect(await preloader.state(of: 0) == .loading)
        #expect(await preloader.state(of: 1) == .loading)
        #expect(await preloader.state(of: 2) == .waiting)

        provider.complete(0)
        let ready0 = PagePreloader.State.ready(expectedFile(refs, folder: folder, page: 0, fetch: 1))
        #expect(await waitUntil { log.states(for: 0) == [.loading, ready0] })
        #expect(await preloader.state(of: 0) == ready0)

        provider.complete(1)
        let ready1 = PagePreloader.State.ready(expectedFile(refs, folder: folder, page: 1, fetch: 2))
        #expect(await waitUntil { log.states(for: 1) == [.loading, ready1] })
        #expect(await preloader.state(of: 1) == ready1)
        #expect(log.states(for: 0) == [.loading, ready0])

        await closeAndSettle(preloader, provider)
        #expect(await waitUntil { log.isFinished })
    }

    @Test("a failed page reports the described error, later focus does not refetch it, and retry does")
    func preloaderFailureAndRetry() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refs = makePages(10)
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      ahead: 4, behind: 1, maxConcurrent: 2,
                                      describe: { _ in "could not load page" })

        await preloader.focus(0)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1]]) })

        provider.complete(0, fail: true)
        #expect(await waitUntil { await preloader.state(of: 0) == .failed("could not load page") })
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2]]) })

        provider.complete(1)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2], [3]]) })
        provider.complete(2)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2], [3], [4]]) })
        provider.complete(3)
        #expect(await waitUntil { await preloader.state(of: 3) == .ready(expectedFile(refs, folder: folder, page: 3, fetch: 4)) })
        provider.complete(4)
        #expect(await waitUntil { await preloader.state(of: 4) == .ready(expectedFile(refs, folder: folder, page: 4, fetch: 5)) })
        #expect(requested(provider, inBatches: [[0, 1], [2], [3], [4]]))

        // Moving focus so page 0 is in the window again (as the page behind) must not refetch it.
        await preloader.focus(1)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2], [3], [4], [5]]) })
        provider.complete(5)
        #expect(await waitUntil { await preloader.state(of: 5) == .ready(expectedFile(refs, folder: folder, page: 5, fetch: 6)) })
        #expect(await preloader.state(of: 0) == .failed("could not load page"))
        #expect(provider.requested.filter { $0 == 0 }.count == 1)

        // Retrying a page that is not failed does nothing.
        await preloader.retry(1)
        #expect(await preloader.state(of: 1) == .ready(expectedFile(refs, folder: folder, page: 1, fetch: 2)))
        #expect(provider.requested.filter { $0 == 1 }.count == 1)

        await preloader.retry(0)
        #expect(await waitUntil { provider.requested.filter { $0 == 0 }.count == 2 })
        #expect(await preloader.state(of: 0) == .loading)

        provider.complete(0)
        // The retry is the seventh fetch started, so it writes `-7.img`.
        #expect(await waitUntil { await preloader.state(of: 0) == .ready(expectedFile(refs, folder: folder, page: 0, fetch: 7)) })

        await closeAndSettle(preloader, provider)
    }

    @Test("moving focus far away cancels in-flight fetches, returns them to waiting, their files are deleted, and a late completion does not ready them")
    func preloaderCancelsWhenFocusMoves() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refs = makePages(10)
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      ahead: 4, behind: 1, maxConcurrent: 2,
                                      describe: { _ in "could not load page" })

        await preloader.focus(0)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1]]) })

        await preloader.focus(8)
        #expect(await waitUntil { Set([0, 1]).isSubset(of: Set(provider.cancelledPages)) })
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [8, 9]]) })
        #expect(await preloader.state(of: 0) == .waiting)
        #expect(await preloader.state(of: 1) == .waiting)
        #expect(await preloader.state(of: 8) == .loading)
        #expect(await preloader.state(of: 9) == .loading)
        #expect(await preloader.state(of: 7) == .waiting)

        // The abandoned fetches finish successfully anyway: that must not ready the pages,
        // and the files they wrote must be deleted as they settle.
        provider.complete(0)
        provider.complete(1)
        #expect(await waitUntil { Set([0, 1]).isSubset(of: Set(provider.finishedPages)) })
        let abandonedFilesDeleted = await waitUntil {
            !FileManager.default.fileExists(atPath: expectedFile(refs, folder: folder, page: 0, fetch: 1).path)
                && !FileManager.default.fileExists(atPath: expectedFile(refs, folder: folder, page: 1, fetch: 2).path)
        }
        #expect(abandonedFilesDeleted)
        let stayedWaiting = await staysTrue {
            let first = await preloader.state(of: 0)
            let second = await preloader.state(of: 1)
            return first == .waiting && second == .waiting
        }
        #expect(stayedWaiting)

        // The new window is fetched: 8 and 9 first, then 7 behind.
        provider.complete(8)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [8], [9], [7]]) })
        provider.complete(9)
        provider.complete(7)
        for (page, fetch) in [(8, 3), (9, 4), (7, 5)] {
            #expect(await waitUntil { await preloader.state(of: page) == .ready(expectedFile(refs, folder: folder, page: page, fetch: fetch)) })
        }
        #expect(await preloader.state(of: 0) == .waiting)
        #expect(await preloader.state(of: 1) == .waiting)
        #expect(requested(provider, inBatches: [[0, 1], [8], [9], [7]]))

        await closeAndSettle(preloader, provider)
    }

    @Test("close ends updates, cancels and waits for in-flight fetches, deletes the folder, and later focus and retry do nothing")
    func preloaderClose() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refs = makePages(10)
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      ahead: 4, behind: 1, maxConcurrent: 2,
                                      describe: { _ in "could not load page" })
        let log = UpdateLog()
        let collector = collectUpdates(of: preloader, into: log)
        _ = collector

        #expect(preloader.count == 10)
        await preloader.focus(0)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1]]) })
        #expect(await waitUntil { log.states(for: 0) == [.loading] && log.states(for: 1) == [.loading] })
        #expect(FileManager.default.fileExists(atPath: folder.path))

        await closeAndSettle(preloader, provider)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(await waitUntil { log.isFinished })
        #expect(await waitUntil { Set([0, 1]).isSubset(of: Set(provider.cancelledPages)) })

        let requestedBefore = provider.requested
        await preloader.focus(5)
        await preloader.retry(0)
        #expect(await staysTrue { provider.requested == requestedBefore })
    }

    @Test("away and back: a late old fetch does not ready the page or keep its file, the new fetch readies it under a new name")
    func preloaderAwayAndBack() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refs = makePages(10)
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      ahead: 4, behind: 1, maxConcurrent: 2,
                                      describe: { _ in "could not load page" })

        await preloader.focus(0)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1]]) })
        #expect(await waitUntil { provider.destinations(for: 0).count == 1 })
        guard let oldDestination = provider.destinations(for: 0).first else { return }
        #expect(oldDestination == expectedFile(refs, folder: folder, page: 0, fetch: 1))

        // Page 0's first fetch is abandoned here and left unsettled.
        await preloader.focus(8)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [8], [9]]) })

        // Coming back starts a fresh fetch of page 0 while the old one is still in flight.
        await preloader.focus(0)
        #expect(await waitUntil { provider.destinations(for: 0).count == 2 })
        guard let newDestination = provider.destinations(for: 0).last else { return }
        // Fetches so far: 0, 1, 8, 9, then 0 and 1 again — the new fetch of 0 is fetch 5.
        #expect(provider.destinations(for: 0) == [oldDestination, expectedFile(refs, folder: folder, page: 0, fetch: 5)])
        #expect(newDestination != oldDestination)
        #expect(isPreloaderFile(oldDestination, for: refs[0], in: folder))
        #expect(isPreloaderFile(newDestination, for: refs[0], in: folder))
        #expect(await preloader.state(of: 0) == .loading)

        // The old fetch finishes late and writes its file: page 0 must stay with the new
        // fetch, and the old file must be deleted as the old fetch settles.
        provider.complete(destination: oldDestination)
        #expect(await waitUntil { !FileManager.default.fileExists(atPath: oldDestination.path) })
        #expect(await preloader.state(of: 0) == .loading)
        #expect(!FileManager.default.fileExists(atPath: oldDestination.path))
        #expect(!FileManager.default.fileExists(atPath: newDestination.path))

        provider.complete(destination: newDestination)
        #expect(await waitUntil { await preloader.state(of: 0) == .ready(newDestination) })
        #expect(FileManager.default.fileExists(atPath: newDestination.path))
        #expect(!FileManager.default.fileExists(atPath: oldDestination.path))

        await closeAndSettle(preloader, provider)
    }

    @Test("close finishes updates at once but does not return or delete the folder until in-flight fetches settle")
    func preloaderCloseWaitsForFetchesToSettle() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refs = makePages(10)
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      ahead: 4, behind: 1, maxConcurrent: 2,
                                      describe: { _ in "could not load page" })
        let log = UpdateLog()
        let collector = collectUpdates(of: preloader, into: log)
        _ = collector

        await preloader.focus(0)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1]]) })
        #expect(FileManager.default.fileExists(atPath: folder.path))

        // The fake ignores cancellation, so these fetches settle only when completed below;
        // completing one (re)creates the folder and writes its file.
        let closeReturned = Mutex<Bool>(false)
        let closeTask = Task {
            await preloader.close()
            closeReturned.withLock { $0 = true }
        }

        // `close` cancels the fetches and finishes `updates` straight away…
        #expect(await waitUntil { Set([0, 1]).isSubset(of: Set(provider.cancelledPages)) })
        #expect(await waitUntil { log.isFinished })
        // …but it must not return, and must not delete the folder, while they are unsettled.
        let waitedAndKeptFolder = await staysTrue {
            !closeReturned.withLock { $0 } && FileManager.default.fileExists(atPath: folder.path)
        }
        #expect(waitedAndKeptFolder)

        provider.complete(0)
        provider.complete(1)
        #expect(await waitUntil { closeReturned.withLock { $0 } })
        await closeTask.value
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("a second close called while the first is still waiting also waits for the cleanup")
    func preloaderConcurrentCloseWaits() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let preloader = PagePreloader(pages: makePages(4), provider: provider, folder: folder,
                                      ahead: 1, behind: 0, maxConcurrent: 1,
                                      describe: { _ in "could not load page" })

        await preloader.focus(0)
        #expect(await waitUntil { provider.requested == [0] })

        let returned = Mutex<[String]>([])
        let first = Task {
            await preloader.close()
            returned.withLock { $0.append("first") }
        }
        #expect(await waitUntil { provider.cancelledPages.contains(0) })
        let second = Task {
            await preloader.close()
            returned.withLock { $0.append("second") }
        }

        // Neither call may return while the fetch is unsettled.
        let bothWaited = await staysTrue { returned.withLock { $0.isEmpty } }
        #expect(bothWaited)

        provider.complete(0)
        await first.value
        await second.value
        #expect(Set(returned.withLock { $0 }) == ["first", "second"])
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("refetch of a ready page deletes its file, reports waiting then loading, and readies it under a new name")
    func preloaderRefetchReadyPage() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refs = makePages(10)
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      ahead: 4, behind: 1, maxConcurrent: 2,
                                      describe: { _ in "could not load page" })
        let log = UpdateLog()
        let collector = collectUpdates(of: preloader, into: log)
        _ = collector

        await preloader.focus(0)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1]]) })
        provider.complete(0)
        let oldFile = expectedFile(refs, folder: folder, page: 0, fetch: 1)
        #expect(await waitUntil { await preloader.state(of: 0) == .ready(oldFile) })
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2]]) })
        #expect(FileManager.default.fileExists(atPath: oldFile.path))

        // Both fetch slots are busy (pages 1 and 2), so the refetch waits for a slot.
        await preloader.refetch(0)
        #expect(!FileManager.default.fileExists(atPath: oldFile.path))
        #expect(await preloader.state(of: 0) == .waiting)
        #expect(provider.destinations(for: 0) == [oldFile])

        provider.complete(1)
        // The refetch is the fourth fetch started, so it writes `-4.img`.
        let newFile = expectedFile(refs, folder: folder, page: 0, fetch: 4)
        #expect(await waitUntil { provider.destinations(for: 0) == [oldFile, newFile] })
        #expect(await waitUntil { await preloader.state(of: 0) == .loading })
        #expect(newFile != oldFile)
        #expect(isPreloaderFile(newFile, for: refs[0], in: folder))

        provider.complete(destination: newFile)
        #expect(await waitUntil { await preloader.state(of: 0) == .ready(newFile) })
        #expect(FileManager.default.fileExists(atPath: newFile.path))
        #expect(!FileManager.default.fileExists(atPath: oldFile.path))
        #expect(await waitUntil {
            log.states(for: 0) == [.loading, .ready(oldFile), .waiting, .loading, .ready(newFile)]
        })

        await closeAndSettle(preloader, provider)
    }

    @Test("refetch does nothing for a failed, waiting or loading page, even once a fetch slot frees, or after close")
    func preloaderRefetchDoesNothingUnlessReady() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refs = makePages(10)
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      ahead: 4, behind: 1, maxConcurrent: 2,
                                      describe: { _ in "could not load page" })

        await preloader.focus(0)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1]]) })
        provider.complete(0, fail: true)
        #expect(await waitUntil { await preloader.state(of: 0) == .failed("could not load page") })
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2]]) })
        provider.complete(1)
        let ready1 = expectedFile(refs, folder: folder, page: 1, fetch: 2)
        #expect(await waitUntil { await preloader.state(of: 1) == .ready(ready1) })
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2], [3]]) })

        // Page 0 is failed, page 4 is waiting in the window, page 9 waiting outside it,
        // and page 2 is loading: none of these may be refetched.
        let requestedBefore = provider.requested
        await preloader.refetch(0)
        await preloader.refetch(4)
        await preloader.refetch(9)
        await preloader.refetch(2)
        #expect(await staysTrue { provider.requested == requestedBefore })
        #expect(await preloader.state(of: 0) == .failed("could not load page"))
        #expect(await preloader.state(of: 4) == .waiting)
        #expect(await preloader.state(of: 9) == .waiting)
        #expect(await preloader.state(of: 2) == .loading)
        #expect(await preloader.state(of: 1) == .ready(ready1))
        #expect(FileManager.default.fileExists(atPath: ready1.path))

        // Freeing slots lets the normal window fetches run (page 4 starts) — the refetches
        // above must have no deferred effect: no second fetch of 0, 2 or 9 ever starts.
        provider.complete(2)
        #expect(await waitUntil { requested(provider, inBatches: [[0, 1], [2], [3], [4]]) })
        provider.complete(3)
        provider.complete(4)
        for (page, fetch) in [(2, 3), (3, 4), (4, 5)] {
            #expect(await waitUntil { await preloader.state(of: page) == .ready(expectedFile(refs, folder: folder, page: page, fetch: fetch)) })
        }
        #expect(requested(provider, inBatches: [[0, 1], [2], [3], [4]]))
        #expect(await preloader.state(of: 0) == .failed("could not load page"))
        #expect(await preloader.state(of: 9) == .waiting)

        // After close, refetching even a ready page does nothing.
        await closeAndSettle(preloader, provider)
        let requestedAfterClose = provider.requested
        await preloader.refetch(1)
        await preloader.refetch(0)
        #expect(await staysTrue { provider.requested == requestedAfterClose })
        #expect(await preloader.state(of: 1) == .ready(ready1))
        #expect(await preloader.state(of: 0) == .failed("could not load page"))
    }

    // No test for a fetch cancelled before it starts (throwing before the folder is
    // created): whether `close`'s actor job lands ahead of the fetch tasks `focus`
    // creates depends on unstructured-task scheduling order, which is not guaranteed,
    // so it cannot be driven deterministically through the public API.

    // MARK: M10 review regressions

    @Test("preload order with pages on screen fetches the shown page, then every visible page nearest first, then the window")
    func preloadOrderVisible() {
        #expect(PreloadPlan.order(current: 5, count: 20, ahead: 2, behind: 1, visible: 2...6)
                == [5, 6, 4, 3, 2, 7])
        // A visible range past the ends is clipped; pages already listed are not repeated.
        #expect(PreloadPlan.order(current: 0, count: 3, ahead: 4, behind: 1, visible: -2...5) == [0, 1, 2])
        // Without a visible range the order is the M9 one.
        #expect(PreloadPlan.order(current: 5, count: 20, ahead: 2, behind: 1, visible: nil) == [5, 6, 7, 4])
    }

    @Test("pages on screen far behind the shown page are fetched, and leave the window when the screen moves on")
    func preloaderFetchesVisiblePages() async {
        let provider = FakePageProvider()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let refs = makePages(12)
        let preloader = PagePreloader(pages: refs, provider: provider, folder: folder,
                                      ahead: 1, behind: 1, maxConcurrent: 2,
                                      describe: { _ in "could not load page" })

        // A slider jump to page 8, then the strip shows short pages 4 to 8 with 8 in the middle.
        await preloader.focus(8, visible: 4...8)
        #expect(await waitUntil { requested(provider, inBatches: [[8, 7]]) })
        provider.complete(8)
        provider.complete(7)
        #expect(await waitUntil { requested(provider, inBatches: [[8, 7], [6, 5]]) })
        provider.complete(6)
        provider.complete(5)
        #expect(await waitUntil { requested(provider, inBatches: [[8, 7], [6, 5], [4, 9]]) })
        #expect(await waitUntil { await preloader.state(of: 5) != .waiting })

        // Scrolling on: pages 4 and 9 still in flight; 4 leaves the screen and the window.
        await preloader.focus(10, visible: 9...11)
        #expect(await waitUntil { await preloader.state(of: 4) == .waiting })
        #expect(await preloader.state(of: 9) == .loading)
        await closeAndSettle(preloader, provider)
    }

    @Test("a view torn down after its replacement installed the page-change callback leaves the replacement's in place")
    @MainActor
    func ownedCallbackReplacement() {
        final class Owner {}
        let callback = OwnedCallback<Int>()
        var old: [Int] = []
        var new: [Int] = []
        let first = Owner()
        let second = Owner()
        callback.install(owner: first) { old.append($0) }
        callback(1)
        // The replacement installs its callback before the old view is dismantled.
        callback.install(owner: second) { new.append($0) }
        callback.remove(owner: first)
        callback(2)
        #expect(old == [1])
        #expect(new == [2])
        #expect(callback.isInstalled)
        // Its own owner removes it.
        callback.remove(owner: second)
        callback(3)
        #expect(new == [2])
        #expect(!callback.isInstalled)
    }

    @Test("a page-change callback whose owner is gone is not called")
    @MainActor
    func ownedCallbackOwnerGone() {
        final class Owner {}
        let callback = OwnedCallback<Int>()
        var calls = 0
        do {
            let owner = Owner()
            callback.install(owner: owner) { _ in calls += 1 }
            callback(1)
        }
        callback(2)
        #expect(calls == 1)
        #expect(!callback.isInstalled)
    }
}
