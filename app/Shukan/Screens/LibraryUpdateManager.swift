// SPDX-License-Identifier: MPL-2.0

import BackgroundTasks
import Foundation
import ShukanBridge
import ShukanExtensions
import SwiftData
import UIKit
import Synchronization
import UserNotifications

/// UserDefaults keys and defaults for M14 Updates & Smart Updates.
enum UpdateSettingsKeys {
    static let skipCompleted = "updates.skipCompleted"
    static let skipWithUnread = "updates.skipWithUnread"
    static let skipNotStarted = "updates.skipNotStarted"
    static let useFetchInterval = "updates.useFetchInterval"
    static let autoRefreshOnOpen = "updates.autoRefreshOnOpen"
    static let minimumAutoRefreshInterval = "updates.minimumAutoRefreshInterval"
    static let backgroundRefreshEnabled = "updates.backgroundRefreshEnabled"
    static let notificationsEnabled = "updates.notificationsEnabled"
    static let lastCheckedAt = "updates.lastCheckedAt"

    static func current(from defaults: UserDefaults = .standard) -> SmartUpdateSettings {
        func bool(_ key: String, default fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        let minInterval: TimeInterval
        if defaults.object(forKey: minimumAutoRefreshInterval) == nil {
            minInterval = 3600
        } else {
            minInterval = max(defaults.double(forKey: minimumAutoRefreshInterval), 0)
        }
        return SmartUpdateSettings(
            skipCompleted: bool(skipCompleted, default: true),
            skipWithUnread: bool(skipWithUnread, default: false),
            skipNotStarted: bool(skipNotStarted, default: false),
            useFetchInterval: bool(useFetchInterval, default: true),
            autoRefreshOnOpen: bool(autoRefreshOnOpen, default: true),
            minimumAutoRefreshInterval: minInterval,
            backgroundRefreshEnabled: bool(backgroundRefreshEnabled, default: true),
            notificationsEnabled: bool(notificationsEnabled, default: false)
        )
    }

    static func lastChecked(from defaults: UserDefaults = .standard) -> Date? {
        let stamp = defaults.double(forKey: lastCheckedAt)
        return stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }

    static func setLastChecked(_ date: Date?, in defaults: UserDefaults = .standard) {
        if let date {
            defaults.set(date.timeIntervalSince1970, forKey: lastCheckedAt)
        } else {
            defaults.removeObject(forKey: lastCheckedAt)
        }
    }
}

/// Handles foreground notification display and tap routing to the Updates tab. Must be in place before
/// the app has finished launching, or the tap that launched it is lost.
final class UpdateNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    var updater: LibraryUpdateManager?

    // UIKit crashes when these are answered off the main thread, which is where the `async` forms of
    // both methods answer from.

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        nonisolated(unsafe) let answer = completionHandler
        Task { @MainActor in answer(updater?.isViewingUpdatesTab == true ? [] : [.banner, .list, .sound]) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        nonisolated(unsafe) let answer = completionHandler
        Task { @MainActor in
            updater?.opensUpdates = true
            answer()
        }
    }
}

/// One-shot continuation gate that resumes a waiting caller immediately when cancelled
/// without cancelling the underlying shared task.
private nonisolated final class OneShotWaitGate: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Void, Never>?
        var resumed = false
    }

    private let state = Mutex(State())

    func install(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
        state.withLock { s in
            if s.resumed { return false }
            s.continuation = continuation
            return true
        }
    }

    func resume() {
        let continuation = state.withLock { s -> CheckedContinuation<Void, Never>? in
            guard !s.resumed else { return nil }
            s.resumed = true
            let c = s.continuation
            s.continuation = nil
            return c
        }
        continuation?.resume()
    }
}

/// Coordinates global, on-open, and background library update passes with Mihon-style Smart Updates,
/// source-polite concurrency, `BGAppRefreshTask` scheduling, and grouped local notifications.
@MainActor @Observable final class LibraryUpdateManager {
    static let backgroundTaskIdentifier = "com.shukanreader.app.libraryRefresh"
    private static let notificationThreadIdentifier = "com.shukanreader.app.updates"
    private static let maxConcurrentSources = 3

    enum Trigger: Sendable {
        case manual
        case appOpen
        case background
    }

    struct RunSummary: Equatable {
        let checked: Int
        let skipped: Int
        let failed: Int
        let newChapters: Int
        let cancelled: Bool
    }

    private enum ItemOutcome: Sendable {
        case loaded(SeriesDetails, expectedRevision: Int)
        case removed
        case failed(cancelled: Bool)
    }

    private struct WorkItem: Sendable {
        let entryID: UUID
        let route: SeriesRoute
        let sourceID: SourceID
        let package: String
        let title: String
    }

    @ObservationIgnored private var coverTask: Task<Void, Never>?
    @ObservationIgnored private var pendingCovers: [WorkItem] = []
    private let library: LibraryStore
    private let defaults: UserDefaults

    private(set) var isUpdating = false
    private(set) var completedCount = 0
    private(set) var totalCount = 0
    private(set) var skippedCount = 0
    private(set) var failedCount = 0
    private(set) var newChaptersCount = 0
    private(set) var currentSeriesTitle: String?
    private(set) var lastCheckedAt: Date?
    private(set) var lastRunSummary: RunSummary?
    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var unseenDiscoveries: [LibraryStore.DiscoveredChapter] = []

    /// Set when a notification was tapped, until the Updates tab is shown.
    var opensUpdates = false

    /// So foreground auto-refresh avoids redundant banners.
    var isViewingUpdatesTab: Bool { !updatesViewers.isEmpty }

    /// Each `UpdatesView` that is visible; every window has its own.
    var updatesViewers: Set<UUID> = [] {
        didSet {
            if isViewingUpdatesTab {
                unseenDiscoveries.removeAll()
            }
        }
    }

    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var succeededCount = 0
    @ObservationIgnored private var currentRunDiscovered: [LibraryStore.DiscoveredChapter] = []
    @ObservationIgnored private var runWantsBackgroundNotification = false
    @ObservationIgnored private var runWantsAppOpenNotification = false

    init(library: LibraryStore, defaults: UserDefaults = .standard) {
        self.library = library
        self.defaults = defaults
        self.lastCheckedAt = UpdateSettingsKeys.lastChecked(from: defaults)
    }

    var progressFraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(max(Double(completedCount) / Double(totalCount), 0), 1)
    }

    /// Derives the Updates tab badge count from retained unseen discoveries under the current
    /// `showAdult` preference and installed extension ratings.
    func visibleUnseenCount(showAdult: Bool) -> Int {
        guard !unseenDiscoveries.isEmpty else { return 0 }
        let adultPackages = Set(library.extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        return unseenDiscoveries.count { discovery in
            showAdult || (!discovery.item.isAdult && !adultPackages.contains(discovery.packageName))
        }
    }

    func clearUnseenDiscoveries() {
        unseenDiscoveries.removeAll()
    }

    func removeUnseenDiscoveries(forEntryID entryID: UUID) {
        unseenDiscoveries.removeAll { $0.entryID == entryID }
    }

    /// Feeds discoveries recorded by global or individual series refreshes into unseen badge
    /// bookkeeping without posting a notification banner.
    func recordExternalDiscoveries(_ discoveries: [LibraryStore.DiscoveredChapter]) {
        guard !discoveries.isEmpty, !isViewingUpdatesTab else { return }
        struct DiscoveryID: Hashable {
            let entryID: UUID
            let chapterURL: String
        }
        var existing = Set(unseenDiscoveries.map { DiscoveryID(entryID: $0.entryID, chapterURL: $0.item.chapterURL) })
        for discovery in discoveries {
            let id = DiscoveryID(entryID: discovery.entryID, chapterURL: discovery.item.chapterURL)
            if existing.insert(id).inserted {
                unseenDiscoveries.append(discovery)
            }
        }
    }

    /// Runs an automatic update check on app open if enabled and the throttle window has elapsed.
    func refreshOnOpenIfDue() async {
        let settings = UpdateSettingsKeys.current(from: defaults)
        guard settings.autoRefreshOnOpen else { return }
        await cancelledRunEnded()
        guard activeTask == nil else { return }
        guard SmartUpdatePlanner.shouldAutoRefresh(
            lastChecked: lastCheckedAt,
            now: Date(),
            minimumInterval: settings.minimumAutoRefreshInterval
        ) else { return }

        let (task, _) = startOrJoinRun(trigger: .appOpen)
        await task.value
    }

    /// Runs a manual Smart Update check from the Updates tab, coalescing onto any active run.
    func refreshManually() async {
        await cancelledRunEnded()
        let (task, _) = startOrJoinRun(trigger: .manual)
        await task.value
    }

    /// A run that was cancelled, as iOS does with one in the background, checks nothing more, so a new
    /// check waits for it to end rather than joining it.
    private func cancelledRunEnded() async {
        while let task = activeTask, task.isCancelled { await task.value }
    }

    /// Entry point invoked by SwiftUI's `.backgroundTask(.appRefresh(...))`.
    /// Reschedules the next refresh immediately, coalesces onto an active run, cancels only a task
    /// started by this background invocation on expiration, and always releases promptly on expiry
    /// while keeping the run slot reserved until the worker exits.
    func runBackgroundRefresh() async {
        scheduleBackgroundRefresh()
        let settings = UpdateSettingsKeys.current(from: defaults)
        guard settings.backgroundRefreshEnabled else { return }

        let (task, owned) = startOrJoinRun(trigger: .background)
        let gate = OneShotWaitGate()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if !gate.install(continuation) {
                    continuation.resume()
                    return
                }
                Task {
                    await task.value
                    gate.resume()
                }
            }
        } onCancel: {
            if owned {
                task.cancel()
            }
            gate.resume()
        }
    }

    /// Cancels an in-flight update run; any series already checked stay saved.
    func cancel() {
        activeTask?.cancel()
    }

    // MARK: - Background Task Scheduling

    /// Submits (or cancels) the pending `BGAppRefreshTaskRequest` using the same eligibility rules
    /// as the update pass so disabling Expected Release Schedule does not wait for stale dates.
    func scheduleBackgroundRefresh() {
        let settings = UpdateSettingsKeys.current(from: defaults)
        guard settings.backgroundRefreshEnabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskIdentifier)
            return
        }

        let now = Date()
        let minimumDelay: TimeInterval = 3600 // 1 hour minimum
        let fallbackDelay: TimeInterval = 4 * 3600 // 4 hours default
        let showAdult = defaults.bool(forKey: ExtensionSettings.showAdultKey)
        let candidates = library.updateCandidates(for: settings).map(\.candidate)
        let plan = SmartUpdatePlanner.plan(candidates, settings: settings, showAdult: showAdult, now: now)

        let targetDate: Date
        if plan.totalEligible > 0 {
            targetDate = now.addingTimeInterval(minimumDelay)
        } else if settings.useFetchInterval,
                  let earliestDue = plan.skipped.compactMap({
                      $0.reason == .outsideReleaseWindow ? $0.candidate.nextUpdate : nil
                  }).min() {
            targetDate = max(earliestDue, now.addingTimeInterval(minimumDelay))
        } else {
            targetDate = now.addingTimeInterval(fallbackDelay)
        }

        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskIdentifier)
        request.earliestBeginDate = targetDate
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Expected on iOS Simulator where BGTaskScheduler is unavailable.
            #if DEBUG
            print("[updates] BGTaskScheduler submit skipped: \(error.localizedDescription)")
            #endif
        }
    }

    // MARK: - Notification Permissions & Delivery

    func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationStatus = settings.authorizationStatus
    }

    /// Requests user notification permission; returns true if granted.
    @discardableResult
    func requestNotificationPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let current = await center.notificationSettings()
        switch current.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            notificationStatus = current.authorizationStatus
            return true
        case .denied:
            notificationStatus = .denied
            return false
        case .notDetermined:
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            await refreshNotificationStatus()
            return granted
        @unknown default:
            await refreshNotificationStatus()
            return false
        }
    }

    /// Removes already-delivered Shūkan update notifications from Notification Center
    /// (e.g., when hiding adult content or clearing updates).
    func clearDeliveredUpdateNotifications() {
        let threadID = Self.notificationThreadIdentifier
        Task {
            let center = UNUserNotificationCenter.current()
            let delivered = await center.deliveredNotifications()
            let ids = delivered
                .filter { $0.request.content.threadIdentifier == threadID }
                .map(\.request.identifier)
            if !ids.isEmpty {
                center.removeDeliveredNotifications(withIdentifiers: ids)
            }
        }
    }

    /// Revalidates notification permissions, disclosure settings, and live SwiftData membership
    /// immediately before submitting so removed or newly hidden series are never disclosed.
    private func postGroupedNotification(
        for discoveries: [LibraryStore.DiscoveredChapter],
        allowWhileViewingUpdates: Bool
    ) async {
        guard !discoveries.isEmpty else { return }

        let center = UNUserNotificationCenter.current()
        let auth = await center.notificationSettings()
        notificationStatus = auth.authorizationStatus
        guard auth.authorizationStatus == .authorized
                || auth.authorizationStatus == .provisional
                || auth.authorizationStatus == .ephemeral else { return }

        // Re-check live preferences and membership after awaiting notification settings.
        let settings = UpdateSettingsKeys.current(from: defaults)
        guard settings.notificationsEnabled else { return }
        if !allowWhileViewingUpdates && isViewingUpdatesTab { return }

        let showAdult = defaults.bool(forKey: ExtensionSettings.showAdultKey)
        let adultPackages = Set(library.extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        let context = library.database.mainContext
        let savedEntries = (try? context.fetch(FetchDescriptor<LibraryEntry>())) ?? []
        let savedByID = Dictionary(uniqueKeysWithValues: savedEntries.map { ($0.uuid, $0) })
        let savedUpdates = (try? context.fetch(FetchDescriptor<UpdateEntry>())) ?? []

        struct UpdateKey: Hashable {
            let sourceID: String
            let seriesURL: String
            let package: String
            let chapterURL: String
        }
        let existingUpdateKeys = Set(savedUpdates.map {
            UpdateKey(sourceID: $0.sourceID, seriesURL: $0.seriesURL, package: $0.package, chapterURL: $0.chapterURL)
        })

        let revalidated: [UpdateNotificationItem] = discoveries.compactMap { discovery in
            guard let entry = savedByID[discovery.entryID] else { return nil }
            let key = UpdateKey(
                sourceID: entry.sourceID,
                seriesURL: entry.seriesURL,
                package: entry.package,
                chapterURL: discovery.item.chapterURL
            )
            guard existingUpdateKeys.contains(key) else { return nil }
            let liveAdult = entry.adult || discovery.item.isAdult || adultPackages.contains(entry.package)
            return UpdateNotificationItem(
                seriesKey: entry.uuid.uuidString,
                seriesTitle: entry.title,
                chapterURL: discovery.item.chapterURL,
                chapterName: discovery.item.chapterName,
                isAdult: liveAdult
            )
        }

        guard let payload = UpdateNotificationSummary.summarize(revalidated, showAdult: showAdult) else { return }

        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = .default
        content.threadIdentifier = Self.notificationThreadIdentifier

        let request = UNNotificationRequest(
            identifier: "shukan.updates.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    // MARK: - Core Update Execution

    /// Synchronously reserves the single active update slot before any suspension point,
    /// coalescing overlapping callers onto the existing task and merging notification intent.
    private func startOrJoinRun(trigger: Trigger) -> (task: Task<Void, Never>, owned: Bool) {
        switch trigger {
        case .background: runWantsBackgroundNotification = true
        case .appOpen: runWantsAppOpenNotification = true
        case .manual: break
        }

        if let existing = activeTask {
            return (existing, false)
        }

        coverTask?.cancel()
        coverTask = nil
        isUpdating = true
        completedCount = 0
        succeededCount = 0
        totalCount = 0
        skippedCount = 0
        failedCount = 0
        newChaptersCount = 0
        currentSeriesTitle = nil
        currentRunDiscovered = []

        let task = Task { [weak self] in
            guard let self else { return }
            await self.executeUpdate()
        }
        activeTask = task
        return (task, true)
    }

    private func executeUpdate() async {
        defer {
            isUpdating = false
            currentSeriesTitle = nil
            activeTask = nil
            runWantsBackgroundNotification = false
            runWantsAppOpenNotification = false
        }

        await library.extensions.loadSaved()
        if Task.isCancelled {
            lastRunSummary = RunSummary(checked: 0, skipped: 0, failed: 0, newChapters: 0, cancelled: true)
            return
        }

        // Prune expired updates even if every series is skipped on this pass.
        let now = Date()
        library.pruneOldUpdates(olderThanDays: 90, now: now)

        let settings = UpdateSettingsKeys.current(from: defaults)
        let showAdult = defaults.bool(forKey: ExtensionSettings.showAdultKey)
        let pairs = library.updateCandidates(for: settings)
        let entriesByID = Dictionary(uniqueKeysWithValues: pairs.map { ($0.entry.uuid, $0.entry) })
        let candidates = pairs.map(\.candidate)

        let plan = SmartUpdatePlanner.plan(
            candidates,
            settings: settings,
            showAdult: showAdult,
            now: now
        )

        skippedCount = plan.totalSkipped

        // Build Sendable work batches, keeping only entries that still decode a valid SeriesRoute.
        var workBatches: [SourcePoliteExecutor.SourceBatch<WorkItem>] = []
        var scheduledCount = 0
        for batch in plan.eligibleBySource {
            let items: [WorkItem] = batch.items.compactMap { candidate in
                guard let entry = entriesByID[candidate.id], let route = entry.route else { return nil }
                return WorkItem(
                    entryID: entry.uuid,
                    route: route,
                    sourceID: route.source.id,
                    package: route.package,
                    title: entry.title
                )
            }
            if !items.isEmpty {
                workBatches.append(SourcePoliteExecutor.SourceBatch(sourceID: batch.sourceID, items: items))
                scheduledCount += items.count
            }
        }

        totalCount = scheduledCount

        guard scheduledCount > 0 else {
            if !Task.isCancelled {
                let checkedAt = Date()
                lastCheckedAt = checkedAt
                UpdateSettingsKeys.setLastChecked(checkedAt, in: defaults)
            }
            lastRunSummary = RunSummary(
                checked: 0,
                skipped: skippedCount,
                failed: 0,
                newChapters: 0,
                cancelled: Task.isCancelled
            )
            scheduleBackgroundRefresh()
            return
        }

        let extensions = library.extensions

        _ = await SourcePoliteExecutor.run(
            batches: workBatches,
            maxConcurrentSources: Self.maxConcurrentSources,
            operation: { [weak self] item -> ItemOutcome in
                if Task.isCancelled { return .failed(cancelled: true) }
                guard let self else { return .failed(cancelled: true) }
                guard await self.preFetchRevision(for: item) != nil else { return .removed }
                do {
                    let service = try await extensions.libraryService(package: item.package, source: item.sourceID)
                    try Task.checkCancellation()
                    // Capture the revision immediately before starting this series' fetch so an earlier
                    // SeriesView refresh while queued does not invalidate our result, while any commit
                    // occurring during the fetch still rejects this response as stale.
                    guard let expectedRevision = await self.preFetchRevision(for: item) else { return .removed }
                    // Fetch details and chapters sequentially so the host's default getMangaUpdate
                    // does not issue two concurrent HTTP requests to the same source.
                    let detailsUpdate = try await service.mangaUpdate(
                        item.sourceID,
                        manga: item.route.manga,
                        chapters: [],
                        fetchDetails: true,
                        fetchChapters: false
                    )
                    try Task.checkCancellation()
                    guard await self.preFetchRevision(for: item) != nil else { return .removed }
                    var chapterInput = detailsUpdate.manga
                    chapterInput.url = item.route.manga.url
                    chapterInput.memo = item.route.manga.memo
                    let chaptersUpdate = try await service.mangaUpdate(
                        item.sourceID,
                        manga: chapterInput,
                        chapters: [],
                        fetchDetails: false,
                        fetchChapters: true
                    )
                    try Task.checkCancellation()
                    let merged = MangaUpdate(manga: detailsUpdate.manga, chapters: chaptersUpdate.chapters)
                    let details = SeriesDetails(initial: item.route.manga, update: merged)
                    return .loaded(details, expectedRevision: expectedRevision)
                } catch {
                    if error is LibrarySourceUnavailable, await self.preFetchRevision(for: item) == nil {
                        return .removed
                    }
                    let cancelled = Task.isCancelled || Self.isCancelled(error)
                    return .failed(cancelled: cancelled)
                }
            },
            onItemCompleted: { [weak self] item, outcome in
                await self?.recordCompletedItem(item, outcome: outcome)
            }
        )

        let wasCancelled = Task.isCancelled
        let completedChecks = succeededCount + failedCount

        if !wasCancelled || completedChecks > 0 {
            let checkedAt = Date()
            lastCheckedAt = checkedAt
            UpdateSettingsKeys.setLastChecked(checkedAt, in: defaults)
        }

        lastRunSummary = RunSummary(
            checked: succeededCount,
            skipped: skippedCount,
            failed: failedCount,
            newChapters: newChaptersCount,
            cancelled: wasCancelled
        )

        let discoveredItems = currentRunDiscovered
        currentRunDiscovered = []

        if !discoveredItems.isEmpty && (runWantsBackgroundNotification || runWantsAppOpenNotification) {
            await postGroupedNotification(
                for: discoveredItems,
                allowWhileViewingUpdates: runWantsBackgroundNotification
            )
        }

        scheduleBackgroundRefresh()

        // Artwork is best effort. Finish all chapter commits and notifications first.
        let covers = pendingCovers
        pendingCovers = []
        guard !Task.isCancelled, !covers.isEmpty else { return }
        // Let the update slot clear before fetching artwork. A new check takes priority.
        coverTask = Task(priority: .utility) { [weak self] in
            for item in covers {
                guard !Task.isCancelled else { return }
                await self?.hydrateCover(for: item)
            }
        }
    }

    private func hydrateCover(for item: WorkItem) async {
        guard let entry = library.contents.entry(item.entryID),
              let url = entry.cover, url != entry.cachedCoverURL,
              let revision = preFetchRevision(for: item) else { return }
        let extensions = library.extensions
        let image = await CoverCache.load(source: item.sourceID, package: item.package, urlString: url) {
            try await extensions.libraryService(package: item.package, source: item.sourceID)
        }
        guard !Task.isCancelled, let image, let data = await LibraryCovers.png(image),
              preFetchRevision(for: item) == revision,
              entry.cover == url, entry.cachedCoverURL != url else { return }
        library.write { _ in entry.saveCover(data, url: url) }
    }

    /// Returns the entry's current revision if it is still saved and allowed under the live
    /// adult-visibility setting, or `nil` if removed or hidden.
    private func preFetchRevision(for item: WorkItem) -> Int? {
        let entryID = item.entryID
        guard let entry = library.contents.entry(entryID) else { return nil }
        let showAdult = defaults.bool(forKey: ExtensionSettings.showAdultKey)
        if !showAdult {
            if entry.adult { return nil }
            if let installed = library.extensions.installed.first(where: { $0.packageName == item.package }),
               installed.contentWarning.isAdult {
                return nil
            }
        }
        return library.entryRevision(for: entryID)
    }

    private func recordCompletedItem(_ item: WorkItem, outcome: ItemOutcome) {
        switch outcome {
        case .loaded(let details, let expectedRevision):
            currentSeriesTitle = item.title
            completedCount += 1
            guard let entry = library.contents.entry(item.entryID) else {
                // Entry was removed from the library while this check was in flight.
                return
            }
            switch library.applySeriesUpdate(
                entry: entry,
                route: item.route,
                details: details,
                expectedRevision: expectedRevision,
                now: Date()
            ) {
            case .saved(let added):
                if entry.cover != entry.cachedCoverURL { pendingCovers.append(item) }
                succeededCount += 1
                if !added.isEmpty {
                    currentRunDiscovered.append(contentsOf: added)
                    newChaptersCount += added.count
                    recordExternalDiscoveries(added)
                }
            case .stale:
                // A newer fetch (e.g., from SeriesView) already committed while this check ran.
                break
            case .failed:
                failedCount += 1
            }
        case .removed:
            completedCount += 1
        case .failed(let cancelled):
            if !cancelled {
                currentSeriesTitle = item.title
                completedCount += 1
                failedCount += 1
            }
        }
    }

    private nonisolated static func isCancelled(_ error: any Error) -> Bool {
        if let serviceError = error as? ExtensionServiceError, case .cancelled = serviceError { return true }
        return error is CancellationError
    }
}
