// SPDX-License-Identifier: MPL-2.0

import BackgroundTasks
import Foundation
import ShukanBridge
import ShukanExtensions
import SwiftData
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

/// Handles foreground notification display and tap routing to the Updates tab.
final class UpdateNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    private let onOpenUpdates: @MainActor () -> Void
    private let isViewingUpdates: @MainActor () -> Bool

    init(
        onOpenUpdates: @escaping @MainActor () -> Void,
        isViewingUpdates: @escaping @MainActor () -> Bool
    ) {
        self.onOpenUpdates = onOpenUpdates
        self.isViewingUpdates = isViewingUpdates
        super.init()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let viewing = await MainActor.run { isViewingUpdates() }
        return viewing ? [] : [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run { onOpenUpdates() }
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
        case loaded(SeriesDetails)
        case failed(cancelled: Bool)
    }

    private struct WorkItem: Sendable {
        let entryID: UUID
        let route: SeriesRoute
        let sourceID: SourceID
        let package: String
        let title: String
    }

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
    private(set) var unseenUpdatesCount = 0

    /// Set by `UpdatesView` while visible so foreground auto-refresh avoids redundant banners.
    var isViewingUpdatesTab = false {
        didSet {
            if isViewingUpdatesTab {
                unseenUpdatesCount = 0
            }
        }
    }

    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var succeededCount = 0
    @ObservationIgnored private var currentRunDiscovered: [UpdateNotificationItem] = []

    init(library: LibraryStore, defaults: UserDefaults = .standard) {
        self.library = library
        self.defaults = defaults
        self.lastCheckedAt = UpdateSettingsKeys.lastChecked(from: defaults)
    }

    var progressFraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(max(Double(completedCount) / Double(totalCount), 0), 1)
    }

    /// Runs an automatic update check on app open if enabled and the throttle window has elapsed.
    func refreshOnOpenIfDue() async {
        let settings = UpdateSettingsKeys.current(from: defaults)
        guard settings.autoRefreshOnOpen else { return }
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
        let (task, _) = startOrJoinRun(trigger: .manual)
        await task.value
    }

    /// Entry point invoked by SwiftUI's `.backgroundTask(.appRefresh(...))`.
    /// Reschedules the next refresh immediately, coalesces onto an active run, and binds
    /// expiration cancellation strictly to a task started by this background invocation.
    func runBackgroundRefresh() async {
        scheduleBackgroundRefresh()
        let settings = UpdateSettingsKeys.current(from: defaults)
        guard settings.backgroundRefreshEnabled else { return }

        let (task, owned) = startOrJoinRun(trigger: .background)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            if owned {
                task.cancel()
            }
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
        let candidates = library.updateCandidates().map(\.candidate)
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

    private func postGroupedNotification(for items: [UpdateNotificationItem]) async {
        let settings = UpdateSettingsKeys.current(from: defaults)
        guard settings.notificationsEnabled else { return }

        let showAdult = defaults.bool(forKey: ExtensionSettings.showAdultKey)
        guard let payload = UpdateNotificationSummary.summarize(items, showAdult: showAdult) else { return }

        let center = UNUserNotificationCenter.current()
        let auth = await center.notificationSettings()
        notificationStatus = auth.authorizationStatus
        guard auth.authorizationStatus == .authorized
                || auth.authorizationStatus == .provisional
                || auth.authorizationStatus == .ephemeral else { return }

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
    /// coalescing overlapping callers onto the existing task.
    private func startOrJoinRun(trigger: Trigger) -> (task: Task<Void, Never>, owned: Bool) {
        if let existing = activeTask {
            return (existing, false)
        }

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
            await self.executeUpdate(trigger: trigger)
        }
        activeTask = task
        return (task, true)
    }

    private func executeUpdate(trigger: Trigger) async {
        defer {
            isUpdating = false
            currentSeriesTitle = nil
            activeTask = nil
        }

        await library.extensions.loadSaved()
        if Task.isCancelled {
            lastRunSummary = RunSummary(checked: 0, skipped: 0, failed: 0, newChapters: 0, cancelled: true)
            return
        }

        let now = Date()
        let settings = UpdateSettingsKeys.current(from: defaults)
        let showAdult = defaults.bool(forKey: ExtensionSettings.showAdultKey)
        let pairs = library.updateCandidates()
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
            operation: { item -> ItemOutcome in
                if Task.isCancelled { return .failed(cancelled: true) }
                do {
                    let service = try await extensions.libraryService(package: item.package, source: item.sourceID)
                    try Task.checkCancellation()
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
                    return .loaded(details)
                } catch {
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
        library.pruneOldUpdates(olderThanDays: 90, now: Date())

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

        if !discoveredItems.isEmpty {
            let shouldPostNotification = switch trigger {
            case .background: true
            case .appOpen: !isViewingUpdatesTab
            case .manual: false
            }
            if shouldPostNotification {
                await postGroupedNotification(for: discoveredItems)
            }
        }

        scheduleBackgroundRefresh()
    }

    private func recordCompletedItem(_ item: WorkItem, outcome: ItemOutcome) {
        switch outcome {
        case .loaded(let details):
            currentSeriesTitle = item.title
            completedCount += 1
            succeededCount += 1
            let entryID = item.entryID
            let fetch = FetchDescriptor<LibraryEntry>(predicate: #Predicate { $0.uuid == entryID })
            if let entry = (try? library.database.mainContext.fetch(fetch))?.first {
                let added = library.applySeriesUpdate(
                    entry: entry,
                    route: item.route,
                    details: details,
                    now: Date()
                )
                if !added.isEmpty {
                    currentRunDiscovered.append(contentsOf: added)
                    newChaptersCount += added.count
                    if !isViewingUpdatesTab {
                        unseenUpdatesCount += added.count
                    }
                }
            }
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
